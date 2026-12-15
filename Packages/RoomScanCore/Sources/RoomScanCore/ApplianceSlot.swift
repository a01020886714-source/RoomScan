import Foundation

/// 가전 설치 칸: 가전이 들어 있는 장 칸의 가로·높이·깊이와, 값마다 얼마나 확실한지.
///
/// 새로 재지 않고 이미 잰 값(가전 앞면 `front`, 장 입구 `opening`, 자리 깊이 `bay`)을 칸 크기로 모은다.
/// 하우스트윈은 `measured`가 아닌 값만 고객 실측으로 확인하면 된다.
/// - 가로: 왼쪽 장 끝 → 오른쪽 장 끝. 둘레 장이 가전 앞면과 같은 면(빌트인 오븐)이면 재단 끝이 가전 테두리 뒤에
///   가려 보이는 값보다 실제 칸이 작거나 같다(`atMost`). 장 끝 경계가 흐리면(틈에 번진 점) `low`…`value` 범위(`range`).
///   한쪽 장을 못 찾으면 적어도 가전 앞면 + 찾은 쪽 틈(`atLeast`).
/// - 높이: 아래 장 끝(바닥에 서는 가전은 바닥) → 위 장 끝. 위 장을 못 찾으면 적어도 가전 높이(`atLeast`).
/// - 깊이: 앞면 → 뒤 벽. 벽을 LiDAR로 봤으면 `measured`, 가려져 RoomPlan 벽이면 `estimated`(참고용).
nonisolated public struct ApplianceSlot: Codable, Sendable, Equatable {
    public enum Certainty: String, Codable, Sendable {
        /// 칸 끝을 LiDAR로 봤다
        case measured
        /// 가전 앞면이 칸 끝을 덮었다: 실제 칸은 이 값 이하
        case atMost
        /// 칸 끝을 못 찾았다: 실제 칸은 적어도 이 값
        case atLeast
        /// 가려진 벽을 RoomPlan으로 추정했다(참고용, 20cm 넘게 틀릴 수 있다)
        case estimated
        /// 칸 끝 경계가 흐리다: 실제 칸은 `low`…`value` 사이
        case range

        public var koreanName: String {
            switch self {
            case .measured: "실측"
            case .atMost: "이하"
            case .atLeast: "이상"
            case .estimated: "추정"
            case .range: "범위"
            }
        }
    }

    public struct Size: Codable, Sendable, Equatable {
        /// m
        public var value: Float
        public var certainty: Certainty
        /// `range`일 때 가장 작게 본 값(m). 그 밖에는 nil
        public var low: Float?
        /// 왜 그런지(한국어 한 줄). `measured`면 nil
        public var reason: String?

        public init(value: Float, certainty: Certainty, low: Float? = nil, reason: String? = nil) {
            self.value = value
            self.certainty = certainty
            self.low = low
            self.reason = reason
        }
    }

    public var width: Size
    public var height: Size
    /// 뒤 벽을 못 찾으면 nil(모름)
    public var depth: Size?
    /// 바닥에서 칸 아래까지(m). 바닥을 모르면 nil
    public var bottomAboveFloor: Float?

    public init(width: Size, height: Size, depth: Size?, bottomAboveFloor: Float?) {
        self.width = width
        self.height = height
        self.depth = depth
        self.bottomAboveFloor = bottomAboveFloor
    }

    /// 고객 실측으로 확인할 값이 있는지
    public var needsMeasure: Bool {
        width.certainty != .measured || height.certainty != .measured || depth?.certainty != .measured
    }
}

nonisolated public extension ApplianceSlot {
    /// 장 앞면이 가전 앞면과 이 안(±m)이면 빌트인처럼 같은 면: 칸(재단) 끝은 가전 테두리 뒤에 가려 보이지 않는다.
    /// 실측: 빌트인 오븐 둘레 장은 −4…+1cm, 냉장고 둘레 장은 12–18cm 안쪽
    static let flush: Float = 0.05
    /// 가전 아래가 바닥에서 이보다 가까우면 바닥에 놓인 가전(장 입구와 같은 기준)
    static let floorClearance: Float = 0.10
    /// 바닥에 서는 가전은 앞면 아래가 이만큼 떠 보여도(아래 틈·걸레받이) 칸 바닥은 바닥
    static let floorStanding: Set<String> = ["refrigerator", "dishwasher", "washerDryer"]
    static let floorStandingClearance: Float = 0.25

    /// 앞면을 잰 가전만 만든다. `kind`가 바닥에 서는 가전이면 칸 바닥은 바닥
    init?(front f: FrontMeasure?, opening: ApplianceOpening?, bay: BayDepth?, kind: String? = nil) {
        guard let f else { return nil }
        let faces = Dictionary(uniqueKeysWithValues: (opening?.faces ?? []).map { ($0.side, $0) })
        func names(_ sides: [ApplianceOpening.Side]) -> String { sides.map(\.koreanName).joined(separator: "·") }

        /// 양쪽 장 끝을 모두 찾았을 때: 앞면 + 두 틈. 같은 면이면 이하, 장 끝이 흐리면 범위, 아니면 실측
        func span(_ base: Float, _ sides: [ApplianceOpening.Side], narrower: String) -> Size {
            let found = sides.compactMap { faces[$0] }
            let value = base + found.map(\.gap).reduce(0, +)
            let flush = found.filter { abs($0.setback) < Self.flush }.map(\.side)
            if !flush.isEmpty {
                return Size(value: value, certainty: .atMost,
                            reason: "\(names(flush)) 장이 가전 앞면과 같은 면이라 칸 끝이 가전 테두리에 가려 보이지 않음(실제 칸은 이보다 \(narrower) 수 있음)")
            }
            let blurred = found.filter { $0.narrowestGap != nil }
            if !blurred.isEmpty {
                let low = base + found.map { $0.narrowestGap ?? $0.gap }.reduce(0, +)
                return Size(value: value, certainty: .range, low: low,
                            reason: "\(names(blurred.map(\.side))) 장 끝 경계가 흐림(틈에 번진 점이 섞임)")
            }
            return Size(value: value, certainty: .measured)
        }

        /// 장 끝을 못 찾은 쪽이 있을 때: 적어도 앞면 + 찾은 쪽 틈. 단 찾은 장이 가전 앞면과 같은 면이면 빌트인이라
        /// 재단은 가전 테두리 뒤에 숨어 보이는 앞면보다 작거나 같다(실측: 오븐 오른쪽 장 끝을 찾느냐에 따라 이상↔이하로 뒤집혔다)
        func partial(_ base: Float, _ sides: [ApplianceOpening.Side], narrower: String, why: String) -> Size {
            let found = sides.compactMap { faces[$0] }
            let missing = sides.filter { faces[$0] == nil }
            let value = base + found.map(\.gap).reduce(0, +)
            if found.contains(where: { abs($0.setback) < Self.flush }) {
                return Size(value: value, certainty: .atMost,
                            reason: "빌트인(둘레 장이 가전 앞면과 같은 면)이라 칸 끝이 가전 테두리에 가려 보이지 않음, \(names(missing)) 장 끝은 못 찾음(실제 칸은 이보다 \(narrower) 수 있음)")
            }
            return Size(value: value, certainty: .atLeast, reason: "\(names(missing)) 장 끝을 찾지 못함(\(why))")
        }

        // 가로
        let lr: [ApplianceOpening.Side] = [.left, .right]
        width = faces[.left] != nil && faces[.right] != nil ? span(f.width, lr, narrower: "좁을")
            : partial(f.width, lr, narrower: "좁을", why: "장이 없거나 가려졌거나 물건이 있음")

        // 높이
        let bottom = f.bottomAboveFloor ?? .infinity
        let onFloor = bottom < Self.floorClearance
            || (kind.map(Self.floorStanding.contains) == true && bottom < Self.floorStandingClearance)
        if onFloor {
            let base = f.topAboveFloor ?? f.height
            height = faces[.top] != nil ? span(base, [.top], narrower: "낮을")
                : Size(value: base, certainty: .atLeast, reason: "위 장 끝을 찾지 못함(위가 트였거나 가려짐)")
            bottomAboveFloor = f.bottomAboveFloor.map { _ in 0 }
        } else {
            let tb: [ApplianceOpening.Side] = [.top, .bottom]
            height = faces[.top] != nil && faces[.bottom] != nil ? span(f.height, tb, narrower: "낮을")
                : partial(f.height, tb, narrower: "낮을", why: "트였거나 가려짐")
            bottomAboveFloor = f.bottomAboveFloor.map { $0 - (faces[.bottom]?.gap ?? 0) }
        }

        // 깊이
        depth = bay.map { b in
            b.backFrom == .lidarWall ? Size(value: b.depth, certainty: .measured)
                : Size(value: b.depth, certainty: .estimated,
                       reason: "뒤 벽이 가려 RoomPlan 벽으로 추정(참고용)")
        }
    }
}

nonisolated public extension LayeredObject {
    /// 설치 칸을 잴 가전 종류: 앞면이 보이는 가전, 또는 그런 가전으로 짐작한 가전 후보(RoomPlan이 수납장으로 잡은 냉장고 등)
    var slotKind: String? {
        if isAppliance { return ApplianceFront.frontCategories.contains(kind) ? kind : nil }
        guard userCategory == nil, let guess = applianceHint?.guess,
              ApplianceFront.frontCategories.contains(guess) else { return nil }
        return guess
    }

    /// 가전 설치 칸(앞면을 잰 가전·가전 후보만). 저장하지 않고 앞면·장 입구·자리 깊이에서 매번 만든다
    var slot: ApplianceSlot? {
        guard let kind = slotKind else { return nil }
        return ApplianceSlot(front: front, opening: opening, bay: bay, kind: kind)
    }
}
