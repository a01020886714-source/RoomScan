import Foundation
import simd

/// 장 앞면에서 찾은 한 부분(칸 상자 로컬 x, 바닥에서 높이).
nonisolated public struct CabinetPart: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// 장 앞면보다 들어간 곳(열린 선반·싱크대 위 빈칸·안으로 들어간 문)
        case recess
        /// 장 앞면과 같은 면인데 색이 다른 앞면(가전·다른 문)
        case otherFront
    }

    public var kind: Kind
    /// 칸 상자 로컬 x(m). 앞에서 볼 때 왼쪽 → 오른쪽
    public var left: Float
    public var right: Float
    public var bottomAboveFloor: Float
    public var topAboveFloor: Float
    /// 장 앞면에서 들어간 깊이(m). 같은 면이면 0 근처
    public var depth: Float
    /// 월드 위치: 파인 곳 부피(앞면 → 깊이)의 가운데와 장 앞면 바깥 방향. 예전 파일에는 없다
    public var center: SIMD3<Float>?
    public var normal: SIMD3<Float>?
    /// 안쪽이 물건에 가려 뒤판을 넓게 못 봤다: 실제 깊이는 `depth` 이상. 예전 파일에는 없다(nil = 아님)
    public var depthAtLeast: Bool?

    public init(kind: Kind, left: Float, right: Float, bottomAboveFloor: Float, topAboveFloor: Float, depth: Float,
                center: SIMD3<Float>? = nil, normal: SIMD3<Float>? = nil) {
        self.kind = kind
        self.left = left
        self.right = right
        self.bottomAboveFloor = bottomAboveFloor
        self.topAboveFloor = topAboveFloor
        self.depth = depth
        self.center = center
        self.normal = normal
    }

    /// 파인 곳 부피 상자(가로 = 장 가로 방향, 세로 = 위, 길이 = 깊이). 월드 위치가 없으면 nil
    public var worldTransform: simd_float4x4? {
        guard let c = center, let n = normal else { return nil }
        let t = SIMD3<Float>(n.z, 0, -n.x)
        return simd_float4x4(columns: (SIMD4(t, 0), SIMD4(0, 1, 0, 0), SIMD4(n, 0), SIMD4(c, 1)))
    }

    public var width: Float { right - left }
    public var height: Float { topAboveFloor - bottomAboveFloor }
}

/// 가전 앞면 옆 틈(앞면 끝 → 옆 장 앞면 시작).
nonisolated public struct CabinetGap: Codable, Sendable, Equatable {
    public enum Side: String, Codable, Sendable {
        case left, right

        public var koreanName: String { self == .left ? "왼쪽" : "오른쪽" }
    }

    public var side: Side
    /// 틈 가로(m). 0이면 붙어 있음
    public var width: Float
    /// 그 자리 점 간격(m). 이보다 좁은 틈은 0으로 보일 수 있다
    public var resolution: Float

    public init(side: Side, width: Float, resolution: Float) {
        self.side = side
        self.width = width
        self.resolution = resolution
    }
}

/// RoomPlan이 놓친 붙박이장을 LiDAR 앞면으로 나눈 칸 하나의 근거.
nonisolated public struct CabinetInfo: Codable, Sendable, Equatable {
    /// 장 묶음 번호(그 장이 들어 있던 LiDAR 덩어리 번호)
    public var run: Int
    /// 왼쪽부터 칸 번호(1…)
    public var index: Int
    /// 장 묶음 전체 가로(m)
    public var runWidth: Float
    /// 장 앞면 → 뒤(m). 파인 칸 안쪽 끝까지 보였을 때만. 없으면 상자 깊이는 기본값
    public var depth: Float?
    /// 이 칸의 파인 곳·다른 색 앞면
    public var parts: [CabinetPart]
    /// 파인 곳 바로 아래가 장 앞면이면(싱크대·조리대) 그 높이(m)
    public var counterHeight: Float?
    /// 가전 앞면일 때 양옆 틈
    public var gaps: [CabinetGap]

    public init(run: Int, index: Int, runWidth: Float, depth: Float?, parts: [CabinetPart],
                counterHeight: Float?, gaps: [CabinetGap]) {
        self.run = run
        self.index = index
        self.runWidth = runWidth
        self.depth = depth
        self.parts = parts
        self.counterHeight = counterHeight
        self.gaps = gaps
    }
}

/// RoomPlan이 수납장 상자를 못 만든 붙박이장(싱크대장·열린 선반·정수기 칸이 한 틀로 붙은 것)을
/// LiDAR 점의 앞면 깊이와 색으로 칸마다 나눈다.
///
/// 실측(사무실 탕비실 2009B9BC): RoomPlan은 냉장고·그 위 장만 잡고, 나머지 장·정수기·싱크대는
/// 2.6×2.6m 덩어리 하나로 묶였다. 점으로는 장 앞면(±3cm), 싱크대 위 빈칸(약 65cm), 윗장(약 25cm 들어감),
/// 열린 선반(약 65cm), 흰 정수기(청록 장과 색이 다른 앞면)가 사진과 같은 자리에 보였다.
/// - 앞면: 덩어리 점을 수평 방향마다 투영해 가장 날카로운 면(1cm 구간 최빈)을 찾고, 앞쪽이 빈 쪽을 앞으로 본다.
/// - 2cm 칸마다 가장 앞 점의 깊이·색으로 파인 곳(8cm 넘게 들어감)과 다른 색 앞면을 찾는다.
/// - 위아래로 거의 다 앞면인 좁은 세로 띠(칸막이)로 칸을 나눈다.
/// - 가전 크기의 다른 색 앞면은 '가전 후보' 물체로 따로 만들고, 양옆 틈을 0.5cm 구간으로 잰다.
nonisolated public enum CabinetFront {
    public struct Options: Sendable {
        public var cell: Float = 0.02
        public var minPoints = 1500
        /// 덩어리가 이만큼 높고 넓어야 장 묶음으로 본다
        public var minHeight: Float = 1.0
        public var minWidth: Float = 0.6
        /// 덩어리 아래가 바닥에서 이만큼 안이어야 한다
        public var floorContact: Float = 0.15
        /// 앞면 평면 점이 덩어리 점의 이 비율 이상
        public var minFaceShare: Float = 0.10
        /// 앞면 앞쪽(빈 쪽) 점 수가 뒤쪽의 이 비율 이하
        public var emptySideRatio: Float = 0.25
        /// 장은 바닥까지 막혀 있다: 바닥 5–30cm 줄에 앞면이 있는 세로줄이 장 가로의 이 비율 이상(책상은 다리 공간이 빔)
        public var minBaseFace: Float = 0.5
        /// 점이 있는 칸 중 앞면 칸 비율(실측: 탕비실 장 약 0.5, 책상 줄은 낮음)
        public var minFaceFill: Float = 0.35
        /// 세로줄 높이의 이 비율 이상이 앞면인 줄이 장 가로의 이 비율 이상
        public var minColumnFace: Float = 0.25
        public var minFaceColumns: Float = 0.8
        /// 장 범위 세로줄: 바닥 10cm–2m 줄의 이 비율 이상에 점
        public var minColumnFill: Float = 0.4
        /// 이보다 덜 들어가면 앞면, 이만큼 넘게 들어가면 파인 곳
        public var faceTolerance: Float = 0.06
        public var recessMin: Float = 0.08
        /// 이웃 칸 깊이 차가 이 안이면 같은 파인 곳
        public var recessJoin: Float = 0.08
        /// 파인 곳·다른 색 앞면 최소 크기(가로, 높이)와 채움 비율
        public var minRecess = SIMD2<Float>(0.12, 0.12)
        /// RoomPlan 수납장 상자 안 파인 곳(열린 칸) 최소 가로·높이
        public var minInnerRecess: Float = 0.15
        /// '들어간 공간' 물체로 만들 최소 가로·높이(이보다 작은 것은 장 근거 글로만 남긴다)
        public var minSpace: Float = 0.15
        /// 칸 가로의 이 비율 이상을 차지하는 파인 곳은 장을 위아래로 끊는 띠(싱크대 위 빈칸·들어간 윗장)
        public var bandShare: Float = 0.7
        /// 이보다 얇은 장 조각(틀)은 상자로 만들지 않는다
        public var minPiece: Float = 0.06
        public var minFront = SIMD2<Float>(0.20, 0.25)
        public var minFill: Float = 0.5
        public var minFrontFill: Float = 0.35
        /// 장 앞면 대표색과 RGB 거리가 이보다 멀면 다른 색
        public var colorDistance: Float = 70
        /// 칸막이: 위아래 이 비율 이상 앞면, 가로 이 이하, 양옆에 앞면 비율이 이 이하인 세로줄
        public var panelFace: Float = 0.85
        public var panelMaxWidth: Float = 0.12
        public var panelNeighbor: Float = 0.7
        public var panelReach: Float = 0.12
        public var minSection: Float = 0.15
        /// 이만큼 넘게 들어간 파인 곳은 뒤 벽까지 보인 것으로 본다(장 깊이)
        public var throughDepth: Float = 0.35
        /// 장 깊이를 모를 때 상자 깊이
        public var defaultDepth: Float = 0.6
        /// 덩어리 점이 이 비율 이상 장 안이면 덩어리를 장 칸으로 바꾼다(아니면 남김)
        public var replaceShare: Float = 0.7
        /// 가전 후보로 볼 앞면 크기
        public var applianceWidth: ClosedRange<Float> = 0.25...1.0
        public var applianceHeight: ClosedRange<Float> = 0.30...1.90
        /// 서 있는 정수기: 바닥에 붙고 좁고 키 큼(실측 정수기 약 35×130cm)
        public var purifierWidth: ClosedRange<Float> = 0.25...0.45
        public var purifierHeight: ClosedRange<Float> = 0.90...1.60
        /// 틈 재기 구간과 찾는 범위
        public var gapBin: Float = 0.005
        public var gapReach: Float = 0.08
        /// 틈: 앞면보다 이만큼 들어갔거나 둘레보다 이 비율만큼 어두우면
        public var gapDepth: Float = 0.04
        public var gapDark: Float = 0.55
        /// 저장할 때 점 간격: 가전 둘레(`DetailRegion`)는 1cm, 나머지 2cm. 이보다 좁은 틈은 점 사이에 숨는다
        public var voxel: Float = 0.02
        public var detailVoxel: Float = DetailRegion.detailVoxel
        public init() {}

        /// RoomPlan이 수납장으로 잡은 상자 안을 볼 때: 장인 것은 이미 알므로 '장다운지' 조건을 풀고,
        /// 문 없는 칸이 많은 장(책장·열린 사물함)도 앞면 띠만으로 본다. 높이에 맞춰 세로줄 채움도 낮춘다.
        func forRoomPlanStorage(height: Float) -> Options {
            var o = self
            o.minHeight = 0.5
            o.minWidth = 0.3
            o.minBaseFace = 0
            o.minFaceFill = 0.1
            o.minColumnFace = 0.1
            o.minFaceColumns = 0.3
            o.minColumnFill = Swift.min(minColumnFill, 0.6 * Swift.max(height - 0.1, 0.3) / 1.9)
            return o
        }
    }

    /// 바닥에 붙은 LiDAR 덩어리 중 장 앞면이 보이는 것을 칸 물체로 바꾼다. 다른 물체는 그대로 둔다.
    /// 장 앞면은 둘레 RoomPlan 상자(싱크대장·냉장고 등) 점까지 함께 보고 찾는다(실측 D938A8BC: RoomPlan이 싱크대장·냉장고를
    /// 잡고 정수기 칸만 남기면 남은 덩어리는 35cm라 혼자서는 장으로 안 보인다). RoomPlan 상자는 그대로 두고,
    /// 그 상자가 차지한 칸에는 상판·위 빈칸 같은 근거만 붙인다(`LayeredObject.cabinet`).
    /// `structure`: 점을 1cm로 남긴 가전 둘레를 알아 틈의 점 간격을 적는 데 쓴다.
    /// `keeping`: 나누지 않을 덩어리 id(사용자가 층·종류를 직접 고른 덩어리. 나누면 그 선택이 사라진다)
    public static func split(_ objects: [LayeredObject], points: [ScanPoint], structure: [StructurePrimitive] = [],
                             floorHeight: Float?, keeping: Set<String> = [], options o: Options = Options()) -> [LayeredObject] {
        guard let floor = floorHeight, !points.isEmpty else { return objects }
        let detail = DetailRegion.appliances(in: structure)
        var used = [Bool](repeating: false, count: points.count)
        var replaced: [String: [LayeredObject]] = [:]
        var kept: [String: LayeredObject] = [:]
        let candidates = objects.filter { obj in
            guard obj.source == .lidar, !keeping.contains(obj.id), let b = obj.bottomAboveFloor, let t = obj.topAboveFloor else { return false }
            return b <= o.floorContact && t - b >= o.minHeight
                && Swift.max(obj.dimensions.x, obj.dimensions.z) >= 0.25 && (obj.pointCount ?? 0) >= o.minPoints
        }.sorted { ($0.pointCount ?? 0) > ($1.pointCount ?? 0) }
        let roomPlan = objects.filter { $0.source == .roomPlan }
        var notes: [String: CabinetInfo] = [:]
        /// 장 앞면보다 들어간 빈 공간(RoomPlan 결과에는 없다)
        var spaces: [LayeredObject] = []
        func hasRecess(_ id: String) -> Bool {
            notes[id]?.parts.contains { $0.kind == .recess } == true
        }
        func note(_ attached: [String: CabinetInfo]) {
            for (id, info) in attached {
                if var old = notes[id] { old.parts += info.parts; old.counterHeight = old.counterHeight ?? info.counterHeight; notes[id] = old }
                else { notes[id] = info }
            }
        }

        for blob in candidates {
            let blo = blob.center - blob.dimensions / 2 - 0.02
            let bhi = blob.center + blob.dimensions / 2 + 0.02
            // 덩어리에 닿는(30cm 안) RoomPlan 상자까지 넓혀 장 전체를 본다
            var lo = blo, hi = bhi
            let near = roomPlan.filter { r in
                let (a, b) = aabb(r)
                return all(a .<= bhi + 0.3) && all(b .>= blo - 0.3)
            }
            for r in near {
                let (a, b) = aabb(r)
                lo = simd_min(lo, a)
                hi = simd_max(hi, b)
            }
            var idx: [Int] = []
            var faceIdx: [Int] = []
            var wallIdx: [Int] = []
            // 틈은 덩어리 밖(RoomPlan 냉장고 상자 안 점 등)까지 보고 잰다
            var context: [ScanPoint] = []
            for (i, p) in points.enumerated() {
                let q = p.position
                guard q.x >= lo.x - 0.2, q.z >= lo.z - 0.2, q.x <= hi.x + 0.2, q.z <= hi.z + 0.2,
                      q.y >= lo.y, q.y <= hi.y else { continue }
                if p.label != .structure { context.append(p) }
                guard !used[i], q.x >= lo.x, q.z >= lo.z, q.x <= hi.x, q.z <= hi.z, q.y - floor >= 0.02 else { continue }
                if p.label == .unclassified || p.label == .object { faceIdx.append(i) }
                // 열린 칸 안쪽 벽면은 RoomPlan 벽 점(structure)이라 깊이 칸에만 쓴다(바닥·천장은 높이로 뺀다)
                else if p.label == .structure, q.y - floor >= 0.05, q.y <= hi.y - 0.05 { wallIdx.append(i) }
                if p.label == .unclassified, all(q .>= blo), all(q .<= bhi) { idx.append(i) }
            }
            guard idx.count >= o.minPoints,
                  var run = analyze(faceIdx.map { points[$0] }, depthOnly: wallIdx.map { points[$0] }, context: context,
                                    floor: floor, options: o) else { continue }
            run.detail = detail
            run.boxes = near.compactMap { known($0, in: run) }
            run.runDepth = throughDepth(run, options: o)
            let runID = Int(blob.id.dropFirst("lidar:".count)) ?? 0
            let (made, attached, found) = Self.objects(for: run, runID: runID, floor: floor, options: o)
            note(attached)
            spaces += found
            guard !made.isEmpty else { continue }
            var inside = 0
            for i in idx where run.contains(points[i].position) {
                used[i] = true
                inside += 1
            }
            if Float(inside) >= o.replaceShare * Float(idx.count) {
                replaced[blob.id] = made
            } else {
                var b = blob
                b.reason += String(format: " · 장 칸 %d개는 따로 나눔", made.filter { $0.category == "storage" }.count)
                kept[blob.id] = b
                replaced[blob.id] = [b] + made
            }
        }
        // RoomPlan이 수납장으로 잡은 장(사물함·책장 …)도 앞면을 봐서 열린 칸·파인 곳을 그 상자에 붙인다.
        // 덩어리 없이 RoomPlan 상자만 있으면 위에서는 보지 않는다(실측 요청: 문 하나 열린 사물함의 칸이 안 잡힘)
        let seeds = roomPlan.filter { r in
            guard r.category == "storage", let b = r.bottomAboveFloor, let t = r.topAboveFloor else { return false }
            return b <= o.floorContact && t - b >= 0.5 && Swift.max(r.dimensions.x, r.dimensions.z) >= 0.3
        }.sorted { $0.dimensions.x * $0.dimensions.y * $0.dimensions.z > $1.dimensions.x * $1.dimensions.y * $1.dimensions.z }
        for (si, seed) in seeds.enumerated() where !hasRecess(seed.id) {
            let (slo, shi) = aabb(seed)
            // 30cm 안에 닿는 상자, 그리고 바로 위(1.2m 안)에 떠 있는 위 장까지 한 가구로 본다.
            // 위 장은 같은 줄이어야 한다: 가로가 작은 쪽의 절반 넘게 겹치고 앞뒤 범위가 겹침(꺾인 벽의 장은 빠짐)
            let tx = SIMD3<Float>(seed.transform.columns.0.x, 0, seed.transform.columns.0.z)
            let tz = SIMD3<Float>(seed.transform.columns.2.x, 0, seed.transform.columns.2.z)
            let near = roomPlan.filter { r in
                let (a, b) = aabb(r)
                if all(a .<= shi + 0.3) && all(b .>= slo - 0.3) { return true }
                guard a.y <= shi.y + 1.2, b.y >= slo.y - 1.2, simd_length(tx) > 0.5, simd_length(tz) > 0.5 else { return false }
                let su = extent(seed, along: simd_normalize(tx)), ru = extent(r, along: simd_normalize(tx))
                let sv = extent(seed, along: simd_normalize(tz)), rv = extent(r, along: simd_normalize(tz))
                let overlap = Swift.min(su.upperBound, ru.upperBound) - Swift.max(su.lowerBound, ru.lowerBound)
                let narrower = Swift.min(su.upperBound - su.lowerBound, ru.upperBound - ru.lowerBound)
                return overlap >= 0.5 * narrower && sv.overlaps(rv)
            }
            var lo = slo, hi = shi
            for r in near where r.category == "storage" {
                let (a, b) = aabb(r)
                lo = simd_min(lo, a)
                hi = simd_max(hi, b)
            }
            lo -= 0.03
            hi += 0.03
            var face: [ScanPoint] = []
            var wall: [ScanPoint] = []
            for p in points {
                let q = p.position
                guard all(q .>= lo), all(q .<= hi), q.y - floor >= 0.02 else { continue }
                if p.label == .unclassified || p.label == .object { face.append(p) }
                else if p.label == .structure, q.y - floor >= 0.05, q.y <= hi.y - 0.05 { wall.append(p) }
            }
            let so = o.forRoomPlanStorage(height: hi.y - floor)
            guard face.count >= 500,
                  var run = analyze(face, depthOnly: wall, floor: floor, options: so) else { continue }
            run.detail = detail
            run.boxes = near.compactMap { known($0, in: run) }
            guard run.boxes.contains(where: { $0.id == seed.id }) else { continue }
            run.runDepth = throughDepth(run, options: so)
            // RoomPlan 상자가 차지한 칸의 근거만 쓴다(새 칸·가전 후보는 덩어리 쪽에서 만든다)
            let (_, attached, found) = Self.objects(for: run, runID: 10_000 + si, floor: floor, options: so, insideOnly: true)
            let fresh = attached.filter { !hasRecess($0.key) }
            note(fresh)
            // 이미 다른 장 줄에서 찾은 공간과 겹치면 빼고 더한다
            spaces += found.filter { f in !spaces.contains { simd_distance($0.center, f.center) < 0.1 } }
        }
        // 바닥에 선 수납장 줄의 상판 위 띠(부엌 상판 ~ 윗장 밑)와 높이 선 장 가운데 열린 단을 월드 좌표에서 점으로 직접 잰다.
        // 위 끝·가로는 RoomPlan 윗장 상자가 아니라 점으로 찾는다: 윗장이 빠지거나 아랫장과 한 상자로 잡히거나 아랫장이 여러 상자로
        // 나뉘어도 같은 띠가 나오게(실측 26건에 상자를 밀기·넓히기·합치기·나누기·빼기 해 본 결과)
        // 오븐·식기세척기처럼 RoomPlan이 가전으로 잡은 자리는 빈 공간이 아니다(실측 601DC896: 붙박이 오븐 앞이 깊게 잡힘)
        let filled = roomPlan.filter { !["storage", "stove", "sink", "table", "chair", "sofa", "bed"].contains($0.category) }
        let found = storageRows(seeds).flatMap { bandSpaces($0, points: points, floor: floor, options: o) }
        for (lower, part, space) in found {
            // 코너(ㄱ자 부엌)에서 다른 위 장과 짝지어 이미 잰 띠와 많이 겹치면(작은 쪽 부피의 30% 넘게) 큰 쪽만 남긴다
            if let other = spaces.first(where: { $0.id.contains("~") && max(volumeShare(space, in: $0), volumeShare($0, in: space)) > 0.3 }) {
                guard space.dimensions.x * space.dimensions.y > other.dimensions.x * other.dimensions.y else { continue }
                spaces.removeAll { $0.id == other.id }
                notes[other.id.split(separator: "~").first.map { String($0.dropFirst("space:".count)) } ?? ""]?
                    .parts.removeAll { p in p.center.map { simd_distance($0, other.center) < 0.05 } ?? false }
            }
            // 같은 자리에서 앞서 찾은 조각 공간·근거는 이 공간으로 바꾼다
            let region = space.dimensions / 2 + 0.03
            func inside(_ c: SIMD3<Float>) -> Bool {
                let l = space.transform.inverse * SIMD4(c, 1)
                return abs(l.x) <= region.x && abs(l.y) <= region.y && abs(l.z) <= region.z
            }
            spaces.removeAll { inside($0.center) }
            var info = notes[lower.id] ?? CabinetInfo(run: 0, index: 0, runWidth: lower.dimensions.x, depth: nil,
                                                       parts: [], counterHeight: nil, gaps: [])
            info.parts.removeAll { p in p.center.map(inside) ?? false }
            info.parts.append(part)
            if let t = lower.topAboveFloor, (0.7...1.05).contains(t), abs(part.bottomAboveFloor - t) <= 0.05 {
                info.counterHeight = info.counterHeight ?? t
            }
            notes[lower.id] = info
            spaces.append(space)
        }
        // 가전 자리는 어느 길로 찾았든 빈 공간에서 뺀다
        spaces.removeAll { sp in filled.contains { volumeShare(sp, in: $0) > 0.3 } }
        guard !replaced.isEmpty || !notes.isEmpty || !spaces.isEmpty else { return objects }
        // 사용자가 층을 고른 공간은 저장된 것을 그대로 두고, 나머지 공간은 새로 찾은 것으로 바꾼다
        let keptSpaces = spaces.filter { !keeping.contains($0.id) }
        return objects.filter { !$0.isSpace || keeping.contains($0.id) }.flatMap { o -> [LayeredObject] in
            if let r = replaced[o.id] { return r }
            guard let info = notes[o.id] else { return [o] }
            var u = o
            u.cabinet = info
            return [u]
        } + keptSpaces
    }

    /// 좁고 길고 얕은 칸(가로 40cm 미만, 높이가 가로의 2.5배 이상, 깊이 20cm 미만)은 유리문 한 장 너머로 보인 선반이다
    /// (실측 328106A0·3633AAF3·517D3A7D 진열장 윗장: 유리 칸마다 20–32×90cm, 10–16cm로 잡힘)
    static func glassPane(_ p: CabinetPart) -> Bool {
        p.kind == .recess && p.depth < 0.2 && p.width < 0.4 && p.height >= 2.5 * p.width
    }

    /// `a` 부피 중 `b` 안에 든 몫(5×5×5 표본)
    static func volumeShare(_ a: LayeredObject, in b: LayeredObject) -> Float {
        let inv = b.transform.inverse, half = b.dimensions / 2
        var hit = 0
        for i in 0..<5 { for j in 0..<5 { for k in 0..<5 {
            let l = (SIMD3<Float>(Float(i), Float(j), Float(k)) + 0.5) / 5 - 0.5
            let w = a.transform * SIMD4(l * a.dimensions, 1)
            let q = inv * w
            if abs(q.x) <= half.x, abs(q.y) <= half.y, abs(q.z) <= half.z { hit += 1 }
        } } }
        return Float(hit) / 125
    }

    /// 바닥에 선 수납장(아래 장)과 그 위 1.2m 안에 떠 있는 같은 줄 수납장(위 장) 짝.
    /// 같은 줄: 아래 장 가로 방향으로 30cm 넘게 겹치고 앞뒤 범위가 겹침
    static func stackedPairs(_ roomPlan: [LayeredObject]) -> [(LayeredObject, LayeredObject)] {
        let storage = roomPlan.filter { $0.category == "storage" }
        var out: [(LayeredObject, LayeredObject)] = []
        for lower in storage {
            guard let lb = lower.bottomAboveFloor, let lt = lower.topAboveFloor, lb <= 0.15 else { continue }
            let tx = SIMD3<Float>(lower.transform.columns.0.x, 0, lower.transform.columns.0.z)
            let tz = SIMD3<Float>(lower.transform.columns.2.x, 0, lower.transform.columns.2.z)
            guard simd_length(tx) > 0.5, simd_length(tz) > 0.5 else { continue }
            let t = simd_normalize(tx), n = simd_normalize(tz)
            for upper in storage where upper.id != lower.id {
                guard let ub = upper.bottomAboveFloor, ub - lt >= 0.15, ub - lt <= 1.2 else { continue }
                let lu = extent(lower, along: t), uu = extent(upper, along: t)
                let ln = extent(lower, along: n), un = extent(upper, along: n)
                let overlap = Swift.min(lu.upperBound, uu.upperBound) - Swift.max(lu.lowerBound, uu.lowerBound)
                guard overlap >= 0.3, ln.overlaps(un) else { continue }
                out.append((lower, upper))
            }
        }
        return out
    }

    /// 바닥에 선 수납장을 같은 줄끼리 묶는다: 같은 방향(8° 안), 앞면이나 뒷면이 6cm 안에서 같은 면, 가로로 10cm 안에 이어짐.
    /// 높이 1.4m 넘는 장(진열장·키큰장)과 낮은 장은 따로 묶는다. RoomPlan이 한 줄 장을 여러 상자로 나눠 잡아도 한 번에 재기 위함.
    static func storageRows(_ boxes: [LayeredObject]) -> [[LayeredObject]] {
        func axes(_ b: LayeredObject) -> (SIMD3<Float>, SIMD3<Float>)? {
            let tx = SIMD3<Float>(b.transform.columns.0.x, 0, b.transform.columns.0.z)
            let tz = SIMD3<Float>(b.transform.columns.2.x, 0, b.transform.columns.2.z)
            guard simd_length(tx) > 0.5, simd_length(tz) > 0.5 else { return nil }
            return (simd_normalize(tx), simd_normalize(tz))
        }
        func tall(_ b: LayeredObject) -> Bool { (b.topAboveFloor ?? 0) - (b.bottomAboveFloor ?? 0) >= 1.4 }
        var groups: [[LayeredObject]] = []
        for b in boxes.sorted(by: { $0.dimensions.x > $1.dimensions.x }) {
            guard let (_, nb) = axes(b) else { continue }
            let gi = groups.firstIndex { g in
                guard let first = g.first, tall(first) == tall(b), let (ta, na) = axes(first), abs(simd_dot(na, nb)) > 0.99 else { return false }
                let ea = extent(first, along: na), eb = extent(b, along: na)
                guard abs(ea.lowerBound - eb.lowerBound) < 0.06 || abs(ea.upperBound - eb.upperBound) < 0.06 else { return false }
                let ub = extent(b, along: ta)
                return g.contains { m in
                    let um = extent(m, along: ta)
                    return ub.lowerBound <= um.upperBound + 0.1 && ub.upperBound >= um.lowerBound - 0.1
                }
            }
            if let gi { groups[gi].append(b) } else { groups.append([b]) }
        }
        return groups
    }

    /// 수납장 줄 앞면에서 들어간 가로 띠를 점으로 잰다(RoomPlan 위 장 상자는 쓰지 않는다).
    /// - 낮은 장 줄: 상판 위 띠(부엌 상판 ~ 윗장 밑). 위 끝은 위가 다시 막히는 곳(같은 면의 윗장 앞면, 또는 뒤로 들어간 윗장 앞면).
    ///   위가 막히지 않은 곳(창문·빈 벽 앞 상판 위)은 장 안 공간이 아니므로 뺀다.
    /// - 높이 선 장: 장 가운데 열린 단(진열장). 위아래가 닫힌 앞면(유리문 포함)이어야 한다.
    /// 앞은 두 긴 면 중 바깥에 벽 점이 적은 쪽. 2cm 칸마다 가장 앞 점이 앞면에서 8cm 넘게 들어갔으면 빈 칸.
    /// 띠: 절반 넘게 빈 줄 묶음에서 시작해, 25% 넘게 비고 안쪽 깊이(줄의 90번째 값)가 12cm 안으로 같은 줄까지 넓힌다.
    static func bandSpaces(_ group: [LayeredObject], points: [ScanPoint], floor: Float,
                           options o: Options) -> [(LayeredObject, CabinetPart, LayeredObject)] {
        guard let main = group.max(by: { $0.dimensions.x < $1.dimensions.x }),
              let lb = group.compactMap(\.bottomAboveFloor).min(), let ltop = main.topAboveFloor else { return [] }
        let tall = ltop - lb >= 1.4
        let from = lb + 0.3, to = tall ? ltop + 0.02 : ltop + 1.2
        let t0 = simd_normalize(SIMD3<Float>(main.transform.columns.0.x, 0, main.transform.columns.0.z))
        let n0 = simd_normalize(SIMD3<Float>(main.transform.columns.2.x, 0, main.transform.columns.2.z))
        var n = n0
        let us = group.map { extent($0, along: t0) }, ns = group.map { extent($0, along: n0) }
        let u = us.map(\.lowerBound).min()!...us.map(\.upperBound).max()!
        let ln = ns.map(\.lowerBound).min()!...ns.map(\.upperBound).max()!
        /// 면 `face`(n 방향 좌표) ±15cm 안, 높이 20–80cm 점(구조 점 빼고)의 1cm 구간 최빈: (가장 많은 구간 점 수, 그 면 좌표)
        func faceAt(_ dir: SIMD3<Float>, _ face: Float) -> (Int, Float) {
            var hist = [Int](repeating: 0, count: 31)
            for p in points where p.label != .structure {
                let h = p.position.y - floor
                guard h > 0.2, h < 0.8, u.contains(simd_dot(p.position, t0)) else { continue }
                let d = simd_dot(p.position, dir) - face
                guard d > -0.15, d < 0.15 else { continue }
                hist[Swift.min(30, Int((d + 0.15) / 0.01))] += 1
            }
            let peak = hist.indices.max { hist[$0] < hist[$1] } ?? 15
            return (hist[peak], face - 0.15 + (Float(peak) + 0.5) * 0.01)
        }
        // 앞 고르기: 문짝 면이 보이는 쪽(장 몸통 높이에서 한 면에 점이 1.5배 넘게 많은 쪽)이 앞.
        // 애매하면 벽 점: 두 긴 면 바로 바깥(15cm 안)의 벽 점(structure)이 많은 쪽이 뒤. 그것도 없으면(아일랜드) 방 가운데 쪽이 앞
        let plusFace = faceAt(n0, ln.upperBound), minusFace = faceAt(-n0, -ln.lowerBound)
        if Swift.max(plusFace.0, minusFace.0) >= 30, plusFace.0 * 2 >= minusFace.0 * 3 || minusFace.0 * 2 >= plusFace.0 * 3 {
            if minusFace.0 > plusFace.0 { n = -n0 }
        } else {
            var plus = 0, minus = 0
            for p in points where p.label == .structure {
                let h = p.position.y - floor
                guard h > 0.2, h < to, u.contains(simd_dot(p.position, t0)) else { continue }
                let w = simd_dot(p.position, n0)
                if w > ln.upperBound - 0.05, w < ln.upperBound + 0.15 { plus += 1 }
                else if w < ln.lowerBound + 0.05, w > ln.lowerBound - 0.15 { minus += 1 }
            }
            if plus == minus {
                let mid = points.reduce(SIMD3<Float>.zero) { $0 + $1.position } / Float(Swift.max(points.count, 1))
                if simd_dot(mid - main.center, n0) < 0 { n = -n0 }
            } else if plus > minus { n = -n0 }
        }
        // 실제 앞면: 상자 앞면 ±15cm 안 점이 가장 많이 모인 1cm 면(RoomPlan 상자는 몇 cm 틀릴 수 있다)
        let boxFront = n == n0 ? ln.upperBound : -ln.lowerBound
        let (peakCount, peakFace) = n == n0 ? plusFace : minusFace
        var front = peakCount >= 30 ? peakFace : boxFront
        // 방향 다시 맞추기: RoomPlan 상자가 1–3° 돌아가 있으면 2m 넘는 줄 끝에서 앞면이 5–10cm 어긋나 띠·윗장 면이 흐려진다.
        // 몸통 높이 문짝 면(앞면 ±6cm) 점들의 수평 주축으로 방향을 잡는다(6° 안일 때만)
        do {
            var face: [SIMD2<Float>] = []
            for p in points where p.label != .structure {
                let h = p.position.y - floor
                guard h > 0.2, h < 0.8, u.contains(simd_dot(p.position, t0)), abs(simd_dot(p.position, n) - front) < 0.06 else { continue }
                face.append(SIMD2(p.position.x, p.position.z))
            }
            if face.count >= 100 {
                let m = face.reduce(SIMD2<Float>.zero, +) / Float(face.count)
                var sxx: Float = 0, sxz: Float = 0, szz: Float = 0
                for f in face { let d = f - m; sxx += d.x * d.x; sxz += d.x * d.y; szz += d.y * d.y }
                let angle = 0.5 * atan2(2 * sxz, sxx - szz)
                var nn = SIMD3<Float>(-sin(angle), 0, cos(angle))
                if simd_dot(nn, n) < 0 { nn = -nn }
                if simd_dot(nn, n) > cos(6 * Float.pi / 180) {
                    n = nn
                    let refit = faceAt(n, simd_dot(SIMD3(m.x, 0, m.y), n))
                    if refit.0 >= 30 { front = refit.1 }
                }
            }
        }
        let t = SIMD3<Float>(n.z, 0, -n.x)
        let depthMax = (ln.upperBound - ln.lowerBound) + 0.15
        let cell = o.cell
        let ua = simd_dot(t0, t) > 0 ? u : (-u.upperBound)...(-u.lowerBound)
        let cols = Int((ua.upperBound - ua.lowerBound) / cell), rows = Int((to - from) / cell)
        guard cols >= Int(0.15 / cell), rows >= Int(0.3 / cell) else { return [] }
        var cellDepth = [Float](repeating: .infinity, count: cols * rows)
        for p in points {
            let h = p.position.y - floor
            guard h >= from, h < to else { continue }
            let uu = simd_dot(p.position, t)
            guard uu >= ua.lowerBound, uu < ua.upperBound else { continue }
            let w = front - simd_dot(p.position, n)
            guard w >= -0.05, w <= depthMax else { continue }
            let c = Swift.min(cols - 1, Int((uu - ua.lowerBound) / cell)), r = Swift.min(rows - 1, Int((h - from) / cell))
            cellDepth[r * cols + c] = Swift.min(cellDepth[r * cols + c], Swift.max(w, 0))
        }
        func share(_ ks: [Int]) -> Float {
            let filled = ks.filter { cellDepth[$0].isFinite }
            guard !filled.isEmpty else { return 0 }
            return Float(filled.filter { cellDepth[$0] >= o.recessMin }.count) / Float(filled.count)
        }
        /// 줄의 안쪽 깊이: 90번째 값(상판 위 물건이 앞을 가려도 뒤 벽이 조금만 보이면 벽 깊이)
        func deep(_ ks: [Int]) -> Float? {
            let v = ks.map { cellDepth[$0] }.filter(\.isFinite).sorted()
            return v.count >= Swift.max(3, cols / 5) ? v[v.count * 9 / 10] : nil
        }
        /// 참인 칸 묶음(사이 거짓 `gap`칸 이하는 잇는다)
        func runs(_ ok: [Bool], gap: Int = 0) -> [ClosedRange<Int>] {
            var out: [ClosedRange<Int>] = []
            var start = -1, last = -1
            for (i, v) in ok.enumerated() where v {
                if start >= 0, i - last - 1 <= gap { last = i; continue }
                if start >= 0 { out.append(start...last) }
                start = i
                last = i
            }
            if start >= 0 { out.append(start...last) }
            return out
        }
        let edge = Int(0.1 / cell)
        // 위를 막은 것: 낮은 장 줄은 30cm 넘게 이어져야 윗장이다(아일랜드 위 물건 밑 틈 빼기). 높이 선 장은 10cm(단 위 문·판)
        let lid = tall ? edge : Int(0.3 / cell)
        let rowShare = (0..<rows).map { r in share((0..<cols).map { r * cols + $0 }) }
        /// 줄의 가장 깊은 면: 빈 칸(8cm 넘게 들어간 칸) 깊이의 90번째 값(물건이 앞을 가려도 뒤 벽이 조금 보이면 벽)
        let rowFar = (0..<rows).map { r -> Float? in
            let v = (0..<cols).map { cellDepth[r * cols + $0] }.filter { $0.isFinite && $0 >= o.recessMin }.sorted()
            return v.count >= 3 ? v[v.count * 9 / 10] : nil
        }
        /// 줄에 평평한 앞면이 있으면 그 깊이: 칸 30% 넘게가 4cm 안에 모인 깊이(뒤로 들어간 윗장 앞면). 물건은 흩어져 있어 안 잡힌다
        let rowPlane = (0..<rows).map { r -> Float? in
            let v = (0..<cols).map { cellDepth[r * cols + $0] }.filter(\.isFinite).sorted()
            guard v.count >= 5 else { return nil }
            var best = 0, at = 0, j = 0
            for i in v.indices {
                while v[i] - v[j] > 0.04 { j += 1 }
                if i - j + 1 > best { best = i - j + 1; at = j }
            }
            guard best * 10 >= v.count * 3 else { return nil }
            return ApplianceFront.median(Array(v[at..<(at + best)]))
        }
        /// 띠 깊이 `ref`보다 12cm 넘게 얕은 앞면이 있는 줄(뒤로 들어간 윗장): 평평한 면이 있거나, 가장 깊은 면까지 얕아짐
        func setback(_ r: Int, _ ref: Float) -> Bool {
            rowPlane[r].map { $0 >= o.recessMin && $0 <= ref - 0.12 } ?? false || (rowFar[r].map { $0 <= ref - 0.12 } ?? false)
        }
        // 절반 넘게 빈 줄 묶음을, 위로 가며 띠보다 12cm 넘게 얕은 앞면이 시작해 20cm 동안 대부분(60%) 이어지는 곳에서 다시 나눈다
        // (띠 위 뒤로 들어간 윗장 앞면도 '빈 줄'이라서. 상판 위 물건은 낮고 흩어져 있어 끊지 않는다)
        var cores: [ClosedRange<Int>] = []
        for run in runs(rowShare.map { $0 >= 0.5 }) {
            var start = run.lowerBound
            let span = Int(0.2 / cell)
            for r in run where r > start + 2 {
                let ref = ApplianceFront.median((Swift.max(start, r - 8)..<r).compactMap { rowFar[$0] })
                let next = r..<Swift.min(rows, r + span)
                if setback(r, ref), next.filter({ setback($0, ref) }).count * 10 >= next.count * 6 {
                    cores.append(start...(r - 1))
                    start = r
                }
            }
            cores.append(start...run.upperBound)
        }
        var found: [(ClosedRange<Int>, Float)] = []
        for core in cores.sorted(by: { $0.count > $1.count }) {
            guard !found.contains(where: { $0.0.overlaps(core) }) else { continue }
            let q = ApplianceFront.median(core.compactMap { rowFar[$0] })
            func same(_ r: Int) -> Bool { rowShare[r] >= 0.25 && rowFar[r] != nil && !setback(r, q) }
            var a = core.lowerBound, b = core.upperBound
            while a > 0, same(a - 1) { a -= 1 }
            while b < rows - 1, same(b + 1) { b += 1 }
            guard !found.contains(where: { $0.0.overlaps(a...b) }) else { continue }
            // 높이 80cm까지(상판~윗장). 높이 선 장에서 50cm 넘는 띠는 75% 넘게 트인 것만(위·아래 장이 한 상자로 잡힌 부엌 띠).
            // 유리문 칸은 절반쯤만 트여 보여 빠진다
            guard a - edge >= 0, b + lid < rows, Float(b - a + 1) * cell <= 0.8, Float(b - a + 1) * cell >= o.minSpace else { continue }
            if tall, Float(b - a + 1) * cell > 0.5, (a...b).map({ rowShare[$0] }).reduce(0, +) / Float(b - a + 1) < 0.75 { continue }
            // 낮은 장 줄은 상판 바로 위 띠만(상판 10cm 아래~15cm 위에서 시작). 장 몸통 안 칸은 장 앞면 칸 나누기가 맡는다
            if !tall { guard abs(from + Float(a) * cell - ltop - 0.025) <= 0.125 else { continue } }
            // 위아래가 다시 막혀야 한다: 빈 칸이 띠의 절반 미만(앞면·유리문)이거나, 띠보다 12cm 넘게 얕은 평평한 앞면(뒤로 들어간 윗장)
            let bs = (a...b).map { rowShare[$0] }.reduce(0, +) / Float(b - a + 1)
            func shut(_ r: Int) -> Bool { rowShare[r] < 0.5 * bs }
            func closed(_ r: Int) -> Bool { shut(r) || setback(r, q) }
            guard (a - edge..<a).filter(closed).count * 10 >= edge * 6 else { continue }
            // 띠 아래 장 몸통(띠 10cm 아래부터 30cm)은 절반 넘게 닫혀 있어야 한다. 몸통까지 트여 보이면 앞면을 잘못 잡은 것
            // (실측 C360B6A7 진열장: 문 앞면 대신 43cm 앞을 앞면으로 잡아 장 전체가 빈 것처럼 보임)
            let body = Swift.max(0, a - edge - lid)..<(a - edge)
            // (높이 선 장은 35% 미만: 유리문 칸은 아래 열린 단까지 몸통으로 보여 빠진다)
            guard body.isEmpty || body.map({ rowShare[$0] }).reduce(0, +) / Float(body.count) < (tall ? 0.35 : 0.5) else { continue }
            if !tall, Float(b - a + 1) * cell < 0.3 {
                // 낮은 띠(30cm 미만, 진열장 단): 바로 위 10cm가 같은 면(단 위 판·문틀, 40% 넘게)으로 막히고, 그 위 30cm에 띠보다 깊이 트인 곳이 없어야
                // 한다(유리문 너머 선반은 띠만큼 얕다). 아일랜드 위 물건 밑 틈은 위가 같은 면이 아니어서 빠진다
                guard (b + 1...b + edge).filter(shut).count * 10 >= edge * 4,
                      (b + 1...b + lid).filter({ shut($0) || (rowFar[$0].map { $0 <= q + 0.05 } ?? false) }).count * 10 >= lid * 6
                else { continue }
            } else {
                guard (b + 1...b + lid).filter(closed).count * 10 >= lid * 6 else { continue }
            }
            found.append((a...b, q))
        }
        // 높이 선 장은 가장 트인 단 하나만(유리문 너머·장 꼭대기 틈 빼기: 유리 칸은 30–60%만 빈 칸으로 보인다)
        func openness(_ r: ClosedRange<Int>) -> Float { r.map { rowShare[$0] }.reduce(0, +) / Float(r.count) }
        if tall, let top = found.max(by: { openness($0.0) < openness($1.0) }) { found = [top] }
        var bands: [(ClosedRange<Int>, ClosedRange<Int>, Float)] = []
        for (rr, q) in found.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            // 세로줄: 띠가 비었고(30% 넘게) 위가 막힌 줄. 위가 트였거나 점이 없는 줄(윗장 없는 곳·창문)에서 끊는다
            // (물건이 막은 10cm 이하는 잇는다). 위가 막힘: 위 칸 절반 넘게 닫혔거나, 열린 칸이 띠보다 12cm 넘게 얕음
            let above = (rr.upperBound + 1)...(rr.upperBound + lid)
            let closedAbove = (0..<cols).map { c -> Bool in
                let v = above.map { cellDepth[$0 * cols + c] }.filter(\.isFinite)
                guard v.count >= 3 else { return false }
                let opened = v.filter { $0 >= o.recessMin }
                return opened.count * 2 < v.count || ApplianceFront.median(opened) <= q - 0.12
            }
            let open = (0..<cols).map { c in closedAbove[c] && share(rr.map { $0 * cols + c }) >= 0.3 }
            let segs = runs(closedAbove, gap: 5).compactMap { seg -> ClosedRange<Int>? in
                let oc = seg.filter { open[$0] }
                guard let c0 = oc.first, let c1 = oc.last else { return nil }
                return c0...c1
            }
            guard let cr = segs.max(by: { $0.filter { open[$0] }.count < $1.filter { open[$0] }.count }) else { continue }
            bands.append((rr, cr, q))
        }
        var out: [(LayeredObject, CabinetPart, LayeredObject)] = []
        for (k, (rr, cr, _)) in bands.enumerated() {
            let ks = rr.flatMap { r in cr.map { r * cols + $0 } }
            guard Float(rr.count) * cell >= o.minSpace, Float(cr.count) * cell >= o.minSpace, share(ks) >= 0.35 else { continue }
            let depths = ks.map { cellDepth[$0] }.filter(\.isFinite).sorted(by: >)
            guard !depths.isEmpty else { continue }
            // 깊이: 칸 15% 이상이 4cm 안에 모인 가장 깊은 면(벽·뒤판). 그런 면이 앞쪽에서야 나오면 뒤판이 물건에 가린 것
            var depth = depths[depths.count / 4]
            var atLeast = true
            var end = 0
            for start in depths.indices {
                while end < depths.count, depths[start] - depths[end] <= 0.04 { end += 1 }
                guard end - start >= Swift.max(6, depths.count * 15 / 100) else { continue }
                depth = ApplianceFront.median(Array(depths[start..<end]))
                atLeast = start >= Swift.max(3, depths.count / 20) && depths[0] - depths[start] > 0.08
                break
            }
            guard depth >= o.recessMin else { continue }
            let left = ua.lowerBound + Float(cr.lowerBound) * cell, right = ua.lowerBound + Float(cr.upperBound + 1) * cell
            let bottom = from + Float(rr.lowerBound) * cell, top = from + Float(rr.upperBound + 1) * cell
            var c = t * ((left + right) / 2) + n * (front - depth / 2)
            c.y = floor + (bottom + top) / 2
            // 띠 가운데가 놓인 상자에 근거를 붙인다
            let mid = (left + right) / 2
            let owner = group.min { a, b in
                func off(_ g: LayeredObject) -> Float {
                    let e = extent(g, along: t)
                    return e.contains(mid) ? 0 : Swift.min(abs(e.lowerBound - mid), abs(e.upperBound - mid))
                }
                return off(a) < off(b)
            } ?? main
            let ownerU = simd_dot(owner.center, t)
            var part = CabinetPart(kind: .recess, left: left - ownerU, right: right - ownerU, bottomAboveFloor: bottom,
                                   topAboveFloor: top, depth: depth, center: c, normal: n)
            if atLeast { part.depthAtLeast = true }
            guard let tf = part.worldTransform else { continue }
            var space = LayeredObject(
                id: "space:\(owner.id)~band\(k == 0 ? "" : String(k + 1))", source: .cabinet,
                category: LayeredObject.spaceCategory, layer: .fixed,
                reason: String(format: "%@ 앞면보다 %.0fcm%@ 들어간 빈 공간(RoomPlan 결과에는 없음)",
                               tall ? "장 가운데 열린 단, 장" : "아래 장 상판 위 ~ 위 장 밑, 아래 장", depth * 100, atLeast ? " 이상" : ""),
                transform: tf, dimensions: SIMD3(right - left, top - bottom, depth),
                bottomAboveFloor: bottom, topAboveFloor: top, pointCount: nil)
            space.cabinet = CabinetInfo(run: 0, index: 0, runWidth: right - left, depth: nil, parts: [part],
                                        counterHeight: nil, gaps: [])
            out.append((owner, part, space))
        }
        return out
    }

    /// 물체 상자를 수평 방향 `d`에 투영한 범위(m)
    static func extent(_ o: LayeredObject, along d: SIMD3<Float>) -> ClosedRange<Float> {
        let h = o.dimensions / 2
        var lo = Float.infinity, hi = -Float.infinity
        for sx: Float in [-1, 1] { for sz: Float in [-1, 1] {
            let p = o.transform * SIMD4(h.x * sx, 0, h.z * sz, 1)
            let v = simd_dot(SIMD3(p.x, p.y, p.z), d)
            lo = Swift.min(lo, v); hi = Swift.max(hi, v)
        } }
        return lo...hi
    }

    /// 물체 상자의 축 정렬 범위(월드)
    static func aabb(_ o: LayeredObject) -> (SIMD3<Float>, SIMD3<Float>) {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        let h = o.dimensions / 2
        for sx: Float in [-1, 1] { for sy: Float in [-1, 1] { for sz: Float in [-1, 1] {
            let p = o.transform * SIMD4(h.x * sx, h.y * sy, h.z * sz, 1)
            lo = simd_min(lo, SIMD3(p.x, p.y, p.z))
            hi = simd_max(hi, SIMD3(p.x, p.y, p.z))
        } } }
        return (lo, hi)
    }

    /// RoomPlan 상자를 장 좌표(가로 u, 바닥에서 높이)로. 앞면이 장 앞면에서 35cm 넘게 떨어지면(다른 줄 가구) 뺀다
    static func known(_ o: LayeredObject, in run: Run) -> KnownBox? {
        let h = o.dimensions / 2
        var u = (Float.infinity, -Float.infinity), w = -Float.infinity
        for sx: Float in [-1, 1] { for sz: Float in [-1, 1] {
            let p4 = o.transform * SIMD4(h.x * sx, 0, h.z * sz, 1)
            let p = SIMD3(p4.x, p4.y, p4.z)
            let uu = simd_dot(p, run.t)
            u = (Swift.min(u.0, uu), Swift.max(u.1, uu))
            w = Swift.max(w, simd_dot(p, run.n) - run.face)
        } }
        guard abs(w) <= 0.35 else { return nil }
        let bottom = o.center.y - h.y - run.floor
        return KnownBox(id: o.id, category: o.category, u: u.0...u.1, h: bottom...(bottom + o.dimensions.y), front: w)
    }

    struct KnownBox {
        var id: String
        var category: String
        var u: ClosedRange<Float>
        var h: ClosedRange<Float>
        /// 상자 앞면이 장 앞면에서 나온 거리(m, 들어갔으면 음수)
        var front: Float = 0

        func contains(u x: Float, h y: Float) -> Bool { u.contains(x) && h.contains(y) }
    }

    /// 장 앞면 가전 후보에 물체 탐지가 가전 이름을 붙였으면 근거를 더한다(정수기는 탐지 이름이 없어 전자레인지·오븐으로 보곤 한다)
    public static func strengthen(_ objects: [LayeredObject]) -> [LayeredObject] {
        objects.map { o in
            guard o.source == .cabinet, var h = o.applianceHint, let d = o.detected, d.kind == .appliance,
                  !h.reasons.contains(.detector) else { return o }
            var u = o
            h.reasons.append(.detector)
            h.strength = .medium
            if h.guess == nil, d.isConfirmed { h.guess = ObjectDetection.labels[d.label]?.roomPlan ?? d.label }
            u.applianceHint = h
            return u
        }
    }

    // MARK: - 앞면 찾기

    struct Run {
        var n: SIMD3<Float>
        var t: SIMD3<Float>
        var face: Float
        var u0: Float
        var cols: Int
        var rows: Int
        var cell: Float
        var top: Float
        var span: ClosedRange<Int>
        /// 칸마다 가장 앞 점 깊이(앞면에서 들어간 m, nil = 점 없음)·색
        var depth: [Float?]
        var color: [SIMD3<Float>]
        var dominant: SIMD3<Float>
        var points: [ScanPoint]
        /// 틈 재기용 둘레 점(RoomPlan 물체 점 포함)
        var context: [ScanPoint]
        var floor: Float
        var runDepth: Float?
        /// 점을 1cm로 남긴 곳
        var detail: [DetailRegion] = []
        /// 이 장에 들어 있는 RoomPlan 상자(싱크대장·냉장고 …)
        var boxes: [KnownBox] = []

        func k(_ c: Int, _ r: Int) -> Int { r * cols + c }
        func u(_ c: Int) -> Float { u0 + Float(c) * cell }
        var spanLeft: Float { u(span.lowerBound) }
        var spanRight: Float { u(span.upperBound + 1) }

        func contains(_ p: SIMD3<Float>) -> Bool {
            let uu = simd_dot(p, t), w = simd_dot(p, n) - face, h = p.y - floor
            return uu >= spanLeft - 0.02 && uu <= spanRight + 0.02 && h <= top + 0.05
                && w <= 0.08 && w >= -((runDepth ?? 0.6) + 0.05)
        }
    }

    /// `pts`: 앞면 방향을 찾고 깊이 칸을 채울 점. `depthOnly`: 깊이 칸에만 쓸 점(열린 칸 안쪽 RoomPlan 벽면)
    static func analyze(_ pts: [ScanPoint], depthOnly: [ScanPoint] = [], context: [ScanPoint] = [], floor: Float,
                        options o: Options) -> Run? {
        // 1. 수평 방향마다 1cm 구간 최빈 — 가장 날카로운 면
        let sample: [SIMD2<Float>] = {
            let all = pts.filter { let h = $0.position.y - floor; return h > 0.1 && h < 2.3 }.map { SIMD2($0.position.x, $0.position.z) }
            let step = Swift.max(1, all.count / 20000)
            return stride(from: 0, to: all.count, by: step).map { all[$0] }
        }()
        guard sample.count >= 500 else { return nil }
        func peak(_ deg: Float) -> (score: Int, at: Float) {
            let a = deg * .pi / 180
            let d = SIMD2(cos(a), sin(a))
            var lo = Float.infinity, hi = -Float.infinity
            let f = sample.map { v -> Float in let x = simd_dot(v, d); lo = Swift.min(lo, x); hi = Swift.max(hi, x); return x }
            let n = Int((hi - lo) / 0.01) + 3
            var hist = [Int](repeating: 0, count: n)
            for x in f { hist[Int((x - lo) / 0.01) + 1] += 1 }
            var best = (0, 0)
            for i in 1..<(n - 1) {
                let s = hist[i - 1] + hist[i] + hist[i + 1]
                if s > best.0 { best = (s, i) }
            }
            return (best.0, lo + (Float(best.1) - 0.5) * 0.01)
        }
        var bestDeg: Float = 0
        var best = peak(0)
        for deg in stride(from: Float(1), to: 180, by: 1) {
            let p = peak(deg)
            if p.score > best.score { best = p; bestDeg = deg }
        }
        for deg in stride(from: bestDeg - 1.5, through: bestDeg + 1.5, by: 0.25) {
            let p = peak(deg)
            if p.score > best.score { best = p; bestDeg = deg }
        }
        guard Float(best.score) >= o.minFaceShare * Float(sample.count) else { return nil }
        let a = bestDeg * .pi / 180
        var n = SIMD3<Float>(cos(a), 0, sin(a))
        // 면 위치: 최빈 구간 ±1.5cm 점 평균
        var face: Float = {
            let near = sample.map { simd_dot($0, SIMD2(n.x, n.z)) }.filter { abs($0 - best.at) <= 0.015 }
            return near.isEmpty ? best.at : near.reduce(0, +) / Float(near.count)
        }()
        // 2. 앞(빈 쪽) 고르기
        var ahead = 0, behind = 0
        for v in sample {
            let w = simd_dot(v, SIMD2(n.x, n.z)) - face
            if w > 0.04, w < 0.6 { ahead += 1 } else if w < -0.04, w > -0.6 { behind += 1 }
        }
        if ahead > behind { n = -n; face = -face; swap(&ahead, &behind) }
        guard Float(ahead) <= o.emptySideRatio * Float(Swift.max(behind, 1)) else { return nil }
        let t = SIMD3<Float>(n.z, 0, -n.x)

        // 3. 2cm 칸: 가장 앞 점 깊이·색
        let near = (pts + depthOnly).filter { let w = simd_dot($0.position, n) - face; return w <= 0.08 && w >= -1.0 }
        guard !near.isEmpty else { return nil }
        let us = near.map { simd_dot($0.position, t) }
        let u0 = us.min()!, u1 = us.max()!
        let cell = o.cell
        let cols = Int((u1 - u0) / cell) + 1
        let maxH = near.map { $0.position.y - floor }.max()!
        let rows = Int(maxH / cell) + 1
        guard cols >= 3, rows >= 3 else { return nil }
        var front = [Float](repeating: -.infinity, count: cols * rows)
        var cellOf = [Int](repeating: -1, count: near.count)
        for (i, p) in near.enumerated() {
            let c = Swift.min(cols - 1, Int((us[i] - u0) / cell)), r = Int((p.position.y - floor) / cell)
            guard r >= 0, r < rows else { continue }
            let k = r * cols + c
            cellOf[i] = k
            front[k] = Swift.max(front[k], simd_dot(p.position, n) - face)
        }
        var sum = [SIMD3<Float>](repeating: .zero, count: cols * rows)
        var cnt = [Float](repeating: 0, count: cols * rows)
        for (i, p) in near.enumerated() {
            let k = cellOf[i]
            guard k >= 0, simd_dot(p.position, n) - face >= front[k] - 0.03 else { continue }
            sum[k] += SIMD3<Float>(p.color)
            cnt[k] += 1
        }
        let depth: [Float?] = front.map { $0 == -.infinity ? nil : -$0 }
        let color = zip(sum, cnt).map { $1 > 0 ? $0 / $1 : SIMD3<Float>(repeating: -1) }

        // 4. 장 범위: 채워진 세로줄(바닥 10cm–2m의 40% 이상), 10cm 이하 빈틈은 이어 봄
        let r0 = Int(0.1 / cell), r1 = Swift.min(rows - 1, Int(2.0 / cell))
        guard r1 > r0 else { return nil }
        let filled = (0..<cols).map { c in
            Float((r0...r1).filter { depth[$0 * cols + c] != nil }.count) / Float(r1 - r0 + 1) >= o.minColumnFill
        }
        var spans: [ClosedRange<Int>] = []
        var start: Int?, lastOn = -100
        for c in 0..<cols where filled[c] {
            if let s = start, c - lastOn > Int(0.1 / cell) + 1 { spans.append(s...lastOn); start = c }
            if start == nil { start = c }
            lastOn = c
        }
        if let s = start { spans.append(s...lastOn) }
        guard let span = spans.max(by: { $0.count < $1.count }), Float(span.count) * cell >= o.minWidth else { return nil }

        // 5. 장 위 끝: 앞면 칸이 장 가로의 30% 이상인 가장 높은 줄
        var topRow = -1
        for r in stride(from: rows - 1, through: 0, by: -1) {
            let faces = span.filter { c in depth[r * cols + c].map { abs($0) < o.faceTolerance } ?? false }.count
            if Float(faces) >= 0.3 * Float(span.count) { topRow = r; break }
        }
        guard topRow >= 0, Float(topRow + 1) * cell >= o.minHeight else { return nil }

        // 6. 장다운지: 바닥까지 막힌 앞면, 앞면 칸 비율
        func isFaceCell(_ c: Int, _ r: Int) -> Bool {
            depth[r * cols + c].map { $0 < o.faceTolerance && $0 > -o.recessMin } ?? false
        }
        let baseRows = Int(0.05 / cell)...Swift.max(Int(0.05 / cell), Int(0.3 / cell))
        let baseFace = span.filter { c in baseRows.contains { r in r <= topRow && isFaceCell(c, r) } }.count
        guard Float(baseFace) >= o.minBaseFace * Float(span.count) else { return nil }
        var faceCells = 0, filledCells = 0
        for r in 0...topRow {
            for c in span where depth[r * cols + c] != nil {
                filledCells += 1
                if isFaceCell(c, r) { faceCells += 1 }
            }
        }
        guard Float(faceCells) >= o.minFaceFill * Float(Swift.max(filledCells, 1)) else { return nil }
        // 앞면이 장 가로 거의 전체에 걸쳐야 한다(둥근 물건은 가운데 띠만 앞면)
        let faceCols = span.filter { c in
            Float((0...topRow).filter { isFaceCell(c, $0) }.count) >= o.minColumnFace * Float(topRow + 1)
        }.count
        guard Float(faceCols) >= o.minFaceColumns * Float(span.count) else { return nil }

        // 장 앞면 대표색(칸 중앙값)
        var faceColors: [SIMD3<Float>] = []
        for r in 0...topRow {
            for c in span where depth[r * cols + c].map({ abs($0) < o.faceTolerance }) ?? false {
                let col = color[r * cols + c]
                if col.x >= 0 { faceColors.append(col) }
            }
        }
        guard !faceColors.isEmpty else { return nil }
        let dominant = SIMD3(ApplianceFront.median(faceColors.map(\.x)), ApplianceFront.median(faceColors.map(\.y)),
                             ApplianceFront.median(faceColors.map(\.z)))
        return Run(n: n, t: t, face: face, u0: u0, cols: cols, rows: topRow + 1, cell: cell,
                   top: Float(topRow + 1) * cell, span: span, depth: Array(depth.prefix((topRow + 1) * cols)),
                   color: Array(color.prefix((topRow + 1) * cols)), dominant: dominant, points: near,
                   context: context.isEmpty ? near : context.filter { let w = simd_dot($0.position, n) - face; return w <= 0.08 && w >= -1.0 },
                   floor: floor,
                   runDepth: nil)
    }

    // MARK: - 파인 곳·다른 색 앞면

    struct Box {
        var c0: Int, c1: Int, r0: Int, r1: Int
        var cells: Int
        var values: [Float]
        /// 더 깊은 점이 흩어져 있어 깊이가 이 값 이상
        var atLeast = false
        var area: Int { (c1 - c0 + 1) * (r1 - r0 + 1) }
    }

    /// 조건을 만족하는 칸끼리 이웃(4방향, 대각 포함은 `diagonal`)으로 묶는다
    static func components(_ run: Run, cols: ClosedRange<Int>? = nil, diagonal: Bool, include: (Int, Int) -> Bool,
                           join: (Int, Int) -> Bool) -> [Box] {
        let span = cols ?? run.span
        var seen = [Bool](repeating: false, count: run.cols * run.rows)
        var boxes: [Box] = []
        let steps: [(Int, Int)] = diagonal
            ? [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)]
            : [(1, 0), (-1, 0), (0, 1), (0, -1)]
        for r in 0..<run.rows {
            for c in span where !seen[run.k(c, r)] && include(c, r) {
                var box = Box(c0: c, c1: c, r0: r, r1: r, cells: 0, values: [])
                var stack = [(c, r)]
                seen[run.k(c, r)] = true
                while let (x, y) = stack.popLast() {
                    box.cells += 1
                    box.c0 = Swift.min(box.c0, x); box.c1 = Swift.max(box.c1, x)
                    box.r0 = Swift.min(box.r0, y); box.r1 = Swift.max(box.r1, y)
                    if let d = run.depth[run.k(x, y)] { box.values.append(d) }
                    for (dx, dy) in steps {
                        let nx = x + dx, ny = y + dy
                        guard span.contains(nx), ny >= 0, ny < run.rows, !seen[run.k(nx, ny)],
                              include(nx, ny), join(run.k(x, y), run.k(nx, ny)) else { continue }
                        seen[run.k(nx, ny)] = true
                        stack.append((nx, ny))
                    }
                }
                boxes.append(box)
            }
        }
        return boxes
    }

    static func isFace(_ run: Run, _ k: Int, _ o: Options) -> Bool {
        run.depth[k].map { $0 < o.faceTolerance && $0 > -o.recessMin } ?? false
    }

    static func isOther(_ run: Run, _ k: Int, _ o: Options) -> Bool {
        isFace(run, k, o) && run.color[k].x >= 0 && simd_distance(run.color[k], run.dominant) > o.colorDistance
    }

    /// `cols`: 칸 하나(칸막이 사이)만 본다. 칸을 넘어 이어지면 상판 모서리 같은 띠가 옆 칸 가전과 한 조각이 된다
    static func parts(_ run: Run, cols: ClosedRange<Int>? = nil, options o: Options,
                      insideStorage: Bool = false) -> (recesses: [Box], fronts: [Box]) {
        let cell = run.cell
        func isRecess(_ c: Int, _ r: Int) -> Bool {
            run.depth[run.k(c, r)].map { $0 >= o.recessMin } ?? false
        }
        func hasEnoughCoverage(_ b: Box) -> Bool {
            Float(b.c1 - b.c0 + 1) * cell >= o.minRecess.x && Float(b.r1 - b.r0 + 1) * cell >= o.minRecess.y
                && Float(b.cells) >= o.minFill * Float(b.area)
        }
        // 입구 크기는 앞면 테두리로, 깊이는 입구 안에서 넓게 관측된 가장 깊은 면으로 잰다.
        // 중간에 튀어나온 물건이나 옆판 때문에 같은 입구를 여러 칸으로 나누지 않는다.
        let enclosed = insideStorage ? components(run, cols: cols, diagonal: false, include: isRecess, join: { _, _ in true })
            .filter(hasEnoughCoverage)
            .compactMap { enclosedRecess($0, run: run, options: o) } : []
        let fragments = components(run, cols: cols, diagonal: false, include: isRecess,
                                   join: { a, b in abs((run.depth[a] ?? 0) - (run.depth[b] ?? 0)) <= o.recessJoin })
            .filter(hasEnoughCoverage)
            .filter { b in
                !enclosed.contains { $0.c0 <= b.c0 && b.c1 <= $0.c1 && $0.r0 <= b.r0 && b.r1 <= $0.r1 }
            }
        let recesses = enclosed + fragments.map { b in
            // 가운데값보다 8cm 넘게 깊은 점이 10% 넘으면 안쪽 일부가 가려진 것(깊이는 그 이상)
            guard !b.values.isEmpty else { return b }
            let m = ApplianceFront.median(b.values)
            var b = b
            b.atLeast = 10 * b.values.filter { $0 > m + 0.08 }.count >= b.values.count
            return b
        }
        guard !insideStorage else { return (recesses, []) }
        // 반사·상판 모서리 같은 작은 조각(10칸 = 40cm² 미만)은 버린다
        var fronts = components(run, cols: cols, diagonal: true, include: { c, r in isOther(run, run.k(c, r), o) },
                                join: { _, _ in true }).filter { $0.cells >= 10 }
        // 한 가전 안의 다른 색(흰 몸체 + 검은 조작부)이 위아래로 떨어져 있으면 합친다:
        // 가로가 작은 쪽의 절반 넘게 겹치고 위아래 사이가 3칸(6cm) 이하
        var merged = true
        while merged {
            merged = false
            outer: for i in fronts.indices {
                for j in fronts.indices where j > i {
                    let a = fronts[i], b = fronts[j]
                    let overlap = Swift.min(a.c1, b.c1) - Swift.max(a.c0, b.c0) + 1
                    let narrower = Swift.min(a.c1 - a.c0, b.c1 - b.c0) + 1
                    if 2 * overlap > narrower, a.r0 - 3 <= b.r1, b.r0 - 3 <= a.r1 {
                        fronts[i] = Box(c0: Swift.min(a.c0, b.c0), c1: Swift.max(a.c1, b.c1), r0: Swift.min(a.r0, b.r0),
                                        r1: Swift.max(a.r1, b.r1), cells: a.cells + b.cells, values: a.values + b.values)
                        fronts.remove(at: j)
                        merged = true
                        break outer
                    }
                }
            }
        }
        fronts = fronts.filter { b in
            Float(b.c1 - b.c0 + 1) * cell >= o.minFront.x && Float(b.r1 - b.r0 + 1) * cell >= o.minFront.y
                && Float(b.cells) >= o.minFrontFill * Float(b.area)
        }
        return (recesses, fronts)
    }

    /// 입구 위아래 테두리(6cm 안)에 앞면 점이 60% 이상 보이면 한 입구로 본다.
    /// 양옆도 막혔으면 사물함 칸, 양옆이 열렸으면 위 장과 아래 장 사이 가운데 띠(열린 단·싱크대 위 빈칸).
    static func enclosedRecess(_ box: Box, run: Run, options o: Options) -> Box? {
        guard box.r0 > 0, box.r1 < run.rows - 1 else { return nil }
        let columns = box.c0...box.c1
        let reach = Swift.max(1, Int(0.06 / run.cell))
        func horizontalRim(_ rows: ClosedRange<Int>) -> Bool {
            let faces = columns.filter { c in rows.contains { isFace(run, run.k(c, $0), o) } }.count
            return 5 * faces >= 3 * columns.count
        }
        guard horizontalRim(Swift.max(0, box.r0 - reach)...(box.r0 - 1)),
              horizontalRim((box.r1 + 1)...Swift.min(run.rows - 1, box.r1 + reach)) else { return nil }

        // 한두 개의 깊은 점은 뒤판으로 보지 않는다. 4cm 띠가 입구 면적의 20%를 채워야 한다.
        let depths = box.values.sorted(by: >)
        let minimum = max(6, (box.area + 4) / 5)
        var end = 0
        for start in depths.indices {
            while end < depths.count, depths[start] - depths[end] <= 0.04 { end += 1 }
            guard end - start >= minimum else { continue }
            var measured = box
            measured.values = Array(depths[start..<end])
            // 더 깊은 점이 흩어져 있는데 넓게 못 봤으면(안쪽 물건에 가림) 깊이는 이 값 이상
            measured.atLeast = start >= Swift.max(3, depths.count / 20) && depths[0] - depths[start] > 0.08
            return measured
        }
        return nil
    }

    /// 칸막이(위아래로 거의 다 앞면인 좁은 세로줄, 양옆은 파인 곳이 많음)로 장 가로를 나눈다
    static func sections(_ run: Run, options o: Options) -> [ClosedRange<Int>] {
        let cell = run.cell
        let r0 = Int(0.1 / cell), r1 = Swift.max(r0, run.rows - 1 - Int(0.1 / cell))
        let share: [Float] = (0..<run.cols).map { c in
            Float((r0...r1).filter { isFace(run, run.k(c, $0), o) }.count) / Float(r1 - r0 + 1)
        }
        let reach = Int(o.panelReach / cell)
        var cuts: [Int] = []
        var c = run.span.lowerBound
        while c <= run.span.upperBound {
            guard share[c] >= o.panelFace else { c += 1; continue }
            var e = c
            while e + 1 <= run.span.upperBound, share[e + 1] >= o.panelFace { e += 1 }
            let width = Float(e - c + 1) * cell
            let leftOpen = (Swift.max(run.span.lowerBound, c - reach)..<c).contains { share[$0] <= o.panelNeighbor }
            let rightOpen = e < run.span.upperBound
                && ((e + 1)...Swift.min(run.span.upperBound, e + reach)).contains { share[$0] <= o.panelNeighbor }
            if width <= o.panelMaxWidth, leftOpen, rightOpen { cuts.append((c + e) / 2) }
            c = e + 1
        }
        // RoomPlan 상자 양 끝도 칸 경계로 쓴다(칸막이를 이미 찾았으면 15cm 안의 상자 끝은 칸막이로)
        let near = Int(0.15 / cell)
        for b in run.boxes {
            for edge in [b.u.lowerBound, b.u.upperBound] {
                let col = Int(((edge - run.u0) / cell).rounded())
                guard col > run.span.lowerBound + Int(o.minSection / cell), col < run.span.upperBound - Int(o.minSection / cell),
                      !cuts.contains(where: { abs($0 - col) <= near }) else { continue }
                cuts.append(col)
            }
        }
        cuts.sort()
        var bounds = [run.span.lowerBound] + cuts + [run.span.upperBound + 1]
        // 너무 좁은 칸은 옆 칸에 붙인다
        var i = 1
        while bounds.count > 2, i < bounds.count {
            if Float(bounds[i] - bounds[i - 1]) * cell < o.minSection {
                bounds.remove(at: i == bounds.count - 1 ? i - 1 : i)
                i = 1
            } else {
                i += 1
            }
        }
        return zip(bounds, bounds.dropFirst()).map { $0...($1 - 1) }
    }

    // MARK: - 물체 만들기

    /// 뒤 벽까지 보인 파인 곳(열린 칸)의 깊이 = 장 깊이. 없으면 nil
    static func throughDepth(_ run: Run, options o: Options) -> Float? {
        sections(run, options: o).flatMap { parts(run, cols: $0, options: o).recesses }.map { ApplianceFront.median($0.values) }.filter { $0 >= o.throughDepth }.max()
    }

    /// 새 물체(장 칸·가전 후보)와, RoomPlan 상자가 차지한 칸에 붙일 근거(상자 id → 근거)
    /// `insideOnly`: RoomPlan 상자 안의 파인 곳만 그 상자에 붙인다(RoomPlan 수납장에서 시작한 장 줄)
    static func objects(for run: Run, runID: Int, floor: Float, options o: Options,
                        insideOnly: Bool = false) -> (made: [LayeredObject], attached: [String: CabinetInfo], spaces: [LayeredObject]) {
        let cell = run.cell
        let depth = run.runDepth ?? o.defaultDepth
        let sections = Self.sections(run, options: o)
        let runWidth = run.spanRight - run.spanLeft

        func box(u: ClosedRange<Float>, h: ClosedRange<Float>, d: Float, setback: Float = 0) -> simd_float4x4 {
            let uc = (u.lowerBound + u.upperBound) / 2
            let xz = run.t * uc + run.n * (run.face - setback - d / 2)
            return simd_float4x4(columns: (SIMD4(run.t, 0), SIMD4(0, 1, 0, 0), SIMD4(run.n, 0),
                                           SIMD4(xz.x, floor + (h.lowerBound + h.upperBound) / 2, xz.z, 1)))
        }
        func part(_ b: Box, _ kind: CabinetPart.Kind, origin: Float) -> CabinetPart {
            let d = b.values.isEmpty ? 0 : ApplianceFront.median(b.values)
            let uc = (run.u(b.c0) + run.u(b.c1 + 1)) / 2
            var c = run.t * uc + run.n * (run.face - Swift.max(d, 0) / 2)
            c.y = floor + Float(b.r0 + b.r1 + 1) / 2 * cell
            var p = CabinetPart(kind: kind, left: run.u(b.c0) - origin, right: run.u(b.c1 + 1) - origin,
                                bottomAboveFloor: Float(b.r0) * cell, topAboveFloor: Float(b.r1 + 1) * cell,
                                depth: d, center: c, normal: run.n)
            if b.atLeast { p.depthAtLeast = true }
            return p
        }

        var out: [LayeredObject] = []
        var attached: [String: CabinetInfo] = [:]
        var spaces: [LayeredObject] = []
        /// 파인 곳 하나를 '들어간 공간' 물체로(장 앞면 → 들어간 깊이까지의 빈 부피)
        func space(_ p: CabinetPart, index: Int, owner: String, k: Int) -> LayeredObject? {
            guard p.kind == .recess, p.width >= o.minSpace, p.height >= o.minSpace, p.depth >= o.recessMin,
                  let t = p.worldTransform else { return nil }
            // 바닥부터 장 꼭대기까지 트인 곳은 가구 안 공간이 아니라 가구 사이 틈·문틀이다
            guard !(p.bottomAboveFloor <= 0.1 && p.topAboveFloor >= run.top - 0.1) else { return nil }
            guard !Self.glassPane(p) else { return nil }
            let open = p.depth >= o.throughDepth
            var obj = LayeredObject(
                id: "space:\(owner)-\(k)", source: .cabinet, category: LayeredObject.spaceCategory, layer: .fixed,
                reason: String(format: "장 앞면보다 %.0fcm%@ 들어간 빈 공간%@(RoomPlan 결과에는 없음)", p.depth * 100,
                               p.depthAtLeast == true ? " 이상" : "",
                               p.depthAtLeast == true ? ", 안쪽 물건에 가려 뒤판은 일부만 보임" : open ? ", 뒤판까지 보임" : ""),
                transform: t, dimensions: SIMD3(p.width, p.height, p.depth),
                bottomAboveFloor: p.bottomAboveFloor, topAboveFloor: p.topAboveFloor, pointCount: nil)
            obj.cabinet = CabinetInfo(run: runID, index: index, runWidth: runWidth, depth: run.runDepth,
                                      parts: [p], counterHeight: nil, gaps: [])
            return obj
        }
        /// 칸 위아래가 장 앞면(또는 RoomPlan 상자)으로 막힌 파인 곳: 위 장과 아래 장 사이 빈칸
        func sandwiched(_ b: Box) -> Bool {
            guard b.r0 >= 1, b.r1 <= run.rows - 2 else { return false }
            let cols = b.c0...b.c1
            func rim(_ rows: ClosedRange<Int>) -> Bool {
                let hit = cols.filter { c in rows.contains { r in isFace(run, run.k(c, r), o) } }.count
                return 5 * hit >= 3 * cols.count
            }
            let reach = Int(0.06 / cell)
            return rim(Swift.max(0, b.r0 - reach)...(b.r0 - 1)) && rim((b.r1 + 1)...Swift.min(run.rows - 1, b.r1 + reach))
        }
        func knownAt(_ b: Box) -> KnownBox? {
            let u = (run.u(b.c0) + run.u(b.c1 + 1)) / 2, h = Float(b.r0 + b.r1 + 1) / 2 * cell
            return run.boxes.first { $0.contains(u: u, h: h) }
        }
        func insideKnown(_ b: Box) -> Bool { knownAt(b) != nil }
        /// RoomPlan 수납장 안의 파인 곳(열린 사물함 칸·열린 선반)은 남긴다. 장 가장자리·꼭대기에 닿은 것은
        /// 상자가 장보다 넓게 잡혀 벽이 보인 것일 수 있어 뺀다(칸은 양옆·위가 장 판으로 막혀 있다)
        func keepRecess(_ b: Box) -> Bool {
            guard let k = knownAt(b) else { return !insideOnly || sandwiched(b) }
            // 상자 앞면 자체가 장 앞면보다 들어간 것(들어간 윗장)은 파인 곳이 아니다
            let d = b.values.isEmpty ? 0 : ApplianceFront.median(b.values)
            let sides = b.c0 > run.span.lowerBound + 1 && b.c1 < run.span.upperBound - 1
            return k.category == "storage" && (sides || sandwiched(b))
                && b.r1 < run.rows - 2 && d > -k.front + o.recessMin
                && Float(b.c1 - b.c0 + 1) * cell >= o.minInnerRecess && Float(b.r1 - b.r0 + 1) * cell >= o.minInnerRecess
        }
        for (si, sec) in sections.enumerated() {
            let index = si + 1
            let su = run.u(sec.lowerBound)...run.u(sec.upperBound + 1)
            let mid = (su.lowerBound + su.upperBound) / 2
            let secWidth = su.upperBound - su.lowerBound
            // RoomPlan 상자가 칸 가로 절반 넘게 차지하면 그 칸은 RoomPlan이 잡은 칸
            let covering = run.boxes.filter { b in
                Swift.min(b.u.upperBound, su.upperBound) - Swift.max(b.u.lowerBound, su.lowerBound) >= 0.5 * secWidth
            }
            let (allRecesses, allFronts) = parts(run, cols: sec, options: o, insideStorage: insideOnly)
            // RoomPlan 상자 안의 파인 곳·다른 색 앞면(냉장고 문 등)은 이미 잡힌 것
            let recesses = allRecesses.filter(keepRecess)
            let secFronts = allFronts.filter { !insideKnown($0) }
            let secRecess = recesses.map { part($0, .recess, origin: mid) }
            var storageH: ClosedRange<Float> = 0...run.top
            var appliances: [LayeredObject] = []
            for (fi, fb) in secFronts.enumerated() {
                var p = part(fb, .otherFront, origin: mid)
                guard o.applianceWidth.contains(p.width), o.applianceHeight.contains(p.height) else { continue }
                // 틈과 앞면 끝은 0.5cm 구간으로 다시 잰다
                let (edges, gaps) = measureGaps(run, box: fb, options: o)
                p.left = edges.lowerBound - mid
                p.right = edges.upperBound - mid
                // 크기로 종류를 짐작할 수 있을 때만 가전 후보로 만든다(실측: 교실 스티로폼·창가 상자가 다른 색 앞면으로 잡힘)
                guard let guess = guessKind(p, options: o) else { continue }
                var reasons: [ApplianceHint.Reason] = [.colorFront]
                if guess == "waterPurifier" { reasons.append(.purifierSize) }
                let f = FrontMeasure(width: p.width, height: p.height, bottomAboveFloor: p.bottomAboveFloor,
                                     topAboveFloor: p.topAboveFloor, center: .zero, plane: depth / 2,
                                     method: .contrast, pointCount: fb.cells)
                let hint = ApplianceHint(reasons: reasons, strength: .low, texts: [], guess: guess, front: f)
                let objDepth = guess == "waterPurifier" ? Swift.min(depth, 0.5) : depth
                let pu = (mid + p.left)...(mid + p.right)
                let info = CabinetInfo(run: runID, index: index, runWidth: runWidth, depth: run.runDepth,
                                       parts: [p], counterHeight: nil, gaps: gaps)
                var obj = LayeredObject(
                    id: "cabinet:\(runID)-\(index)a\(fi + 1)", source: .cabinet, category: "unclassified",
                    layer: .fixed, reason: "장 앞면에서 둘레 장과 색이 다른 앞면(가전일 수 있음)",
                    transform: box(u: pu, h: p.bottomAboveFloor...p.topAboveFloor, d: objDepth),
                    dimensions: SIMD3(p.width, p.height, objDepth),
                    bottomAboveFloor: p.bottomAboveFloor, topAboveFloor: p.topAboveFloor, pointCount: fb.cells,
                    applianceHint: hint)
                obj.front = FrontMeasure(width: p.width, height: p.height, bottomAboveFloor: p.bottomAboveFloor,
                                         topAboveFloor: p.topAboveFloor, center: .zero, plane: objDepth / 2,
                                         method: .contrast, pointCount: fb.cells)
                obj.cabinet = info
                appliances.append(obj)
                // 칸 가로 대부분을 차지하는 가전이 바닥이나 위 끝에 붙어 있으면 장 상자는 그 나머지
                // (칸 너비에는 칸막이·옆판이 들어 있어, 남는 가로가 25cm 미만이어도 가전이 칸을 차지한 것으로 본다)
                if p.width >= 0.7 * secWidth || secWidth - p.width < 0.25 {
                    if p.bottomAboveFloor <= 0.1 {
                        storageH = Swift.max(storageH.lowerBound, p.topAboveFloor)...storageH.upperBound
                    } else if p.topAboveFloor >= run.top - 0.1 {
                        storageH = storageH.lowerBound...Swift.min(storageH.upperBound, p.bottomAboveFloor)
                    }
                }
            }
            let counter = secRecess.first { r in
                r.bottomAboveFloor >= 0.7 && r.bottomAboveFloor <= 1.05 && r.depth >= o.throughDepth
            }?.bottomAboveFloor
            if !covering.isEmpty {
                // RoomPlan이 잡은 칸: 상자는 그대로 두고 근거만 아래 수납장(없으면 싱크대) 상자에 붙인다
                out += appliances
                // 파인 곳은 그 자리를 담은 수납장 상자에(사물함이 상자 여러 개로 잡혀도 제 칸에), 나머지는 가장 아래 수납장에
                let lowest = covering.filter { $0.category == "storage" }.min { $0.h.lowerBound < $1.h.lowerBound }
                    ?? covering.first { $0.category == "sink" }
                var byTarget: [String: (KnownBox, [CabinetPart])] = [:]
                for (b, r) in zip(recesses, secRecess) where !Self.glassPane(r) {
                    let k = knownAt(b).flatMap { $0.category == "storage" ? $0 : nil } ?? lowest
                    guard let k else { continue }
                    let off = mid - (k.u.lowerBound + k.u.upperBound) / 2
                    var r = r
                    r.left += off
                    r.right += off
                    byTarget[k.id, default: (k, [])].1.append(r)
                }
                if let lowest, counter != nil, byTarget[lowest.id] == nil { byTarget[lowest.id] = (lowest, []) }
                for (id, (_, parts)) in byTarget {
                    for (k, p) in parts.enumerated() {
                        // RoomPlan 장 안의 작고 얕은 칸(한 변 25cm 미만, 깊이 30cm 미만)은 상자가 몇 cm만 달라도 생겼다 없어져
                        // 공간으로 만들지 않는다(실측 26건에 상자를 3cm 밀어 본 결과). 근거로는 남긴다
                        guard min(p.width, p.height) >= 0.25 || p.depth >= 0.3 else { continue }
                        if let sp = space(p, index: index, owner: id, k: (attached[id]?.parts.count ?? 0) + k + 1) { spaces.append(sp) }
                    }
                    var info = attached[id] ?? CabinetInfo(run: runID, index: index, runWidth: runWidth, depth: run.runDepth,
                                                           parts: [], counterHeight: nil, gaps: [])
                    info.parts += parts
                    if id == lowest?.id { info.counterHeight = info.counterHeight ?? counter }
                    attached[id] = info
                }
                continue
            }
            // RoomPlan 칸 옆 좁고 평평한 띠(옆판·벽 모서리)는 칸으로 만들지 않는다(실측: 냉장고 오른쪽 30cm 띠)
            if recesses.isEmpty, appliances.isEmpty, secWidth < 0.4, !run.boxes.isEmpty { continue }
            // 파인 곳·칸막이·가전 후보가 하나도 없는 평평한 덩어리는 장인지 확실하지 않아 '확인 필요'로 둔다
            let structured = sections.count > 1 || !recesses.isEmpty || !appliances.isEmpty
            let owner = "cabinet:\(runID)-\(index)"
            for (k, p) in secRecess.enumerated() {
                if let sp = space(p, index: index, owner: owner, k: k + 1) { spaces.append(sp) }
            }
            if storageH.upperBound - storageH.lowerBound >= 0.15 {
                var desc: [String] = []
                if let counter { desc.append(String(format: "상판 %.0fcm", counter * 100)) }
                desc += secRecess.map { String(format: "파인 곳 %.0f×%.0fcm 깊이 %.0fcm", $0.width * 100, $0.height * 100, $0.depth * 100) }
                let reason = (structured ? "RoomPlan이 못 잡은 붙박이장을 LiDAR 앞면으로 나눈 칸"
                              : "앞면이 평평하고 바닥까지 막힌 덩어리(장일 수 있음, 확인 필요)")
                    + (desc.isEmpty ? "" : " (" + desc.joined(separator: ", ") + ")")
                let allParts = secRecess + secFronts.map { part($0, .otherFront, origin: mid) }
                for (n, piece) in Self.pieces(storageH, bands: secRecess.filter { $0.width >= o.bandShare * secWidth },
                                              depth: depth, options: o).enumerated() {
                    let d = depth - piece.setback
                    var obj = LayeredObject(
                        id: n == 0 ? owner : "\(owner)-p\(n + 1)", source: .cabinet, category: "storage",
                        layer: structured ? .fixed : .review,
                        reason: reason + (piece.setback > 0 ? String(format: " · 앞면이 %.0fcm 들어간 장", piece.setback * 100) : ""),
                        transform: box(u: su, h: piece.h, d: d, setback: piece.setback),
                        dimensions: SIMD3(su.upperBound - su.lowerBound, piece.h.upperBound - piece.h.lowerBound, d),
                        bottomAboveFloor: piece.h.lowerBound, topAboveFloor: piece.h.upperBound,
                        pointCount: nil)
                    // 근거는 그 조각 높이에 걸친 것만. 상판은 상판 높이에서 끝나는 조각에
                    let mine = allParts.filter { p in
                        Swift.min(p.topAboveFloor, piece.h.upperBound) - Swift.max(p.bottomAboveFloor, piece.h.lowerBound) > 0.02
                    }
                    let top = counter.flatMap { abs($0 - piece.h.upperBound) <= 0.06 ? $0 : nil }
                    obj.cabinet = CabinetInfo(run: runID, index: index, runWidth: runWidth, depth: run.runDepth,
                                              parts: mine, counterHeight: top, gaps: [])
                    out.append(obj)
                }
            }
            out += appliances
        }
        return (out, attached, spaces)
    }

    /// 장 칸 높이를 가로 대부분을 차지하는 파인 띠로 끊어 실제 모양대로 나눈다.
    /// 띠 위아래는 앞면 그대로인 장, 띠는 뒤판까지 열렸으면 비우고 덜 들어갔으면 그만큼 뒤로 물린 장(들어간 윗장).
    static func pieces(_ h: ClosedRange<Float>, bands: [CabinetPart], depth: Float,
                       options o: Options) -> [(h: ClosedRange<Float>, setback: Float)] {
        var out: [(h: ClosedRange<Float>, setback: Float)] = []
        var cur = h.lowerBound
        for band in bands.sorted(by: { $0.bottomAboveFloor < $1.bottomAboveFloor }) {
            let b0 = Swift.max(band.bottomAboveFloor, cur), b1 = Swift.min(band.topAboveFloor, h.upperBound)
            guard b1 - b0 >= 0.04 else { continue }
            if b0 - cur >= o.minPiece { out.append((cur...b0, 0)) }
            if band.depth < depth - 0.1 { out.append((b0...b1, band.depth)) }
            cur = b1
        }
        if h.upperBound - cur >= o.minPiece { out.append((cur...h.upperBound, 0)) }
        return out
    }

    static func guessKind(_ p: CabinetPart, options o: Options) -> String? {
        let w = p.width, h = p.height, b = p.bottomAboveFloor
        if b <= 0.1, o.purifierWidth.contains(w), o.purifierHeight.contains(h) { return "waterPurifier" }
        if h >= 1.4, w >= 0.5 { return "refrigerator" }
        if (0.54...0.66).contains(w) {
            if (0.70...0.90).contains(h), b <= 0.2 { return "dishwasher" }
            if (0.40...0.62).contains(h), b >= 0.5 { return "oven" }
        }
        return nil
    }

    // MARK: - 틈

    /// 가전 앞면 양 끝을 0.5cm 구간으로 다시 찾고, 옆 장 앞면까지 틈을 잰다.
    /// 구간마다 높이 2cm 줄별로 '가전 색 / 장 색 / 틈(들어감·어두움)'을 매기고 다수결로 정한다.
    static func measureGaps(_ run: Run, box b: Box, options o: Options) -> (ClosedRange<Float>, [CabinetGap]) {
        let cell = run.cell
        let left = run.u(b.c0), right = run.u(b.c1 + 1)
        let h0 = Float(b.r0) * cell, h1 = Float(b.r1 + 1) * cell
        let band = (h0 + 0.1 * (h1 - h0))...(h1 - 0.1 * (h1 - h0))
        // 가전 앞면 색(다른 색 칸 중앙값)
        var own: [SIMD3<Float>] = []
        for r in b.r0...b.r1 {
            for c in b.c0...b.c1 where isOther(run, run.k(c, r), o) { own.append(run.color[run.k(c, r)]) }
        }
        let partColor = own.isEmpty ? run.dominant
            : SIMD3(ApplianceFront.median(own.map(\.x)), ApplianceFront.median(own.map(\.y)), ApplianceFront.median(own.map(\.z)))
        func bright(_ c: SIMD3<Float>) -> Float { (c.x + c.y + c.z) / 3 }
        let darkLimit = o.gapDark * Swift.min(bright(partColor), bright(run.dominant))

        enum Kind { case part, face, gap, unknown }
        let bin = o.gapBin
        let lo = left - o.gapReach - 0.04, hi = right + o.gapReach + 0.04
        let bins = Int((hi - lo) / bin) + 1
        let rowCount = Int((band.upperBound - band.lowerBound) / cell) + 1
        var front = [Float](repeating: -.infinity, count: bins * rowCount)
        var sum = [SIMD3<Float>](repeating: .zero, count: bins * rowCount)
        var cnt = [Float](repeating: 0, count: bins * rowCount)
        var mine: [(Int, Float, SIMD3<Float>)] = []
        for p in run.context {
            let u = simd_dot(p.position, run.t), h = p.position.y - run.floor
            guard u >= lo, u < hi, band.contains(h) else { continue }
            let k = Swift.min(rowCount - 1, Int((h - band.lowerBound) / cell)) * bins + Int((u - lo) / bin)
            let w = simd_dot(p.position, run.n) - run.face
            front[k] = Swift.max(front[k], w)
            mine.append((k, w, SIMD3<Float>(p.color)))
        }
        for (k, w, c) in mine where w >= front[k] - 0.02 {
            sum[k] += c
            cnt[k] += 1
        }
        let kinds: [Kind] = (0..<bins).map { i in
            var votes = [0, 0, 0]
            for r in 0..<rowCount {
                let k = r * bins + i
                guard cnt[k] > 0 else { continue }
                let col = sum[k] / cnt[k]
                if -front[k] >= o.gapDepth || bright(col) < darkLimit { votes[2] += 1 }
                else if simd_distance(col, partColor) <= simd_distance(col, run.dominant) { votes[0] += 1 }
                else { votes[1] += 1 }
            }
            let total = votes.reduce(0, +)
            guard total > 0, let m = votes.max(), votes.filter({ $0 == m }).count == 1 else { return .unknown }
            return [Kind.part, .face, .gap][votes.firstIndex(of: m)!]
        }
        // 그 자리 점 간격: 가전 둘레(1cm로 남긴 곳) 안이면 1cm, 아니면 2cm.
        // (점끼리 거리로 재면 깊이가 다른 점이 섞여 실제보다 촘촘하게 나온다)
        func resolution(at edge: Float) -> Float {
            let xz = run.t * edge + run.n * run.face
            let p = SIMD3(xz.x, run.floor + (band.lowerBound + band.upperBound) / 2, xz.z)
            return run.detail.contains { $0.contains(p) } ? o.detailVoxel : o.voxel
        }
        func side(_ edge: Float, _ dir: Int) -> (Float, CabinetGap?) {
            // 가전 안쪽 4cm에서 바깥으로: 가전 색이 끝나는 곳 → 틈 → 장 앞면
            var i = Int((edge - Float(dir) * 0.04 - lo) / bin)
            var lastPart = i
            var misses = 0
            while i >= 0, i < bins {
                switch kinds[i] {
                case .part: lastPart = i; misses = 0
                case .unknown: misses += 1
                default: misses = 99
                }
                if misses > 2 { break }
                i += dir
            }
            let partEdge = lo + Float(lastPart) * bin + (dir > 0 ? bin : 0)
            var j = lastPart + dir
            while j >= 0, j < bins, abs(Float(j - lastPart)) * bin <= o.gapReach {
                if kinds[j] == .face {
                    let faceStart = lo + Float(j) * bin + (dir > 0 ? 0 : bin)
                    let width = Swift.max(0, (faceStart - partEdge) * Float(dir))
                    return (partEdge, CabinetGap(side: dir < 0 ? .left : .right, width: width,
                                                 resolution: resolution(at: partEdge)))
                }
                j += dir
            }
            return (partEdge, nil)
        }
        let (l, gl) = side(left, -1)
        let (r, gr) = side(right, 1)
        let edges = r - l >= 0.1 ? l...r : left...right
        return (edges, [gl, gr].compactMap { $0 })
    }
}
