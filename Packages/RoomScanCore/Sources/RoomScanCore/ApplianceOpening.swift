import Foundation
import simd

/// 가전이 들어 있는 장 입구: 가전 둘레 장 앞면을 왼쪽·오른쪽·위·아래에서 따로 찾아 잰다.
///
/// - `setback`: 장 앞면이 가전 앞면보다 안쪽(+)에 있는 거리 = 가전이 장보다 튀어나온 길이.
///   가전 앞면과 같은 면(빌트인)이면 0 가까이, 장이 더 나와 있으면 음수.
/// - `gap`: 가전 앞면 끝에서 장 앞면 끝까지(옆 틈). 장 입구 가로·높이는 가전 앞면 + 틈.
/// - 장 앞면은 그쪽 점 대부분이 한 면에 모여 있을 때만 쓴다(창·물건처럼 들쭉날쭉한 곳은 장이 아니다).
/// 왼쪽·오른쪽은 가전 앞에 서서 볼 때 기준. 모두 눈에 보이는 면만 쓰므로 가려진 벽 추정과 상관없다.
/// 가전 앞면 가로가 점 번짐으로 크게 잡히면 틈은 그만큼 작게 나온다(입구 가로는 같다).
nonisolated public struct ApplianceOpening: Codable, Sendable, Equatable {
    public enum Side: String, Codable, Sendable, CaseIterable {
        case left, right, top, bottom

        public var koreanName: String {
            switch self {
            case .left: "왼쪽"
            case .right: "오른쪽"
            case .top: "위"
            case .bottom: "아래"
            }
        }
    }

    public struct Face: Codable, Sendable, Equatable {
        public var side: Side
        /// 장 앞면이 가전 앞면(그쪽 끝)보다 안쪽으로 들어간 거리(m). + = 가전이 튀어나옴
        public var setback: Float
        /// 가전 앞면 끝 → 장 앞면 끝(m)
        public var gap: Float
        public var points: Int
        /// 장 앞면을 찾은 구간: 가전 끝을 따라(옆은 가전 앞면 가운데 기준 높이, 위·아래는 가로) m.
        /// 옆 장이 아래만 있고 위는 거울·물건이면 아래 구간만 남는다
        public var along: ClosedRange<Float>?
        /// 옆(왼쪽·오른쪽) 장 앞면을 찾은 높이(바닥에서, m). 바닥을 모르거나 위·아래 장이면 nil
        public var heightAboveFloor: ClosedRange<Float>?
        /// 장 끝이 흐릴 때(틈에 번진 점이 장 앞면과 섞임) 가장 좁게 본 틈(m). `gap`은 장 앞면만 모인 첫 칸.
        /// 둘이 2cm 안이면 nil
        public var narrowestGap: Float?

        public init(side: Side, setback: Float, gap: Float, points: Int,
                    along: ClosedRange<Float>? = nil, heightAboveFloor: ClosedRange<Float>? = nil) {
            self.side = side
            self.setback = setback
            self.gap = gap
            self.points = points
            self.along = along
            self.heightAboveFloor = heightAboveFloor
        }
    }

    public var faces: [Face]
    /// 장 입구 가로(왼쪽 장 끝 → 오른쪽 장 끝, m). 양쪽 장을 모두 찾았을 때만
    public var width: Float?
    /// 장 입구 높이(m): 아래 장 끝(바닥에 놓인 가전은 바닥) → 위 장 끝. 위 장을 찾았을 때만
    public var height: Float?
    /// 가전이 장 앞면보다 튀어나온 길이(m): 왼쪽·오른쪽 장 중 큰 값(없으면 위·아래). 쪽마다 값은 `faces`
    public var protrusion: Float?

    public init(faces: [Face], width: Float?, height: Float?, protrusion: Float?) {
        self.faces = faces
        self.width = width
        self.height = height
        self.protrusion = protrusion
    }

    public func face(_ side: Side) -> Face? { faces.first { $0.side == side } }
}

nonisolated public extension ApplianceOpening {
    struct Options: Sendable {
        /// 가전 앞면 끝에서 이만큼 바깥까지 장 앞면을 찾는다(m)
        public var reach: Float = 0.35
        /// 가전 앞면보다 이만큼 앞(−)·안쪽(+)까지를 장 앞면 후보로 본다(m)
        public var setbackRange: ClosedRange<Float> = -0.05...0.40
        public var bin: Float = 0.01
        /// 장 앞면 두께(±m)
        public var faceBand: Float = 0.02
        /// 장 앞면 기울기를 처음 맞출 때 쓰는 봉우리 둘레(±m)
        public var tiltWindow: Float = 0.05
        /// 가전 끝을 따라 이 길이로 나눠 칸마다 장인지 본다(m). 옆 장이 아래만 장이고 위는 거울·물건일 수 있다
        public var band: Float = 0.30
        public var minBandPoints = 30
        /// 칸마다 찾은 장 앞면이 이 안에 있으면 같은 장으로 묶는다(m)
        public var bandMerge: Float = 0.03
        public var minFacePoints = 60
        /// 가전 끝에서 이만큼 떨어진 곳(틈·가전 옆면·윗면이 섞이지 않는 곳)의 점 중
        /// `minFaceShare` 이상이 한 면에 있어야 장 앞면으로 본다
        public var shareFrom: Float = 0.10
        public var minFaceShare: Float = 0.35
        /// 장 끝: 가전 쪽에서부터 칸마다 보아, 장 앞면 칸 점 수 중앙값의 이 비율을 처음 넘는 칸
        public var edgeDensity: Float = 0.5
        /// 장 끝 칸: 그 칸 점(가전 앞면 −5cm…+40cm 깊이) 중 이 비율 이상이 장 앞면(±faceBand)에 있어야 한다
        public var edgePurity: Float = 0.6
        /// 가전 아래가 바닥에서 이보다 가까우면 아래 장은 찾지 않는다(m)
        public var floorClearance: Float = 0.10
        /// 가전 앞면 점: 앞면 평면에서 ±m
        public var frontBand: Float = 0.05
        public init() {}
    }

    static func measure(_ object: LayeredObject, points: [ScanPoint], floorHeight: Float?,
                        options o: Options = Options()) -> ApplianceOpening? {
        guard let f = object.front else { return nil }
        let t = object.transform
        guard var ex = ApplianceBay.horizontal(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z)),
              var fz = ApplianceBay.horizontal(SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z)) else { return nil }
        // fz: 앞면에서 방 쪽. 앞에 서서 볼 때 오른쪽이 +ex가 되도록 함께 뒤집는다
        if f.plane < 0 { fz = -fz; ex = -ex }
        let fc4 = t * SIMD4(f.center.x, f.center.y, f.plane, 1)
        let fc = SIMD3(fc4.x, fc4.y, fc4.z)
        let hw = f.width / 2, hh = f.height / 2
        let floorY = floorHeight ?? -.infinity
        let onFloor = (f.bottomAboveFloor ?? .infinity) < o.floorClearance

        var front: [(x: Float, z: Float)] = []
        // t: 가전 앞면 끝에서 바깥으로, u: 그 끝을 따라(옆은 높이, 위·아래는 가로), z: 앞면 방향
        var side: [Side: [(t: Float, u: Float, z: Float)]] = [:]
        for p in points {
            let q = p.position - fc
            let lx = simd_dot(q, ex), ly = q.y, lz = simd_dot(q, fz)
            guard lz >= -o.setbackRange.upperBound - 0.1, lz <= 0.15, p.position.y > floorY + 0.05 else { continue }
            if abs(lx) < hw - 0.03, abs(ly) < hh - 0.03 {
                if abs(lz) <= o.frontBand { front.append((lx, lz)) }
                continue
            }
            if abs(ly) <= hh - 0.10, abs(lx) >= hw, abs(lx) <= hw + o.reach {
                side[lx < 0 ? .left : .right, default: []].append((abs(lx) - hw, ly, lz))
            } else if abs(lx) <= hw - 0.05, abs(ly) >= hh, abs(ly) <= hh + o.reach {
                if ly < 0, onFloor { continue }
                side[ly > 0 ? .top : .bottom, default: []].append((abs(ly) - hh, lx, lz))
            }
        }
        guard front.count >= 30 else { return nil }
        // 가전 앞면이 RoomPlan 상자와 틀어져 있을 수 있어 앞면 평면을 직접 맞춘다
        guard let (slope, offset) = fitLine(front) else { return nil }
        func frontAt(_ x: Float) -> Float { slope * x + offset }

        var faces: [Face] = []
        for s in Side.allCases {
            guard let pts = side[s] else { continue }
            let edgeZ = frontAt(s == .left ? -hw : s == .right ? hw : 0)
            let setbacks = pts.map { (t: $0.t, u: $0.u, s: edgeZ - $0.z) }.filter { o.setbackRange.contains($0.s) }
            guard let picked = pickBands(setbacks, options: o), var face = face(s, picked.points, options: o) else { continue }
            face.along = picked.along
            if s == .left || s == .right, let floorHeight {
                let base = fc.y - floorHeight
                face.heightAboveFloor = (picked.along.lowerBound + base)...(picked.along.upperBound + base)
            }
            faces.append(face)
        }
        guard !faces.isEmpty else { return nil }
        let byside = Dictionary(uniqueKeysWithValues: faces.map { ($0.side, $0) })
        var width: Float?
        if let l = byside[.left], let r = byside[.right] { width = f.width + l.gap + r.gap }
        var height: Float?
        if let top = byside[.top] {
            if onFloor, let topAbove = f.topAboveFloor {
                height = topAbove + top.gap
            } else if let bottom = byside[.bottom] {
                height = f.height + top.gap + bottom.gap
            }
        }
        let sides = faces.filter { $0.side == .left || $0.side == .right }
        let protrusion = (sides.isEmpty ? faces : sides).map(\.setback).max()
        return ApplianceOpening(faces: faces, width: width, height: height, protrusion: protrusion)
    }

    /// 한쪽 점들에서 장 앞면(가장 빽빽한 깊이)과 그 끝을 찾는다
    /// 가전 끝을 따라 칸으로 나눠, 한 면으로 모인 칸(장)만 남긴다. 깊이가 같은 칸끼리 묶어 점이 가장 많은 무리.
    private static func pickBands(_ pts: [(t: Float, u: Float, s: Float)], options o: Options)
        -> (points: [(t: Float, u: Float, s: Float)], along: ClosedRange<Float>)? {
        guard let lo = pts.map(\.u).min(), let hi = pts.map(\.u).max() else { return nil }
        let n = max(1, Int(((hi - lo) / o.band).rounded(.up)))
        var bands = [[(t: Float, u: Float, s: Float)]](repeating: [], count: n)
        for p in pts { bands[min(n - 1, Int((p.u - lo) / o.band))].append(p) }
        var good: [(index: Int, center: Float, count: Int)] = []
        for (i, band) in bands.enumerated() {
            let outer = band.filter { $0.t >= o.shareFrom }
            guard outer.count >= o.minBandPoints, let c = peak(outer.map(\.s), options: o) else { continue }
            let on = outer.filter { abs($0.s - c) <= o.faceBand }.count
            if Float(on) >= o.minFaceShare * Float(outer.count) { good.append((i, c, outer.count)) }
        }
        let groups = good.map { seed in good.filter { abs($0.center - seed.center) <= o.bandMerge } }
        guard let best = groups.max(by: { $0.reduce(0) { $0 + $1.count } < $1.reduce(0) { $0 + $1.count } }),
              let first = best.map(\.index).min(), let last = best.map(\.index).max() else { return nil }
        let keep = Set(best.map(\.index))
        let points = bands.enumerated().filter { keep.contains($0.offset) }.flatMap(\.element)
        let along = (lo + Float(first) * o.band)...min(hi, lo + Float(last + 1) * o.band)
        return (points, along)
    }

    /// 1cm 칸으로 가장 빽빽한 깊이
    private static func peak(_ values: [Float], options o: Options) -> Float? {
        let lo = o.setbackRange.lowerBound
        let n = Int(((o.setbackRange.upperBound - lo) / o.bin).rounded(.up))
        var hist = [Int](repeating: 0, count: n)
        for v in values { hist[min(n - 1, max(0, Int((v - lo) / o.bin)))] += 1 }
        let smooth = (0..<n).map { k in hist[max(0, k - 1)...min(n - 1, k + 1)].reduce(0, +) }
        guard let k = smooth.indices.max(by: { smooth[$0] < smooth[$1] }), smooth[k] > 0 else { return nil }
        return lo + (Float(k) + 0.5) * o.bin
    }

    /// 장 앞면은 가전 앞면과 몇 도 틀어져 있을 수 있다(실측: 냉장고 위 장 5°). 끝을 따라 기울기를 맞춘 뒤
    /// 가전 가운데(u = 0)에서의 값을 쓴다.
    private static func face(_ side: Side, _ pts: [(t: Float, u: Float, s: Float)], options o: Options) -> Face? {
        let outer = pts.filter { $0.t >= o.shareFrom }
        guard outer.count >= o.minFacePoints else { return nil }
        guard let center = peak(outer.map(\.s), options: o) else { return nil }
        // 봉우리 둘레(±tiltWindow)로 장 앞면을 맞추고, 맞춘 면 ±faceBand로 다시 맞춘다.
        // 장 앞면은 끝을 따라(u)도, 가전에서 멀어지며(t)도 기울 수 있다
        guard let first = fitPlane(outer.filter { abs($0.s - center) <= o.tiltWindow }) else { return nil }
        guard let plane = fitPlane(outer.filter { abs($0.s - first.at($0.t, $0.u)) <= o.faceBand }) else { return nil }
        func onFace(_ p: (t: Float, u: Float, s: Float)) -> Bool { abs(p.s - plane.at(p.t, p.u)) <= o.faceBand }
        let onOuter = outer.filter(onFace).count
        guard onOuter >= o.minFacePoints, Float(onOuter) >= o.minFaceShare * Float(outer.count) else { return nil }
        let on = pts.filter(onFace)

        // 장 끝: 가전 쪽부터 칸을 보며 장 앞면 점이 충분히 빽빽하고, 그 칸 점 대부분이 장 앞면에 있는 첫 칸.
        // 가전 앞면 끝과 장 앞면 사이 틈에는 두 면 사이를 잇는 번진 점(비스듬한 줄)이 생긴다. 실측: 냉장고 왼쪽 틈 9cm가
        // 번진 점이 장 앞면 깊이를 지나가 0으로 잡혔다. 번진 점은 여러 깊이에 퍼져 있어 그 칸은 장 앞면 비율이 낮다
        let m = Int((o.reach / o.bin).rounded(.up))
        var counts = [Int](repeating: 0, count: m), totals = [Int](repeating: 0, count: m)
        for p in on { counts[min(m - 1, max(0, Int(p.t / o.bin)))] += 1 }
        for p in pts { totals[min(m - 1, max(0, Int(p.t / o.bin)))] += 1 }
        let filled = counts.filter { $0 > 0 }.sorted()
        guard !filled.isEmpty else { return nil }
        let need = max(1, Int(Float(filled[filled.count / 2]) * o.edgeDensity))
        guard let dense = counts.firstIndex(where: { $0 >= need }) else { return nil }
        let edge = counts.indices.first(where: {
            counts[$0] >= need && Float(counts[$0]) >= o.edgePurity * Float(totals[$0])
        }) ?? dense
        let gap = Float(edge) * o.bin
        // 튀어나온 길이는 장 끝(가전 바로 옆), 가전 가운데 높이·가로에서
        var face = Face(side: side, setback: plane.at(gap, 0), gap: gap, points: on.count)
        if edge - dense >= 2 { face.narrowestGap = Float(dense) * o.bin }
        return face
    }

    /// s = b + a_t·t + a_u·u. 한 방향으로 안 퍼졌으면 그 방향 기울기는 0
    private struct Plane {
        var b: Float, at_: Float, au: Float
        func at(_ t: Float, _ u: Float) -> Float { b + at_ * t + au * u }
    }

    private static func fitPlane(_ v: [(t: Float, u: Float, s: Float)]) -> Plane? {
        guard v.count >= 10 else { return nil }
        let n = Float(v.count)
        let mt = v.reduce(0) { $0 + $1.t } / n, mu = v.reduce(0) { $0 + $1.u } / n, ms = v.reduce(0) { $0 + $1.s } / n
        var ctt: Float = 0, cuu: Float = 0, ctu: Float = 0, cts: Float = 0, cus: Float = 0
        for p in v {
            let dt = p.t - mt, du = p.u - mu, ds = p.s - ms
            ctt += dt * dt; cuu += du * du; ctu += dt * du; cts += dt * ds; cus += du * ds
        }
        let spreadT = ctt / n > 0.0025, spreadU = cuu / n > 0.0025 // 표준편차 5cm 넘게 퍼져야 기울기를 잰다
        var a_t: Float = 0, a_u: Float = 0
        if spreadT, spreadU {
            let det = ctt * cuu - ctu * ctu
            if abs(det) > 1e-9 {
                a_t = (cts * cuu - cus * ctu) / det
                a_u = (cus * ctt - cts * ctu) / det
            }
        } else if spreadT {
            a_t = cts / ctt
        } else if spreadU {
            a_u = cus / cuu
        }
        return Plane(b: ms - a_t * mt - a_u * mu, at_: a_t, au: a_u)
    }

    /// z = a·x + b. 두 번 맞춰 다른 면(손잡이 등) 점은 뺀다
    private static func fitLine(_ v: [(x: Float, z: Float)]) -> (Float, Float)? {
        guard v.count >= 10 else { return nil }
        func fit(_ v: [(x: Float, z: Float)]) -> (Float, Float) {
            let n = Float(v.count)
            let mx = v.reduce(0) { $0 + $1.x } / n, mz = v.reduce(0) { $0 + $1.z } / n
            let sxx = v.reduce(0) { $0 + ($1.x - mx) * ($1.x - mx) }
            guard sxx > 1e-6 else { return (0, mz) }
            let a = v.reduce(0) { $0 + ($1.x - mx) * ($1.z - mz) } / sxx
            return (a, mz - a * mx)
        }
        let (a0, b0) = fit(v)
        let kept = v.filter { abs($0.z - (a0 * $0.x + b0)) <= 0.015 }
        return kept.count >= 20 ? fit(kept) : (a0, b0)
    }
}
