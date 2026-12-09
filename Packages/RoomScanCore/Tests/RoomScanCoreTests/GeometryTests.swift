import Foundation
import simd
import Testing
@testable import RoomScanCore

/// 배열 기반 깊이 프레임 (테스트 전용)
struct ArrayDepthFrame: DepthFrameSource {
    var depthWidth: Int
    var depthHeight: Int
    var depths: [Float]
    var confidences: [UInt8]?
    var colorFn: @Sendable (Float, Float) -> SIMD3<UInt8> = { _, _ in SIMD3(10, 20, 30) }

    func depth(x: Int, y: Int) -> Float { depths[y * depthWidth + x] }
    func confidence(x: Int, y: Int) -> UInt8? { confidences?[y * depthWidth + x] }
    func color(u: Float, v: Float) -> SIMD3<UInt8> { colorFn(u, v) }
}

/// iPhone LiDAR와 비슷한 비율: 영상 1920×1440, 깊이 256×192
let imageSize = SIMD2<Float>(1920, 1440)
let imageK = simd_float3x3(columns: (SIMD3(1450, 0, 0), SIMD3(0, 1450, 0), SIMD3(955, 725, 1)))

@Suite("카메라 기하")
struct CameraGeometryTests {
    @Test("내부 파라미터를 깊이 해상도로 축소한다")
    func scaleIntrinsics() {
        let k = PinholeIntrinsics(matrix: imageK).scaled(from: imageSize, to: SIMD2(256, 192))
        #expect(abs(k.fx - 1450 * 256 / 1920) < 1e-3)
        #expect(abs(k.fy - 1450 * 192 / 1440) < 1e-3)
        #expect(abs(k.cx - 955 * 256 / 1920) < 1e-3)
        #expect(abs(k.cy - 725 * 192 / 1440) < 1e-3)
    }

    @Test("축소 파라미터 역투영은 영상 좌표 역투영과 같다 (Apple 샘플 방식)")
    func scaledMatchesImageSpace() {
        let full = PinholeIntrinsics(matrix: imageK)
        let small = full.scaled(from: imageSize, to: SIMD2(256, 192))
        for (x, y) in [(0, 0), (100, 50), (255, 191), (128, 96)] {
            let depthPixel = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
            let imagePixel = depthPixel / SIMD2(256, 192) * imageSize
            let a = small.cameraPoint(pixel: depthPixel, depth: 2)
            let b = full.cameraPoint(pixel: imagePixel, depth: 2)
            #expect(simd_distance(a, b) < 1e-4)
        }
    }

    @Test("역투영 후 다시 투영하면 같은 픽셀")
    func roundTrip() {
        let k = PinholeIntrinsics(matrix: imageK)
        let px = SIMD2<Float>(300, 1000)
        let p = k.cameraPoint(pixel: px, depth: 1.7)
        #expect(p.z == -1.7)
        #expect(simd_distance(k.project(cameraPoint: p), px) < 1e-3)
        // 영상 아래쪽 픽셀은 카메라 좌표에서 y가 음수(ARKit: y 위)
        #expect(p.y < 0)
    }

    @Test("YCbCr full range 변환")
    func ycbcr() {
        #expect(YCbCr.rgb(y: 128, cb: 128, cr: 128) == SIMD3(128, 128, 128))
        #expect(YCbCr.rgb(y: 255, cb: 128, cr: 128) == SIMD3(255, 255, 255))
        let red = YCbCr.rgb(y: 76, cb: 85, cr: 255)
        #expect(red.x > 240 && red.y < 10 && red.z < 10)
    }
}

@Suite("깊이 프레임 샘플링")
struct DepthUnprojectionTests {
    @Test("평면 깊이는 카메라 변환을 거쳐 월드의 한 평면에 놓인다")
    func planeToWorld() {
        let frame = ArrayDepthFrame(depthWidth: 256, depthHeight: 192,
                                    depths: Array(repeating: 2.0, count: 256 * 192),
                                    confidences: Array(repeating: 2, count: 256 * 192))
        var camToWorld = matrix_identity_float4x4
        camToWorld.columns.3 = SIMD4(1, 1.5, 0, 1)
        let r = DepthUnprojection.sample(frame, imageIntrinsics: imageK, imageSize: imageSize,
                                         cameraToWorld: camToWorld, config: DepthSamplingConfig(stride: 4))
        #expect(!r.rejectedForLowConfidence)
        #expect(r.points.count == 64 * 48)
        #expect(r.validRatio == 1)
        #expect(r.medianDepth == 2)
        for p in r.points { #expect(abs(p.position.z - -2) < 1e-5) }
        let xs = r.points.map(\.position.x)
        // 수평 시야 ≈ 2·atan(960/1450) → 2m에서 폭 ≈ 2.65m, 카메라 x=1 중심
        #expect(xs.min()! < 1 - 1.2 && xs.max()! > 1 + 1.2)
    }

    @Test("낮은 신뢰도와 범위 밖 깊이를 거르고, 비율이 낮으면 프레임 전체를 거부한다")
    func confidenceFiltering() {
        var depths = Array(repeating: Float(1.5), count: 16 * 12)
        var conf = Array(repeating: UInt8(0), count: 16 * 12)
        for i in 0..<20 { conf[i] = 2 }
        depths[0] = 9 // 범위 밖
        let frame = ArrayDepthFrame(depthWidth: 16, depthHeight: 12, depths: depths, confidences: conf)
        let r = DepthUnprojection.sample(frame, imageIntrinsics: imageK, imageSize: imageSize,
                                         cameraToWorld: matrix_identity_float4x4,
                                         config: DepthSamplingConfig(stride: 1, minValidRatio: 0.15))
        #expect(r.validPixels == 19)
        #expect(r.rejectedForLowConfidence)
        #expect(r.points.isEmpty)
    }

    @Test("NaN 깊이는 버린다")
    func nanDepth() {
        let frame = ArrayDepthFrame(depthWidth: 4, depthHeight: 4,
                                    depths: Array(repeating: .nan, count: 16), confidences: nil)
        let r = DepthUnprojection.sample(frame, imageIntrinsics: imageK, imageSize: imageSize,
                                         cameraToWorld: matrix_identity_float4x4,
                                         config: DepthSamplingConfig(stride: 1))
        #expect(r.validPixels == 0)
        #expect(r.medianDepth == nil)
    }
}

@Suite("복셀 다운샘플링과 누적")
struct VoxelTests {
    @Test("같은 복셀의 점은 평균 위치·평균 색으로 합친다")
    func mergesVoxel() {
        let pts = [
            ScanPoint(position: SIMD3(0.001, 0.001, 0.001), color: SIMD3(0, 0, 0)),
            ScanPoint(position: SIMD3(0.009, 0.009, 0.009), color: SIMD3(200, 100, 50)),
            ScanPoint(position: SIMD3(0.5, 0.5, 0.5), color: SIMD3(1, 2, 3)),
        ]
        let out = VoxelGrid.downsample(pts, voxelSize: 0.01)
        #expect(out.count == 2)
        #expect(simd_distance(out[0].position, SIMD3(0.005, 0.005, 0.005)) < 1e-6)
        #expect(out[0].color == SIMD3(100, 50, 25))
    }

    @Test("음수 좌표도 올바른 복셀로 나눈다")
    func negativeCoordinates() {
        let a = VoxelGrid.key(of: SIMD3(-0.001, 0, 0), size: 0.01)
        let b = VoxelGrid.key(of: SIMD3(0.001, 0, 0), size: 0.01)
        #expect(a != b)
    }

    @Test("라벨은 다수결")
    func labelVote() {
        let pts = [
            ScanPoint(position: .zero, color: .zero, label: .structure),
            ScanPoint(position: .zero, color: .zero, label: .unclassified),
            ScanPoint(position: .zero, color: .zero, label: .unclassified),
        ]
        #expect(VoxelGrid.downsample(pts, voxelSize: 0.1).first?.label == .unclassified)
    }

    @Test("누적기는 soft cap에서 압축하고 hard cap을 넘지 않는다")
    func accumulatorCaps() async {
        let acc = PointAccumulator(limits: .init(softCap: 1000, hardCap: 1500, compactionVoxel: 0.05))
        // 같은 1cm 영역에 몰린 점 → 압축하면 크게 줄어든다
        let dense = (0..<800).map { i in
            ScanPoint(position: SIMD3(Float(i % 10) * 0.001, 0, 0), color: SIMD3(1, 1, 1))
        }
        _ = await acc.add(dense)
        _ = await acc.add(dense)
        var s = await acc.stats()
        #expect(s.compactions == 1)
        #expect(s.count < 1000)
        #expect(!s.capReached)

        // 서로 다른 위치의 점이 계속 들어오면 결국 상한에 걸린다
        for batch in 0..<10 {
            let spread = (0..<400).map { i in
                ScanPoint(position: SIMD3(Float(batch), Float(i) * 0.1, 0), color: SIMD3(1, 1, 1))
            }
            _ = await acc.add(spread)
        }
        s = await acc.stats()
        #expect(s.capReached)
        #expect(s.count <= 1500)
        let final = await acc.finalize(voxelSize: 0.02)
        #expect(!final.isEmpty)
        #expect(await acc.stats().count == 0)
    }
}

@Suite("구조 분석")
struct StructureAnalysisTests {
    @Test("합성 방: 같은 좌표계면 정렬 판정")
    func aligned() {
        let r = StructureAnalysis.alignment(points: SyntheticRoom.points(), structure: SyntheticRoom.structure())
        #expect(r.verdict == .aligned)
        #expect(r.wallCount == 4)
        #expect((r.medianDistance ?? 1) < 0.01)
        #expect(r.inlierRatio > 0.9)
    }

    @Test("합성 방: 20cm 어긋나면 불일치 판정")
    func misaligned() {
        let shifted = SyntheticRoom.points(offset: SIMD3(0.2, 0, 0.2))
        let r = StructureAnalysis.alignment(points: shifted, structure: SyntheticRoom.structure())
        #expect(r.verdict == .misaligned || r.verdict == .insufficientOverlap)
    }

    @Test("구조가 없으면 판정하지 않는다")
    func noStructure() {
        let r = StructureAnalysis.alignment(points: SyntheticRoom.points(), structure: [])
        #expect(r.verdict == .noStructure)
        #expect(StructureAnalysis.label(SyntheticRoom.points(), structure: []).allSatisfy { $0.label == .unknown })
    }

    @Test("RoomPlan이 분류하지 않은 상자를 미분류 기하로 남긴다")
    func unclassifiedCluster() {
        let points = VoxelGrid.downsample(SyntheticRoom.points(spacing: 0.02), voxelSize: 0.02)
        let result = StructureAnalysis.analyze(points: points, structure: SyntheticRoom.structure())
        let labels = Dictionary(grouping: result.points, by: \.label).mapValues(\.count)
        #expect((labels[.structure] ?? 0) > (labels[.unclassified] ?? 0))
        #expect((labels[.object] ?? 0) > 0)
        #expect(result.clusters.count == 1)
        let cluster = try! #require(result.clusters.first)
        let c = SyntheticRoom.unclassifiedBoxCenter
        #expect(simd_distance(SIMD2(cluster.bounds.center.x, cluster.bounds.center.z), SIMD2(c.x, c.z)) < 0.1)
        #expect(cluster.bounds.max.y > 0.45)
    }
}

@Suite("천장·바닥 추정 (실기기 관찰 반영)")
struct LevelTests {
    @Test("천장 점이 벽 윗변보다 9cm 낮아도 구조로 분류하고 거대 미분류 덩어리를 만들지 않는다")
    func droppedCeiling() {
        let points = VoxelGrid.downsample(SyntheticRoom.points(spacing: 0.02, ceilingDrop: 0.09), voxelSize: 0.02)
        let levels = StructureAnalysis.estimatedLevels(points: points,
                                                       walls: SyntheticRoom.structure().filter { $0.kind == .wall })
        #expect(levels.ceilingFromPoints)
        #expect(abs(levels.ceiling! - (SyntheticRoom.height - 0.09)) <= 0.02)
        let result = StructureAnalysis.analyze(points: points, structure: SyntheticRoom.structure())
        #expect(result.clusters.count == 1)
        #expect(simd_reduce_max(result.clusters[0].bounds.size) < 0.7)
    }

    @Test("점이 부족하면 벽 높이를 그대로 쓴다")
    func fallbackToWalls() {
        let levels = StructureAnalysis.estimatedLevels(points: [], walls: SyntheticRoom.structure().filter { $0.kind == .wall })
        #expect(!levels.ceilingFromPoints && !levels.floorFromPoints)
        #expect(levels.ceiling == SyntheticRoom.height)
        #expect(levels.floor == 0)
    }
}

@Suite("깊이 품질 측정")
struct DepthQualityTests {
    @Test("가까운 깊이(렌즈 가림)와 유효 깊이를 구분한다")
    func nearVsValid() {
        var depths = Array(repeating: Float(0.05), count: 64 * 48)
        for i in 0..<(64 * 12) { depths[i] = 2.0 }
        let frame = ArrayDepthFrame(depthWidth: 64, depthHeight: 48, depths: depths,
                                    confidences: Array(repeating: 2, count: 64 * 48))
        let q = DepthUnprojection.quality(frame, stride: 4)
        #expect(q.samples == 16 * 12)
        #expect(abs(q.validRatio - 0.25) < 0.01)
        #expect(abs(q.tooNearRatio - 0.75) < 0.01)
    }
}
