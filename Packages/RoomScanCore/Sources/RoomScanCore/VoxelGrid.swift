import simd

/// 복셀 격자 키. 각 축 21비트(±1,048,575칸)를 Int64 하나에 담아 해시 비용을 줄인다.
nonisolated public enum VoxelGrid {
    static let bias: Int64 = 1 << 20
    static let mask: Int64 = (1 << 21) - 1

    @inline(__always)
    public static func cell(of p: SIMD3<Float>, size: Float) -> SIMD3<Int32> {
        SIMD3(Int32((p.x / size).rounded(.down)),
              Int32((p.y / size).rounded(.down)),
              Int32((p.z / size).rounded(.down)))
    }

    @inline(__always)
    public static func key(_ c: SIMD3<Int32>) -> Int64 {
        ((Int64(c.x) + bias) & mask)
            | (((Int64(c.y) + bias) & mask) << 21)
            | (((Int64(c.z) + bias) & mask) << 42)
    }

    @inline(__always)
    public static func key(of p: SIMD3<Float>, size: Float) -> Int64 {
        key(cell(of: p, size: size))
    }

    /// 같은 복셀의 점을 평균 위치·평균 색 하나로 합친다. 라벨은 가장 많은 값을 따른다.
    /// 출력 순서는 각 복셀이 처음 나타난 순서다(결정적).
    public static func downsample(_ points: [ScanPoint], voxelSize: Float) -> [ScanPoint] {
        guard voxelSize > 0, points.count > 1 else { return points }

        struct Accum {
            var position: SIMD3<Float>
            var color: SIMD3<UInt32>
            var count: UInt32
            var labelVotes: SIMD4<UInt32>
        }

        var index: [Int64: Int] = [:]
        index.reserveCapacity(points.count / 2)
        var cells: [Accum] = []
        cells.reserveCapacity(points.count / 2)

        for p in points {
            let k = key(of: p.position, size: voxelSize)
            var vote = SIMD4<UInt32>(repeating: 0)
            vote[Int(p.label.rawValue)] = 1
            if let i = index[k] {
                cells[i].position += p.position
                cells[i].color &+= SIMD3<UInt32>(truncatingIfNeeded: p.color)
                cells[i].count += 1
                cells[i].labelVotes &+= vote
            } else {
                index[k] = cells.count
                cells.append(Accum(position: p.position,
                                   color: SIMD3<UInt32>(truncatingIfNeeded: p.color),
                                   count: 1, labelVotes: vote))
            }
        }

        return cells.map { c in
            let n = Float(c.count)
            let color = SIMD3<UInt8>(truncatingIfNeeded: c.color / SIMD3(repeating: c.count))
            var best = 0
            for i in 1..<4 where c.labelVotes[i] > c.labelVotes[best] { best = i }
            return ScanPoint(position: c.position / n, color: color,
                             label: PointLabel(rawValue: UInt8(best)) ?? .unknown)
        }
    }
}
