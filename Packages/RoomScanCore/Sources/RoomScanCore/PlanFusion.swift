import Foundation
import simd

/// 도면 + 스캔 합치기.
///
/// 도면 벽(중심선 + 두께)과 스캔에서 보인 벽면을 같은 평면 좌표(m, 위에서 본 x·z)에 겹친 뒤,
/// - 스캔에 보인 벽은 스캔 위치로 옮기고(`source = .scan`),
/// - 스캔에 안 보인 벽은 도면 그대로 두되 `.plan`(도면만)으로 표시한다.
///
/// 정렬은 스캔 면의 "방 안쪽" 방향과 도면 벽 면의 바깥 방향을 맞추는 방식이라, 벽 두께 쪽을 헷갈리지 않는다.
/// 도면 자체가 실제와 몇 cm~수십 cm 다를 수 있으므로, 정렬은 겹치는 길이가 가장 긴 배치를 고르고
/// 남은 차이는 벽마다 `offset`으로 보고한다(그 차이가 곧 "도면이 틀린 곳" 후보다).
nonisolated public enum PlanFusion {
    // MARK: 입력

    /// 도면 벽: 중심선 양 끝과 두께(m).
    public struct PlanWall: Sendable, Equatable, Identifiable {
        public var id: String
        public var start: SIMD2<Double>
        public var end: SIMD2<Double>
        public var thickness: Double
        /// 문·개구부 구간(시작점에서 잰 거리, m). 이 구간 너머로 바닥이 보여도 모순이 아니다.
        public var gaps: [ClosedRange<Double>]

        public init(id: String, start: SIMD2<Double>, end: SIMD2<Double>, thickness: Double,
                    gaps: [ClosedRange<Double>] = []) {
            self.id = id
            self.start = start
            self.end = end
            self.thickness = thickness
            self.gaps = gaps
        }

        public var length: Double { simd_distance(start, end) }
        public var direction: SIMD2<Double> { simd_normalize(end - start) }
        /// 진행 방향의 왼쪽(반시계 90°) 법선. 면 `side = +1`이 이쪽이다.
        public var normal: SIMD2<Double> { let d = direction; return SIMD2(-d.y, d.x) }
    }

    /// 스캔에서 보인 벽면 한 조각. `inward`는 벽에서 방 안쪽(찍은 사람 쪽)을 향하는 단위 벡터.
    public struct ScanFace: Sendable, Equatable, Identifiable {
        public var id: Int
        public var start: SIMD2<Double>
        public var end: SIMD2<Double>
        public var inward: SIMD2<Double>

        public init(id: Int, start: SIMD2<Double>, end: SIMD2<Double>, inward: SIMD2<Double>) {
            self.id = id
            self.start = start
            self.end = end
            self.inward = simd_normalize(inward)
        }

        public var length: Double { simd_distance(start, end) }
        var mid: SIMD2<Double> { (start + end) / 2 }
    }

    /// 스캔에서 바닥이 보인 칸(스캔 좌표, 한 변 `cell` m). 도면 벽이 이 칸을 지나가면 그 배치는 모순이다.
    public struct OpenFloor: Sendable, Equatable {
        public var cell: Double
        var cells: Set<SIMD2<Int32>>
        /// 칸 중심(스캔 좌표)
        var centers: [SIMD2<Double>]

        public init(cell: Double, centers: [SIMD2<Double>]) {
            self.cell = cell
            cells = Set(centers.map { SIMD2(Int32(floor($0.x / cell)), Int32(floor($0.y / cell))) })
            self.centers = cells.map { (SIMD2<Double>(Double($0.x), Double($0.y)) + 0.5) * cell }
        }

        public var area: Double { Double(cells.count) * cell * cell }

        public var isEmpty: Bool { cells.isEmpty }

        func contains(_ p: SIMD2<Double>) -> Bool {
            cells.contains(SIMD2(Int32(floor(p.x / cell)), Int32(floor(p.y / cell))))
        }
    }

    // MARK: 출력

    /// 스캔 좌표 → 도면 좌표 (회전 후 이동).
    public struct Pose: Sendable, Equatable {
        public var angle: Double
        public var translation: SIMD2<Double>

        public init(angle: Double, translation: SIMD2<Double>) {
            self.angle = angle
            self.translation = translation
        }

        public func rotate(_ v: SIMD2<Double>) -> SIMD2<Double> {
            let c = cos(angle), s = sin(angle)
            return SIMD2(c * v.x - s * v.y, s * v.x + c * v.y)
        }

        public func apply(_ p: SIMD2<Double>) -> SIMD2<Double> { rotate(p) + translation }
    }

    public struct Match: Sendable, Equatable {
        public var wallID: String
        /// +1: 도면 벽의 왼쪽 법선 쪽 면, -1: 반대쪽 면
        public var side: Int
        public var faceID: Int
        /// 스캔 면 − 도면 면 (면 바깥 방향, m). +이면 실제 벽면이 도면보다 방 쪽으로 나와 있다(방이 더 좁다).
        public var offset: Double
        /// 벽을 따라 겹친 길이(m)
        public var overlap: Double
        /// 겹친 구간(도면 벽 시작점에서 잰 거리, m)
        public var range: ClosedRange<Double>
    }

    public struct Alignment: Sendable, Equatable {
        public var pose: Pose
        public var matches: [Match]
        /// 스캔에 한 번도 안 보인 도면 벽
        public var planOnly: [String]
        /// 도면 벽과 맞지 않는 스캔 면(가구 앞면, 도면에 없는 벽 등)
        public var extraFaces: [Int]
        /// 도면 벽과 맞은 스캔 면 길이 합 / 전체 스캔 면 길이 합
        public var matchedLength: Double
        public var faceLength: Double
        /// 스캔에서 바닥이 보인 곳을 지나가는 도면 벽 길이(m). 0에 가까워야 맞는 배치다.
        public var crossedLength: Double
        /// 도면 집 바깥에 떨어진 보인 바닥 넓이(m²)
        public var outsideArea: Double
    }

    public enum Source: String, Sendable, Equatable, Codable {
        case scan, plan
    }

    public struct FusedWall: Sendable, Equatable, Identifiable {
        public var id: String
        public var start: SIMD2<Double>
        public var end: SIMD2<Double>
        public var thickness: Double
        public var source: Source
        /// 스캔에 보인 길이(m, 벽 길이 이하)
        public var seen: Double
        /// 스캔에 보인 구간(옮기기 전 도면 벽 시작점에서 잰 거리, m). 하우스트윈 `seen_m`과 같은 뜻. 안 보였으면 nil
        public var seenRange: ClosedRange<Double>?
        /// 중심선을 옮긴 거리(도면 왼쪽 법선 방향, m)
        public var shift: Double
    }

    // MARK: 설정

    public struct Options: Sendable, Equatable {
        /// 면이 같은 벽이라고 볼 최대 거리(m). 도면 오차가 커서 넉넉히 둔다.
        public var matchTolerance: Double = 0.25
        /// 면 방향이 이 각도 안이면 같은 방향
        public var angleTolerance: Double = 10 * .pi / 180
        /// 이보다 짧게 겹치면 같은 벽으로 보지 않음(m)
        public var minOverlap: Double = 0.3
        /// 바닥이 보인 곳을 지나가는 도면 벽 1m당 깎는 점수(m)
        public var crossPenalty: Double = 2
        /// 보인 바닥이 도면 집 바깥(벽 범위 밖)에 떨어지면 1m²당 깎는 점수(m)
        public var outsidePenalty: Double = 1
        public init() {}
    }

    // MARK: 정렬

    /// 스캔 면을 도면에 겹친다. 회전은 벽 주방향의 네 가지(90° 간격) 후보와 ±1.5° 미세 조정 중
    /// 겹치는 길이가 가장 긴 것을 고른다. 맞는 배치가 없으면 nil.
    public static func align(plan: [PlanWall], faces: [ScanFace], openFloor: OpenFloor? = nil,
                             options: Options = Options()) -> Alignment? {
        let plan = plan.filter { $0.length > 0.01 }
        let faces = faces.filter { $0.length > 0.05 }
        guard !plan.isEmpty, !faces.isEmpty else { return nil }
        let planAngle = dominantAngle(plan.map { ($0.end - $0.start, $0.length) })
        let scanAngle = dominantAngle(faces.map { ($0.end - $0.start, $0.length) })
        let axes = (SIMD2(cos(planAngle), sin(planAngle)), SIMD2(-sin(planAngle), cos(planAngle)))

        var best: (score: Double, pose: Pose)?
        for k in 0..<4 {
            let base = planAngle - scanAngle + Double(k) * .pi / 2
            guard let pose = bestTranslation(angle: base, plan: plan, faces: faces, openFloor: openFloor,
                                             axes: axes, options: options) else { continue }
            let s = score(pose: pose, plan: plan, faces: faces, openFloor: openFloor, options: options)
            if best == nil || s > best!.score { best = (s, pose) }
        }
        guard var chosen = best else { return nil }
        // 미세 회전: 도면과 스캔 주방향이 정확히 평행하지 않을 수 있다.
        for step in stride(from: -1.5, through: 1.5, by: 0.25) where step != 0 {
            var p = chosen.pose
            p.angle += step * .pi / 180
            p = refine(pose: p, plan: plan, faces: faces, axes: axes, options: options)
            let s = score(pose: p, plan: plan, faces: faces, openFloor: openFloor, options: options)
            if s > chosen.score + 1e-6 { chosen = (s, p) }
        }
        let matches = match(pose: chosen.pose, plan: plan, faces: faces, options: options)
        let seenWalls = Set(matches.map(\.wallID))
        let matchedFaces = Set(matches.map(\.faceID))
        return Alignment(
            pose: chosen.pose,
            matches: matches,
            planOnly: plan.map(\.id).filter { !seenWalls.contains($0) },
            extraFaces: faces.map(\.id).filter { !matchedFaces.contains($0) },
            matchedLength: matchedLength(pose: chosen.pose, plan: plan, faces: faces, options: options),
            faceLength: faces.reduce(0) { $0 + $1.length },
            crossedLength: openFloor.map { crossed(pose: chosen.pose, plan: plan, floor: $0) } ?? 0,
            outsideArea: openFloor.map { outside(pose: chosen.pose, plan: plan, floor: $0) } ?? 0)
    }

    /// 스캔 면과 도면 면을 짝짓는다. 한 스캔 면이 한 줄로 이어진 여러 도면 벽에 걸칠 수 있다.
    public static func match(pose: Pose, plan: [PlanWall], faces: [ScanFace], options: Options = Options()) -> [Match] {
        let cosTol = cos(options.angleTolerance)
        var out: [Match] = []
        for f in faces {
            let a = pose.apply(f.start), b = pose.apply(f.end), nin = pose.rotate(f.inward), mid = (a + b) / 2
            var cands: [Match] = []
            for w in plan {
                for side in [1, -1] {
                    let no = w.normal * Double(side)
                    guard simd_dot(no, nin) >= cosTol else { continue }
                    let face0 = w.start + no * (w.thickness / 2)
                    let offset = simd_dot(mid - face0, no)
                    guard abs(offset) <= options.matchTolerance else { continue }
                    let r = overlapRange(a, b, wall: w)
                    let ov = r.map { $0.upperBound - $0.lowerBound } ?? 0
                    guard let r, ov >= min(options.minOverlap, 0.5 * f.length) else { continue }
                    cands.append(Match(wallID: w.id, side: side, faceID: f.id, offset: offset, overlap: ov, range: r))
                }
            }
            guard let nearest = cands.min(by: { abs($0.offset) < abs($1.offset) }) else { continue }
            // 같은 줄(거의 같은 offset)에 있는 벽들만 남긴다. 벽 양면 중 먼 쪽 같은 오답을 버린다.
            out += cands.filter { abs($0.offset - nearest.offset) < 0.05 }
        }
        return out
    }

    // MARK: 합치기

    /// 정렬 결과로 도면 벽을 옮긴다. 양면이 다 보이면 두께도 스캔 값으로 바꾼다.
    /// 옮긴 뒤 모서리(벽 끝이 다른 벽 중심선에 닿던 곳)는 새 중심선끼리 다시 만나게 늘이거나 줄인다.
    public static func fuse(plan: [PlanWall], alignment: Alignment) -> [FusedWall] {
        var fused: [FusedWall] = plan.map { w in
            let ms = alignment.matches.filter { $0.wallID == w.id }
            func side(_ s: Int) -> (offset: Double, overlap: Double)? {
                let m = ms.filter { $0.side == s }
                let total = m.reduce(0) { $0 + $1.overlap }
                guard total > 0 else { return nil }
                return (m.reduce(0) { $0 + $1.offset * $1.overlap } / total, total)
            }
            let plus = side(1), minus = side(-1)
            var thickness = w.thickness, shift = 0.0
            switch (plus, minus) {
            case let (p?, m?):
                // 왼쪽 법선 축 위의 새 면 위치. offset +는 면이 자기 방 쪽(면 바깥 방향)으로 나온 것.
                let pf = w.thickness / 2 + p.offset
                let mf = -w.thickness / 2 - m.offset
                if pf - mf > 0.03 {
                    thickness = pf - mf
                    shift = (pf + mf) / 2
                } else {
                    shift = (p.offset * p.overlap - m.offset * m.overlap) / (p.overlap + m.overlap)
                }
            case let (p?, nil): shift = p.offset
            case let (nil, m?): shift = -m.offset
            case (nil, nil): break
            }
            let seen = min(w.length, max(plus?.overlap ?? 0, minus?.overlap ?? 0))
            let n = w.normal
            let seenRange = ms.isEmpty ? nil
                : ms.map(\.range.lowerBound).min()!...ms.map(\.range.upperBound).max()!
            return FusedWall(id: w.id, start: w.start + n * shift, end: w.end + n * shift, thickness: thickness,
                             source: seen > 0 ? .scan : .plan, seen: seen, seenRange: seenRange, shift: shift)
        }
        // 모서리 다시 잇기
        for i in plan.indices {
            for endIndex in 0..<2 {
                let p = endIndex == 0 ? plan[i].start : plan[i].end
                for j in plan.indices where j != i {
                    guard abs(simd_dot(plan[i].direction, plan[j].direction)) < 0.5,
                          distanceToSegment(p, plan[j].start, plan[j].end) < 0.02,
                          let x = intersect(fused[i].start, fused[i].end, fused[j].start, fused[j].end) else { continue }
                    let current = endIndex == 0 ? fused[i].start : fused[i].end
                    guard simd_distance(x, current) < 0.5 else { continue }
                    if endIndex == 0 { fused[i].start = x } else { fused[i].end = x }
                    break
                }
            }
        }
        return fused
    }

    // MARK: Room Scan 스캔에서 면 만들기

    /// RoomPlan 벽에서 스캔 면을 만든다. 방 안쪽은 벽 중심들의 평균 쪽으로 본다(한 방 스캔 기준).
    public static func faces(from structure: [StructurePrimitive]) -> [ScanFace] {
        let walls = structure.filter { $0.kind == .wall }
        guard !walls.isEmpty else { return [] }
        let center = walls.map { SIMD2<Double>(Double($0.transform.columns.3.x), Double($0.transform.columns.3.z)) }
            .reduce(.zero, +) / Double(walls.count)
        return walls.enumerated().map { i, w in
            let t = SIMD2<Double>(Double(w.transform.columns.3.x), Double(w.transform.columns.3.z))
            let u = simd_normalize(SIMD2<Double>(Double(w.transform.columns.0.x), Double(w.transform.columns.0.z)))
            let half = Double(w.dimensions.x) / 2
            var n = SIMD2(-u.y, u.x)
            if simd_dot(center - t, n) < 0 { n = -n }
            return ScanFace(id: i, start: t - u * half, end: t + u * half, inward: n)
        }
    }

    // MARK: 내부 계산

    /// 길이 가중 주방향(90° 주기). 결과는 -45°…45°.
    static func dominantAngle(_ segments: [(SIMD2<Double>, Double)]) -> Double {
        var c = 0.0, s = 0.0
        for (v, w) in segments {
            let a = atan2(v.y, v.x) * 4
            c += cos(a) * w
            s += sin(a) * w
        }
        return atan2(s, c) / 4
    }

    static func overlapRange(_ a: SIMD2<Double>, _ b: SIMD2<Double>, wall w: PlanWall) -> ClosedRange<Double>? {
        let d = w.direction
        let ua = simd_dot(a - w.start, d), ub = simd_dot(b - w.start, d)
        let lo = max(min(ua, ub), 0), hi = min(max(ua, ub), w.length)
        return hi > lo ? lo...hi : nil
    }

    /// 맞은 길이 − 바닥을 가로지르는 도면 벽 길이 × 벌점.
    static func score(pose: Pose, plan: [PlanWall], faces: [ScanFace], openFloor: OpenFloor?, options: Options) -> Double {
        let m = matchedLength(pose: pose, plan: plan, faces: faces, options: options)
        guard let openFloor, !openFloor.isEmpty else { return m }
        return m - options.crossPenalty * crossed(pose: pose, plan: plan, floor: openFloor)
            - options.outsidePenalty * outside(pose: pose, plan: plan, floor: openFloor)
    }

    /// 보인 바닥 중 도면 벽 범위(사각형, 벽 두께만큼 넓힘) 밖에 떨어지는 넓이(m²).
    static func outside(pose: Pose, plan: [PlanWall], floor: OpenFloor) -> Double {
        let ends = plan.flatMap { [$0.start, $0.end] }
        guard let first = ends.first else { return 0 }
        let pad = (plan.map(\.thickness).max() ?? 0) / 2 + 0.05
        var lo = first, hi = first
        for e in ends { lo = simd_min(lo, e); hi = simd_max(hi, e) }
        lo -= pad; hi += pad
        var n = 0
        for c in floor.centers {
            let p = pose.apply(c)
            if p.x < lo.x || p.y < lo.y || p.x > hi.x || p.y > hi.y { n += 1 }
        }
        return Double(n) * floor.cell * floor.cell
    }

    /// 도면 벽 중심선을 5cm마다 스캔 좌표로 옮겨, 바닥이 보인 칸에 떨어지는 길이를 잰다.
    /// 벽 끝 10cm와 문·개구부 구간은 빼고 센다(문 너머 바닥, 모서리 오차).
    static func crossed(pose: Pose, plan: [PlanWall], floor: OpenFloor) -> Double {
        let inv = Pose(angle: -pose.angle, translation: .zero)
        let step = 0.05
        var total = 0.0
        for w in plan where w.length > 0.25 {
            let d = w.direction
            for s in stride(from: 0.1, through: w.length - 0.1, by: step) where !w.gaps.contains(where: { $0.contains(s) }) {
                if floor.contains(inv.rotate(w.start + d * s - pose.translation)) { total += step }
            }
        }
        return total
    }

    /// 도면 벽과 맞은 스캔 면 길이 합(면마다 자기 길이를 넘지 않게).
    static func matchedLength(pose: Pose, plan: [PlanWall], faces: [ScanFace], options: Options) -> Double {
        var tight = options
        tight.matchTolerance = min(options.matchTolerance, 0.15)
        let ms = match(pose: pose, plan: plan, faces: faces, options: tight)
        var perFace: [Int: Double] = [:]
        for m in ms { perFace[m.faceID, default: 0] += m.overlap }
        return faces.reduce(0) { $0 + min($1.length, perFace[$1.id] ?? 0) }
    }

    /// 주어진 회전에서 이동량을 투표로 찾는다. 축마다 상위 후보를 조합해 점수가 가장 높은 것을 고른다.
    static func bestTranslation(angle: Double, plan: [PlanWall], faces: [ScanFace], openFloor: OpenFloor?,
                                axes: (SIMD2<Double>, SIMD2<Double>), options: Options) -> Pose? {
        let rot = Pose(angle: angle, translation: .zero)
        let cosTol = cos(options.angleTolerance)
        var votes: [[Int: Double]] = [[:], [:]]
        let bin = 0.02
        for f in faces {
            let nin = rot.rotate(f.inward), mid = rot.apply(f.mid)
            for w in plan {
                for side in [1.0, -1.0] {
                    let no = w.normal * side
                    guard simd_dot(no, nin) >= cosTol else { continue }
                    let need = simd_dot(w.start + no * (w.thickness / 2) - mid, no)   // t·no
                    let weight = min(f.length, w.length)
                    for (k, e) in [axes.0, axes.1].enumerated() {
                        let c = simd_dot(no, e)
                        guard abs(c) > 0.98 else { continue }
                        votes[k][Int((need * (c > 0 ? 1 : -1) / bin).rounded()), default: 0] += weight
                    }
                }
            }
        }
        func peaks(_ v: [Int: Double]) -> [Double] {
            let smooth = v.keys.map { k in (k, (v[k - 1] ?? 0) + 2 * v[k]! + (v[k + 1] ?? 0)) }
                .sorted { $0.1 > $1.1 }
            var keep: [Int] = []
            for (k, _) in smooth where keep.count < 12 && keep.allSatisfy({ abs($0 - k) >= 5 }) { keep.append(k) }
            return keep.map { Double($0) * bin }
        }
        let p0 = peaks(votes[0]), p1 = peaks(votes[1])
        guard !p0.isEmpty, !p1.isEmpty else { return nil }
        var best: (Double, Pose)?
        for a in p0 {
            for b in p1 {
                let pose = refine(pose: Pose(angle: angle, translation: axes.0 * a + axes.1 * b),
                                  plan: plan, faces: faces, axes: axes, options: options)
                let s = score(pose: pose, plan: plan, faces: faces, openFloor: openFloor, options: options)
                if best == nil || s > best!.0 { best = (s, pose) }
            }
        }
        return best?.1
    }

    /// 짝지어진 면들의 차이를 축마다 가중 중앙값으로 줄인다(도면이 틀린 벽 몇 개에 끌려가지 않게).
    static func refine(pose: Pose, plan: [PlanWall], faces: [ScanFace],
                       axes: (SIMD2<Double>, SIMD2<Double>), options: Options) -> Pose {
        var pose = pose
        var tight = options
        tight.matchTolerance = min(options.matchTolerance, 0.15)
        let byID = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0) })
        for _ in 0..<4 {
            let ms = match(pose: pose, plan: plan, faces: faces, options: tight)
            var samples: [[(Double, Double)]] = [[], []]
            for m in ms {
                guard let w = byID[m.wallID] else { continue }
                let no = w.normal * Double(m.side)
                for (k, e) in [axes.0, axes.1].enumerated() {
                    let c = simd_dot(no, e)
                    guard abs(c) > 0.98 else { continue }
                    samples[k].append((-m.offset * (c > 0 ? 1 : -1), m.overlap))
                }
            }
            let d0 = weightedMedian(samples[0]), d1 = weightedMedian(samples[1])
            pose.translation += axes.0 * d0 + axes.1 * d1
            if abs(d0) < 1e-4 && abs(d1) < 1e-4 { break }
        }
        return pose
    }

    static func weightedMedian(_ s: [(Double, Double)]) -> Double {
        guard !s.isEmpty else { return 0 }
        let sorted = s.sorted { $0.0 < $1.0 }
        let half = sorted.reduce(0) { $0 + $1.1 } / 2
        var acc = 0.0
        for (v, w) in sorted {
            acc += w
            if acc >= half { return v }
        }
        return sorted.last!.0
    }

    static func distanceToSegment(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let ab = b - a, l2 = simd_length_squared(ab)
        guard l2 > 0 else { return simd_distance(p, a) }
        let t = max(0, min(1, simd_dot(p - a, ab) / l2))
        return simd_distance(p, a + ab * t)
    }

    /// 두 직선(선분 연장)의 교점.
    static func intersect(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ d: SIMD2<Double>) -> SIMD2<Double>? {
        let r = b - a, s = d - c
        let den = r.x * s.y - r.y * s.x
        guard abs(den) > 1e-9 else { return nil }
        let t = ((c - a).x * s.y - (c - a).y * s.x) / den
        return a + r * t
    }
}
