import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 맞붙은 상자 묶음과 상판 높이 맞추기. 배치는 실제 부엌 스캔(2026-12-15 00:11)을 줄인 것:
/// 레인지 쪽 하부장(벽 따라) + 식탁 옆으로 나온 상판(직각) + 모서리장 + 개수대 쪽 하부장, 위 장 두 개, 떨어진 식탁.
@Suite struct JoinedGroupTests {
    let floor: Float = -1.375

    func transform(x: Float, y: Float, z: Float, yaw: Float = 0) -> simd_float4x4 {
        let c = cos(yaw), s = sin(yaw)
        return simd_float4x4(columns: (SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(x, y, z, 1)))
    }

    /// 바닥 기준 아래·위 높이로 RoomPlan 상자를 만든다
    func box(_ id: UUID, _ category: String = "storage", x: Float, z: Float, w: Float, d: Float,
             bottom: Float = 0, top: Float, yaw: Float = 0, counter: Float? = nil,
             layer: ObjectLayer = .fixed) -> LayeredObject {
        var o = LayeredObject(id: "roomplan:\(id.uuidString)", source: .roomPlan, category: category, layer: layer,
                              reason: "t", transform: transform(x: x, y: floor + (bottom + top) / 2, z: z, yaw: yaw),
                              dimensions: SIMD3(w, top - bottom, d))
        if let counter {
            o.cabinet = CabinetInfo(run: 0, index: 1, runWidth: w, depth: nil, parts: [], counterHeight: counter, gaps: [])
        }
        return o
    }

    let wallRun = UUID(), peninsula = UUID(), corner = UUID(), sinkRun = UUID()
    let upperA = UUID(), upperB = UUID(), table = UUID(), farUpper = UUID()

    /// 벽(x = -2) 따라 z 0…1.5에 선 하부장, 그 앞(x = -1.4)에서 +x로 1.06m 나온 상판, 벽 끝 모서리장, 뒤 벽(z = -0.6) 하부장
    var kitchen: [LayeredObject] {
        [
            box(wallRun, x: -1.7, z: 0.75, w: 0.6, d: 1.5, top: 0.912, counter: 0.892),
            box(peninsula, x: -0.87, z: 1.1, w: 1.06, d: 0.8, top: 0.912),
            box(corner, x: -1.7, z: -0.3, w: 0.6, d: 0.6, top: 0.929),
            box(sinkRun, x: -0.3, z: -0.3, w: 2.2, d: 0.6, top: 0.929, counter: 0.909),
            box(upperA, x: -1.8, z: 0.55, w: 0.4, d: 1.5, bottom: 1.6, top: 2.33),
            box(upperB, x: -0.7, z: -0.4, w: 1.8, d: 0.4, bottom: 1.6, top: 2.33),
            box(table, "table", x: -0.5, z: 2.1, w: 1.6, d: 0.85, top: 0.8),
            box(farUpper, x: 3, z: 3, w: 1, d: 0.4, bottom: 1.6, top: 2.3),
        ]
    }

    @Test func groupsTouchingBoxesByBand() throws {
        let groups = HouseTwinSidecar.joinedGroups(objects: kitchen, floorHeight: floor)
        let lower = try #require(groups.first { $0.band == .lower })
        #expect(Set(lower.ids) == [wallRun, peninsula, corner, sinkRun])
        // LiDAR 상판 높이 두 개(89.2, 90.9) 중 가운데 값
        #expect(lower.topAboveFloor == 0.909)
        let upper = try #require(groups.first { $0.band == .upper })
        #expect(Set(upper.ids) == [upperA, upperB])
        // 식탁은 장이 아니고, 떨어진 위 장은 혼자라 묶음이 없다
        #expect(!groups.contains { $0.ids.contains(table) || $0.ids.contains(farUpper) })
        #expect(groups.count == 2)
    }

    @Test func stepTooLargeOrTemporaryIsNotJoined() {
        let a = UUID(), b = UUID(), c = UUID()
        let objects = [
            box(a, x: 0, z: 0, w: 1, d: 0.6, top: 0.9),
            box(b, x: 1, z: 0, w: 1, d: 0.6, top: 0.8),   // 10cm 낮은 식탁 높이 장: 다른 상판
            box(c, x: -1, z: 0, w: 1, d: 0.6, top: 0.9, layer: .temporary),  // 임시 물체는 USDZ에서 빠진다
        ]
        #expect(HouseTwinSidecar.joinedGroups(objects: objects, floorHeight: floor).isEmpty)
    }

    /// CapturedRoom JSON 꼴(필요한 키만)
    func roomJSON(_ objects: [LayeredObject], extra: [[String: Any]] = []) throws -> Data {
        func flat(_ t: simd_float4x4) -> [Double] {
            [t.columns.0, t.columns.1, t.columns.2, t.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }.map(Double.init)
        }
        let items: [[String: Any]] = objects.map { o in
            ["identifier": String(o.id.dropFirst("roomplan:".count)), "category": [o.category: [String: Any]()],
             "transform": flat(o.transform), "dimensions": [o.dimensions.x, o.dimensions.y, o.dimensions.z].map(Double.init)]
        } + extra
        let wall: [String: Any] = ["transform": flat(transform(x: 0, y: floor + 1.17, z: -0.9)), "dimensions": [3.0, 2.34, 0.0]]
        return try JSONSerialization.data(withJSONObject: ["objects": items, "walls": [wall]])
    }

    func read(_ data: Data) throws -> [String: (t: [Float], d: [Float])] {
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var out: [String: (t: [Float], d: [Float])] = [:]
        for o in root["objects"] as? [[String: Any]] ?? [] {
            let t = (o["transform"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.floatValue }
            let d = (o["dimensions"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.floatValue }
            out[o["identifier"] as? String ?? ""] = (t, d)
        }
        return out
    }

    @Test func levelsCounterTopsAndMovesSinkWithThem() throws {
        let sink = UUID()
        let sinkTransform = transform(x: -0.5, y: floor + 0.929 - 0.125, z: -0.3)
        let sinkItem: [String: Any] = [
            "identifier": sink.uuidString, "category": ["sink": [String: Any]()],
            "transform": [sinkTransform.columns.0, sinkTransform.columns.1, sinkTransform.columns.2, sinkTransform.columns.3]
                .flatMap { [$0.x, $0.y, $0.z, $0.w] }.map(Double.init),
            "dimensions": [0.6, 0.25, 0.43],
        ]
        let objects = kitchen
        let groups = HouseTwinSidecar.joinedGroups(objects: objects, floorHeight: floor)
        let target = try #require(groups.first { $0.band == .lower }?.topAboveFloor)
        let result = try HouseTwinSidecar.levelCounters(roomJSON: roomJSON(objects, extra: [sinkItem]), groups: groups)
        let out = try read(result.data)
        for id in [wallRun, peninsula, corner, sinkRun] {
            let o = try #require(out[id.uuidString])
            #expect(abs(o.t[13] + o.d[1] / 2 - (floor + target)) < 0.001, "윗면이 상판 높이")
            #expect(abs(o.t[13] - o.d[1] / 2 - floor) < 0.001, "바닥은 그대로")
        }
        // 위 장·식탁은 그대로
        let upper = try #require(out[upperA.uuidString])
        #expect(abs(upper.d[1] - 0.73) < 0.001)
        #expect(abs(try #require(out[table.uuidString]).d[1] - 0.8) < 0.001)
        // 개수대는 개수대 쪽 하부장이 내려간 만큼 같이 내려간다
        let movedSink = try #require(out[sink.uuidString])
        let sinkMove = result.adjustments.first { $0.id == sink }?.to ?? 99
        #expect(abs(movedSink.t[13] - (sinkTransform.columns.3.y + target - 0.929)) < 0.001, "moved \(movedSink.t[13] - sinkTransform.columns.3.y) adj \(sinkMove) target \(target)")
        // 바꾼 것마다 근거가 남는다
        #expect(result.adjustments.contains { $0.id == sink && $0.field == "y" && $0.source == .lidar })
        #expect(result.adjustments.filter { $0.field == "top" }.count == 4)
    }

    @Test func farOffTopIsLeftAlone() throws {
        let a = UUID(), b = UUID()
        let objects = [box(a, x: 0, z: 0, w: 1, d: 0.6, top: 0.95, counter: 0.86),
                       box(b, x: 1, z: 0, w: 1, d: 0.6, top: 0.95)]
        let groups = HouseTwinSidecar.joinedGroups(objects: objects, floorHeight: floor)
        #expect(groups.first?.topAboveFloor == 0.86)
        // 9cm 차이는 LiDAR 상판이 다른 것(선반 등)을 잰 것일 수 있어 바꾸지 않는다
        let result = try HouseTwinSidecar.levelCounters(roomJSON: roomJSON(objects), groups: groups)
        #expect(result.adjustments.isEmpty)
    }

    @Test func oldSidecarWithoutNewKeysStillDecodes() throws {
        let s = HouseTwinSidecar.make(scan: .init(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), appVersion: "1"),
                                      objects: kitchen, walls: [], floorHeight: floor, levels: nil, alignment: nil,
                                      hasPoints: true)
        #expect(s.joinedGroups?.count == 2)
        var json = try #require(try JSONSerialization.jsonObject(with: HouseTwinSidecar.encoder.encode(s)) as? [String: Any])
        json["joinedGroups"] = nil
        json["adjustments"] = nil
        let old = try HouseTwinSidecar.decoder.decode(HouseTwinSidecar.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.joinedGroups == nil && old.adjustments == nil)
        let round = try HouseTwinSidecar.decoder.decode(HouseTwinSidecar.self, from: HouseTwinSidecar.encoder.encode(s))
        #expect(round == s)
    }

    @Test func usdzNamesFollowCategoryOrder() throws {
        let w0 = UUID(), w1 = UUID(), door = UUID(), s0 = UUID(), fridge = UUID(), s1 = UUID(), washer = UUID()
        func item(_ id: UUID, _ cat: String? = nil) -> [String: Any] {
            var o: [String: Any] = ["identifier": id.uuidString]
            if let cat { o["category"] = [cat: [String: Any]()] }
            return o
        }
        let json = try JSONSerialization.data(withJSONObject: [
            "walls": [item(w0), item(w1)], "doors": [item(door)],
            "objects": [item(s0, "storage"), item(fridge, "refrigerator"), item(s1, "storage"), item(washer, "washerDryer")],
        ])
        let names = try HouseTwinSidecar.usdzNames(roomJSON: json)
        #expect(names == ["Wall0": w0, "Wall1": w1, "Door0": door, "Storage0": s0, "Refrigerator0": fridge,
                          "Storage1": s1, "Washerdryer0": washer])
    }

    @Test func syncBoxesFollowsLeveledUSDZ() throws {
        let objects = kitchen
        let groups = HouseTwinSidecar.joinedGroups(objects: objects, floorHeight: floor)
        let leveled = try HouseTwinSidecar.levelCounters(roomJSON: roomJSON(objects), groups: groups)
        var s = HouseTwinSidecar.make(scan: .init(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), appVersion: "1"),
                                      objects: objects, walls: [], floorHeight: floor, levels: nil, alignment: nil,
                                      hasPoints: true)
        let before = try #require(s.cabinets.first { $0.id == "roomplan:\(wallRun.uuidString)" })
        #expect(abs(before.box.y - 0.912) < 0.001)
        try s.syncBoxes(roomJSON: leveled.data)
        let after = try #require(s.cabinets.first { $0.id == "roomplan:\(wallRun.uuidString)" })
        #expect(abs(after.box.y - 0.909) < 0.001)
        #expect(abs(after.center.y + after.box.y / 2 - (floor + 0.909)) < 0.001)
        #expect(after.scannedMM.h == 909)
    }
}
