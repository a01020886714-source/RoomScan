import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 냉장고 앞면 z = 0(가로 −0.455…0.455), 양옆 장 앞면은 15cm 들어간 z = −0.15.
/// 카메라는 앞(z = 1.5)에서 x를 따라 지나간다. 오른쪽에서 비스듬히 본 프레임은 오른쪽 모서리 밖 10cm에
/// 앞면 깊이 그대로 점을 찍는다(실측 번짐). 정면 프레임은 그 자리를 뚫고 뒤 장을 본다.
@Suite("모서리 번짐 지우기")
struct FreeSpaceVotesTests {
    static let edge: Float = 0.455
    static let smear: Float = 0.10
    static func moved(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(t, 1)
        return m
    }
    let region = DetailRegion(transform: moved(SIMD3(0, 0.9, -0.35)),
                              size: SIMD3(0.91, 1.4, 0.7), margin: DetailRegion.defaultMargin)

    /// 카메라 x에서 본 한 프레임의 점. `smearing`이면 오른쪽 모서리 밖에 번짐을 찍는다
    func frame(cameraX: Float, smearing: Bool, jitter: Float = 0) -> (points: [ScanPoint], origin: SIMD3<Float>) {
        let origin = SIMD3<Float>(cameraX, 0.9, 1.5)
        // 프레임마다 자세·깊이 오차: 이 프레임의 점 전체가 앞뒤로 jitter만큼 밀린다
        var pts: [ScanPoint] = []
        for y in stride(from: Float(0.3), through: 1.5, by: 0.02) {
            for x in stride(from: Float(-0.80), through: 0.80, by: 0.02) {
                if abs(x) <= Self.edge {
                    pts.append(ScanPoint(position: SIMD3(x, y, jitter), color: SIMD3(repeating: 200)))
                    continue
                }
                // 뒤 장 점: 빛줄기가 냉장고 앞면을 지나면 가려진다
                let p = SIMD3<Float>(x, y, -0.15)
                let t = origin.z / (origin.z - p.z)
                let cross = origin.x + (p.x - origin.x) * t
                if abs(cross) <= Self.edge { continue }
                if smearing, cross > Self.edge, cross <= Self.edge + Self.smear {
                    // 번짐: 뒤 장 대신 앞면 깊이(z = 0)에 찍힌다
                    pts.append(ScanPoint(position: SIMD3(cross, y, 0), color: SIMD3(repeating: 200)))
                } else {
                    pts.append(ScanPoint(position: p + SIMD3(0, 0, jitter), color: SIMD3(repeating: 120)))
                }
            }
        }
        return (pts, origin)
    }

    func run(_ order: [(Float, Bool)]) -> (kept: [ScanPoint], removed: [ScanPoint]) {
        var votes = FreeSpaceVotes()
        var all: [ScanPoint] = []
        for (x, smearing) in order {
            let f = frame(cameraX: x, smearing: smearing)
            votes.add(f.points, origin: f.origin, regions: [region])
            all += f.points
        }
        return votes.split(all, regions: [region])
    }

    /// 오른쪽에서 비스듬히 본 프레임(번짐) + 정면·왼쪽 프레임
    var smearFrames: [(Float, Bool)] { stride(from: Float(0.9), through: 1.5, by: 0.1).map { ($0, true) } }
    var clearFrames: [(Float, Bool)] { stride(from: Float(-1.2), through: 0.4, by: 0.1).map { ($0, false) } }

    /// 격자(2cm) 위 실제 앞면 점은 x = −0.44…0.44라 88cm. 장면 위아래 끝(뒤 장 점이 없는 곳)은 빼고 본다
    static let clean: Float = 0.88
    func faceWidth(_ pts: [ScanPoint]) -> Float {
        let xs = pts.filter { abs($0.position.z) < 0.03 && (0.5...1.3).contains($0.position.y) }.map(\.position.x)
        return (xs.max() ?? 0) - (xs.min() ?? 0)
    }

    @Test("번짐 뒤로 정면 프레임이 오면: 번짐을 지우고 앞면 가로는 실제대로")
    func smearThenClear() {
        let (kept, removed) = run(smearFrames + clearFrames)
        let before = faceWidth(kept + removed)
        #expect(before > Self.clean + 0.08, "번짐 포함 \(before)")
        #expect(abs(faceWidth(kept) - Self.clean) <= 0.02, "\(faceWidth(kept))")
        #expect(removed.allSatisfy { $0.position.x > Self.edge - 0.02 })
    }

    @Test("정면 프레임이 먼저, 번짐이 나중이어도 지운다")
    func clearThenSmear() {
        let (kept, _) = run(clearFrames + smearFrames)
        #expect(abs(faceWidth(kept) - Self.clean) <= 0.02, "\(faceWidth(kept))")
    }

    @Test("번짐 없는 스캔: 앞면·뒤 장 점을 지우지 않는다(모서리를 스치는 빛줄기로 깎지 않음)")
    func noSmearKeepsEverything() {
        let (kept, removed) = run(clearFrames + stride(from: Float(0.5), through: 1.5, by: 0.1).map { ($0, false) })
        #expect(removed.isEmpty, "\(removed.count)개 지움, 예: \(removed.prefix(3).map(\.position))")
        #expect(abs(faceWidth(kept) - Self.clean) <= 0.02)
    }

    @Test("비스듬한 빛줄기 + 프레임마다 ±1.5cm 오차: 진짜 앞면·뒤 장을 깎지 않는다(실측 첫 판은 앞면 12% 지움)")
    func obliqueJitterKeepsSurfaces() {
        var votes = FreeSpaceVotes()
        var all: [ScanPoint] = []
        for (i, x) in stride(from: Float(-3), through: 3, by: 0.25).enumerated() {
            let f = frame(cameraX: x, smearing: false, jitter: i % 2 == 0 ? 0.015 : -0.015)
            votes.add(f.points, origin: f.origin, regions: [region])
            all += f.points
        }
        let removed = votes.split(all, regions: [region]).removed
        #expect(Float(removed.count) <= Float(all.count) * 0.005, "\(removed.count)/\(all.count) 지움, 예: \(removed.prefix(3).map(\.position))")
    }

    @Test("가전 둘레 밖은 세지도 지우지도 않는다")
    func outsideRegionUntouched() {
        var votes = FreeSpaceVotes()
        let far = DetailRegion(transform: Self.moved(SIMD3(10, 0, 10)), size: SIMD3(1, 1, 1), margin: 0.3)
        var all: [ScanPoint] = []
        for (x, s) in smearFrames + clearFrames {
            let f = frame(cameraX: x, smearing: s)
            votes.add(f.points, origin: f.origin, regions: [far])
            all += f.points
        }
        #expect(votes.split(all, regions: [far]).removed.isEmpty)
        #expect(votes.split(all, regions: [region]).removed.isEmpty, "빛줄기를 세지 않은 곳은 지울 근거가 없다")
    }

    @Test("누적기: 카메라 위치와 같이 넣으면 끝에서 번짐을 덜어 내고 시간을 잰다")
    func accumulator() async throws {
        let acc = PointAccumulator()
        await acc.setDetail([region])
        for (x, s) in smearFrames + clearFrames {
            let f = frame(cameraX: x, smearing: s)
            _ = await acc.add(f.points, origin: f.origin)
        }
        let stats = await acc.stats()
        #expect(stats.carveMs?.count == smearFrames.count + clearFrames.count)
        #expect(stats.voteCells > 0 && !stats.voteCellsFull)
        let out = await acc.finalizeSplit(voxelSize: 0.02, detail: [region])
        #expect(!out.removed.isEmpty)
        // 프레임 기록: 다시 읽어 같은 기준으로 세면 같은 점을 지운다
        let frames = try #require(try SmearReplay.decode(#require(out.replay)))
        #expect(frames.count == smearFrames.count + clearFrames.count)
        var replayed = FreeSpaceVotes()
        for f in frames { replayed.add(f.points.map { ScanPoint(position: $0, color: .zero) }, origin: f.origin, regions: [region]) }
        let again = (smearFrames + clearFrames).flatMap { frame(cameraX: $0.0, smearing: $0.1).points }
        #expect(replayed.split(again, regions: [region]).removed.count > 0)
        #expect(abs(faceWidth(out.points) - Self.clean) <= 0.02, "\(faceWidth(out.points))")
    }
}
