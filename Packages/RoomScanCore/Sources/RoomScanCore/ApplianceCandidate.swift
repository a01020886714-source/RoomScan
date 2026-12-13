import Foundation
import simd

/// RoomPlan이 수납장(storage)으로 나눈 상자가 실제로는 빌트인 가전일 수 있다는 표시.
///
/// 근거: 그 상자 위에서 읽은 브랜드·제품군 글자(LG, DIOS …)와, 밝기로 잰 앞면이 둘레보다 어두운지(검은 유리 문).
/// 글자가 없으면 표시하지 않는다(어두운 장 문만으로는 가전이라 하기 어렵다).
/// 판정은 하우스트윈 쪽에서 한다. 여기서는 근거만 남기고 물체 분류(category)는 바꾸지 않는다.
nonisolated public struct ApplianceHint: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable {
        /// 브랜드 글자를 읽음
        case brandText
        /// 제품군 글자를 읽음
        case seriesText
        /// 글자 둘레 앞면이 둘레 장보다 어둡고 가전 크기
        case darkFront
    }

    public enum Strength: String, Codable, Sendable {
        /// 글자만
        case medium
        /// 글자 + 어두운 앞면
        case high
    }

    public var reasons: [Reason]
    public var strength: Strength
    /// 읽은 글자(많이 읽은 순)
    public var texts: [String]
    /// 앞면 높이로 짐작한 가전 종류(oven, dishwasher, refrigerator). 모르면 nil
    public var guess: String?
    /// 글자 둘레에서 잰 어두운 앞면(상자 로컬 좌표). 못 쟀으면 nil
    public var front: FrontMeasure?

    public init(reasons: [Reason], strength: Strength, texts: [String], guess: String?, front: FrontMeasure?) {
        self.reasons = reasons
        self.strength = strength
        self.texts = texts
        self.guess = guess
        self.front = front
    }
}

nonisolated public enum ApplianceCandidate {
    public struct Options: Sendable {
        /// 글자 주인을 찾을 때 상자 바깥 여유(ProductText와 같게)
        public var margin: Float = 0.15
        /// 앞면을 잴 창 크기(가로, 높이). 가운데 절반이 문 안에 들어가야 하므로 문보다 작게. 높이 1.75배 창도 본다
        public var probe = SIMD2<Float>(0.4, 0.3)
        /// 창을 옮겨 볼 범위: 글자 기준 좌우 ±x, 아래로 y·위로 x(글자는 대개 문 위·문 위쪽에 있다)
        public var search = SIMD2<Float>(0.3, 0.6)
        public var step: Float = 0.1
        /// 잰 앞면 가운데가 창 가운데에서 이보다 멀면 창이 문 한쪽에 걸친 것
        public var centerAgree: Float = 0.12
        /// 가전 크기로 볼 앞면 가로·높이(m)
        public var width: ClosedRange<Float> = 0.35...1.0
        public var height: ClosedRange<Float> = 0.30...1.90
        /// 앞면과 글자 사이 거리(앞면 테두리 바깥으로). 글자는 문 위 조작부에 있곤 하다
        public var textReach: Float = 0.15
        public init() {}
    }

    /// RoomPlan 수납장 중 가전 글자를 읽은 상자에 `applianceHint`를 붙인다. 다른 물체는 그대로 둔다.
    public static func annotate(_ objects: [LayeredObject], sightings: [TextSighting], points: [ScanPoint],
                                floorHeight: Float?, options o: Options = Options()) -> [LayeredObject] {
        var byOwner: [String: [TextSighting]] = [:]
        for s in sightings {
            guard let owner = ProductText.carrier(of: s, in: objects, margin: o.margin),
                  !owner.isAppliance else { continue }
            byOwner[owner.id, default: []].append(s)
        }
        return objects.map { obj in
            guard ProductText.carriesText(obj), !obj.isAppliance else { return obj }
            var u = obj
            u.applianceHint = byOwner[obj.id].flatMap {
                hint(for: obj, sightings: $0, points: points, floorHeight: floorHeight, options: o)
            }
            return u
        }
    }

    static func hint(for obj: LayeredObject, sightings: [TextSighting], points: [ScanPoint],
                     floorHeight: Float?, options o: Options) -> ApplianceHint? {
        let words = sightings.filter { $0.kind == .brand || $0.kind == .series }
        guard !words.isEmpty else { return nil }
        var reasons: [ApplianceHint.Reason] = []
        if sightings.contains(where: { $0.kind == .brand }) { reasons.append(.brandText) }
        if sightings.contains(where: { $0.kind == .series }) { reasons.append(.seriesText) }
        let counts = Dictionary(sightings.map { ($0.text, 1) }, uniquingKeysWith: +)
        let texts = counts.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.map(\.key)

        let front = darkFront(around: words.map(\.position), in: obj, points: points,
                              floorHeight: floorHeight, options: o)
        if front != nil { reasons.append(.darkFront) }
        return ApplianceHint(reasons: reasons, strength: front == nil ? .medium : .high, texts: texts,
                             guess: guess(front: front, box: obj, floorHeight: floorHeight), front: front)
    }

    /// 글자 둘레에서 작은 창을 옮겨 가며 앞면을 잰다. 수납장 상자 전체로 재면 옆 장까지 한 앞면으로 본다.
    /// 창 가운데가 어두운 문 안에 들어가야 밝기로 잴 수 있으므로(글자는 문 위 조작부에 있곤 하다) 여러 자리를 본다.
    /// 밝기로 쟀고, 둘레보다 어둡고, 가전 크기이고, 잰 앞면 가운데가 창 가운데와 맞고(창이 문 한쪽에 걸쳐 잰 값이 아님),
    /// 글자가 그 앞면 가까이 있을 때만 돌려준다. 여러 개면 창 가운데와 가장 잘 맞는 것.
    static func darkFront(around texts: [SIMD3<Float>], in obj: LayeredObject, points: [ScanPoint],
                          floorHeight: Float?, options o: Options) -> FrontMeasure? {
        guard !points.isEmpty, !texts.isEmpty else { return nil }
        let t = obj.transform
        let axes = simd_float3x3(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
                                 SIMD3(t.columns.1.x, t.columns.1.y, t.columns.1.z),
                                 SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z))
        let toLocal = axes.transpose
        let local = texts.map { toLocal * ($0 - t.translation) }
        let mid = SIMD2(ApplianceFront.median(local.map(\.x)), ApplianceFront.median(local.map(\.y)))
        let half = obj.dimensions / 2
        // 창이 닿을 수 있는 점만 한 번 골라 둔다(창마다 전체 점을 훑지 않게)
        let reach = SIMD3(o.search.x + o.probe.x / 2, max(o.search.y, o.search.x) + o.probe.y, 0) + ApplianceFront.Options().window
        let near = points.filter { pt in
            let l = toLocal * (pt.position - t.translation)
            return abs(l.x - mid.x) <= reach.x + o.probe.y && abs(l.y - mid.y) <= reach.y + o.probe.y
                && abs(l.z) <= half.z + reach.z
        }
        var best: (FrontMeasure, Float)?
        for size in [o.probe, SIMD2(o.probe.x, o.probe.y * 1.75)] {
            for dy in stride(from: -o.search.y, through: o.search.x, by: o.step) {
                for dx in stride(from: -o.search.x, through: o.search.x, by: o.step) {
                    let c = SIMD2(mid.x + dx, mid.y + dy)
                    guard abs(c.x) <= half.x, abs(c.y) <= half.y else { continue }
                    var probe = obj
                    var shifted = t
                    shifted.columns.3 = t * SIMD4(c.x, c.y, 0, 1)
                    probe.transform = shifted
                    probe.dimensions = SIMD3(size.x, size.y, obj.dimensions.z)
                    guard var f = ApplianceFront.measure(probe, points: near, floorHeight: floorHeight),
                          f.method == .contrast, f.darkerThanSurround == true,
                          o.width.contains(f.width), o.height.contains(f.height) else { continue }
                    let off = simd_length(f.center)
                    guard off <= o.centerAgree else { continue }
                    // 수납장 상자 로컬 좌표로 되돌린다
                    f.center += c
                    let close = local.contains { p in
                        abs(p.x - f.center.x) <= f.width / 2 + o.textReach && abs(p.y - f.center.y) <= f.height / 2 + o.textReach
                    }
                    if close, best == nil || off < best!.1 { best = (f, off) }
                }
            }
        }
        return best?.0
    }

    /// 앞면(없으면 상자) 높이와 바닥에서 높이로 짐작한다
    static func guess(front: FrontMeasure?, box: LayeredObject, floorHeight: Float?) -> String? {
        let h = front?.height ?? box.dimensions.y
        guard let bottom = front?.bottomAboveFloor ?? box.bottomAboveFloor else { return nil }
        if h >= 1.4 { return "refrigerator" }
        if bottom < 0.2, h <= 0.95 { return front == nil ? nil : "dishwasher" }
        if bottom >= 0.3, h <= 0.8 { return "oven" }
        return nil
    }
}
