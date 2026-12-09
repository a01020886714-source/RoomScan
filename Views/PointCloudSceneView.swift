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

    final class Coordinator: NSObject {
        var points: SCNNode?
        var ceiling: SCNNode?
        var surfaces: SCNNode?
        var objects: SCNNode?
        var objectNodes: [String: SCNNode] = [:]
        var appliedLayers: [String: ObjectLayer] = [:]
        var mode: DisplayMode = .combined
        var onSelect: (String) -> Void = { _ in }

        /// 물체 상자만 검사한다(벽·바닥은 반투명이라 그 너머 물체를 보고 누르므로 막지 않는다).
        /// 가장 가까운 상자 안에 다른 상자가 들어 있으면(큰 미분류 덩어리 안의 의자 등) 그중 가장 작은 것을 고른다.
        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard mode != .points, let view = recognizer.view as? SCNView else { return }
            let hits = view.hitTest(recognizer.location(in: view), options: [
                .searchMode: SCNHitTestSearchMode.all.rawValue,
                .ignoreHiddenNodes: true,
                .boundingBoxOnly: true,
                .categoryBitMask: PointCloudSceneView.objectCategory,
            ])
            var seen = Set<String>()
            let candidates = hits.compactMap { hit -> SCNNode? in
                guard let id = hit.node.name, objectNodes[id] != nil, seen.insert(id).inserted else { return nil }
                return hit.node
            }
            guard let nearest = candidates.first, let outer = PointCloudSceneView.worldBox(nearest) else { return }
            var pick = nearest
            var pickVolume = Float.greatestFiniteMagnitude
            for node in candidates.dropFirst() {
                guard let box = PointCloudSceneView.worldBox(node), outer.contains(box, tolerance: 0.02) else { continue }
                let volume = box.volume
                if volume < pickVolume {
                    pick = node
                    pickVolume = volume
                }
            }
            if let id = pick.name { onSelect(id) }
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
        if content.points.count > 0 {
            let node = SCNNode(geometry: Self.pointGeometry(content.points))
            scene.rootNode.addChildNode(node)
            c.points = node
        }
        if content.ceiling.count > 0 {
            let node = SCNNode(geometry: Self.pointGeometry(content.ceiling))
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
        context.coordinator.onSelect = onSelect
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.2
        apply(mode, to: context.coordinator)
        SCNTransaction.commit()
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
                Self.style(node, for: layer)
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
            group.addChildNode(node)
        }
        return group
    }

    static let objectCategory = 1 << 1

    /// 노드 상자의 월드 축 정렬 경계 (회전된 RoomPlan 물체 포함)
    static func worldBox(_ node: SCNNode) -> AxisAlignedBox? {
        let (lo, hi) = node.boundingBox
        let a = SIMD3<Float>(lo), b = SIMD3<Float>(hi)
        var corners: [SIMD3<Float>] = []
        for x in [a.x, b.x] { for y in [a.y, b.y] { for z in [a.z, b.z] { corners.append(SIMD3(x, y, z)) } } }
        let world = corners.map { node.simdConvertPosition($0, to: nil) }
        guard let first = world.first else { return nil }
        return AxisAlignedBox(min: world.reduce(first, simd_min), max: world.reduce(first, simd_max))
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
        return node
    }

    /// 가구·가전: 보라 면 · 임시 물체: 반투명 노랑 면 · 확인 필요: 주황 선
    static func style(_ node: SCNNode, for layer: ObjectLayer) {
        guard let m = node.geometry?.firstMaterial else { return }
        m.diffuse.contents = color(for: layer)
        m.fillMode = layer == .review ? .lines : .fill
        m.transparency = layer == .temporary ? 0.55 : 1
    }

    static func color(for layer: ObjectLayer) -> UIColor {
        switch layer {
        case .fixed: .systemPurple
        case .temporary: .systemYellow
        case .review: .systemOrange
        }
    }
}

extension AxisAlignedBox {
    var volume: Float { size.x * size.y * size.z }

    func contains(_ other: AxisAlignedBox, tolerance: Float) -> Bool {
        let lo = min - SIMD3(repeating: tolerance)
        let hi = max + SIMD3(repeating: tolerance)
        return all(other.min .>= lo) && all(other.max .<= hi)
    }
}
