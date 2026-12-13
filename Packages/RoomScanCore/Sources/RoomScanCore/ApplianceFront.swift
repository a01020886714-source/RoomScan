import Foundation
import simd

/// LiDAR 컬러 점으로 다시 잰 가전 앞면.
///
/// RoomPlan 가전 상자는 옆 장까지 걸쳐 잡히는 일이 많다(실측: 오븐 문 60×46cm를 76×55cm로).
/// 그래서 상자 앞면 평면의 점을 모아 실제 앞면 경계를 찾는다.
/// - `contrast`: 앞면이 둘레와 밝기가 다를 때(검은 오븐 유리, 흰 장 사이 은색 냉장고 등) 그 경계
/// - `outline`: 앞면이 홀로 서 있을 때 점이 있는 범위
/// 옆 장과 같은 면·같은 색으로 이어져 경계를 못 찾으면 재지 않는다(nil). 깊이는 앞면만 보이므로 재지 않는다.
nonisolated public struct FrontMeasure: Codable, Sendable, Equatable {
    public enum Method: String, Codable, Sendable {
        case contrast, outline
    }

    /// 앞면 가로·세로(m)
    public var width: Float
    public var height: Float
    /// 바닥에서 앞면 아래·위까지(m). 바닥을 모르면 nil
    public var bottomAboveFloor: Float?
    public var topAboveFloor: Float?
    /// 앞면 가운데(물체 상자 로컬 x·y, m). 상자 가운데에서 얼마나 비켜 있는지
    public var center: SIMD2<Float>
    /// 앞면 평면의 상자 로컬 z(m)
    public var plane: Float
    public var method: Method
    /// 앞면 평면에서 쓴 점 수
    public var pointCount: Int
    /// 앞면이 RoomPlan 상자 앞면과 틀어진 각(도, y축). 맞춰 돌린 뒤 쟀다. 예전 파일에는 없다
    public var yawDegrees: Float?
    /// 밝기로 쟀을 때 앞면이 둘레보다 어두운지(검은 유리 문 등). 윤곽으로 쟀거나 예전 파일이면 nil
    public var darkerThanSurround: Bool?

    public init(width: Float, height: Float, bottomAboveFloor: Float?, topAboveFloor: Float?,
                center: SIMD2<Float>, plane: Float, method: Method, pointCount: Int) {
        self.width = width
        self.height = height
        self.bottomAboveFloor = bottomAboveFloor
        self.topAboveFloor = topAboveFloor
        self.center = center
        self.plane = plane
        self.method = method
        self.pointCount = pointCount
    }
}

nonisolated public enum ApplianceFront {
    /// 앞면이 있는 가전. 레인지(쿡탑)는 윗면만 보여 재지 않는다.
    public static let frontCategories: Set<String> = ["refrigerator", "oven", "dishwasher", "washerDryer"]

    public struct Options: Sendable {
        /// 상자 밖으로 이만큼까지 본다(m). RoomPlan 상자가 실제보다 작거나 비켜 있을 수 있다
        public var window: Float = 0.25
        /// 앞면 평면 두께(±m)
        public var planeBand: Float = 0.04
        /// 윤곽(튀어나온 앞면)으로 가로 끝을 찾을 때 쓰는 앞면 평면 두께(±m). 먼 쪽 끝 너머 뒤 장을 비스듬히 본
        /// 깊이 칸은 앞면과 뒤 장 사이 깊이로 찍혀 끝 바깥으로 끌려 나온다(띠 두께 × 비스듬한 정도).
        /// 실측 8건: ±4cm → ±2cm에서 냉장고 가로가 0–3cm 줄고 늘어난 적 없음. 밝기로 잴 때(같은 면의 오븐)는
        /// 좁히면 오히려 흔들려(61→63, 62→66) 그대로 둔다
        public var edgeBand: Float = 0.02
        /// 경계를 찾는 칸 크기(m)
        public var bin: Float = 0.01
        /// 앞면 평면에 이보다 점이 적으면 재지 않는다
        public var minPoints = 150
        /// 앞면 안쪽과 둘레의 밝기 차(0~255)가 이 이상이면 밝기 경계를 쓴다
        public var minContrast: Float = 40
        /// 칸 하나에 이만큼 점이 있어야 그 칸을 판단한다
        public var minBinPoints = 3
        /// 점이 빈 칸(유리·반사)은 이만큼까지 이어진 것으로 본다
        public var maxGapBins = 3
        /// 윤곽으로 잴 때: 가운데 칸 점 밀도의 이 비율보다 듬성한 칸은 다른 면(옆 장 옆판·벽 끝)으로 본다
        public var outlineDensity: Float = 0.3
        /// 튀어나온 앞면의 높이 윤곽: 위아래 밖은 둘레가 들어가 있어 띠에 점이 거의 없다. 위에서 비스듬히 본 아래쪽은
        /// 점이 듬성해도(가운데의 1/4) 앞면이므로 더 낮게 본다(실측 146 → 177cm). 가로는 옆면 번짐이 붙어 그대로 둔다
        public var proudDensity: Float = 0.1
        /// 밝기로 잴 때: 가운데 칸 점 밀도의 이 비율보다 듬성한 칸(가전과 장 사이 깊은 틈)은 경계로 본다
        public var contrastDensity: Float = 0.3
        /// 앞면이 상자와 이 각도보다 틀어져 있으면 돌려서 잰다(도). 너무 크면 다른 면으로 보고 돌리지 않는다
        /// 둘레(상자 밖 창) 점 중 앞면 띠에 있는 비율이 이보다 낮으면 앞면이 튀어나온 것: 윤곽으로 잰다.
        /// 실측: 장과 같은 면인 오븐 0.65, 장보다 11–15cm 나온 냉장고 0.04–0.07.
        /// 튀어나온 면은 모양 경계가 뚜렷하고, 밝기는 조명 기울기(아래가 어두움)에 끊겨 짧게 잰다(146 대 177cm)
        public var flushShare: Float = 0.25
        /// 둘레 점을 볼 앞뒤 거리
        public var surroundDepth: Float = 0.25
        public var minYaw: Float = 1
        public var maxYaw: Float = 15
        public init() {}
    }

    /// 가전 물체에만 앞면 측정값을 붙인다. 점이 없으면 그대로 돌려준다.
    public static func annotate(_ objects: [LayeredObject], points: [ScanPoint], floorHeight: Float?,
                                options: Options = Options()) -> [LayeredObject] {
        guard !points.isEmpty else { return objects }
        return objects.map { o in
            guard o.isAppliance, frontCategories.contains(o.category) else { return o }
            var u = o
            u.front = measure(o, points: points, floorHeight: floorHeight, options: options)
            return u
        }
    }

    public static func measure(_ object: LayeredObject, points: [ScanPoint], floorHeight: Float?,
                               options o: Options = Options()) -> FrontMeasure? {
        let t = object.transform
        let axes = simd_float3x3(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
                                 SIMD3(t.columns.1.x, t.columns.1.y, t.columns.1.z),
                                 SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z))
        let toLocal = axes.transpose
        let origin = t.translation
        let half = object.dimensions / 2
        let lim = half + o.window

        var local: [(p: SIMD3<Float>, lum: Float)] = []
        for pt in points {
            let l = toLocal * (pt.position - origin)
            guard abs(l.x) <= lim.x, abs(l.y) <= lim.y, abs(l.z) <= lim.z else { continue }
            let c = SIMD3<Float>(Float(pt.color.x), Float(pt.color.y), Float(pt.color.z))
            local.append((l, (c.x + c.y + c.z) / 3))
        }

        // 앞면 평면: 상자 가로·높이 안 점들의 z 분포에서 가장 빽빽한 칸
        func facePlane(_ pts: [(p: SIMD3<Float>, lum: Float)]) -> Float? {
            var zHist: [Int: Int] = [:]
            for e in pts where abs(e.p.x) <= half.x && abs(e.p.y) <= half.y {
                zHist[Int((e.p.z / o.bin).rounded(.down)), default: 0] += 1
            }
            guard let peak = zHist.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key < $1.key) }) else { return nil }
            return (Float(peak.key) + 0.5) * o.bin
        }
        guard var plane = facePlane(local) else { return nil }
        // 앞면이 RoomPlan 상자와 몇 도 틀어져 있으면(실측 4.6°) 한쪽 끝이 앞면 띠를 벗어나 좁게 잰다.
        // 앞면 기울기를 맞춰 상자 로컬 좌표를 y축으로 돌린 뒤 잰다
        var yaw: Float = 0
        let rough = local.filter { abs($0.p.z - plane) <= o.planeBand * 1.5 && abs($0.p.x) <= half.x && abs($0.p.y) <= half.y }
        if let a = Self.slope(rough.map { ($0.p.x, $0.p.z) }), abs(a) > tan(o.minYaw * .pi / 180), abs(a) < tan(o.maxYaw * .pi / 180) {
            yaw = atan(a)
            let c = cos(yaw), sn = sin(yaw)
            local = local.map { (SIMD3($0.p.x * c + $0.p.z * sn, $0.p.y, -$0.p.x * sn + $0.p.z * c), $0.lum) }
            guard let p = facePlane(local) else { return nil }
            plane = p
        }
        let face = local.filter { abs($0.p.z - plane) <= o.planeBand }
        guard face.count >= o.minPoints else { return nil }
        let outlineFace = o.edgeBand >= o.planeBand ? face : face.filter { abs($0.p.z - plane) <= o.edgeBand }

        let coreX = -half.x * 0.5...half.x * 0.5
        let coreY = -half.y * 0.5...half.y * 0.5
        var method = FrontMeasure.Method.outline
        var darker: Bool?
        var xr: ClosedRange<Float>?
        var yr: ClosedRange<Float>?

        let inner = face.filter { coreX.contains($0.p.x) && coreY.contains($0.p.y) }.map(\.lum)
        let ring = face.filter { abs($0.p.x) > half.x + 0.03 || abs($0.p.y) > half.y + 0.03 }.map(\.lum)
        let surround = local.filter {
            (abs($0.p.x) > half.x + 0.03 || abs($0.p.y) > half.y + 0.03) && abs($0.p.z - plane) <= o.surroundDepth
        }.count
        let proud = surround >= 30 && Float(ring.count) < o.flushShare * Float(surround)
        if inner.count >= 30, ring.count >= 30, !proud {
            let mi = median(inner), mr = median(ring)
            if abs(mi - mr) >= o.minContrast {
                let threshold = (mi + mr) / 2
                let darkInside = mi < mr
                func inside(_ v: Float) -> Bool { darkInside ? v < threshold : v > threshold }
                // 가전과 장 사이 틈도 어두워 밝기로는 가전과 같다. 틈은 깊어서 앞면 띠에 점이 적으니 듬성한 칸은 경계로 본다
                xr = run(face.filter { coreY.contains($0.p.y) }.map { ($0.p.x, inside($0.lum)) },
                         span: -lim.x...lim.x, core: coreX, options: o, density: o.contrastDensity)
                yr = run(face.filter { coreX.contains($0.p.x) }.map { ($0.p.y, inside($0.lum)) },
                         span: -lim.y...lim.y, core: coreY, options: o, density: o.contrastDensity)
                method = .contrast
                darker = darkInside
            }
        }
        if xr == nil || yr == nil {
            method = .outline
            xr = run(outlineFace.filter { coreY.contains($0.p.y) }.map { ($0.p.x, true) },
                     span: -lim.x...lim.x, core: coreX, options: o, density: o.outlineDensity)
            yr = run(face.filter { coreX.contains($0.p.x) }.map { ($0.p.y, true) },
                     span: -lim.y...lim.y, core: coreY, options: o, density: proud ? o.proudDensity : o.outlineDensity)
        }
        guard let xr, var yr else { return nil }
        // 앞면 띠에 걸린 바닥 점은 앞면이 아니다: 바닥 높이 아래는 자른다
        if let floorHeight, abs(axes.columns.1.y) > 0.99 {
            let floorLocal = (floorHeight - origin.y) / axes.columns.1.y
            if yr.lowerBound < floorLocal, yr.upperBound > floorLocal + o.bin { yr = floorLocal...yr.upperBound }
        }
        // 창 끝까지 이어지면 옆 장과 한 면이라 경계를 모른다
        let edge = o.bin * 1.5
        guard xr.lowerBound > -lim.x + edge, xr.upperBound < lim.x - edge,
              yr.lowerBound > -lim.y + edge, yr.upperBound < lim.y - edge else { return nil }

        let bottom = (origin + axes * SIMD3(0, yr.lowerBound, 0)).y
        let top = (origin + axes * SIMD3(0, yr.upperBound, 0)).y
        // 돌린 좌표의 앞면 가운데를 상자 로컬로 되돌린다(plane은 그 가운데 점의 z)
        let cx = (xr.lowerBound + xr.upperBound) / 2
        let c = cos(yaw), sn = sin(yaw)
        var m = FrontMeasure(width: xr.upperBound - xr.lowerBound, height: yr.upperBound - yr.lowerBound,
                             bottomAboveFloor: floorHeight.map { bottom - $0 },
                             topAboveFloor: floorHeight.map { top - $0 },
                             center: SIMD2(cx * c - plane * sn, (yr.lowerBound + yr.upperBound) / 2),
                             plane: cx * sn + plane * c, method: method, pointCount: face.count)
        m.yawDegrees = yaw * 180 / .pi
        m.darkerThanSurround = method == .contrast ? darker : nil
        return m
    }

    /// 칸마다 '안쪽' 점이 절반 이상이면 안쪽 칸. 가운데 범위(`core`)와 겹치는 가장 긴 안쪽 구간을 돌려준다.
    /// 점이 모자란 칸은 `maxGapBins`까지 이어 준다(유리·검은 면은 LiDAR 점이 듬성하다).
    /// `density`: 가운데 칸 점 수 중앙값의 이 비율보다 적은 칸은 바깥으로 본다(윤곽 측정).
    static func run(_ samples: [(Float, Bool)], span: ClosedRange<Float>, core: ClosedRange<Float>,
                    options o: Options, density: Float? = nil) -> ClosedRange<Float>? {
        let n = Int(((span.upperBound - span.lowerBound) / o.bin).rounded(.up))
        guard n > 0 else { return nil }
        var count = [Int](repeating: 0, count: n), yes = [Int](repeating: 0, count: n)
        for (v, inside) in samples {
            let k = Int((v - span.lowerBound) / o.bin)
            guard k >= 0, k < n else { continue }
            count[k] += 1
            if inside { yes[k] += 1 }
        }
        // 점 간격(복셀 2cm)이 칸(1cm)보다 넓어 칸마다 들쭉날쭉하므로 양옆 칸과 합쳐 본다
        let raw = (count, yes)
        for k in 0..<n {
            count[k] = raw.0[max(0, k - 1)...min(n - 1, k + 1)].reduce(0, +)
            yes[k] = raw.1[max(0, k - 1)...min(n - 1, k + 1)].reduce(0, +)
        }
        func center(_ k: Int) -> Float { span.lowerBound + (Float(k) + 0.5) * o.bin }
        var sparse = 0
        if let density {
            let coreCounts = (0..<n).filter { core.contains(center($0)) }.map { count[$0] }.sorted()
            if !coreCounts.isEmpty { sparse = Int(Float(coreCounts[coreCounts.count / 2]) * density) }
        }
        // 칸 상태. 밝기로 가른 바깥(`colour`)만 경계가 정확하고, 점이 끊기거나 듬성해져 끝난 경계는
        // 양옆 칸을 합치며 한 칸 넓어졌으므로 그쪽 끝은 한 칸 되돌린다.
        enum State { case inside, colour, sparse, unknown }
        let state: [State] = (0..<n).map { k in
            if count[k] < o.minBinPoints { return .unknown }
            if count[k] < sparse { return .sparse }
            return yes[k] * 2 >= count[k] ? .inside : .colour
        }
        var best: (Int, Int)?
        var start: Int?
        var lastIn = -1
        func close() {
            guard let s = start, lastIn >= s else { return }
            let lo = span.lowerBound + Float(s) * o.bin, hi = span.lowerBound + Float(lastIn + 1) * o.bin
            guard hi > core.lowerBound, lo < core.upperBound else { return }
            if best == nil || lastIn - s > best!.1 - best!.0 { best = (s, lastIn) }
        }
        for k in 0..<n {
            switch state[k] {
            case .inside:
                if start == nil { start = k }
                lastIn = k
            case .colour, .sparse:
                close()
                start = nil
            case .unknown:
                if start != nil, k - lastIn > o.maxGapBins {
                    close()
                    start = nil
                }
            }
        }
        close()
        guard let (a, b) = best else { return nil }
        let lo = a > 0 && state[a - 1] == .colour ? a : a + 1
        let hi = b + 1 < n && state[b + 1] == .colour ? b : b - 1
        guard hi >= lo else { return nil }
        return (span.lowerBound + Float(lo) * o.bin)...(span.lowerBound + Float(hi + 1) * o.bin)
    }

    /// z = a·x + b의 a. 두 번 맞춰 다른 면 점은 뺀다. 가로로 30cm 넘게 안 퍼졌으면 nil
    static func slope(_ v: [(Float, Float)]) -> Float? {
        let xs = v.map(\.0).sorted()
        guard v.count >= 50, xs[xs.count * 9 / 10] - xs[xs.count / 10] >= 0.30 else { return nil }
        func fit(_ v: [(Float, Float)]) -> (Float, Float)? {
            let n = Float(v.count)
            let mx = v.reduce(0) { $0 + $1.0 } / n, mz = v.reduce(0) { $0 + $1.1 } / n
            let sxx = v.reduce(0) { $0 + ($1.0 - mx) * ($1.0 - mx) }
            guard sxx > 1e-6 else { return nil }
            let a = v.reduce(0) { $0 + ($1.0 - mx) * ($1.1 - mz) } / sxx
            return (a, mz - a * mx)
        }
        guard let (a0, b0) = fit(v) else { return nil }
        let kept = v.filter { abs($0.1 - (a0 * $0.0 + b0)) <= 0.015 }
        guard kept.count >= 30, let (a, _) = fit(kept) else { return a0 }
        return a
    }

    static func median(_ v: [Float]) -> Float {
        let s = v.sorted()
        return s.isEmpty ? 0 : s[s.count / 2]
    }
}
