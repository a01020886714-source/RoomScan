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
        /// 글자는 못 읽었지만 어두운 앞면이 빌트인 표준 크기(가로 약 60cm의 오븐·식기세척기)
        case builtInSize
        /// 기기 안 물체 탐지기가 여러 번 가전(오븐·냉장고·전자레인지)으로 봄
        case detector
        /// 장 앞면과 같은 면인데 둘레 장과 색이 다른 앞면(`CabinetFront`)
        case colorFront
        /// 바닥에 서 있는 좁고 키 큰 앞면(서 있는 정수기 크기)
        case purifierSize
    }

    public enum Strength: String, Codable, Sendable {
        /// 글자 없이 빌트인 크기의 어두운 앞면만
        case low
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
        /// 글자 없이 앞면 전체를 훑을 때 창 간격. 문(가로 54cm 넘음)의 가운데 절반 안에 한 번은 들어가게
        public var scanStep: Float = 0.15
        /// 자리 찾기에 쓸 점 간격(m)과, 원래 점으로 다시 잴 후보 수
        public var searchVoxel: Float = 0.02
        public var refineCount = 6
        /// 잰 앞면 가운데가 창 가운데에서 이보다 멀면 창이 문 한쪽에 걸친 것
        public var centerAgree: Float = 0.12
        /// 글자 없이 볼 빌트인 표준 앞면(가로 60cm 모듈). 오븐: 바닥에서 50cm 넘게 띄워 넣음, 식기세척기: 바닥에 붙음
        public var builtInWidth: ClosedRange<Float> = 0.54...0.66
        public var ovenHeight: ClosedRange<Float> = 0.40...0.62
        public var ovenMinBottom: Float = 0.5
        public var dishwasherHeight: ClosedRange<Float> = 0.70...0.90
        public var dishwasherMaxBottom: Float = 0.2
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
        let appliances = objects.filter(\.isAppliance)
        return objects.map { obj in
            // 장 앞면으로 나눈 칸(`CabinetFront`)은 글자를 받지 않지만, 탐지기가 여러 번 가전으로 본 칸이면 후보로 올린다.
            // 실측(13 Pro 부엌 B311A866): RoomPlan 수납장으로 잡힌 냉장고가 칸으로 나뉜 뒤 탐지 냉장고 3/3인데 후보가 없었다
            if obj.source == .cabinet, !obj.isSpace, obj.applianceHint == nil, let det = obj.detected, det.isConfirmed,
               det.kind == .appliance, det.label != "tvmonitor",
               let entry = ObjectDetection.labels[det.label], entry.fits(obj.dimensions),
               entry.extent.contains(obj.dimensions.y) { // 칸 높이도 그 가전 크기(넓고 낮은 서랍장을 냉장고로 보지 않게)
                var u = obj
                u.applianceHint = detectorHint(det, text: nil, for: obj, points: points, floorHeight: floorHeight, options: o)
                return u
            }
            guard ProductText.carriesText(obj), !obj.isAppliance else { return obj }
            var u = obj
            let textHint = byOwner[obj.id].flatMap {
                hint(for: obj, sightings: $0, points: points, floorHeight: floorHeight, options: o)
            }
            if let det = obj.detected, det.isConfirmed, det.kind == .appliance, det.label != "tvmonitor" {
                u.applianceHint = detectorHint(det, text: textHint, for: obj, points: points, floorHeight: floorHeight, options: o)
                return u
            }
            u.applianceHint = textHint ?? builtInHint(for: obj, points: points, floorHeight: floorHeight, options: o).flatMap { h in
                // 그 어두운 앞면이 이미 RoomPlan 가전 상자 안이면(오븐 상자와 장 상자가 겹침) 따로 알리지 않는다
                guard let f = h.front else { return h }
                let c = obj.transform * SIMD4(f.center.x, f.center.y, f.plane, 1)
                return ProductText.owner(of: SIMD3(c.x, c.y, c.z), in: appliances, margin: o.margin) == nil ? h : nil
            }
            return u
        }
    }

    /// 냉장고·오븐처럼 앞면이 보이는 가전으로 짐작한 후보도 가전과 같은 방법으로 앞면·장 입구·자리 깊이를 잰다.
    /// 후보는 근거(글자·탐지)를 붙인 뒤에야 알 수 있어, 가전 측정(`ApplianceFront`·`ApplianceBay`) 다음에 따로 잰다
    public static func measureSlots(_ objects: [LayeredObject], points: [ScanPoint], structure: [StructurePrimitive],
                                    floorHeight: Float?, bayOptions: ApplianceBay.Options = .init()) -> [LayeredObject] {
        guard !points.isEmpty, objects.contains(where: { !$0.isAppliance && $0.slotKind != nil }) else { return objects }
        let walls = ApplianceBay.numberedWalls(structure)
        let boxes = structure.filter { $0.kind == .object }
            .map { ($0.transform.inverse, $0.dimensions * 0.5 + bayOptions.objectMargin) }
        return objects.map { o in
            guard !o.isAppliance, o.slotKind != nil else { return o }
            var u = o
            u.front = ApplianceFront.measure(o, points: points, floorHeight: floorHeight)
            // 후보 상자가 장 한 줄 전체면 앞면도 장 전체로 잡힌다(실측 93DE710F: 식기세척기 후보 앞면 330×161) → 재지 않음
            guard let f = u.front, let kind = o.slotKind, plausibleFront(f, kind: kind) else {
                u.front = nil; u.opening = nil; u.bay = nil; return u
            }
            u.opening = ApplianceOpening.measure(u, points: points, floorHeight: floorHeight)
            u.bay = walls.isEmpty ? nil
                : ApplianceBay.measure(u, points: points, walls: walls, boxes: boxes, floorHeight: floorHeight, options: bayOptions)
            return u
        }
    }

    /// 가전 후보 앞면으로 볼 수 있는 가로·높이(m). 이 밖이면 가전 하나의 앞면이 아니다
    static let frontSizes: [String: (width: ClosedRange<Float>, height: ClosedRange<Float>)] = [
        "refrigerator": (0.45...1.3, 1.0...2.4),
        "oven": (0.35...1.0, 0.3...1.0),
        "dishwasher": (0.4...0.7, 0.6...0.95),
        "washerDryer": (0.5...0.8, 0.6...2.0),
    ]

    static func plausibleFront(_ f: FrontMeasure, kind: String) -> Bool {
        guard let r = frontSizes[kind] else { return false }
        return r.width.contains(f.width) && r.height.contains(f.height)
    }

    static func hint(for obj: LayeredObject, sightings: [TextSighting], points: [ScanPoint],
                     floorHeight: Float?, options o: Options) -> ApplianceHint? {
        // 소형 가전 브랜드(밥솥 등)는 빌트인 가전 근거가 아니다
        let sightings = sightings.filter { !($0.kind == .brand && ProductText.smallApplianceBrands.contains($0.text)) }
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

    /// 탐지기가 수납장 상자를 여러 번 가전으로 봤을 때. 글자 근거가 있으면 더하고, 없으면 앞면 전체에서
    /// 가전 크기의 어두운 앞면을 찾아 더한다. 근거 두 가지 이상이면 높음
    static func detectorHint(_ det: DetectedLabel, text: ApplianceHint?, for obj: LayeredObject, points: [ScanPoint],
                             floorHeight: Float?, options o: Options) -> ApplianceHint {
        let guess = ObjectDetection.labels[det.label]?.roomPlan ?? det.label
        if var h = text {
            h.reasons.append(.detector)
            h.strength = .high
            h.guess = guess
            return h
        }
        let half = obj.dimensions / 2
        var centers: [SIMD2<Float>] = []
        for y in stride(from: -half.y, through: half.y, by: o.scanStep) {
            for x in stride(from: -half.x, through: half.x, by: o.scanStep) { centers.append(SIMD2(x, y)) }
        }
        let dark = floorHeight == nil ? nil : search(obj, centers: centers, points: points, floorHeight: floorHeight, options: o) {
            o.width.contains($0.width) && o.height.contains($0.height)
        }
        return ApplianceHint(reasons: dark == nil ? [.detector] : [.detector, .darkFront],
                             strength: dark == nil ? .medium : .high, texts: [], guess: guess, front: dark)
    }

    /// 글자를 못 읽은 수납장: 앞면 전체를 창으로 훑어 빌트인 표준 크기의 어두운 앞면이 있으면 '낮음'.
    /// 검은 장 문·거울 반사도 어둡게 보이므로 크기와 높이가 오븐·식기세척기 자리와 맞을 때만 본다(실측: 가짜 3곳은 가로 37–50cm)
    static func builtInHint(for obj: LayeredObject, points: [ScanPoint], floorHeight: Float?,
                            options o: Options) -> ApplianceHint? {
        guard floorHeight != nil, obj.dimensions.x >= o.builtInWidth.lowerBound - 0.1 else { return nil }
        let half = obj.dimensions / 2
        var centers: [SIMD2<Float>] = []
        for y in stride(from: -half.y, through: half.y, by: o.scanStep) {
            for x in stride(from: -half.x, through: half.x, by: o.scanStep) { centers.append(SIMD2(x, y)) }
        }
        guard let f = search(obj, centers: centers, points: points, floorHeight: floorHeight, options: o, accept: { f in
            guard o.builtInWidth.contains(f.width), let b = f.bottomAboveFloor else { return false }
            return (o.ovenHeight.contains(f.height) && b >= o.ovenMinBottom)
                || (o.dishwasherHeight.contains(f.height) && b <= o.dishwasherMaxBottom)
        }) else { return nil }
        return ApplianceHint(reasons: [.darkFront, .builtInSize], strength: .low, texts: [],
                             guess: guess(front: f, box: obj, floorHeight: floorHeight), front: f)
    }

    /// 글자 둘레에서 작은 창을 옮겨 가며 앞면을 잰다. 수납장 상자 전체로 재면 옆 장까지 한 앞면으로 본다.
    /// 창 가운데가 어두운 문 안에 들어가야 밝기로 잴 수 있으므로(글자는 문 위 조작부에 있곤 하다) 여러 자리를 본다.
    /// 가전 크기이고 글자가 그 앞면 가까이 있을 때만 돌려준다.
    static func darkFront(around texts: [SIMD3<Float>], in obj: LayeredObject, points: [ScanPoint],
                          floorHeight: Float?, options o: Options) -> FrontMeasure? {
        guard !texts.isEmpty else { return nil }
        let t = obj.transform
        let local = texts.map { simd_float3x3(columns: (SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
                                                          SIMD3(t.columns.1.x, t.columns.1.y, t.columns.1.z),
                                                          SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z))).transpose * ($0 - t.translation) }
        let mid = SIMD2(ApplianceFront.median(local.map(\.x)), ApplianceFront.median(local.map(\.y)))
        var centers: [SIMD2<Float>] = []
        for dy in stride(from: -o.search.y, through: o.search.x, by: o.step) {
            for dx in stride(from: -o.search.x, through: o.search.x, by: o.step) { centers.append(mid + SIMD2(dx, dy)) }
        }
        return search(obj, centers: centers, points: points, floorHeight: floorHeight, options: o) { f in
            o.width.contains(f.width) && o.height.contains(f.height) && local.contains { p in
                abs(p.x - f.center.x) <= f.width / 2 + o.textReach && abs(p.y - f.center.y) <= f.height / 2 + o.textReach
            }
        }
    }

    /// 상자 로컬 창 가운데(`centers`)마다 작은 창으로 앞면을 잰다. 밝기로 쟀고, 둘레보다 어둡고,
    /// 잰 앞면 가운데가 창 가운데와 맞고(창이 문 한쪽에 걸쳐 잰 값이 아님), `accept`를 통과한 것 중
    /// 창 가운데와 가장 잘 맞는 것. 앞면은 수납장 상자 로컬 좌표로 돌려준다.
    static func search(_ obj: LayeredObject, centers: [SIMD2<Float>], points: [ScanPoint], floorHeight: Float?,
                       options o: Options, accept: (FrontMeasure) -> Bool) -> FrontMeasure? {
        let half = obj.dimensions / 2
        let inBox = centers.filter { abs($0.x) <= half.x && abs($0.y) <= half.y }
        guard !points.isEmpty, !inBox.isEmpty else { return nil }
        let t = obj.transform
        let toLocal = simd_float3x3(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
                                    SIMD3(t.columns.1.x, t.columns.1.y, t.columns.1.z),
                                    SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z)).transpose
        let sizes = [o.probe, SIMD2(o.probe.x, o.probe.y * 1.75)]
        // 창이 닿을 수 있는 점만 한 번 골라 둔다(창마다 전체 점을 훑지 않게)
        let pad = SIMD2(o.probe.x, o.probe.y * 1.75) / 2 + ApplianceFront.Options().window
        let lo = inBox.reduce(SIMD2<Float>(repeating: .infinity)) { simd_min($0, $1) } - pad
        let hi = inBox.reduce(SIMD2<Float>(repeating: -.infinity)) { simd_max($0, $1) } + pad
        let near = points.filter { pt in
            let l = toLocal * (pt.position - t.translation)
            return l.x >= lo.x && l.x <= hi.x && l.y >= lo.y && l.y <= hi.y
                && abs(l.z) <= half.z + ApplianceFront.Options().window
        }
        // 자리 찾기는 2cm로 솎은 점으로 한다(가전 둘레는 1cm로 남겨 수십만 점이라 창마다 다 쓰면 수십 초).
        // 찾은 자리는 원래 점으로 다시 재서 가로·높이는 1cm 점 기준으로 돌려준다
        let coarse = Self.thinned(near, voxel: o.searchVoxel)
        func measured(_ c: SIMD2<Float>, _ size: SIMD2<Float>, _ pts: [ScanPoint]) -> (FrontMeasure, Float)? {
            var probe = obj
            var shifted = t
            shifted.columns.3 = t * SIMD4(c.x, c.y, 0, 1)
            probe.transform = shifted
            probe.dimensions = SIMD3(size.x, size.y, obj.dimensions.z)
            guard var f = ApplianceFront.measure(probe, points: pts, floorHeight: floorHeight),
                  f.method == .contrast, f.darkerThanSurround == true else { return nil }
            let off = simd_length(f.center)
            guard off <= o.centerAgree else { return nil }
            f.center += c
            return accept(f) ? (f, off) : nil
        }
        var found: [(c: SIMD2<Float>, size: SIMD2<Float>, off: Float)] = []
        for size in sizes {
            for c in inBox {
                if let (_, off) = measured(c, size, coarse) { found.append((c, size, off)) }
            }
        }
        // 솎은 점에서 잘 맞은 순서로 원래 점에서 다시 재 처음 통과한 것(몇 개만)
        for cand in found.sorted(by: { $0.off < $1.off }).prefix(o.refineCount) {
            if let (f, _) = measured(cand.c, cand.size, near) { return f }
        }
        return nil
    }

    /// 칸마다 첫 점만 남긴다(색은 그 점 색)
    static func thinned(_ points: [ScanPoint], voxel: Float) -> [ScanPoint] {
        guard voxel > 0 else { return points }
        var seen = Set<SIMD3<Int32>>()
        seen.reserveCapacity(points.count / 4)
        return points.filter { p in
            seen.insert(SIMD3<Int32>((p.position / voxel).rounded(.down))).inserted
        }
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
