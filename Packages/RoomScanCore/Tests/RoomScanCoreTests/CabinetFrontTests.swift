import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 사진(사무실 탕비실)과 같은 꼴의 합성 붙박이장: 왼쪽 싱크대 칸(아래 장 · 상판 위 빈칸 · 들어간 윗장),
/// 칸막이, 오른쪽 칸(서 있는 흰 정수기 + 위 열린 선반). 앞면은 로컬 z = 0, 앞은 +z, 바닥 y = 0.
@Suite("장 앞면 칸 나누기")
struct CabinetFrontTests {
    static let teal = SIMD3<UInt8>(50, 85, 92)
    static let white = SIMD3<UInt8>(215, 212, 210)
    static let dark = SIMD3<UInt8>(15, 15, 15)
    static let back = SIMD3<UInt8>(30, 55, 60)

    /// `yaw`만큼 돌리고 `origin`으로 옮긴 합성 장 점. `gap`: 정수기 양옆 틈(m)
    static func cabinet(yaw: Float = 0, origin: SIMD3<Float> = .zero, gap: Float = 0.04, step: Float = 0.01) -> [ScanPoint] {
        var pts: [ScanPoint] = []
        func add(_ x: Float, _ y: Float, _ z: Float, _ c: SIMD3<UInt8>) {
            let r = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
            pts.append(ScanPoint(position: r.act(SIMD3(x, y, z)) + origin, color: c, label: .unclassified))
        }
        let purifier = (0.84 + gap - 0.04)...(1.16 - gap + 0.04)
        for x in stride(from: Float(0), through: 1.24, by: step) {
            for y in stride(from: Float(0.02), through: 2.3, by: step) {
                // 왼쪽 싱크대 칸 0–0.7
                if x < 0.7 {
                    if y < 0.9 || y >= 2.2 { add(x, y, 0, teal) }
                    else if y < 1.55 { add(x, y, -0.6, back) }          // 상판 위 빈칸(뒤 벽)
                    else { add(x, y, -0.25, teal) }                     // 들어간 윗장
                } else if x < 0.8 {
                    add(x, y, 0, teal)                                  // 칸막이
                } else if x < 1.2 {
                    if y >= 2.2 { add(x, y, 0, teal) }
                    else if y >= 1.35 { add(x, y, -0.6, back) }         // 열린 선반
                    else if purifier.contains(x) { add(x, y, 0, y > 1.0 && y < 1.2 ? dark : white) }
                    else { add(x, y, -0.3, dark) }                      // 정수기 옆 틈
                } else {
                    add(x, y, 0, teal)                                  // 오른쪽 옆판
                }
            }
        }
        // 상판 윗면
        for x in stride(from: Float(0), to: 0.7, by: step) {
            for z in stride(from: Float(-0.58), through: 0, by: step) { add(x, 0.9, z, SIMD3(200, 195, 180)) }
        }
        return pts
    }

    static func blob(_ pts: [ScanPoint]) -> LayeredObject {
        let box = AxisAlignedBox.enclosing(pts)!
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(box.center, 1)
        return LayeredObject(id: "lidar:1", source: .lidar, category: "unclassified", layer: .review, reason: "덩어리",
                             transform: t, dimensions: box.size, bottomAboveFloor: box.min.y, topAboveFloor: box.max.y,
                             pointCount: pts.count)
    }

    @Test("싱크대 칸·정수기 칸으로 나누고 파인 곳·상판·정수기 후보를 찾는다", arguments: [Float(0), 0.52])
    func splitsLikePhoto(yaw: Float) throws {
        let pts = Self.cabinet(yaw: yaw, origin: SIMD3(1, 0, -2))
        let out = CabinetFront.split([Self.blob(pts)], points: pts, floorHeight: 0)
        #expect(!out.contains { $0.id == "lidar:1" })
        let storage = out.filter { $0.category == "storage" }
        // 싱크대 칸은 실제 모양대로 아래 장(0–90) · 들어간 윗장(155–220, 25cm 뒤로) · 위 틀(220–230)로, 정수기 칸은 위 틀만
        let sinkPieces = storage.filter { $0.cabinet?.index == 1 }.sorted { ($0.bottomAboveFloor ?? 0) < ($1.bottomAboveFloor ?? 0) }
        #expect(sinkPieces.count == 3, "\(sinkPieces.map { ($0.bottomAboveFloor ?? -1, $0.topAboveFloor ?? -1) })")
        let sink = try #require(sinkPieces.first)
        #expect(sink.id == "cabinet:1-1")
        let info = try #require(sink.cabinet)
        #expect(abs(sink.dimensions.x - 0.74) < 0.06)
        #expect(abs((sink.topAboveFloor ?? 0) - 0.9) < 0.04)
        #expect(abs((info.counterHeight ?? 0) - 0.9) < 0.04)
        #expect(abs((info.depth ?? 0) - 0.6) < 0.03)
        let upper = try #require(sinkPieces.dropFirst().first)
        #expect(abs((upper.bottomAboveFloor ?? 0) - 1.55) < 0.04)
        #expect(abs(upper.dimensions.z - 0.35) < 0.03, "\(upper.dimensions)")
        // 들어간 윗장 앞면은 장 앞면에서 25cm 뒤
        let n = SIMD3<Float>(upper.transform.columns.2.x, 0, upper.transform.columns.2.z)
        let sinkFront = simd_dot(sink.center, n) + sink.dimensions.z / 2
        let upperFront = simd_dot(upper.center, n) + upper.dimensions.z / 2
        #expect(abs(sinkFront - upperFront - 0.25) < 0.03)
        #expect(sinkPieces.last?.displayName.contains("조각") == true)

        // 들어간 공간: 싱크대 위 빈칸(깊이 60) · 들어간 윗장 앞(깊이 25) · 정수기 위 열린 선반(깊이 60)
        let spaces = out.filter(\.isSpace).sorted { ($0.bottomAboveFloor ?? 0) < ($1.bottomAboveFloor ?? 0) }
        #expect(spaces.count == 3, "\(spaces.map(\.displayName))")
        let niche = try #require(spaces.first)
        #expect(abs(niche.dimensions.z - 0.6) < 0.03 && abs(niche.dimensions.y - 0.65) < 0.05)
        #expect(abs((niche.bottomAboveFloor ?? 0) - 0.9) < 0.04)
        #expect(niche.displayName.hasPrefix("들어간 공간"))
        #expect(spaces.contains { abs($0.dimensions.z - 0.25) < 0.03 && abs(($0.bottomAboveFloor ?? 0) - 1.55) < 0.04 })
        #expect(spaces.contains { abs($0.dimensions.z - 0.6) < 0.03 && abs(($0.bottomAboveFloor ?? 0) - 1.35) < 0.04 })
        // 빈 공간 상자는 장 앞면에서 시작해 안쪽으로 들어간다(앞면 = 장 앞면)
        let nicheFront = simd_dot(niche.center, n) + niche.dimensions.z / 2
        #expect(abs(nicheFront - sinkFront) < 0.03)

        let purifier = try #require(out.first { $0.source == .cabinet && $0.category != "storage" })
        #expect(purifier.applianceHint?.guess == "waterPurifier")
        #expect(purifier.applianceHint?.reasons.contains(.purifierSize) == true)
        #expect(abs(purifier.dimensions.x - 0.32) < 0.02)
        #expect(abs(purifier.dimensions.y - 1.33) < 0.04)
        #expect(purifier.displayName.contains("정수기"))
        // 정수기 칸 장 상자는 정수기 위(선반)만
        let shelf = try #require(storage.first { $0.cabinet?.index == 2 })
        #expect(storage.filter { $0.cabinet?.index == 2 }.count == 1)
        #expect((shelf.bottomAboveFloor ?? 0) >= 1.3, "\(shelf.dimensions) \(shelf.bottomAboveFloor ?? -1) \(storage.map { ($0.cabinet!.index, $0.dimensions.x) })")

        let gaps = purifier.cabinet?.gaps ?? []
        #expect(gaps.count == 2)
        for g in gaps { #expect(abs(g.width - 0.04) <= 0.015, "\(g.side) \(g.width)") }
    }

    @Test("RoomPlan이 싱크대장을 잡았으면 그 상자는 두고 근거만 붙이며, 정수기 칸은 따로 만든다")
    func keepsRoomPlanBoxes() throws {
        var pts = Self.cabinet()
        // RoomPlan 싱크대장 상자(아래 장 0–0.9m, 가로 0–0.7) 안 점은 object로
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(0.35, 0.45, -0.3, 1)
        let sinkBase = LayeredObject(id: "roomplan:sink-base", source: .roomPlan, category: "storage", layer: .fixed,
                                     reason: "RoomPlan", transform: t, dimensions: SIMD3(0.7, 0.9, 0.6),
                                     bottomAboveFloor: 0, topAboveFloor: 0.9)
        for i in pts.indices where pts[i].position.x < 0.7 && pts[i].position.y < 0.9 { pts[i].label = .object }
        let rest = pts.filter { $0.label == .unclassified }
        let out = CabinetFront.split([sinkBase, Self.blob(rest)], points: pts, floorHeight: 0)
        let base = try #require(out.first { $0.id == sinkBase.id })
        #expect(base.dimensions == sinkBase.dimensions)
        #expect(abs((base.cabinet?.counterHeight ?? 0) - 0.9) < 0.04)
        #expect(base.cabinet?.parts.contains { $0.kind == .recess && abs($0.depth - 0.6) < 0.03 } == true)
        // 싱크대 칸은 RoomPlan이 잡았으니 새 장 칸은 정수기 칸 위 선반뿐
        let storage = out.filter { $0.source == .cabinet && $0.category == "storage" }
        #expect(storage.count == 1 && (storage.first?.bottomAboveFloor ?? 0) >= 1.3)
        #expect(out.contains { $0.applianceHint?.guess == "waterPurifier" })
    }

    /// 사진(사무실 사물함)과 같은 꼴: 2.4×1.9m 흰 사물함 전체를 RoomPlan이 수납장 상자 하나로 잡았고,
    /// 문 하나(가로 1.2–1.55, 높이 1.45–1.8)가 열려 안 칸(깊이 42cm)이 보이며 문짝은 앞으로 35cm 열려 있다.
    static func lockers(open: Bool = true) -> ([ScanPoint], LayeredObject) {
        var pts: [ScanPoint] = []
        let cubby = { (x: Float, y: Float) in open && x >= 1.2 && x < 1.55 && y >= 1.45 && y < 1.8 }
        for x in stride(from: Float(0), through: 2.4, by: 0.01) {
            for y in stride(from: Float(0.02), through: 1.9, by: 0.01) {
                pts.append(ScanPoint(position: SIMD3(x, y, cubby(x, y) ? -0.42 : 0), color: Self.white, label: .object))
            }
        }
        if open {
            for z in stride(from: Float(0.01), through: 0.35, by: 0.01) {
                for y in stride(from: Float(1.45), to: 1.8, by: 0.01) {
                    pts.append(ScanPoint(position: SIMD3(1.19, y, z), color: Self.white, label: .object))
                }
            }
        }
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(1.2, 0.95, -0.225, 1)
        let box = LayeredObject(id: "roomplan:lockers", source: .roomPlan, category: "storage", layer: .fixed,
                                reason: "RoomPlan", transform: t, dimensions: SIMD3(2.4, 1.9, 0.45),
                                bottomAboveFloor: 0, topAboveFloor: 1.9)
        return (pts, box)
    }

    @Test("RoomPlan이 잡은 사물함도 열린 칸을 찾아 그 상자에 붙인다(크기·깊이·3D 자리)",
          arguments: [false, true])
    func findsOpenLocker(userEdited: Bool) throws {
        let (pts, box) = Self.lockers()
        let out = CabinetFront.split([box], points: pts, floorHeight: 0, keeping: userEdited ? [box.id] : [])
        let lockers = try #require(out.first { $0.id == box.id })
        #expect(lockers.dimensions == box.dimensions)
        let recesses = lockers.cabinet?.parts.filter { $0.kind == .recess } ?? []
        #expect(recesses.count == 1)
        let r = try #require(recesses.first)
        #expect(abs(r.width - 0.35) < 0.04 && abs(r.height - 0.35) < 0.04, "\(r.width) \(r.height)")
        #expect(abs(r.depth - 0.42) < 0.03)
        #expect(abs(r.bottomAboveFloor - 1.45) < 0.03)
        // 3D: 칸 부피 가운데 (1.375, 1.625, -0.21)
        let c = try #require(r.center)
        #expect(simd_distance(c, SIMD3(1.375, 1.625, -0.21)) < 0.04, "\(c)")
        let m = try #require(r.worldTransform)
        #expect(abs(simd_dot(SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z), SIMD3(0, 0, 1)) - 1) < 0.01)
        #expect(lockers.cabinet?.depth.map { abs($0 - 0.42) < 0.03 } == true)
        // 열린 칸은 '들어간 공간' 물체 하나로도 나온다(새 장 칸·가전 후보는 없음)
        let made = out.filter { $0.source == .cabinet }
        #expect(made.count == 1 && made.allSatisfy(\.isSpace))
        let space = try #require(made.first)
        #expect(simd_distance(space.dimensions, SIMD3(0.35, 0.35, 0.42)) < 0.05, "\(space.dimensions)")
        #expect(simd_distance(space.center, SIMD3(1.375, 1.625, -0.21)) < 0.04)
    }

    /// 위 장 · 들어간 가운데 · 아래 장이 한 틀인 가구(가로 0.8m). RoomPlan은 아래 장(0–0.9m)과 위 장(1.5–2.2m)만
    /// 수납장 상자로 잡고, 가운데(0.9–1.5m, 깊이 55cm)는 상자가 없다. 가운데 안쪽 벽은 RoomPlan 벽 점(structure).
    static func upperLower(sides: Bool) -> ([ScanPoint], [LayeredObject]) {
        var pts: [ScanPoint] = []
        for x in stride(from: Float(0), through: 0.8, by: 0.01) {
            for y in stride(from: Float(0.02), through: 2.2, by: 0.01) {
                let side = sides && (x < 0.03 || x > 0.77)
                if side { pts.append(ScanPoint(position: SIMD3(x, y, 0), color: Self.teal, label: .unclassified)) }
                else if y >= 0.9 && y < 1.5 { pts.append(ScanPoint(position: SIMD3(x, y, -0.55), color: Self.back, label: .structure)) }
                else { pts.append(ScanPoint(position: SIMD3(x, y, 0), color: Self.teal, label: .object)) }
            }
        }
        func box(_ id: String, y: ClosedRange<Float>) -> LayeredObject {
            var t = matrix_identity_float4x4
            t.columns.3 = SIMD4(0.4, (y.lowerBound + y.upperBound) / 2, -0.3, 1)
            return LayeredObject(id: id, source: .roomPlan, category: "storage", layer: .fixed, reason: "RoomPlan",
                                 transform: t, dimensions: SIMD3(0.8, y.upperBound - y.lowerBound, 0.6),
                                 bottomAboveFloor: y.lowerBound, topAboveFloor: y.upperBound)
        }
        return (pts, [box("roomplan:lower", y: 0...0.9), box("roomplan:upper", y: 1.5...2.2)])
    }

    @Test("주방처럼 윗장이 아랫장보다 뒤로 들어가 있어도 상판~윗장 밑 띠만 공간으로 잰다")
    func setbackUpperKitchen() throws {
        var pts: [ScanPoint] = []
        for x in stride(from: Float(0), through: 0.8, by: 0.01) {
            for y in stride(from: Float(0.02), through: 2.2, by: 0.01) {
                if y < 0.9 { pts.append(ScanPoint(position: SIMD3(x, y, 0), color: Self.teal, label: .object)) }
                else if y < 1.5 { pts.append(ScanPoint(position: SIMD3(x, y, -0.6), color: Self.back, label: .structure)) }
                else { pts.append(ScanPoint(position: SIMD3(x, y, -0.25), color: Self.white, label: .object)) }
            }
        }
        func box(_ id: String, y: ClosedRange<Float>, front: Float) -> LayeredObject {
            var t = matrix_identity_float4x4
            let depth = 0.6 + front
            t.columns.3 = SIMD4(0.4, (y.lowerBound + y.upperBound) / 2, front - depth / 2, 1)
            return LayeredObject(id: id, source: .roomPlan, category: "storage", layer: .fixed, reason: "RoomPlan",
                                 transform: t, dimensions: SIMD3(0.8, y.upperBound - y.lowerBound, depth),
                                 bottomAboveFloor: y.lowerBound, topAboveFloor: y.upperBound)
        }
        let boxes = [box("roomplan:lower", y: 0...0.9, front: 0), box("roomplan:upper", y: 1.5...2.2, front: -0.25)]
        let out = CabinetFront.split(boxes, points: pts, floorHeight: 0)
        let spaces = out.filter(\.isSpace)
        #expect(spaces.count == 1, "\(spaces.map { ($0.displayName, $0.dimensions) })")
        let space = try #require(spaces.first)
        // 윗장 밑면(1.5) 위로 넘지 않는다
        #expect(abs((space.bottomAboveFloor ?? 0) - 0.9) < 0.03 && abs((space.topAboveFloor ?? 0) - 1.5) < 0.03,
                "\(space.bottomAboveFloor ?? 0)–\(space.topAboveFloor ?? 0)")
        #expect(abs(space.dimensions.z - 0.6) < 0.03, "\(space.dimensions)")
        #expect(abs(space.dimensions.x - 0.8) < 0.05)
    }

    /// 부엌 한 줄: 아랫장(0–0.9, 앞면 z=0, 깊이 0.6) 위 빈 띠(뒤 벽 z=-0.6), 윗장(1.5–2.2)은 `upper` 가로 범위에만 25cm 뒤로 들어가 있다.
    /// 윗장 없는 곳은 천장까지 벽. 상판 위 물건은 제각각 깊이.
    static func kitchenRow(width: Float, upper: ClosedRange<Float>) -> [ScanPoint] {
        var pts: [ScanPoint] = []
        for x in stride(from: Float(0), through: width, by: 0.01) {
            for y in stride(from: Float(0.02), through: 2.3, by: 0.01) {
                if y < 0.9 { pts.append(ScanPoint(position: SIMD3(x, y, 0), color: Self.teal, label: .object)) }
                else if y >= 1.5, y < 2.2, upper.contains(x) {
                    pts.append(ScanPoint(position: SIMD3(x, y, -0.25), color: Self.white, label: .object))
                } else if y < 1.1, Int(x * 10) % 5 == 1 {
                    pts.append(ScanPoint(position: SIMD3(x, y, -0.1 - 0.05 * Float(Int(x * 10) % 3)), color: Self.white, label: .object))
                } else { pts.append(ScanPoint(position: SIMD3(x, y, -0.6), color: Self.back, label: .structure)) }
            }
        }
        return pts
    }

    static func storageBox(_ id: String, x: ClosedRange<Float>, y: ClosedRange<Float>, front: Float, depth: Float,
                           yaw: Float = 0) -> LayeredObject {
        var t = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        t.columns.3 = SIMD4((x.lowerBound + x.upperBound) / 2, (y.lowerBound + y.upperBound) / 2, front - depth / 2, 1)
        return LayeredObject(id: id, source: .roomPlan, category: "storage", layer: .fixed, reason: "RoomPlan",
                             transform: t, dimensions: SIMD3(x.upperBound - x.lowerBound, y.upperBound - y.lowerBound, depth),
                             bottomAboveFloor: y.lowerBound, topAboveFloor: y.upperBound)
    }

    /// RoomPlan 상자가 스캔마다 다르게 잡혀도(윗장 일부만·윗장 빠짐·위아래 한 상자·아랫장 둘·2° 돌아감) 같은 띠가 나온다
    @Test("부엌 띠는 RoomPlan 상자 모양과 상관없이 점으로 잰다", arguments: ["윗장 있음", "윗장 빠짐", "위아래 한 상자", "아랫장 둘", "2도 돌아감"])
    func kitchenBandIndependentOfBoxes(_ variant: String) throws {
        let pts = Self.kitchenRow(width: 2.0, upper: 0.2...1.4)
        let lower = Self.storageBox("roomplan:lower", x: 0...2.0, y: 0...0.9, front: 0, depth: 0.6)
        let upper = Self.storageBox("roomplan:upper", x: 0.2...1.4, y: 1.5...2.2, front: -0.25, depth: 0.35)
        let boxes: [LayeredObject]
        switch variant {
        case "윗장 빠짐": boxes = [lower]
        case "위아래 한 상자": boxes = [Self.storageBox("roomplan:all", x: 0...2.0, y: 0...2.2, front: 0, depth: 0.6)]
        case "아랫장 둘": boxes = [Self.storageBox("roomplan:l1", x: 0...1.1, y: 0...0.9, front: 0, depth: 0.6),
                                 Self.storageBox("roomplan:l2", x: 1.1...2.0, y: 0...0.9, front: 0, depth: 0.6), upper]
        case "2도 돌아감": boxes = [Self.storageBox("roomplan:lower", x: 0...2.0, y: 0...0.9, front: 0, depth: 0.6, yaw: 2 * .pi / 180), upper]
        default: boxes = [lower, upper]
        }
        let spaces = CabinetFront.split(boxes, points: pts, floorHeight: 0).filter(\.isSpace)
        #expect(spaces.count == 1, "\(spaces.map { ($0.displayName, $0.dimensions, $0.bottomAboveFloor ?? 0) })")
        let space = try #require(spaces.first)
        // 윗장이 있는 가로(0.2–1.4)만, 상판(0.9)~윗장 밑(1.5), 뒤 벽까지 60cm
        #expect(abs(space.dimensions.x - 1.2) < 0.08, "\(space.dimensions)")
        #expect(abs((space.bottomAboveFloor ?? 0) - 0.9) < 0.04 && abs((space.topAboveFloor ?? 0) - 1.5) < 0.04,
                "\(space.bottomAboveFloor ?? 0)–\(space.topAboveFloor ?? 0)")
        #expect(abs(space.dimensions.z - 0.6) < 0.04, "\(space.dimensions)")
        #expect(abs(space.center.x - 0.8) < 0.06, "\(space.center)")
    }

    @Test("위·아래 장 사이를 RoomPlan 오븐이 차지하면 빈 공간으로 만들지 않는다")
    func ovenIsNotSpace() {
        var (pts, boxes) = Self.upperLower(sides: true)
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(0.4, 1.2, -0.3, 1)
        boxes.append(LayeredObject(id: "roomplan:oven", source: .roomPlan, category: "oven", layer: .fixed, reason: "RoomPlan",
                                   transform: t, dimensions: SIMD3(0.7, 0.55, 0.55), bottomAboveFloor: 0.92, topAboveFloor: 1.47))
        // 검은 유리문은 LiDAR가 잘 못 봐 안쪽 깊이로 잡힌다(실측 601DC896)
        pts = pts.filter { $0.position.y < 0.9 || $0.position.y >= 1.5 || $0.label != .structure } + pts.filter {
            $0.position.y >= 0.9 && $0.position.y < 1.5 && $0.label == .structure }.map { var p = $0; p.label = .object; return p }
        let out = CabinetFront.split(boxes, points: pts, floorHeight: 0)
        #expect(out.filter(\.isSpace).isEmpty, "\(out.filter(\.isSpace).map(\.displayName))")
    }

    @Test("RoomPlan이 진열장을 바닥부터 꼭대기까지 한 상자로 잡아도 가운데 열린 단을 찾고, 유리문 칸은 뺀다")
    func tallDisplayShelf() throws {
        var pts: [ScanPoint] = []
        for x in stride(from: Float(0), through: 1.4, by: 0.01) {
            for y in stride(from: Float(0.02), through: 2.2, by: 0.01) {
                var z: Float = 0
                var label = PointLabel.object
                if y >= 0.9 && y < 1.15 {
                    // 열린 단: 가운데 물건(앞에서 5cm), 나머지는 뒤판
                    if x >= 0.5 && x < 0.9 { z = -0.05 } else { z = -0.33; label = .structure }
                } else if y >= 1.2 && y < 2.1, Int((x * 100).rounded()) % 30 < 9 {
                    // 유리문 너머 선반(유리 칸 30%)
                    z = -0.2
                }
                pts.append(ScanPoint(position: SIMD3(x, y, z), color: Self.white, label: label))
                pts.append(ScanPoint(position: SIMD3(x, y, -0.37), color: Self.back, label: .structure))
            }
        }
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(0.7, 1.1, -0.175, 1)
        let box = LayeredObject(id: "roomplan:display", source: .roomPlan, category: "storage", layer: .fixed, reason: "RoomPlan",
                                transform: t, dimensions: SIMD3(1.4, 2.2, 0.35), bottomAboveFloor: 0, topAboveFloor: 2.2)
        let out = CabinetFront.split([box], points: pts, floorHeight: 0)
        let spaces = out.filter(\.isSpace)
        #expect(spaces.count == 1, "\(spaces.map { ($0.displayName, $0.dimensions, $0.bottomAboveFloor ?? 0) })")
        let space = try #require(spaces.first)
        #expect(abs((space.bottomAboveFloor ?? 0) - 0.9) < 0.04 && abs(space.dimensions.y - 0.25) < 0.05, "\(space.dimensions)")
        #expect(space.dimensions.x > 1.3)
        #expect(abs(space.dimensions.z - 0.33) < 0.03, "\(space.dimensions)")
    }

    @Test("RoomPlan이 위·아래 장만 잡으면 그 사이 들어간 가운데 공간을 따로 만든다", arguments: [true, false])
    func spaceBetweenUpperAndLower(sides: Bool) throws {
        let (pts, boxes) = Self.upperLower(sides: sides)
        let out = CabinetFront.split(boxes, points: pts, floorHeight: 0)
        // RoomPlan 상자는 그대로
        for b in boxes { #expect(out.first { $0.id == b.id }?.dimensions == b.dimensions) }
        let spaces = out.filter(\.isSpace)
        #expect(spaces.count == 1, "\(spaces.map(\.displayName))")
        let space = try #require(spaces.first)
        #expect(abs(space.dimensions.y - 0.6) < 0.04, "\(space.dimensions)")
        #expect(abs(space.dimensions.z - 0.55) < 0.03)
        #expect(abs(space.dimensions.x - (sides ? 0.74 : 0.8)) < 0.05)
        #expect(abs((space.bottomAboveFloor ?? 0) - 0.9) < 0.03)
        // 아래 장에 상판 높이·장 깊이 근거가 붙는다
        let lower = try #require(out.first { $0.id == "roomplan:lower" })
        #expect(abs((lower.cabinet?.counterHeight ?? 0) - 0.9) < 0.03)
        #expect(lower.cabinet?.depth.map { abs($0 - 0.55) < 0.03 } == true)
        // 빈 공간은 벽 앞 공간을 막지 않는다
        #expect(space.layer == .fixed && space.isSpace && !space.isAppliance)
    }

    @Test("다시 열어도 들어간 공간은 하나씩만, 사용자가 층을 고른 공간은 그대로 남는다")
    func spacesSurviveReopen() {
        let (pts, boxes) = Self.upperLower(sides: true)
        let first = CabinetFront.split(boxes, points: pts, floorHeight: 0)
        let again = CabinetFront.split(first, points: pts, floorHeight: 0)
        #expect(again.filter(\.isSpace).count == 1)
        guard var chosen = first.first(where: { $0.isSpace }) else {
            Issue.record("공간이 없음")
            return
        }
        chosen.layer = .temporary
        chosen.decidedBy = .user
        let saved = first.map { $0.id == chosen.id ? chosen : $0 }
        let reopened = CabinetFront.split(saved, points: pts, floorHeight: 0, keeping: [chosen.id])
        #expect(reopened.filter(\.isSpace).count == 1)
        #expect(reopened.first { $0.id == chosen.id }?.layer == .temporary)
    }

    /// 0.3·0.7: 뒤판이 일부라도(공간 넓이의 15% 넘게) 보이면 그 깊이를 그대로 잰다.
    /// 1.0: 뒤판이 귀퉁이만 보이면 보이는 앞쪽까지만 재고 '이상'으로 적는다.
    @Test("가운데 공간에 물건이 있어도 한 공간으로 재고, 뒤판이 거의 가려지면 '이상'으로 적는다", arguments: [0.3, 0.7, 1.0])
    func itemsInMiddleSpace(hidden: Float) throws {
        var (pts, boxes) = Self.upperLower(sides: true)
        // 가운데 칸 바닥 쪽에 물건(앞면에서 12–24cm 안쪽): 가로의 `hidden` 비율, 높이 0.9–1.2
        let itemEnd = 0.03 + hidden * 0.74
        for i in pts.indices {
            let q = pts[i].position
            if q.y >= 0.9, q.y < 1.2, q.x >= 0.03, q.x < itemEnd, q.z < -0.5 {
                // 물건 앞면은 제각각(10cm 폭마다 12–24cm): 한 면으로 모인 장 앞면과 다르다
                pts[i].position.z = -0.12 - 0.04 * Float(Int(q.x * 10) % 4)
                pts[i].label = .unclassified
            }
        }
        // 뒤판이 거의 가려지면 위쪽 뒤판도 물건 앞면으로
        if hidden > 0.5 {
            for i in pts.indices where pts[i].position.y >= 1.2 && pts[i].position.y < 1.5 && pts[i].position.z < -0.5
                && pts[i].position.x < 0.6 {
                pts[i].position.z = -0.14 - 0.04 * Float(Int(pts[i].position.x * 10) % 4)
                pts[i].label = .unclassified
            }
        }
        let out = CabinetFront.split(boxes, points: pts, floorHeight: 0)
        let spaces = out.filter(\.isSpace)
        #expect(spaces.count == 1, "\(spaces.map { ($0.displayName, $0.dimensions.z) })")
        let space = try #require(spaces.first)
        #expect(abs(space.dimensions.x - 0.74) < 0.05 && abs(space.dimensions.y - 0.6) < 0.04, "\(space.dimensions)")
        let part = try #require(space.cabinet?.parts.first)
        if hidden < 1 {
            #expect(abs(space.dimensions.z - 0.55) < 0.03, "\(space.dimensions.z)")
            #expect(part.depthAtLeast != true)
        } else {
            #expect(part.depthAtLeast == true, "\(space.dimensions.z)")
            #expect(space.dimensions.z < 0.55)
        }
    }

    @Test("칸 안 물건이 뒤판 절반을 가려도 입구를 나누지 않고 관측한 안쪽 깊이를 잰다")
    func partiallyObscuredLocker() throws {
        let (points, box) = Self.lockers()
        var obscured = points.map { point in
            var point = point
            if point.position.z < -0.4, point.position.y < 1.66 {
                point.position.z = -0.15
            }
            return point
        }
        obscured.append(ScanPoint(position: SIMD3(1.30, 1.72, -0.46), color: Self.white, label: .object))
        let result = CabinetFront.split([box], points: obscured, floorHeight: 0)
        let parts = result.first?.cabinet?.parts.filter { $0.kind == .recess } ?? []
        #expect(parts.count == 1)
        let opening = try #require(parts.first)
        #expect(abs(opening.width - 0.35) < 0.04)
        #expect(abs(opening.height - 0.35) < 0.04)
        #expect(abs(opening.depth - 0.42) < 0.03)
    }

    @Test("문이 다 닫힌 사물함에는 파인 곳을 붙이지 않는다")
    func closedLockersHaveNoRecess() {
        let (pts, box) = Self.lockers(open: false)
        let out = CabinetFront.split([box], points: pts, floorHeight: 0)
        let parts = out.first { $0.id == box.id }?.cabinet?.parts ?? []
        #expect(parts.isEmpty)
    }

    @Test("틈이 없으면 0으로 잰다")
    func noGap() throws {
        let pts = Self.cabinet(gap: 0)
        let out = CabinetFront.split([Self.blob(pts)], points: pts, floorHeight: 0)
        let purifier = try #require(out.first { $0.source == .cabinet && $0.category != "storage" })
        for g in purifier.cabinet?.gaps ?? [] { #expect(g.width <= 0.01) }
    }

    @Test("앞면이 없는 덩어리(소파처럼 둥근 것)는 그대로 둔다")
    func keepsBlobWithoutFace() {
        var pts: [ScanPoint] = []
        for a in stride(from: Float(0), to: 2 * .pi, by: 0.02) {
            for y in stride(from: Float(0.02), through: 1.2, by: 0.02) {
                pts.append(ScanPoint(position: SIMD3(cos(a) * 0.5, y, sin(a) * 0.5), color: Self.white, label: .unclassified))
            }
        }
        let blob = Self.blob(pts)
        #expect(CabinetFront.split([blob], points: pts, floorHeight: 0) == [blob])
    }

    @Test("사용자가 고른 덩어리는 나누지 않는다")
    func keepsUserChosenBlob() {
        let pts = Self.cabinet()
        let blob = Self.blob(pts)
        #expect(CabinetFront.split([blob], points: pts, floorHeight: 0, keeping: [blob.id]) == [blob])
    }

    @Test("바닥을 모르면 나누지 않는다")
    func needsFloor() {
        let pts = Self.cabinet()
        let blob = Self.blob(pts)
        #expect(CabinetFront.split([blob], points: pts, floorHeight: nil) == [blob])
    }

    @Test("직접 고른 종류는 규칙이 다시 돌아도 남고, 가전 종류면 가전으로 센다")
    func userKindSurvivesMerge() throws {
        let pts = Self.cabinet()
        let rules = CabinetFront.split([Self.blob(pts)], points: pts, floorHeight: 0)
        let id = try #require(rules.first { $0.category != "storage" }?.id)
        var saved = rules
        let i = saved.firstIndex { $0.id == id }!
        #expect(!saved[i].isAppliance)
        saved[i].userCategory = "waterPurifier"
        let merged = ObjectLayering.merge(rules: rules, saved: saved)
        let o = try #require(merged.first { $0.id == id })
        #expect(o.userCategory == "waterPurifier" && o.isAppliance && o.displayName == "정수기")
        // objects.json 왕복
        let data = try JSONEncoder().encode(ObjectLayerFile(floorHeight: 0, objects: merged))
        let back = try JSONDecoder().decode(ObjectLayerFile.self, from: data)
        #expect(back.all.first { $0.id == id }?.userCategory == "waterPurifier")
        #expect(back.all.first { $0.id == id }?.cabinet == o.cabinet)
    }

    @Test("하우스트윈 정보 파일에 장 칸·가전 후보가 들어간다")
    func sidecarHasCabinets() throws {
        let pts = Self.cabinet()
        let objects = CabinetFront.split([Self.blob(pts)], points: pts, floorHeight: 0)
        let s = HouseTwinSidecar.make(scan: .init(id: UUID(), createdAt: Date(timeIntervalSince1970: 1_765_000_000), appVersion: "t"), objects: objects,
                                      walls: [], floorHeight: 0, levels: nil, alignment: nil, hasPoints: true)
        // 장 조각 4개(싱크대 칸 아래 장·들어간 윗장·위 틀, 정수기 칸 위 틀)와 들어간 공간 3개
        #expect(s.cabinets.filter { $0.kind == "storage" }.count == 4)
        let spaces = s.cabinets.filter { $0.kind == "recessSpace" }
        #expect(spaces.count == 3 && spaces.allSatisfy { $0.depthKnown && $0.scannedMM.d != nil })
        #expect(!s.unknowns.contains { u in u.kind == .cabinetDepth && spaces.contains { $0.id == u.target } })
        let cand = try #require(s.cabinets.first { $0.kind == "applianceCandidate" })
        #expect(cand.guess == "waterPurifier" && !cand.depthKnown && cand.scannedMM.d == nil)
        #expect(s.unknowns.contains { $0.kind == .applianceCandidate && $0.target == cand.id })
        let json = try HouseTwinSidecar.encoder.encode(s)
        #expect(try HouseTwinSidecar.decoder.decode(HouseTwinSidecar.self, from: json) == s)
    }
}
