import Foundation
import simd

/// 스캔 중 포인트 누적기. 메인 스레드 밖(actor)에서 동작하며 메모리 상한을 지킨다.
///
/// - `softCap`을 넘으면 `compactionVoxel` 크기로 압축(복셀 다운샘플링)해 공간을 확보한다.
/// - 압축 후에도 많이 남으면 다음 압축 복셀을 키운다.
/// - `hardCap`을 넘는 추가는 거부하고 `capReached`를 기록한다.
/// - 가전 둘레(`detail`)는 압축 복셀이 커져도 1cm로 남긴다(앞면 측정용).
/// - 카메라 위치를 같이 주면 가전 둘레에서 다른 프레임이 뚫고 지나간 자리(모서리 번짐)를 세어 두었다가
///   `finalizeSplit`에서 덜어 낸다(`FreeSpaceVotes`).
public actor PointAccumulator {
    public struct Limits: Sendable, Equatable {
        public var softCap: Int
        public var hardCap: Int
        public var compactionVoxel: Float

        public init(softCap: Int = 500_000, hardCap: Int = 800_000, compactionVoxel: Float = 0.01) {
            self.softCap = softCap
            self.hardCap = Swift.max(hardCap, softCap)
            self.compactionVoxel = compactionVoxel
        }
    }

    public enum AddOutcome: Sendable, Equatable {
        case accepted(total: Int)
        case capReached(total: Int)
    }

    public struct Stats: Sendable, Equatable {
        public var count: Int
        public var accepted: Int
        public var compactions: Int
        public var capReached: Bool
        public var currentCompactionVoxel: Float
        /// 번짐 세기에 든 시간(프레임당 ms)과 칸 수
        public var carveMs: LatencySummary?
        public var voteCells: Int = 0
        public var voteCellsFull = false
    }

    public struct Final: Sendable {
        /// 저장할 점
        public var points: [ScanPoint]
        /// 번짐으로 보고 덜어 낸 점(가전 둘레, 1cm로 합침). 확인용으로 따로 남긴다
        public var removed: [ScanPoint]
        /// 프레임별 카메라 위치와 가전 둘레 점(`SmearReplay`). 기준을 다시 맞춰 볼 때 쓴다
        public var replay: Data?
    }

    private let limits: Limits
    private var points: [ScanPoint] = []
    private var compactionVoxel: Float
    private var accepted = 0
    private var compactions = 0
    private var capReached = false
    private var detail: [DetailRegion] = []
    private var votes: FreeSpaceVotes
    private var carveLatency = LatencyRecorder(capacity: 2048)
    private var replay = SmearReplay()

    public init(limits: Limits = Limits(), votes: FreeSpaceVotes.Options = .init()) {
        self.limits = limits
        self.compactionVoxel = limits.compactionVoxel
        self.votes = FreeSpaceVotes(options: votes)
    }

    /// 한 프레임의 점과 그 프레임의 카메라 위치(월드)
    public func add(_ newPoints: [ScanPoint], origin: SIMD3<Float>) -> AddOutcome {
        let outcome = add(newPoints)
        if case .accepted = outcome {
            let clock = ContinuousClock()
            let start = clock.now
            votes.add(newPoints, origin: origin, regions: detail)
            if !detail.isEmpty {
                replay.append(origin: origin, points: newPoints.lazy.map(\.position)
                    .filter { p in self.detail.contains { $0.contains(p) } })
            }
            let d = clock.now - start
            carveLatency.record(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
        }
        return outcome
    }

    public func add(_ newPoints: [ScanPoint]) -> AddOutcome {
        if capReached { return .capReached(total: points.count) }
        if points.count + newPoints.count > limits.softCap {
            compact()
        }
        if points.count + newPoints.count > limits.hardCap {
            capReached = true
            return .capReached(total: points.count)
        }
        points.append(contentsOf: newPoints)
        accepted += newPoints.count
        return .accepted(total: points.count)
    }

    /// 스캔 중 RoomPlan이 찾은 가전 둘레. 다음 압축부터 쓴다
    public func setDetail(_ regions: [DetailRegion]) {
        detail = regions
    }

    public func stats() -> Stats {
        Stats(count: points.count, accepted: accepted, compactions: compactions,
              capReached: capReached, currentCompactionVoxel: compactionVoxel,
              carveMs: carveLatency.summary(), voteCells: votes.cellCount, voteCellsFull: votes.full)
    }

    /// 최종 다운샘플링 결과. `detail` 안은 1cm로 남긴다. 누적 데이터는 비운다.
    public func finalize(voxelSize: Float, detail final: [DetailRegion] = []) -> [ScanPoint] {
        finalizeSplit(voxelSize: voxelSize, detail: final).points
    }

    /// 최종 다운샘플링 + 가전 둘레 번짐 덜어 내기. 누적 데이터는 비운다.
    public func finalizeSplit(voxelSize: Float, detail final: [DetailRegion] = []) -> Final {
        let (kept, removed) = votes.split(points, regions: final)
        let recorded = replay.frames.isEmpty ? nil : replay.encode()
        points = []
        votes = FreeSpaceVotes(options: votes.options)
        replay = SmearReplay()
        return Final(points: VoxelGrid.downsample(kept, voxelSize: voxelSize, detail: final),
                     removed: VoxelGrid.downsample(removed, voxelSize: DetailRegion.detailVoxel),
                     replay: recorded)
    }

    private func compact() {
        points = VoxelGrid.downsample(points, voxelSize: compactionVoxel, detail: detail)
        compactions += 1
        if Double(points.count) > Double(limits.softCap) * 0.7 {
            compactionVoxel *= 1.5
        }
    }
}
