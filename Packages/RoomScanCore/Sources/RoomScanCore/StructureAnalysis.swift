import Foundation
import simd

nonisolated public enum StructureKind: String, Codable, Sendable, CaseIterable {
    case wall, door, window, opening, floor, object

    public var isSurface: Bool { self != .object }
}

/// RoomPlan `CapturedRoom`의 표면·물체를 프레임워크 독립 형태로 옮긴 것.
/// 표면은 로컬 XY 평면(법선 = 로컬 z)에 `dimensions.x × dimensions.y`로 놓이고,
/// 물체는 로컬 원점을 중심으로 `dimensions` 크기의 상자다.
nonisolated public struct StructurePrimitive: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: StructureKind
    public var category: String
    public var confidence: String
    public var transform: simd_float4x4
    public var dimensions: SIMD3<Float>

    public init(id: UUID = UUID(), kind: StructureKind, category: String, confidence: String = "",
                transform: simd_float4x4, dimensions: SIMD3<Float>) {
        self.id = id
        self.kind = kind
        self.category = category
        self.confidence = confidence
        self.transform = transform
        self.dimensions = dimensions
    }

    enum CodingKeys: String, CodingKey { case id, kind, category, confidence, transform, dimensions }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(StructureKind.self, forKey: .kind)
        category = try c.decode(String.self, forKey: .category)
        confidence = try c.decodeIfPresent(String.self, forKey: .confidence) ?? ""
        let m = try c.decode([Float].self, forKey: .transform)
        guard m.count == 16 else {
            throw DecodingError.dataCorruptedError(forKey: .transform, in: c, debugDescription: "transform must have 16 values")
        }
        transform = simd_float4x4(columns: (SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                                            SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])))
        dimensions = try c.decode(SIMD3<Float>.self, forKey: .dimensions)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(category, forKey: .category)
        try c.encode(confidence, forKey: .confidence)
        let t = transform
        let flat: [Float] = [t.columns.0, t.columns.1, t.columns.2, t.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
        try c.encode(flat, forKey: .transform)
        try c.encode(dimensions, forKey: .dimensions)
    }
}

nonisolated public struct StructureSummary: Codable, Sendable, Equatable {
    public var walls = 0, doors = 0, windows = 0, openings = 0, floors = 0, objects = 0

    public init(walls: Int = 0, doors: Int = 0, windows: Int = 0, openings: Int = 0, floors: Int = 0, objects: Int = 0) {
        self.walls = walls; self.doors = doors; self.windows = windows
        self.openings = openings; self.floors = floors; self.objects = objects
    }

    public init(_ primitives: [StructurePrimitive]) {
        for p in primitives {
            switch p.kind {
            case .wall: walls += 1
            case .door: doors += 1
            case .window: windows += 1
            case .opening: openings += 1
            case .floor: floors += 1
            case .object: objects += 1
            }
        }
    }

    public var isEmpty: Bool { walls + doors + windows + openings + floors + objects == 0 }
}

/// RoomPlan이 분류하지 못했지만 LiDAR 포인트로 존재하는 기하 덩어리.
nonisolated public struct GeometryCluster: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    public var bounds: AxisAlignedBox
    public var pointCount: Int
}

nonisolated public struct AlignmentReport: Codable, Sendable, Equatable {
    public enum Verdict: String, Codable, Sendable {
        case aligned, misaligned, insufficientOverlap, noStructure
    }

    public var wallCount: Int
    /// 벽 범위 안, 벽 평면에서 30cm 이내의 점 수 (표본 기준)
    public var nearWallPoints: Int
    /// 그중 5cm 이내인 점의 비율
    public var inlierRatio: Float
    /// 벽 평면까지의 중앙 거리(미터). 벽 앞 물건 점도 섞여 부엌처럼 벽에 붙은 물건이 많으면 커진다
    public var medianDistance: Float?
    /// LiDAR 벽면이 RoomPlan 벽에서 떨어진 거리의 대표값(벽 길이 가중 중앙값, m). 판정은 이 값으로 한다.
    /// 예전 스캔 파일에는 없다(nil)
    public var surfaceOffset: Float?
    public var verdict: Verdict

    public init(wallCount: Int, nearWallPoints: Int, inlierRatio: Float, medianDistance: Float?,
                surfaceOffset: Float? = nil, verdict: Verdict) {
        self.wallCount = wallCount
        self.nearWallPoints = nearWallPoints
        self.inlierRatio = inlierRatio
        self.medianDistance = medianDistance
        self.surfaceOffset = surfaceOffset
        self.verdict = verdict
    }
}

nonisolated public struct AnalysisResult: Sendable {
    public var points: [ScanPoint]
    public var clusters: [GeometryCluster]
    public var alignment: AlignmentReport
    /// 추정 바닥 높이(월드 y). 구조가 없으면 nil
    public var floorHeight: Float?
}

nonisolated public enum StructureAnalysis {
    public struct Options: Sendable {
        public var planeTolerance: Float = 0.06
        public var objectMargin: Float = 0.05
        /// 실측: 10cm 칸은 20cm 틈까지 이어 붙여 방 크기 덩어리(3.2×2.6×3.2m)를 만들었다.
        /// 5cm 칸 + 벽 근처 제외로 같은 스캔의 최대 덩어리가 1.7×1.0×1.5m로 줄었다.
        public var clusterVoxel: Float = 0.05
        /// 벽 평면에서 이 거리 안의 점(커튼·벽걸이·벽 오차)은 묶을 때 빼서 물건끼리 이어지지 않게 한다
        public var clusterWallBand: Float = 0.12
        public var minClusterPoints: Int = 60
        public var minClusterExtent: Float = 0.08
        public var maxClusters: Int = 50
        public var alignmentBand: Float = 0.30
        public var alignmentInlier: Float = 0.05
        public var alignedMedianLimit: Float = 0.04
        public var minAlignmentPoints: Int = 100
        public var alignmentSampleLimit: Int = 60_000
        /// 천장·바닥 높이 추정 창: 벽에서 얻은 높이 기준 아래/위 범위
        public var levelSearchBelow: Float = 0.35
        public var levelSearchAbove: Float = 0.30
        public var levelBin: Float = 0.02
        public var minLevelPoints: Int = 200
        /// 추정 천장 높이에서 이만큼 아래까지 천장으로 본다 (실기기: 벽 윗변보다 3~11cm 아래에 퍼짐)
        public var ceilingTolerance: Float = 0.08
        public var floorTolerance: Float = 0.07

        public init() {}
    }

    public static func analyze(points: [ScanPoint], structure: [StructurePrimitive],
                               options: Options = Options()) -> AnalysisResult {
        let levels = structure.isEmpty ? nil
            : estimatedLevels(points: points, walls: structure.filter { $0.kind == .wall }, options: options)
        let labeled = label(points, structure: structure, levels: levels, options: options)
        let unclassified = labeled.filter { $0.label == .unclassified }
        return AnalysisResult(points: labeled,
                              clusters: clusters(of: unclassified, walls: structure, options: options),
                              alignment: alignment(points: points, structure: structure, options: options),
                              floorHeight: levels?.floor)
    }

    struct LocalFrame {
        let toLocal: simd_float4x4
        let half: SIMD3<Float>
        let kind: StructureKind
    }

    static func frames(_ structure: [StructurePrimitive]) -> [LocalFrame] {
        structure.map { LocalFrame(toLocal: $0.transform.inverse, half: $0.dimensions * 0.5, kind: $0.kind) }
    }

    /// 구조가 없으면 모든 점을 그대로(unknown) 둔다.
    public static func label(_ points: [ScanPoint], structure: [StructurePrimitive],
                             options: Options = Options()) -> [ScanPoint] {
        label(points, structure: structure, levels: nil, options: options)
    }

    static func label(_ points: [ScanPoint], structure: [StructurePrimitive], levels known: Levels?,
                      options: Options) -> [ScanPoint] {
        guard !structure.isEmpty else { return points }
        let all = frames(structure)
        let surfaces = all.filter { $0.kind.isSurface }
        let objects = all.filter { $0.kind == .object }
        let walls = structure.filter { $0.kind == .wall }
        let tol = options.planeTolerance
        let m = options.objectMargin

        let levels = known ?? estimatedLevels(points: points, walls: walls, options: options)
        let ceilingCut = levels.ceiling.map { $0 - options.ceilingTolerance }
        let floorCut = levels.floor.map { $0 + options.floorTolerance }

        return points.map { p in
            var q = p
            q.label = .unclassified
            if let ceilingCut, p.position.y >= ceilingCut { q.label = .structure; return q }
            if let floorCut, p.position.y <= floorCut { q.label = .structure; return q }
            for f in surfaces {
                let l = f.toLocal.transformPoint(p.position)
                if abs(l.z) <= tol, abs(l.x) <= f.half.x + tol, abs(l.y) <= f.half.y + tol {
                    q.label = .structure
                    return q
                }
            }
            for f in objects {
                let l = f.toLocal.transformPoint(p.position)
                if abs(l.x) <= f.half.x + m, abs(l.y) <= f.half.y + m, abs(l.z) <= f.half.z + m {
                    q.label = .object
                    return q
                }
            }
            return q
        }
    }

    public struct Levels: Sendable, Equatable {
        public var floor: Float?
        public var ceiling: Float?
        /// 포인트 분포로 추정했는지(아니면 벽 높이 그대로)
        public var floorFromPoints: Bool
        public var ceilingFromPoints: Bool
    }

    /// RoomPlan은 천장을 주지 않고, 벽 윗변·아랫변은 실제 천장·바닥과 몇 cm 어긋난다.
    /// 벽에서 얻은 높이 근처에서 점 높이의 최빈값(2cm 구간)을 실제 수평면 높이로 쓴다.
    /// 점이 부족하면 벽 높이를 그대로 쓴다.
    public static func estimatedLevels(points: [ScanPoint], walls: [StructurePrimitive],
                                       options: Options = Options()) -> Levels {
        let wallCeiling = walls.map { $0.transform.translation.y + $0.dimensions.y * 0.5 }.max()
        let wallFloor = walls.map { $0.transform.translation.y - $0.dimensions.y * 0.5 }.min()
        let ceiling = wallCeiling.flatMap { dominantHeight(points, around: $0, options: options) }
        let floor = wallFloor.flatMap { dominantHeight(points, around: $0, options: options) }
        return Levels(floor: floor ?? wallFloor, ceiling: ceiling ?? wallCeiling,
                      floorFromPoints: floor != nil, ceilingFromPoints: ceiling != nil)
    }

    static func dominantHeight(_ points: [ScanPoint], around guess: Float, options: Options) -> Float? {
        let lo = guess - options.levelSearchBelow
        let hi = guess + options.levelSearchAbove
        let bin = options.levelBin
        var counts: [Int: Int] = [:]
        for p in points where p.position.y >= lo && p.position.y <= hi {
            counts[Int(((p.position.y - lo) / bin).rounded(.down)), default: 0] += 1
        }
        guard let best = counts.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }),
              best.value >= options.minLevelPoints else { return nil }
        return lo + (Float(best.key) + 0.5) * bin
    }

    /// 미분류 점을 복셀 연결 요소(26-이웃)로 묶어 경계 상자를 만든다.
    /// 벽 평면 가까이(`clusterWallBand`) 있는 점은 서로 다른 물건을 잇는 다리가 되므로 뺀다.
    public static func clusters(of input: [ScanPoint], walls structure: [StructurePrimitive] = [],
                                options: Options = Options()) -> [GeometryCluster] {
        let band = options.clusterWallBand
        let walls = band > 0 ? frames(structure.filter { $0.kind == .wall }) : []
        let points = walls.isEmpty ? input : input.filter { p in
            !walls.contains { w in
                let l = w.toLocal.transformPoint(p.position)
                return abs(l.z) <= band && abs(l.x) <= w.half.x + band && abs(l.y) <= w.half.y + band
            }
        }
        guard !points.isEmpty else { return [] }
        let size = options.clusterVoxel

        struct Cell { var count: Int; var lo: SIMD3<Float>; var hi: SIMD3<Float>; var coord: SIMD3<Int32> }
        var cells: [Int64: Cell] = [:]
        for p in points {
            let c = VoxelGrid.cell(of: p.position, size: size)
            let k = VoxelGrid.key(c)
            if var cell = cells[k] {
                cell.count += 1
                cell.lo = simd_min(cell.lo, p.position)
                cell.hi = simd_max(cell.hi, p.position)
                cells[k] = cell
            } else {
                cells[k] = Cell(count: 1, lo: p.position, hi: p.position, coord: c)
            }
        }

        var visited = Set<Int64>()
        var result: [GeometryCluster] = []
        // 결정적 순서를 위해 키를 정렬해 순회한다.
        for seed in cells.keys.sorted() where !visited.contains(seed) {
            visited.insert(seed)
            var stack = [seed]
            var count = 0
            var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
            while let k = stack.popLast() {
                guard let cell = cells[k] else { continue }
                count += cell.count
                lo = simd_min(lo, cell.lo)
                hi = simd_max(hi, cell.hi)
                for dz: Int32 in -1...1 {
                    for dy: Int32 in -1...1 {
                        for dx: Int32 in -1...1 where dx != 0 || dy != 0 || dz != 0 {
                            let n = VoxelGrid.key(cell.coord &+ SIMD3(dx, dy, dz))
                            if cells[n] != nil, !visited.contains(n) {
                                visited.insert(n)
                                stack.append(n)
                            }
                        }
                    }
                }
            }
            let box = AxisAlignedBox(min: lo, max: hi)
            if count >= options.minClusterPoints, simd_reduce_max(box.size) >= options.minClusterExtent {
                result.append(GeometryCluster(id: 0, bounds: box, pointCount: count))
            }
        }
        result.sort { $0.pointCount > $1.pointCount }
        return result.prefix(options.maxClusters).enumerated().map { i, c in
            GeometryCluster(id: i + 1, bounds: c.bounds, pointCount: c.pointCount)
        }
    }

    /// LiDAR 포인트와 RoomPlan 벽 평면이 같은 좌표계에 놓였는지 확인한다.
    /// 좌표계가 다르면 벽 범위 안 30cm 띠에 점이 거의 없거나 중앙 거리가 커진다.
    public static func alignment(points: [ScanPoint], structure: [StructurePrimitive],
                                 options: Options = Options()) -> AlignmentReport {
        let walls = frames(structure.filter { $0.kind == .wall })
        guard !walls.isEmpty else {
            return AlignmentReport(wallCount: 0, nearWallPoints: 0, inlierRatio: 0,
                                   medianDistance: nil, verdict: .noStructure)
        }
        let step = Swift.max(1, points.count / options.alignmentSampleLimit)
        var distances: [Float] = []
        var i = 0
        while i < points.count {
            let p = points[i].position
            var best = Float.greatestFiniteMagnitude
            for w in walls {
                let l = w.toLocal.transformPoint(p)
                if abs(l.x) <= w.half.x, abs(l.y) <= w.half.y {
                    best = Swift.min(best, abs(l.z))
                }
            }
            if best <= options.alignmentBand { distances.append(best) }
            i += step
        }
        guard distances.count >= options.minAlignmentPoints else {
            return AlignmentReport(wallCount: walls.count, nearWallPoints: distances.count,
                                   inlierRatio: 0, medianDistance: nil, verdict: .insufficientOverlap)
        }
        distances.sort()
        let median = distances[distances.count / 2]
        let inliers = distances.reduce(0) { $1 <= options.alignmentInlier ? $0 + 1 : $0 }
        let ratio = Float(inliers) / Float(distances.count)
        // 실측(부엌 스캔 3633AAF3): 벽면은 RoomPlan 벽에서 0.5–5.5cm인데, 장·가전 점이 섞여 중앙 거리가 9.7cm → 거짓 '어긋남'.
        // 그래서 벽마다 가장 바깥 빽빽한 면(실제 벽면)의 위치로 판정한다. 벽면을 못 찾으면 예전 방식.
        let surface = WallEvidenceAnalysis.typicalOffset(WallEvidenceAnalysis.analyze(points: points, structure: structure))
        let verdict: AlignmentReport.Verdict = if let surface {
            surface <= options.alignedMedianLimit ? .aligned : .misaligned
        } else {
            median <= options.alignedMedianLimit ? .aligned : .misaligned
        }
        return AlignmentReport(wallCount: walls.count, nearWallPoints: distances.count,
                               inlierRatio: ratio, medianDistance: median, surfaceOffset: surface, verdict: verdict)
    }
}
