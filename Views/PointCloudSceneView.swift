import SceneKit
import SwiftUI
import UIKit

enum DisplayMode: String, CaseIterable, Identifiable {
    case combined = "통합"
    case structure = "구조"
    case points = "포인트"
    var id: String { rawValue }
}

nonisolated struct PointBuffer: Sendable {
    var positions: Data   // Float32 × 3 × count
    var colors: Data      // Float32 × 3 × count (0...1)
    var count: Int

    init(_ points: [ScanPoint]) {
        var pos: [Float] = []
        var col: [Float] = []
        pos.reserveCapacity(points.count * 3)
        col.reserveCapacity(points.count * 3)
        for p in points {
            pos += [p.position.x, p.position.y, p.position.z]
            col += [Float(p.color.x) / 255, Float(p.color.y) / 255, Float(p.color.z) / 255]
        }
        positions = pos.withUnsafeBufferPointer { Data(buffer: $0) }
        colors = col.withUnsafeBufferPointer { Data(buffer: $0) }
        count = points.count
    }
}

/// SceneKit에 넘길 준비가 끝난 데이터. 파일 읽기·변환은 메인 밖에서 만든다.
/// 천장 포인트는 방 안을 가리므로 따로 나눠 켜고 끌 수 있게 한다.
nonisolated struct SceneContent: Sendable {
    var points: PointBuffer
    var ceiling: PointBuffer
    var structure: [StructurePrimitive]
    /// 층을 나눌 물체(RoomPlan 물체 + LiDAR 덩어리). 층은 화면에서 바뀔 수 있어 따로 넘긴다.
    var objects: [LayeredObject]
    var bounds: AxisAlignedBox?

    static let maxDisplayPoints = 600_000
    static let ceilingBand: Float = 0.10

    init(points all: [ScanPoint], structure: [StructurePrimitive], objects: [LayeredObject]) {
        let step = max(1, all.count / Self.maxDisplayPoints)
        let shown = step == 1 ? all : stride(from: 0, to: all.count, by: step).map { all[$0] }

        // 천장 높이: 벽 윗변 최댓값. 구조가 없으면 포인트 높이의 99.5 백분위.
        let walls = structure.filter { $0.kind == .wall }
        var ceilingY = walls.map { $0.transform.translation.y + $0.dimensions.y * 0.5 }.max()
        if ceilingY == nil, shown.count > 100 {
            let ys = shown.map(\.position.y).sorted()
            ceilingY = ys[Int(Double(ys.count - 1) * 0.995)]
        }
        if let ceilingY {
            let threshold = ceilingY - Self.ceilingBand
            points = PointBuffer(shown.filter { $0.position.y < threshold })
            ceiling = PointBuffer(shown.filter { $0.position.y >= threshold })
        } else {
            points = PointBuffer(shown)
            ceiling = PointBuffer([])
        }
        self.structure = structure
        self.objects = objects

        var box = AxisAlignedBox.enclosing(all)
        for s in structure {
            let c = s.transform.translation
            let r = simd_length(s.dimensions) * 0.5
            let b = AxisAlignedBox(min: c - SIMD3(repeating: r), max: c + SIMD3(repeating: r))
            box = box.map { AxisAlignedBox(min: simd_min($0.min, b.min), max: simd_max($0.max, b.max)) } ?? b
        }
        bounds = box
    }

    var pointCount: Int { points.count + ceiling.count }
}

/// 한 손가락 회전, 두 손가락 이동, 핀치 확대. 물체 상자를 한 번 누르면 `onSelect`로 알린다.
struct PointCloudSceneView: UIViewRepresentable {
    let content: SceneContent
    let mode: DisplayMode
    let showCeiling: Bool
    /// 물체 id → 지금 층
    var layers: [String: ObjectLayer] = [:]
    var showTemporary = false
    var onSelect: (String) -> Void = { _ in }
    /// 고른 물체(밝게 강조해 무엇이 골라졌는지 보이게 한다)
    var selectedID: String?
    /// 치수 재기: 켜져 있으면 누른 곳(벽·바닥·물체 표면)의 월드 좌표를 `onMeasure`로 알린다
    var measuring = false
    var measurePoints: [SIMD3<Float>] = []
    var onMeasure: (SIMD3<Float>) -> Void = { _ in }
    /// 벽 앞 빈 공간 강조
    var wallOverlay: WallOverlay?

    struct WallOverlay: Equatable {
        var report: WallSpace.WallReport
        var query: WallSpace.Query
    }

    final class Coordinator: NSObject {
        var points: SCNNode?
        var ceiling: SCNNode?
        var surfaces: SCNNode?
        var objects: SCNNode?
        var objectNodes: [String: SCNNode] = [:]
        var appliedLayers: [String: ObjectLayer] = [:]
        var appliedSelected: String?
        var mode: DisplayMode = .combined
        var onSelect: (String) -> Void = { _ in }
        var measuring = false
        var onMeasure: (SIMD3<Float>) -> Void = { _ in }
        var root: SCNNode?
        var measureNode: SCNNode?
        var appliedMeasure: [SIMD3<Float>] = []
        var overlayNode: SCNNode?
        var appliedOverlay: WallOverlay?

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard mode != .points, let view = recognizer.view as? SCNView else { return }
            if measuring {
                measure(at: recognizer.location(in: view), in: view)
            } else {
                select(at: recognizer.location(in: view), in: view)
            }
        }

        /// 실제 면(삼각형)에 닿은 가장 가까운 점. 포인트 구름은 면이 없어 잴 수 없으므로 뺀다.
        func measure(at location: CGPoint, in view: SCNView) {
            let hits = view.hitTest(location, options: [
                .searchMode: SCNHitTestSearchMode.closest.rawValue,
                .ignoreHiddenNodes: true,
                .categoryBitMask: PointCloudSceneView.surfaceCategory | PointCloudSceneView.objectCategory,
            ])
            if let hit = hits.first { onMeasure(SIMD3<Float>(hit.worldCoordinates)) }
        }

        /// 물체 상자만 검사한다(벽·바닥은 반투명이라 그 너머 물체를 보고 누르므로 막지 않는다).
        /// 면으로 그린 상자(가구·가전·임시)가 선으로 그린 '확인 필요' 덩어리보다 먼저다: 큰 덩어리 선 상자가
        /// 가구·가전을 감싸고 있어도 손가락 아래 보이는 상자를 고른다. 같은 종류끼리는 카메라에서 가장 가까운 것.
        func select(at location: CGPoint, in view: SCNView) {
            let hits = view.hitTest(location, options: [
                .searchMode: SCNHitTestSearchMode.all.rawValue,
                .ignoreHiddenNodes: true,
                .categoryBitMask: PointCloudSceneView.objectCategory,
            ])
            let eye = view.pointOfView.map { SIMD3<Float>($0.worldPosition) } ?? .zero
            var nearest: [String: Float] = [:]
            for hit in hits {
                guard let id = hit.node.name, objectNodes[id] != nil else { continue }
                let d = simd_distance(SIMD3<Float>(hit.worldCoordinates), eye)
                nearest[id] = min(nearest[id] ?? .infinity, d)
            }
            let ordered = nearest.sorted { $0.value < $1.value }.map(\.key)
            let solid = ordered.first { appliedLayers[$0] != .review }
            if let id = solid ?? ordered.first { onSelect(id) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(white: 0.08, alpha: 1)
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true

        let scene = SCNScene()
        let c = context.coordinator
        c.root = scene.rootNode
        if content.points.count > 0 {
            let node = SCNNode(geometry: Self.pointGeometry(content.points))
            node.categoryBitMask = Self.pointCategory
            scene.rootNode.addChildNode(node)
            c.points = node
        }
        if content.ceiling.count > 0 {
            let node = SCNNode(geometry: Self.pointGeometry(content.ceiling))
            node.categoryBitMask = Self.pointCategory
            scene.rootNode.addChildNode(node)
            c.ceiling = node
        }
        c.surfaces = Self.surfaceNode(content.structure.filter { $0.kind.isSurface })
        if !content.objects.isEmpty {
            let group = SCNNode()
            for o in content.objects {
                let node = Self.objectNode(o)
                group.addChildNode(node)
                c.objectNodes[o.id] = node
            }
            c.objects = group
        }
        for n in [c.surfaces, c.objects].compactMap({ $0 }) { scene.rootNode.addChildNode(n) }
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleTap(_:)))
        // 카메라 조작의 두 번 누르기와 겹치지 않게 한다
        for r in view.gestureRecognizers ?? [] {
            if let double = r as? UITapGestureRecognizer, double.numberOfTapsRequired >= 2 { tap.require(toFail: double) }
        }
        view.addGestureRecognizer(tap)

        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.01
        camera.camera?.zFar = 200
        if let b = content.bounds {
            let center = b.center
            let radius = max(simd_length(b.size) * 0.5, 0.5)
            camera.simdPosition = center + SIMD3(radius * 0.6, radius * 1.8, radius * 1.2)
            camera.simdLook(at: center)
            view.defaultCameraController.target = SCNVector3(center)
        }
        scene.rootNode.addChildNode(camera)
        view.scene = scene
        view.pointOfView = camera
        apply(mode, to: c)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        c.onSelect = onSelect
        if c.appliedSelected != selectedID {
            for id in [c.appliedSelected, selectedID].compactMap({ $0 }) {
                c.objectNodes[id]?.geometry?.firstMaterial?.emission.contents =
                    id == selectedID ? UIColor(white: 0.7, alpha: 1) : UIColor.black
            }
            c.appliedSelected = selectedID
        }
        c.measuring = measuring
        c.onMeasure = onMeasure
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.2
        apply(mode, to: c)
        SCNTransaction.commit()
        if c.appliedMeasure != measurePoints {
            c.measureNode?.removeFromParentNode()
            c.measureNode = Self.measureNode(measurePoints)
            if let n = c.measureNode { c.root?.addChildNode(n) }
            c.appliedMeasure = measurePoints
        }
        if c.appliedOverlay != wallOverlay {
            c.overlayNode?.removeFromParentNode()
            c.overlayNode = wallOverlay.map(Self.overlayNode)
            if let n = c.overlayNode { c.root?.addChildNode(n) }
            // 다른 벽을 고르면 그 벽이 보이도록 카메라를 돌린다 (크기만 바꾼 경우는 그대로)
            if let r = wallOverlay?.report, r.id != c.appliedOverlay?.report.id { Self.focus(view, on: r) }
            c.appliedOverlay = wallOverlay
        }
    }

    /// 벽 가운데를 방 안쪽 높은 곳에서 비스듬히 내려다본다(사이 가구에 덜 가린다).
    /// 아래쪽은 시트가 덮으므로 벽보다 조금 아래를 겨눠 벽이 화면 위쪽에 오게 한다.
    static func focus(_ view: SCNView, on r: WallSpace.WallReport) {
        guard let camera = view.pointOfView else { return }
        let target = r.world(u: r.length * 0.5, v: 0.3, y: 0.4)
        let distance = max(r.length * 1.1, 2.5)
        let eye = target + r.inward * distance + SIMD3(0, distance * 1.2, 0)
        let aim = target - SIMD3(0, distance * 0.45, 0)
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.5
        camera.simdPosition = eye
        camera.simdLook(at: aim, up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
        SCNTransaction.commit()
        view.defaultCameraController.target = SCNVector3(target)
    }

    private func apply(_ mode: DisplayMode, to c: Coordinator) {
        c.mode = mode
        switch mode {
        case .combined:
            c.points?.isHidden = false
            c.ceiling?.isHidden = !showCeiling
            c.surfaces?.isHidden = false; c.surfaces?.opacity = 0.3
            c.objects?.isHidden = false; c.objects?.opacity = 0.55
        case .structure:
            c.points?.isHidden = true
            c.ceiling?.isHidden = true
            c.surfaces?.isHidden = false; c.surfaces?.opacity = 0.9
            c.objects?.isHidden = false; c.objects?.opacity = 0.8
        case .points:
            c.points?.isHidden = false
            c.ceiling?.isHidden = !showCeiling
            c.surfaces?.isHidden = true
            c.objects?.isHidden = true
        }
        for o in content.objects {
            guard let node = c.objectNodes[o.id] else { continue }
            let layer = layers[o.id] ?? o.layer
            node.isHidden = layer == .temporary && !showTemporary
            if c.appliedLayers[o.id] != layer {
                Self.style(node, for: layer, appliance: o.isAppliance)
                c.appliedLayers[o.id] = layer
            }
        }
    }

    // MARK: - 지오메트리

    static func pointGeometry(_ buffer: PointBuffer) -> SCNGeometry {
        let n = buffer.count
        let vertices = SCNGeometrySource(data: buffer.positions, semantic: .vertex, vectorCount: n,
                                         usesFloatComponents: true, componentsPerVector: 3,
                                         bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let colors = SCNGeometrySource(data: buffer.colors, semantic: .color, vectorCount: n,
                                       usesFloatComponents: true, componentsPerVector: 3,
                                       bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let indices = (0..<UInt32(n)).map { $0 }
        let element = SCNGeometryElement(indices: indices, primitiveType: .point)
        element.pointSize = 3
        element.minimumPointScreenSpaceRadius = 1
        element.maximumPointScreenSpaceRadius = 4
        let geometry = SCNGeometry(sources: [vertices, colors], elements: [element])
        let material = SCNMaterial()
        material.lightingModel = .constant
        geometry.materials = [material]
        return geometry
    }

    static func color(for p: StructurePrimitive) -> UIColor {
        switch p.kind {
        case .wall: UIColor(white: 0.85, alpha: 1)
        case .door: .systemBrown
        case .window: .systemTeal
        case .opening: .systemGreen
        case .floor: UIColor(white: 0.45, alpha: 1)
        case .object: .systemPurple
        }
    }

    static func material(_ color: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.isDoubleSided = true
        m.lightingModel = .lambert
        return m
    }

    static func surfaceNode(_ surfaces: [StructurePrimitive]) -> SCNNode? {
        guard !surfaces.isEmpty else { return nil }
        let group = SCNNode()
        for s in surfaces {
            // 문·창은 벽 앞으로 살짝 띄워 겹침 깜빡임을 피한다.
            let thickness: CGFloat = s.kind == .wall || s.kind == .floor ? 0.02 : 0.04
            let box = SCNBox(width: CGFloat(max(s.dimensions.x, 0.01)),
                             height: CGFloat(max(s.dimensions.y, 0.01)),
                             length: max(CGFloat(s.dimensions.z), thickness), chamferRadius: 0)
            box.materials = [material(color(for: s))]
            let node = SCNNode(geometry: box)
            node.simdTransform = s.transform
            node.categoryBitMask = surfaceCategory
            group.addChildNode(node)
        }
        return group
    }

    static let objectCategory = 1 << 1
    static let pointCategory = 1 << 2
    static let surfaceCategory = 1 << 3

    /// 누른 점(흰 구)과 두 점 사이 선. 다른 물체에 가려도 보이게 깊이 검사를 끈다.
    static func measureNode(_ points: [SIMD3<Float>]) -> SCNNode? {
        guard !points.isEmpty else { return nil }
        let group = SCNNode()
        let m = SCNMaterial()
        m.diffuse.contents = UIColor.white
        m.lightingModel = .constant
        m.readsFromDepthBuffer = false
        for p in points {
            let s = SCNSphere(radius: 0.025)
            s.materials = [m]
            let n = SCNNode(geometry: s)
            n.simdPosition = p
            n.renderingOrder = 10
            group.addChildNode(n)
        }
        if points.count == 2 {
            let a = points[0], b = points[1]
            let length = simd_length(b - a)
            if length > 0.001 {
                let cylinder = SCNCylinder(radius: 0.008, height: CGFloat(length))
                cylinder.materials = [m]
                let n = SCNNode(geometry: cylinder)
                n.simdPosition = (a + b) * 0.5
                n.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: (b - a) / length)
                n.renderingOrder = 10
                group.addChildNode(n)
            }
        }
        return group
    }

    /// 고른 벽: 파란 밑줄, 들어가는 곳은 요청 크기의 초록 상자, 막힌 곳은 바닥의 빨간 띠
    static func overlayNode(_ overlay: WallOverlay) -> SCNNode {
        let r = overlay.report, q = overlay.query
        let group = SCNNode()
        let yaw = atan2(-r.direction.z, r.direction.x)
        func add(from start: Float, to end: Float, depth: Float, height: Float, v: Float, y: Float,
                 color: UIColor, transparency: CGFloat) {
            let length = end - start
            guard length > 0.005 else { return }
            let box = SCNBox(width: CGFloat(length), height: CGFloat(height), length: CGFloat(depth), chamferRadius: 0)
            let m = SCNMaterial()
            m.diffuse.contents = color
            m.lightingModel = .constant
            m.transparency = transparency
            m.isDoubleSided = true
            box.materials = [m]
            let n = SCNNode(geometry: box)
            n.simdPosition = r.world(u: (start + end) * 0.5, v: v, y: y)
            n.simdOrientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
            n.renderingOrder = 5
            group.addChildNode(n)
        }
        add(from: 0, to: r.length, depth: 0.04, height: 0.04, v: 0.02, y: 0.02, color: .systemBlue, transparency: 1)
        for b in r.blocks {
            add(from: b.start, to: b.end, depth: q.depth, height: 0.02, v: q.depth * 0.5, y: 0.01,
                color: .systemRed, transparency: 0.6)
        }
        for f in r.fits {
            add(from: f.start, to: f.end, depth: q.depth, height: q.height, v: q.depth * 0.5, y: q.height * 0.5,
                color: .systemGreen, transparency: 0.35)
        }
        return group
    }

    /// 물체 상자 하나. 이름에 물체 id를 넣어 눌렀을 때 찾는다.
    static func objectNode(_ o: LayeredObject) -> SCNNode {
        let s = o.dimensions
        let box = SCNBox(width: CGFloat(max(s.x, 0.02)), height: CGFloat(max(s.y, 0.02)),
                         length: CGFloat(max(s.z, 0.02)), chamferRadius: 0)
        box.materials = [material(.systemPurple)]
        let node = SCNNode(geometry: box)
        node.simdTransform = o.transform
        node.name = o.id
        node.categoryBitMask = objectCategory
        // 장 안 파인 곳(열린 칸·열린 선반)을 흰 선 상자로 그린다. 누르기는 바깥 상자가 받는다(이름 없음)
        let inverse = o.transform.inverse
        for p in o.cabinet?.parts ?? [] where p.kind == .recess {
            guard let world = p.worldTransform else { continue }
            let box = SCNBox(width: CGFloat(max(p.width, 0.02)), height: CGFloat(max(p.height, 0.02)),
                             length: CGFloat(max(p.depth, 0.02)), chamferRadius: 0)
            let m = material(.white)
            m.fillMode = .lines
            m.readsFromDepthBuffer = false
            box.materials = [m]
            let child = SCNNode(geometry: box)
            child.simdTransform = inverse * world
            child.renderingOrder = 10
            node.addChildNode(child)
        }
        return node
    }

    /// 가구: 보라 면 · 기존 가전: 청록 면(장과 구별) · 임시 물체: 반투명 노랑 면(가전은 반투명 청록) · 확인 필요: 주황 선
    static func style(_ node: SCNNode, for layer: ObjectLayer, appliance: Bool = false) {
        guard let m = node.geometry?.firstMaterial else { return }
        m.diffuse.contents = appliance && layer != .review ? applianceColor : color(for: layer)
        m.fillMode = layer == .review ? .lines : .fill
        m.transparency = layer == .temporary ? 0.55 : 1
    }

    static let applianceColor = UIColor.systemTeal

    static func color(for layer: ObjectLayer) -> UIColor {
        switch layer {
        case .fixed: .systemPurple
        case .temporary: .systemYellow
        case .review: .systemOrange
        }
    }
}

