import simd

/// 포인트가 RoomPlan 구조와 어떤 관계인지 나타내는 라벨.
nonisolated public enum PointLabel: UInt8, Sendable, Codable, CaseIterable {
    /// 아직 분석되지 않음 (스캔 중 누적 단계)
    case unknown = 0
    /// 벽·바닥·천장·문·창 평면 위의 점
    case structure = 1
    /// RoomPlan이 분류한 물체 상자 안의 점
    case object = 2
    /// RoomPlan이 설명하지 못한 LiDAR 기하
    case unclassified = 3
}

/// 월드 좌표(ARSession 기준, 미터)에 놓인 컬러 포인트.
nonisolated public struct ScanPoint: Sendable, Equatable {
    public var position: SIMD3<Float>
    public var color: SIMD3<UInt8>
    public var label: PointLabel

    public init(position: SIMD3<Float>, color: SIMD3<UInt8>, label: PointLabel = .unknown) {
        self.position = position
        self.color = color
        self.label = label
    }
}

nonisolated public struct AxisAlignedBox: Sendable, Equatable, Codable {
    public var min: SIMD3<Float>
    public var max: SIMD3<Float>

    public init(min: SIMD3<Float>, max: SIMD3<Float>) {
        self.min = min
        self.max = max
    }

    public var center: SIMD3<Float> { (min + max) * 0.5 }
    public var size: SIMD3<Float> { max - min }

    public static func enclosing(_ points: [ScanPoint]) -> AxisAlignedBox? {
        guard let first = points.first else { return nil }
        var lo = first.position
        var hi = first.position
        for p in points {
            lo = simd_min(lo, p.position)
            hi = simd_max(hi, p.position)
        }
        return AxisAlignedBox(min: lo, max: hi)
    }
}
