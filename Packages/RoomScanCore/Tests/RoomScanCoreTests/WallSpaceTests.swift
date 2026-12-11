import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 합성 방(4m × 3m × 2.5m, 바닥 y = 0). 뒷벽은 z = -1.5, 방향 +x, 왼쪽 끝 x = -2 → u = x + 2.
@Suite("벽 앞 빈 공간")
struct WallSpaceTests {
    let walls = SyntheticRoom.structure().filter { $0.kind == .wall }
    let fridge = WallSpace.Query(width: 0.9, depth: 0.7, height: 1.8)
    let washer = WallSpace.Query(width: 0.6, depth: 0.6, height: 0.85)

    func box(_ id: String, center: SIMD3<Float>, size: SIMD3<Float>, layer: ObjectLayer = .fixed,
             bottom: Float? = nil, yaw: Float = 0) -> LayeredObject {
        var t = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        let b = bottom ?? 0
        t.columns.3 = SIMD4(center.x, b + size.y / 2, center.z, 1)
        return LayeredObject(id: id, source: .roomPlan, category: "storage", layer: layer, reason: "",
                             transform: t, dimensions: size, bottomAboveFloor: b, topAboveFloor: b + size.y)
    }

    func opening(_ kind: StructureKind, x: Float, width: Float, bottom: Float, height: Float) -> StructurePrimitive {
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(x, bottom + height / 2, -1.5, 1)
        return StructurePrimitive(kind: kind, category: kind.rawValue, transform: t, dimensions: SIMD3(width, height, 0))
    }

    func backWall(_ reports: [WallSpace.WallReport]) throws -> WallSpace.WallReport {
        try #require(reports.first { abs($0.origin.z + 1.5) < 0.01 })
    }

    func approx(_ a: Float, _ b: Float, _ tol: Float = 0.005) -> Bool { abs(a - b) <= tol }

    @Test("빈 방: 벽 전체가 빈 곳, 모서리에서 만나는 벽은 막지 않음, 긴 벽부터 번호")
    func emptyRoom() throws {
        let r = WallSpace.analyze(structure: walls, objects: [], floorHeight: 0, query: washer)
        #expect(r.count == 4)
        #expect(r.map(\.number) == [1, 2, 3, 4])
        #expect(approx(r[0].length, 4) && approx(r[1].length, 4) && approx(r[2].length, 3))
        for w in r {
            #expect(w.blocks.isEmpty)
            #expect(w.free.count == 1 && approx(w.free[0].length, w.length))
            #expect(w.fits.count == 1)
            #expect(approx(w.height, 2.5))
            // 안쪽 방향은 방 가운데를 향한다
            #expect(simd_dot(SIMD3<Float>(0, 0, 0) - w.origin, w.inward) > 0)
        }
    }

    @Test("벽에 붙은 가구가 그 구간을 막는다")
    func furnitureBlocks() throws {
        let cabinet = box("roomplan:a", center: SIMD3(0, 0, -1.2), size: SIMD3(1.0, 0.9, 0.6))
        let r = try backWall(WallSpace.analyze(structure: walls, objects: [cabinet], floorHeight: 0, query: washer))
        #expect(r.blocks.count == 1)
        #expect(approx(r.blocks[0].start, 1.5) && approx(r.blocks[0].end, 2.5))
        #expect(r.free.count == 2 && approx(r.free[0].length, 1.5) && approx(r.free[1].length, 1.5))
        #expect(r.fits.count == 2)
        let wide = WallSpace.Query(width: 1.6, depth: 0.6, height: 0.85)
        #expect(try backWall(WallSpace.analyze(structure: walls, objects: [cabinet], floorHeight: 0, query: wide)).fits.isEmpty)
    }

    @Test("방 가운데 물건은 요청 깊이 밖이면 막지 않고, 깊이 안이면 막는다")
    func depthBand() throws {
        // 뒷벽에서 0.9–1.5m 떨어진 테이블
        let table = box("roomplan:t", center: SIMD3(0, 0, -0.3), size: SIMD3(1.0, 0.75, 0.6))
        let shallow = try backWall(WallSpace.analyze(structure: walls, objects: [table], floorHeight: 0, query: washer))
        #expect(shallow.blocks.isEmpty)
        let deep = WallSpace.Query(width: 0.6, depth: 1.0, height: 0.85)
        #expect(try backWall(WallSpace.analyze(structure: walls, objects: [table], floorHeight: 0, query: deep)).blocks.count == 1)
    }

    @Test("임시 물체는 막지 않고, 확인 필요는 기본으로 막되 끌 수 있다")
    func layers() throws {
        let temp = box("lidar:1", center: SIMD3(-1, 0, -1.3), size: SIMD3(0.4, 0.3, 0.4), layer: .temporary)
        let review = box("lidar:2", center: SIMD3(1, 0, -1.3), size: SIMD3(0.4, 0.3, 0.4), layer: .review)
        let on = try backWall(WallSpace.analyze(structure: walls, objects: [temp, review], floorHeight: 0, query: washer))
        #expect(on.blocks.map(\.name) == [review.displayName])
        var q = washer
        q.reviewBlocks = false
        let off = try backWall(WallSpace.analyze(structure: walls, objects: [temp, review], floorHeight: 0, query: q))
        #expect(off.blocks.isEmpty)
    }

    @Test("요청 높이 위에 떠 있는 벽장은 아래 공간을 막지 않는다")
    func floatingCabinet() throws {
        let wallCabinet = box("roomplan:w", center: SIMD3(0, 0, -1.35), size: SIMD3(1.2, 0.7, 0.3), bottom: 1.5)
        #expect(try backWall(WallSpace.analyze(structure: walls, objects: [wallCabinet], floorHeight: 0, query: washer)).blocks.isEmpty)
        #expect(try backWall(WallSpace.analyze(structure: walls, objects: [wallCabinet], floorHeight: 0, query: fridge)).blocks.count == 1)
    }

    @Test("문은 항상 막고, 창은 창 아래턱이 요청 높이보다 낮을 때만 막는다")
    func doorsAndWindows() throws {
        let door = opening(.door, x: 1.0, width: 0.9, bottom: 0, height: 2.0)
        let window = opening(.window, x: -1.0, width: 1.2, bottom: 0.9, height: 1.2)
        let low = try backWall(WallSpace.analyze(structure: walls + [door, window], objects: [], floorHeight: 0, query: washer))
        #expect(low.blocks.map(\.name) == ["문"])
        #expect(approx(low.blocks[0].start, 2.55) && approx(low.blocks[0].end, 3.45))
        let tall = try backWall(WallSpace.analyze(structure: walls + [door, window], objects: [], floorHeight: 0, query: fridge))
        #expect(tall.blocks.map(\.name) == ["창", "문"])
        #expect(tall.fits.allSatisfy { $0.length >= 0.9 })
    }

    @Test("벽보다 높은 물건은 들어가지 않는다")
    func tooTall() throws {
        let q = WallSpace.Query(width: 0.6, depth: 0.6, height: 2.6)
        #expect(WallSpace.analyze(structure: walls, objects: [], floorHeight: 0, query: q).allSatisfy { $0.fits.isEmpty })
    }

    @Test("벽 가운데로 들어오는 다른 벽(T자)은 빈 곳을 나눈다")
    func partitionWall() throws {
        var t = SyntheticRoom.rotationY(.pi / 2)
        t.columns.3 = SIMD4(0.5, 1.25, -1.0, 1) // x = 0.5에서 뒷벽에 닿는 1m 칸막이
        let partition = StructurePrimitive(kind: .wall, category: "wall", transform: t, dimensions: SIMD3(1.0, 2.5, 0))
        let r = try backWall(WallSpace.analyze(structure: walls + [partition], objects: [], floorHeight: 0, query: washer))
        #expect(r.free.count == 2)
        #expect(approx(r.free[0].end, 2.5) && approx(r.free[1].start, 2.5))
    }

    @Test("회전된 물체는 바닥 사각형 꼭짓점 범위로 막는다")
    func rotatedObject() throws {
        let rotated = box("roomplan:r", center: SIMD3(0, 0, -1.0), size: SIMD3(0.6, 0.9, 0.6), yaw: .pi / 4)
        let r = try backWall(WallSpace.analyze(structure: walls, objects: [rotated], floorHeight: 0, query: washer))
        let half = 0.3 * Float(2).squareRoot()
        #expect(r.blocks.count == 1)
        #expect(approx(r.blocks[0].start, 2 - half, 0.01) && approx(r.blocks[0].end, 2 + half, 0.01))
    }

    @Test("바닥 높이가 없으면 벽 아랫변을 바닥으로 쓴다")
    func floorFallback() throws {
        let r = WallSpace.analyze(structure: walls, objects: [], floorHeight: nil, query: washer)
        #expect(r.allSatisfy { approx($0.origin.y, 0) })
    }

    @Test("두 점 거리: 전체·수평·수직")
    func measure() {
        let m = Measure.distance(SIMD3(0, 0, 0), SIMD3(3, 1, 4))
        #expect(approx(m.horizontal, 5) && approx(m.vertical, 1) && approx(m.total, Float(26).squareRoot()))
    }
}
