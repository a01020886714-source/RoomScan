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
        #expect(storage.count == 2)
        let sink = try #require(storage.first { $0.cabinet?.index == 1 })
        let info = try #require(sink.cabinet)
        #expect(abs(sink.dimensions.x - 0.74) < 0.06)
        #expect(abs((info.counterHeight ?? 0) - 0.9) < 0.04)
        #expect(abs((info.depth ?? 0) - 0.6) < 0.03)
        let open = info.parts.filter { $0.kind == .recess }.sorted { $0.bottomAboveFloor < $1.bottomAboveFloor }
        #expect(open.count == 2)
        #expect(abs(open[0].depth - 0.6) < 0.03 && abs(open[0].height - 0.65) < 0.05)
        #expect(abs(open[1].depth - 0.25) < 0.03)

        let purifier = try #require(out.first { $0.source == .cabinet && $0.category != "storage" })
        #expect(purifier.applianceHint?.guess == "waterPurifier")
        #expect(purifier.applianceHint?.reasons.contains(.purifierSize) == true)
        #expect(abs(purifier.dimensions.x - 0.32) < 0.02)
        #expect(abs(purifier.dimensions.y - 1.33) < 0.04)
        #expect(purifier.displayName.contains("정수기"))
        // 정수기 칸 장 상자는 정수기 위(선반)만
        let shelf = try #require(storage.first { $0.cabinet?.index == 2 })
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
        #expect(!out.contains { $0.source == .cabinet })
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
        #expect(s.cabinets.filter { $0.kind == "storage" }.count == 2)
        let cand = try #require(s.cabinets.first { $0.kind == "applianceCandidate" })
        #expect(cand.guess == "waterPurifier" && !cand.depthKnown && cand.scannedMM.d == nil)
        #expect(s.unknowns.contains { $0.kind == .applianceCandidate && $0.target == cand.id })
        let json = try HouseTwinSidecar.encoder.encode(s)
        #expect(try HouseTwinSidecar.decoder.decode(HouseTwinSidecar.self, from: json) == s)
    }
}
