import simd

/// 스캔 중 포인트 누적기. 메인 스레드 밖(actor)에서 동작하며 메모리 상한을 지킨다.
///
/// - `softCap`을 넘으면 `compactionVoxel` 크기로 압축(복셀 다운샘플링)해 공간을 확보한다.
/// - 압축 후에도 많이 남으면 다음 압축 복셀을 키운다.
/// - `hardCap`을 넘는 추가는 거부하고 `capReached`를 기록한다.
/// - 가전 둘레(`detail`)는 압축 복셀이 커져도 1cm로 남긴다(앞면 측정용).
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
    }

    private let limits: Limits
    private var points: [ScanPoint] = []
    private var compactionVoxel: Float
    private var accepted = 0
    private var compactions = 0
    private var capReached = false
    private var detail: [DetailRegion] = []

    public init(limits: Limits = Limits()) {
        self.limits = limits
        self.compactionVoxel = limits.compactionVoxel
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
              capReached: capReached, currentCompactionVoxel: compactionVoxel)
    }

    /// 최종 다운샘플링 결과. `detail` 안은 1cm로 남긴다. 누적 데이터는 비운다.
    public func finalize(voxelSize: Float, detail final: [DetailRegion] = []) -> [ScanPoint] {
        let result = VoxelGrid.downsample(points, voxelSize: voxelSize, detail: final)
        points = []
        return result
    }

    private func compact() {
        points = VoxelGrid.downsample(points, voxelSize: compactionVoxel, detail: detail)
        compactions += 1
        if Double(points.count) > Double(limits.softCap) * 0.7 {
            compactionVoxel *= 1.5
        }
    }
}
