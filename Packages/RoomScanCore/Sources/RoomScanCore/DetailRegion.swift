import simd

/// 점을 더 촘촘하게(`VoxelGrid.downsample(_:voxelSize:detail:detailVoxel:)`) 남길 곳.
///
/// 실측(오븐 LG MZ385EBT, 실제 앞면 59.5×45.9cm): 2cm 간격 점으로 잰 앞면이 62.0×46.0cm.
/// 밝기 기준을 바꿔도 61–62cm로 같아 2cm 칸 양자화 오차로 본다. 그래서 가전 둘레만 1cm로 남긴다.
nonisolated public struct DetailRegion: Sendable, Equatable {
    public var toLocal: simd_float4x4
    public var half: SIMD3<Float>
    /// 상자 앞뒤 축(월드, 길이 1). 모서리 번짐을 셀 때 '앞면에서 얼마나 앞인가'를 이 축으로 잰다
    public var normal: SIMD3<Float>

    /// `transform`·`size`: 물체 상자. `margin`만큼 넓힌다(앞면 측정 창 25cm보다 커야 둘레까지 촘촘하다)
    public init(transform: simd_float4x4, size: SIMD3<Float>, margin: Float) {
        toLocal = transform.inverse
        half = size * 0.5 + margin
        let z = SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
        normal = simd_length(z) > 0 ? simd_normalize(z) : SIMD3(0, 0, 1)
    }

    @inline(__always)
    public func contains(_ p: SIMD3<Float>) -> Bool {
        let l = toLocal.transformPoint(p)
        return abs(l.x) <= half.x && abs(l.y) <= half.y && abs(l.z) <= half.z
    }

    /// 앞면을 재는 가전 둘레
    public static let defaultMargin: Float = 0.30
    public static let detailVoxel: Float = 0.01

    public static func appliances(in structure: [StructurePrimitive], margin: Float = defaultMargin) -> [DetailRegion] {
        structure.filter { $0.kind == .object && ApplianceFront.frontCategories.contains($0.category) }
            .map { DetailRegion(transform: $0.transform, size: $0.dimensions, margin: margin) }
    }
}

nonisolated extension VoxelGrid {
    /// `detail` 안의 점은 `detailVoxel`로, 나머지는 `voxelSize`로 합친다.
    public static func downsample(_ points: [ScanPoint], voxelSize: Float, detail: [DetailRegion],
                                  detailVoxel: Float = DetailRegion.detailVoxel) -> [ScanPoint] {
        guard !detail.isEmpty, detailVoxel < voxelSize else { return downsample(points, voxelSize: voxelSize) }
        var fine: [ScanPoint] = []
        var coarse: [ScanPoint] = []
        coarse.reserveCapacity(points.count)
        for p in points {
            if detail.contains(where: { $0.contains(p.position) }) { fine.append(p) } else { coarse.append(p) }
        }
        return downsample(coarse, voxelSize: voxelSize) + downsample(fine, voxelSize: detailVoxel)
    }
}
