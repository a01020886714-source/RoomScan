import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 합성 도면: 중심선 6m × 4m, 두께 0.2. 오른쪽 벽에서 안쪽으로 1.5m 가벽(두께 0.1, y = 2.5).
/// 방 안쪽 면: 아래 y = 0.1, 오른쪽 x = 5.9, 위 y = 3.9, 왼쪽 x = 0.1, 가벽 y = 2.45 / 2.55.
@Suite("도면 + 스캔 합치기")
struct PlanFusionTests {
    typealias V = SIMD2<Double>
    let plan: [PlanFusion.PlanWall] = [
        .init(id: "bottom", start: V(0, 0), end: V(6, 0), thickness: 0.2),
        .init(id: "right", start: V(6, 0), end: V(6, 4), thickness: 0.2),
        .init(id: "top", start: V(6, 4), end: V(0, 4), thickness: 0.2),
        .init(id: "left", start: V(0, 4), end: V(0, 0), thickness: 0.2),
        .init(id: "stub", start: V(6, 2.5), end: V(4.5, 2.5), thickness: 0.1),
    ]
    /// 스캔 좌표 → 도면 좌표
    let truth = PlanFusion.Pose(angle: 0.5, translation: V(3, -2))

    /// 실제 방의 면(도면 좌표)을 스캔 좌표로 옮긴다.
    func face(_ id: Int, _ a: V, _ b: V, inward: V) -> PlanFusion.ScanFace {
        let inv = PlanFusion.Pose(angle: -truth.angle, translation: .zero)
        return .init(id: id, start: inv.rotate(a - truth.translation), end: inv.rotate(b - truth.translation),
                     inward: inv.rotate(inward))
    }

    func room(top: Double = 3.9, stubFaces: (Double, Double) = (2.45, 2.55),
              skip: Set<Int> = [], extra: [PlanFusion.ScanFace] = []) -> [PlanFusion.ScanFace] {
        let all = [
            face(0, V(0.1, 0.1), V(5.9, 0.1), inward: V(0, 1)),
            face(1, V(5.9, 0.1), V(5.9, stubFaces.0), inward: V(-1, 0)),
            face(2, V(5.9, stubFaces.1), V(5.9, top), inward: V(-1, 0)),
            face(3, V(5.9, top), V(0.1, top), inward: V(0, -1)),
            face(4, V(0.1, top), V(0.1, 0.1), inward: V(1, 0)),
            face(5, V(5.9, stubFaces.0), V(4.5, stubFaces.0), inward: V(0, -1)),
            face(6, V(4.5, stubFaces.1), V(5.9, stubFaces.1), inward: V(0, 1)),
        ]
        return all.filter { !skip.contains($0.id) } + extra
    }

    func offsets(_ a: PlanFusion.Alignment, _ wall: String) -> [Double] {
        a.matches.filter { $0.wallID == wall }.map(\.offset)
    }

    @Test("도면과 같은 방: 회전·이동을 되찾고 모든 벽이 스캔으로 확인됨")
    func exactRoom() throws {
        let a = try #require(PlanFusion.align(plan: plan, faces: room()))
        #expect(abs(a.pose.angle - truth.angle) < 0.005)
        #expect(simd_distance(a.pose.translation, truth.translation) < 0.01)
        #expect(a.planOnly.isEmpty)
        #expect(a.extraFaces.isEmpty)
        for m in a.matches { #expect(abs(m.offset) < 0.01) }
        #expect(abs(a.matchedLength - a.faceLength) < 0.05)
    }

    @Test("실제 위쪽 벽이 도면보다 5cm 나와 있으면: 정렬은 다수에 맞추고 그 벽만 +5cm로 보고, 합치면 옮겨짐")
    func shiftedWall() throws {
        let a = try #require(PlanFusion.align(plan: plan, faces: room(top: 3.85)))
        #expect(simd_distance(a.pose.translation, truth.translation) < 0.01)
        for o in offsets(a, "top") { #expect(abs(o - 0.05) < 0.01) }
        for o in offsets(a, "bottom") { #expect(abs(o) < 0.01) }

        let fused = PlanFusion.fuse(plan: plan, alignment: a)
        let top = try #require(fused.first { $0.id == "top" })
        #expect(top.source == .scan)
        #expect(abs(top.start.y - 3.95) < 0.01 && abs(top.end.y - 3.95) < 0.01)
        // 이웃 벽 끝도 새 위치에서 만난다
        let left = try #require(fused.first { $0.id == "left" })
        let right = try #require(fused.first { $0.id == "right" })
        #expect(abs(left.start.y - 3.95) < 0.01)
        #expect(abs(right.end.y - 3.95) < 0.01)
    }

    @Test("일부만 스캔: 안 보인 벽은 도면 그대로, '도면만'으로 표시")
    func partialScan() throws {
        let a = try #require(PlanFusion.align(plan: plan, faces: room(skip: [3, 4])))
        #expect(simd_distance(a.pose.translation, truth.translation) < 0.01)
        #expect(Set(a.planOnly) == ["top", "left"])
        let fused = PlanFusion.fuse(plan: plan, alignment: a)
        let left = try #require(fused.first { $0.id == "left" })
        #expect(left.source == .plan && left.seen == 0 && left.shift == 0)
        let bottom = try #require(fused.first { $0.id == "bottom" })
        #expect(bottom.source == .scan && abs(bottom.seen - 5.8) < 0.05)
        let r = try #require(bottom.seenRange)
        #expect(abs(r.lowerBound - 0.1) < 0.01 && abs(r.upperBound - 5.9) < 0.01)
        #expect(left.seenRange == nil)
    }

    @Test("가벽 양면이 보이면 두께를 스캔 값으로")
    func measuredThickness() throws {
        let a = try #require(PlanFusion.align(plan: plan, faces: room(stubFaces: (2.42, 2.58))))
        let stub = try #require(PlanFusion.fuse(plan: plan, alignment: a).first { $0.id == "stub" })
        #expect(abs(stub.thickness - 0.16) < 0.005)
        #expect(abs(stub.start.y - 2.5) < 0.005)
    }

    @Test("도면에 없는 면(가구 앞면)은 짝이 없음으로 남김")
    func extraFace() throws {
        let cabinet = face(99, V(1, 1.0), V(2.5, 1.0), inward: V(0, 1))
        let a = try #require(PlanFusion.align(plan: plan, faces: room(extra: [cabinet])))
        #expect(a.extraFaces == [99])
        #expect(simd_distance(a.pose.translation, truth.translation) < 0.01)
    }

    @Test("RoomPlan 벽에서 만든 면은 방 안쪽을 향함")
    func facesFromStructure() {
        let faces = PlanFusion.faces(from: SyntheticRoom.structure())
        #expect(faces.count == 4)
        for f in faces {
            let mid = (f.start + f.end) / 2
            #expect(simd_dot(-mid, f.inward) > 0)
        }
    }

    @Test("똑같은 방이 둘이면: 스캔에서 바닥이 보인 곳을 도면 벽이 지나가는 쪽은 버린다")
    func openFloorBreaksTie() throws {
        // A(0…4)와 B(4…8)는 같은 크기, 같은 위치에 가벽. B에는 바닥을 가로지르는 칸막이(x = 6)가 더 있다.
        let twin: [PlanFusion.PlanWall] = [
            .init(id: "south", start: V(0, 0), end: V(8, 0), thickness: 0.2),
            .init(id: "east", start: V(8, 0), end: V(8, 3), thickness: 0.2),
            .init(id: "north", start: V(8, 3), end: V(0, 3), thickness: 0.2),
            .init(id: "west", start: V(0, 3), end: V(0, 0), thickness: 0.2),
            .init(id: "middle", start: V(4, 0), end: V(4, 3), thickness: 0.2),
            .init(id: "stubA", start: V(0, 2), end: V(0.8, 2), thickness: 0.1),
            .init(id: "stubB", start: V(4, 2), end: V(4.8, 2), thickness: 0.1),
            .init(id: "partition", start: V(6, 0), end: V(6, 1.5), thickness: 0.1),
        ]
        let faces = [
            face(0, V(0.1, 0.1), V(3.9, 0.1), inward: V(0, 1)),
            face(1, V(3.9, 0.1), V(3.9, 2.9), inward: V(-1, 0)),
            face(2, V(3.9, 2.9), V(0.1, 2.9), inward: V(0, -1)),
            face(3, V(0.1, 2.9), V(0.1, 2.05), inward: V(1, 0)),
            face(4, V(0.1, 1.95), V(0.1, 0.1), inward: V(1, 0)),
            face(5, V(0.1, 1.95), V(0.8, 1.95), inward: V(0, -1)),
            face(6, V(0.8, 2.05), V(0.1, 2.05), inward: V(0, 1)),
        ]
        let inv = PlanFusion.Pose(angle: -truth.angle, translation: .zero)
        var cells: [V] = []
        for x in stride(from: 0.15, through: 3.85, by: 0.05) {
            for y in stride(from: 0.15, through: 2.85, by: 0.05) where !(abs(y - 2) < 0.1 && x < 0.85) {
                cells.append(inv.rotate(V(x, y) - truth.translation))
            }
        }
        let a = try #require(PlanFusion.align(plan: twin, faces: faces,
                                              openFloor: PlanFusion.OpenFloor(cell: 0.05, centers: cells)))
        #expect(simd_distance(a.pose.translation, truth.translation) < 0.02)
        #expect(a.crossedLength < 0.2)
        #expect(a.outsideArea == 0)
        #expect(a.planOnly.contains("partition"))
    }
}
