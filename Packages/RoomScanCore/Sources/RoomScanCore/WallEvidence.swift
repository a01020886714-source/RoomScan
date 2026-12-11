import Foundation
import simd

/// RoomPlan 벽 하나를 LiDAR 점이 얼마나 뒷받침하는지.
///
/// - `offset`: LiDAR로 본 실제 벽면이 RoomPlan 벽 평면에서 방 안쪽(+)·바깥쪽(−)으로 떨어진 거리.
///   벽 앞의 물건(장·가전 옆면 등)은 벽면보다 안쪽에 있으므로, 벽 근처의 빽빽한 면 중 가장 바깥 면을 벽면으로 본다.
/// - `seen`: 벽 시작점(`start`)에서 잰 구간 중 벽면 점이 있는 곳(높이 무관). 나머지는 가구 뒤이거나 스캔하지 않은 곳이라
///   위치를 RoomPlan 추정에만 기대고 있다. 하우스트윈 `Wall.seen_m`과 같은 뜻(구간이 여러 개일 수 있다).
nonisolated public struct WallEvidence: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// 길이 순 번호(1 = 가장 긴 벽). 벽 앞 빈 공간 화면의 벽 번호와 같다
    public var number: Int
    public var length: Float
    public var height: Float
    /// 벽 아래 가운데 줄의 양 끝(월드, y = 벽 아랫변)
    public var start: SIMD3<Float>
    public var end: SIMD3<Float>
    /// 방 안쪽을 향하는 수평 법선
    public var inward: SIMD3<Float>
    public var offset: Float?
    /// 벽면으로 본 점 수
    public var surfacePoints: Int
    public var seen: [ClosedRange<Float>]
    public var seenLength: Float { seen.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
    public var seenRatio: Float { length > 0 ? min(1, seenLength / length) : 0 }
    /// 못 본 구간
    public var unseen: [ClosedRange<Float>] {
        var out: [ClosedRange<Float>] = []
        var cursor: Float = 0
        for r in seen.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if r.lowerBound > cursor { out.append(cursor...r.lowerBound) }
            cursor = max(cursor, r.upperBound)
        }
        if cursor < length { out.append(cursor...length) }
        return out
    }

    public init(id: UUID, number: Int, length: Float, height: Float, start: SIMD3<Float>, end: SIMD3<Float>,
                inward: SIMD3<Float>, offset: Float?, surfacePoints: Int, seen: [ClosedRange<Float>]) {
        self.id = id
        self.number = number
        self.length = length
        self.height = height
        self.start = start
        self.end = end
        self.inward = inward
        self.offset = offset
        self.surfacePoints = surfacePoints
        self.seen = seen
    }
}

nonisolated public enum WallEvidenceAnalysis {
    public struct Options: Sendable {
        /// 벽 평면에서 이 거리 안의 점만 본다(m)
        public var band: Float = 0.30
        public var bin: Float = 0.01
        /// 가장 빽빽한 면의 이 비율 이상인 면만 벽면 후보
        public var peakRatio: Float = 0.5
        /// 벽면 후보가 되려면 (양옆 칸 합쳐) 이만큼 점이 있어야 한다
        public var minPeakPoints = 30
        /// 벽면 두께(±m)
        public var surfaceBand: Float = 0.03
        /// 이보다 벽면 점이 적으면 위치(offset)를 말하지 않는다
        public var minSurfacePoints = 150
        /// 본 구간을 나누는 칸(m)과 칸마다 필요한 점 수
        public var coverageBin: Float = 0.10
        public var minCoveragePoints = 5
        /// 바닥·천장 점이 벽면으로 섞이지 않게 벽 위아래에서 뺀다(m)
        public var edgeMargin: Float = 0.10
        /// RoomPlan 물체 상자에서 이만큼 넓혀 그 안의 점은 뺀다
        public var objectMargin: Float = 0.05
        public init() {}
    }

    public static func analyze(points: [ScanPoint], structure: [StructurePrimitive],
                               options o: Options = Options()) -> [WallEvidence] {
        let walls = structure.filter { $0.kind == .wall && $0.dimensions.x > 0.05 }
            .sorted { $0.dimensions.x > $1.dimensions.x }
        guard !walls.isEmpty else { return [] }
        let roomCenter = walls.map(\.transform.translation).reduce(.zero, +) / Float(walls.count)
        let boxes = structure.filter { $0.kind == .object }.map { ($0.transform.inverse, $0.dimensions * 0.5 + o.objectMargin) }
        let usable = points.filter { p in
            !boxes.contains { inv, half in
                let l = inv.transformPoint(p.position)
                return abs(l.x) <= half.x && abs(l.y) <= half.y && abs(l.z) <= half.z
            }
        }
        return walls.enumerated().map { i, w in evidence(w, number: i + 1, points: usable, roomCenter: roomCenter, options: o) }
    }

    static func evidence(_ wall: StructurePrimitive, number: Int, points: [ScanPoint], roomCenter: SIMD3<Float>,
                         options o: Options) -> WallEvidence {
        let t = wall.transform
        let center = t.translation
        let axisX = simd_normalize(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z))
        var normal = simd_normalize(SIMD3(t.columns.2.x, 0, t.columns.2.z))
        if !sameSpot(roomCenter, center), simd_dot(roomCenter - center, normal) < 0 { normal = -normal }
        let half = wall.dimensions * 0.5
        let start = center - axisX * half.x - SIMD3(0, half.y, 0)
        let end = center + axisX * half.x - SIMD3(0, half.y, 0)

        // u: 벽 시작에서 잰 거리, d: 방 안쪽(+) 거리, y: 벽 아랫변에서 높이
        var near: [(u: Float, d: Float)] = []
        for p in points {
            let r = p.position - start
            let u = simd_dot(r, axisX)
            let y = p.position.y - start.y
            let d = simd_dot(p.position - center, normal)
            guard u >= 0, u <= wall.dimensions.x, y >= o.edgeMargin, y <= wall.dimensions.y - o.edgeMargin,
                  abs(d) <= o.band else { continue }
            near.append((u, d))
        }
        let n = Int((2 * o.band / o.bin).rounded(.up))
        var raw = [Int](repeating: 0, count: n)
        for e in near {
            let k = min(n - 1, max(0, Int((e.d + o.band) / o.bin)))
            raw[k] += 1
        }
        let smooth = (0..<n).map { k in raw[max(0, k - 1)...min(n - 1, k + 1)].reduce(0, +) }
        let top = smooth.max() ?? 0
        let need = max(o.minPeakPoints, Int(Float(top) * o.peakRatio))
        // 빽빽한 면 중 가장 바깥(벽 쪽) 봉우리
        let peak = (0..<n).first { k in
            smooth[k] >= need && (k == 0 || smooth[k] >= smooth[k - 1]) && (k == n - 1 || smooth[k] >= smooth[k + 1])
        }
        var offset: Float?
        var seen: [ClosedRange<Float>] = []
        var surfaceCount = 0
        if let peak {
            let guess = -o.band + (Float(peak) + 0.5) * o.bin
            let surface = near.filter { abs($0.d - guess) <= o.surfaceBand }
            surfaceCount = surface.count
            if surface.count >= o.minSurfacePoints {
                let ds = surface.map(\.d).sorted()
                offset = ds[ds.count / 2]
            }
            let cells = Int((wall.dimensions.x / o.coverageBin).rounded(.up))
            var counts = [Int](repeating: 0, count: max(cells, 1))
            for e in surface { counts[min(counts.count - 1, Int(e.u / o.coverageBin))] += 1 }
            var runStart: Int?
            for k in 0...counts.count {
                let on = k < counts.count && counts[k] >= o.minCoveragePoints
                if on, runStart == nil { runStart = k }
                if !on, let s = runStart {
                    seen.append(Float(s) * o.coverageBin...min(wall.dimensions.x, Float(k) * o.coverageBin))
                    runStart = nil
                }
            }
        }
        return WallEvidence(id: wall.id, number: number, length: wall.dimensions.x, height: wall.dimensions.y,
                            start: start, end: end, inward: normal, offset: offset, surfacePoints: surfaceCount, seen: seen)
    }

    /// 방 가운데가 벽 가운데와 같으면(벽 하나뿐) 안쪽을 정할 수 없다 → 로컬 +z를 쓴다
    private static func sameSpot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool {
        simd_length(SIMD2(a.x - b.x, a.z - b.z)) < 1e-3
    }

    /// 벽면 위치 오차의 대표값: 벽 길이로 가중한 |offset| 중앙값. 잴 수 있는 벽이 없으면 nil
    public static func typicalOffset(_ walls: [WallEvidence]) -> Float? {
        let items = walls.compactMap { w in w.offset.map { (abs($0), w.length) } }.sorted { $0.0 < $1.0 }
        let total = items.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        var acc: Float = 0
        for (v, len) in items {
            acc += len
            if acc >= total / 2 { return v }
        }
        return items.last?.0
    }
}
