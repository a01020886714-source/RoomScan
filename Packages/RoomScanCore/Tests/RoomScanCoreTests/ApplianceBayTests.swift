import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 바닥 y = 0. 뒤 벽은 z = 0 평면(가로 x, 방 안쪽 +z), 장 앞면은 z ≈ 0.58.
/// 오븐 문(60×46)은 바닥에서 87–133cm, 가운데 x = 0.
@Suite("가전 자리 깊이")
struct ApplianceBayTests {
    let wallID = UUID()

    func wall(yaw: Float = 0, center: SIMD3<Float> = SIMD3(0, 1.2, 0), length: Float = 3) -> StructurePrimitive {
        var t = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        t.columns.3 = SIMD4(center, 1)
        return StructurePrimitive(id: yaw == 0 ? wallID : UUID(), kind: .wall, category: "wall",
                                  transform: t, dimensions: SIMD3(length, 2.4, 0))
    }

    func oven() -> LayeredObject {
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(0, 1.1, 0.29, 1)
        let front = FrontMeasure(width: 0.60, height: 0.46, bottomAboveFloor: 0.87, topAboveFloor: 1.33,
                                 center: SIMD2(0, 0), plane: 0.29, method: .contrast, pointCount: 2000)
        return LayeredObject(id: "roomplan:\(UUID().uuidString)", source: .roomPlan, category: "oven",
                             layer: .fixed, reason: "", transform: t, dimensions: SIMD3(0.76, 0.55, 0.58), front: front)
    }

    /// 키 큰 장 앞면(문 자리는 비우고 문은 5mm 안쪽). `tilt`: 앞면이 벽과 틀어진 각(도)
    func cabinet(depth: Float = 0.58, tilt: Float = 0, x: ClosedRange<Float> = -0.6...0.6) -> [ScanPoint] {
        var out: [ScanPoint] = []
        let k = tan(tilt * .pi / 180)
        for px in stride(from: x.lowerBound, through: x.upperBound, by: 0.02) {
            for py in stride(from: Float(0.3), through: 2.0, by: 0.02) {
                let door = abs(px) < 0.3 && py > 0.87 && py < 1.33
                let z = depth + k * px - (door ? 0.005 : 0)
                out.append(ScanPoint(position: SIMD3(px, py, z), color: SIMD3(repeating: door ? 40 : 210)))
            }
        }
        return out
    }

    /// 벽면 점(z = offset)
    func wallPoints(x: ClosedRange<Float>, offset: Float) -> [ScanPoint] {
        var out: [ScanPoint] = []
        for px in stride(from: x.lowerBound, through: x.upperBound, by: 0.02) {
            for py in stride(from: Float(0.2), through: 2.2, by: 0.02) {
                out.append(ScanPoint(position: SIMD3(px, py, offset), color: SIMD3(repeating: 230)))
            }
        }
        return out
    }

    func measure(_ points: [ScanPoint], walls: [StructurePrimitive]? = nil) -> BayDepth? {
        ApplianceBay.annotate([oven()], points: points, structure: walls ?? [wall()], floorHeight: 0)[0].bay
    }

    @Test("장에 가려 벽이 안 보이면: 둘레 장 앞면 → RoomPlan 벽(추정)")
    func hiddenWall() throws {
        let b = try #require(measure(cabinet()))
        #expect(b.frontFrom == .surround && b.backFrom == .roomPlanWall)
        #expect(abs(b.depth - 0.58) <= 0.005)
        #expect(abs(b.tiltDegrees) < 0.5 && b.maxDepth - b.minDepth < 0.005)
        #expect(b.wallID == wallID && b.wallNumber == 1 && b.wallPoints == 0)
    }

    @Test("장 옆에서 벽면이 보이면 그 벽면 위치를 뒤로 쓴다")
    func seenWall() throws {
        // 실제 벽면이 RoomPlan 벽보다 2cm 안쪽
        let b = try #require(measure(cabinet() + wallPoints(x: 0.7...1.2, offset: 0.02)))
        #expect(b.backFrom == .lidarWall && b.wallPoints >= 100)
        #expect(abs(b.depth - 0.56) <= 0.005)
    }

    @Test("가전에서 멀리 떨어진 벽면은 쓰지 않는다(벽이 곧지 않을 수 있다)")
    func farWall() throws {
        let b = try #require(measure(cabinet() + wallPoints(x: 1.0...1.4, offset: 0.06)))
        #expect(b.backFrom == .roomPlanWall)
    }

    @Test("앞면이 벽과 4° 틀어지면 가전 양 끝 깊이 범위를 준다")
    func tilted() throws {
        let b = try #require(measure(cabinet(tilt: 4)))
        #expect(abs(b.tiltDegrees - 4) <= 0.5)
        #expect(abs(b.depth - 0.58) <= 0.01)
        // 문 반폭 0.3m × tan4° ≈ 2.1cm
        #expect(abs(b.minDepth - 0.559) <= 0.005 && abs(b.maxDepth - 0.601) <= 0.005)
    }

    @Test("둘레 장이 안 보이면 가전 앞면을 쓴다")
    func applianceOnly() throws {
        let door = cabinet().filter { abs($0.position.x) < 0.3 && $0.position.y > 0.87 && $0.position.y < 1.33 }
        let b = try #require(measure(door))
        #expect(b.frontFrom == .applianceFront)
        #expect(abs(b.depth - 0.575) <= 0.005)
    }

    @Test("뒤에 앞면과 같은 쪽을 보는 벽이 없으면 재지 않는다")
    func noWallBehind() {
        #expect(measure(cabinet(), walls: [wall(yaw: .pi / 2, center: SIMD3(-1.5, 1.2, 1))]) == nil)
        // 벽이 가전 가로 위치를 지나지 않음
        #expect(measure(cabinet(), walls: [wall(center: SIMD3(3, 1.2, 0), length: 1)]) == nil)
        // 앞면을 못 잰 가전
        var o = oven()
        o.front = nil
        #expect(ApplianceBay.annotate([o], points: cabinet(), structure: [wall()], floorHeight: 0)[0].bay == nil)
    }

    @Test("하우스트윈 정보 파일: 자리 깊이와 출처, 깊이 안내에 함께 적음, 없으면 null")
    func sidecar() throws {
        let objects = ApplianceBay.annotate([oven(), oven()], points: cabinet(), structure: [wall()], floorHeight: 0)
        var second = objects[1]
        second.bay = nil
        let s = HouseTwinSidecar.make(scan: .init(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), appVersion: "1"),
                                      objects: [objects[0], second], walls: [], floorHeight: 0, levels: nil,
                                      alignment: nil, hasPoints: true)
        let bay = try #require(s.appliances[0].bay)
        #expect(abs(bay.depth - 0.58) <= 0.005 && bay.backFrom == .roomPlanWall && bay.frontFrom == .surround)
        #expect(s.appliances[0].scannedMM.d == nil)
        let messages = s.unknowns.filter { $0.kind == .applianceDepth }.map(\.message)
        #expect(messages[0].contains("자리 깊이(둘레 장 앞면→벽 1)는 58cm") && messages[0].contains("RoomPlan 추정"))
        #expect(!messages[1].contains("자리 깊이"))
        let json = String(decoding: try HouseTwinSidecar.encoder.encode(s), as: UTF8.self)
        #expect(json.contains("\"bay\" : null"))
        let back = try HouseTwinSidecar.decoder.decode(HouseTwinSidecar.self, from: Data(json.utf8))
        #expect(back == s)
    }
}
