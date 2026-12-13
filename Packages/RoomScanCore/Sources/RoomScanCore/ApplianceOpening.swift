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

        public init(side: Side, setback: Float, gap: Float, points: Int) {
            self.side = side
            self.setback = setback
            self.gap = gap
            self.points = points
        }
    }

    public var faces: [Face]
    /// 장 입구 가로(왼쪽 장 끝 → 오른쪽 장 끝, m). 양쪽 장을 모두 찾았을 때만
    public var width: Float?
    /// 장 입구 높이(m): 아래 장 끝(바닥에 놓인 가전은 바닥) → 위 장 끝. 위 장을 찾았을 때만
    public var height: Float?
    /// 가전이 장 앞면보다 튀어나온 길이(m): 왼쪽·오른쪽 장 중 큰 값(없으면 위·아래)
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
        public var minFacePoints = 60
        /// 가전 끝에서 이만큼 떨어진 곳(틈·가전 옆면·윗면이 섞이지 않는 곳)의 점 중
        /// `minFaceShare` 이상이 한 면에 있어야 장 앞면으로 본다
        public var shareFrom: Float = 0.10
        public var minFaceShare: Float = 0.35
        /// 장 끝: 가전 쪽에서부터 칸마다 보아, 장 앞면 칸 점 수 중앙값의 이 비율을 처음 넘는 칸
        public var edgeDensity: Float = 0.5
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
            guard let face = face(s, setbacks, options: o) else { continue }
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
    /// 장 앞면은 가전 앞면과 몇 도 틀어져 있을 수 있다(실측: 냉장고 위 장 5°). 끝을 따라 기울기를 맞춘 뒤
    /// 가전 가운데(u = 0)에서의 값을 쓴다.
    private static func face(_ side: Side, _ pts: [(t: Float, u: Float, s: Float)], options o: Options) -> Face? {
        let outer = pts.filter { $0.t >= o.shareFrom }
        guard outer.count >= o.minFacePoints else { return nil }
        let lo = o.setbackRange.lowerBound
        let n = Int(((o.setbackRange.upperBound - lo) / o.bin).rounded(.up))
        var hist = [Int](repeating: 0, count: n)
        for p in outer { hist[min(n - 1, max(0, Int((p.s - lo) / o.bin)))] += 1 }
        let smooth = (0..<n).map { k in hist[max(0, k - 1)...min(n - 1, k + 1)].reduce(0, +) }
        guard let peak = smooth.indices.max(by: { smooth[$0] < smooth[$1] }) else { return nil }
        let center = lo + (Float(peak) + 0.5) * o.bin
        // 봉우리 둘레(±tiltWindow)로 기울기를 맞추고, 맞춘 면 ±faceBand로 다시 맞춘다
        var line = fitLine(outer.filter { abs($0.s - center) <= o.tiltWindow }.map { (x: $0.u, z: $0.s) })
        guard let first = line else { return nil }
        line = fitLine(outer.filter { abs($0.s - (first.0 * $0.u + first.1)) <= o.faceBand }.map { (x: $0.u, z: $0.s) })
        guard let (a, b) = line else { return nil }
        func onFace(_ p: (t: Float, u: Float, s: Float)) -> Bool { abs(p.s - (a * p.u + b)) <= o.faceBand }
        let onOuter = outer.filter(onFace).count
        guard onOuter >= o.minFacePoints, Float(onOuter) >= o.minFaceShare * Float(outer.count) else { return nil }
        let on = pts.filter(onFace)
        let setback = b

        // 장 끝: 가전 쪽부터 칸을 보며 장 앞면 점이 충분히 빽빽해지는 첫 칸
        let m = Int((o.reach / o.bin).rounded(.up))
        var counts = [Int](repeating: 0, count: m)
        for p in on { counts[min(m - 1, max(0, Int(p.t / o.bin)))] += 1 }
        let filled = counts.filter { $0 > 0 }.sorted()
        guard !filled.isEmpty else { return nil }
        let need = max(1, Int(Float(filled[filled.count / 2]) * o.edgeDensity))
        guard let first = counts.firstIndex(where: { $0 >= need }) else { return nil }
        return Face(side: side, setback: setback, gap: Float(first) * o.bin, points: on.count)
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
