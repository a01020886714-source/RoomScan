import Foundation

/// ARKit `ARCamera.TrackingState`를 옮긴 신호.
nonisolated public enum TrackingSignal: String, Sendable, Equatable, Codable {
    case normal, initializing, excessiveMotion, insufficientFeatures, relocalizing, unavailable

    /// 추적이 저하된 상태(완료 직전 추가 훑기 판단에 사용)
    public var isDegraded: Bool {
        switch self {
        case .normal, .initializing: false
        case .excessiveMotion, .insufficientFeatures, .relocalizing, .unavailable: true
        }
    }
}

/// RoomPlan `RoomCaptureSession.Instruction`을 옮긴 신호. 아직 받지 못했으면 `.none`.
nonisolated public enum CoachingSignal: String, Sendable, Equatable, Codable {
    case none, normal, moveCloseToWall, moveAwayFromWall, slowDown, turnOnLight, lowTexture
}

/// 화면 한 줄 안내의 종류. 문구는 원인에 맞는 행동을 말한다.
nonisolated public enum GuidanceKind: String, Sendable, Codable, CaseIterable {
    case start
    case trackingLost
    case moveSlower
    case needTexture
    case needLight
    case moveCloser
    case moveBack
    case depthUnavailable
    case continueSweep
    case extraSweep

    public var message: String {
        switch self {
        case .start: "벽 한쪽에서 시작해 방 둘레를 천천히 훑어 주세요"
        case .trackingLost: "방금 본 벽을 다시 비춰 주세요"
        case .moveSlower: "폰을 천천히 돌려 주세요"
        case .needTexture: "무늬나 가구가 함께 보이도록 비춰 주세요"
        case .needLight: "조명을 켜거나 더 밝은 쪽을 비춰 주세요"
        case .moveCloser: "한 걸음 가까이 가서 다시 비춰 주세요"
        case .moveBack: "한 걸음 물러나 벽이 더 넓게 보이게 해 주세요"
        case .depthUnavailable: "깊이 신호를 받지 못하고 있어요. 잠시 그대로 비춰 주세요"
        case .continueSweep: "방금 본 벽이 화면에 조금 남도록 다음 벽으로 이동하세요"
        case .extraSweep: "놓친 곳을 같은 방향으로 한 번 더 천천히 훑어 주세요"
        }
    }

    public var systemImage: String {
        switch self {
        case .start: "figure.walk.motion"
        case .trackingLost: "arrow.uturn.backward.circle"
        case .moveSlower: "tortoise"
        case .needTexture: "square.grid.3x3"
        case .needLight: "lightbulb"
        case .moveCloser: "arrow.down.forward.and.arrow.up.backward"
        case .moveBack: "arrow.up.backward.and.arrow.down.forward"
        case .depthUnavailable: "sensor"
        case .continueSweep: "arrow.right.circle"
        case .extraSweep: "arrow.clockwise.circle"
        }
    }

    /// 품질 경고는 일반 촬영 팁보다 항상 우선한다.
    public var isWarning: Bool {
        switch self {
        case .start, .continueSweep, .extraSweep: false
        default: true
        }
    }

    public var priority: Int {
        switch self {
        case .trackingLost: 100
        case .moveSlower: 90
        case .needTexture: 80
        case .needLight: 75
        case .moveCloser, .moveBack: 70
        case .depthUnavailable: 60
        case .extraSweep: 30
        case .start: 20
        case .continueSweep: 10
        }
    }
}

nonisolated public struct GuidanceInput: Sendable, Equatable {
    public var time: TimeInterval
    public var tracking: TrackingSignal
    public var coaching: CoachingSignal
    /// 최근 처리 프레임의 유효 깊이 비율. 오래됐거나 모르면 nil.
    public var depthValidRatio: Float?
    /// 최근 프레임에 sceneDepth가 없었는지
    public var depthMissing: Bool
    /// 최소 깊이보다 가까운 샘플 비율. 모르면 nil.
    public var depthTooNearRatio: Float?
    /// 카메라 회전 속도(도/초, 연속 프레임 자세 차이로 측정). 모르면 nil.
    public var angularSpeed: Float?

    public init(time: TimeInterval, tracking: TrackingSignal, coaching: CoachingSignal = .none,
                depthValidRatio: Float? = nil, depthMissing: Bool = false,
                depthTooNearRatio: Float? = nil, angularSpeed: Float? = nil) {
        self.time = time
        self.tracking = tracking
        self.coaching = coaching
        self.depthValidRatio = depthValidRatio
        self.depthMissing = depthMissing
        self.depthTooNearRatio = depthTooNearRatio
        self.angularSpeed = angularSpeed
    }
}

nonisolated public enum ExtraSweepAdvice: String, Sendable, Equatable, Codable {
    case trackingUnstable, depthWeak

    public var title: String {
        switch self {
        case .trackingUnstable: "최근 추적이 불안정했어요"
        case .depthWeak: "최근 깊이 신호가 약했어요"
        }
    }

    public var message: String {
        switch self {
        case .trackingUnstable:
            "처음 비춘 벽을 다시 비춘 뒤, 놓친 곳을 같은 세션에서 한 번 더 천천히 훑을 수 있어요."
        case .depthWeak:
            "한 걸음 가까이 가서 놓친 곳을 같은 세션에서 한 번 더 훑을 수 있어요."
        }
    }
}

/// 신호 → 한 줄 안내. 짧은 신호 변화는 걸러내고 같은 안내가 깜빡이지 않게 한다.
///
/// 규칙
/// 1. 매 갱신마다 신호로부터 '후보' 안내를 고른다(우선순위 최고).
/// 2. 후보가 경고면 `warningOnset`, 팁이면 `tipOnset` 동안 유지돼야 표시 후보가 된다.
/// 3. 더 높은 우선순위는 즉시(온셋 후) 교체, 낮거나 같은 우선순위는 현재 안내가
///    `minimumDwell` 이상 표시된 뒤에만 교체한다.
nonisolated public struct GuidanceEngine: Sendable {
    public struct Timing: Sendable, Equatable {
        public var warningOnset: TimeInterval = 0.6
        public var tipOnset: TimeInterval = 1.2
        public var minimumDwell: TimeInterval = 2.0
        public var startMinimum: TimeInterval = 3.0
        public var extraSweepDuration: TimeInterval = 6.0
        public var qualityWindow: TimeInterval = 10.0
        public var weakDepthRatio: Float = 0.35
        /// 약한 깊이 중 이 비율 이상이 최소 깊이보다 가까우면 '물러나기'로 안내
        public var tooNearRatio: Float = 0.30
        /// 최근 `fastRotationWindow`초 안에 이 회전 속도(도/초) 이상 측정이
        /// `fastRotationSamples`번 이상이면 '천천히 돌려 주세요'.
        /// 실측(iPhone 15 Pro): 보통 이동 p95 50–59°/s · p99 75°/s, 의도적으로 빠르게 돌림 86–138°/s → 경계 80°/s
        public var fastRotation: Float = 80
        public var fastRotationWindow: TimeInterval = 1.0
        public var fastRotationSamples: Int = 2
        public init() {}
    }

    public private(set) var current: GuidanceKind?
    public private(set) var currentSince: TimeInterval = 0
    public private(set) var changeCount = 0
    /// 지금까지 표시한 안내 종류
    public private(set) var shownKinds: Set<GuidanceKind> = []

    private let timing: Timing
    private var startedAt: TimeInterval?
    private var candidate: GuidanceKind?
    private var candidateSince: TimeInterval = 0
    private var extraSweepUntil: TimeInterval?
    private var hasTrackedNormally = false
    private var quality: [(time: TimeInterval, badTracking: Bool, weakDepth: Bool)] = []
    private var fastRotationTimes: [TimeInterval] = []

    public init(timing: Timing = Timing()) {
        self.timing = timing
    }

    /// 스캔 시작 시 호출. 시작 안내를 즉시 표시한다.
    public mutating func begin(at time: TimeInterval) {
        startedAt = time
        current = .start
        currentSince = time
        candidate = .start
        candidateSince = time
        changeCount = 1
        shownKinds = [.start]
        quality.removeAll()
        hasTrackedNormally = false
        extraSweepUntil = nil
    }

    /// 사용자가 '추가로 훑기'를 선택했을 때. 경고가 없으면 추가 훑기 안내를 잠시 보인다.
    public mutating func beginExtraSweep(at time: TimeInterval) {
        extraSweepUntil = time + timing.extraSweepDuration
        quality.removeAll()
    }

    /// 신호를 반영하고 표시 안내가 바뀌었으면 새 안내를 돌려준다.
    @discardableResult
    public mutating func update(_ input: GuidanceInput) -> GuidanceKind? {
        let t = input.time
        if startedAt == nil { begin(at: t) }
        recordQuality(input)
        recordRotation(input)
        if input.tracking == .normal { hasTrackedNormally = true }

        let raw = desiredKind(for: input)
        if raw != candidate {
            candidate = raw
            candidateSince = t
        }
        guard let candidate, candidate != current else { return nil }

        let onset = candidate.isWarning ? timing.warningOnset : timing.tipOnset
        guard t - candidateSince >= onset else { return nil }

        let currentPriority = current?.priority ?? Int.min
        let dwellDone = t - currentSince >= timing.minimumDwell
        guard candidate.priority > currentPriority || dwellDone else { return nil }

        current = candidate
        currentSince = t
        changeCount += 1
        shownKinds.insert(candidate)
        return candidate
    }

    /// 완료 직전 최근 구간에 추적 손실/깊이 부족이 계속됐으면 추가 훑기를 권한다.
    public func extraSweepAdvice(at time: TimeInterval) -> ExtraSweepAdvice? {
        let window = quality.filter { time - $0.time <= timing.qualityWindow }
        guard let first = window.first, time - first.time >= timing.qualityWindow * 0.5 else { return nil }
        let n = Float(window.count)
        let bad = Float(window.filter(\.badTracking).count) / n
        let weak = Float(window.filter(\.weakDepth).count) / n
        if bad >= 0.4 { return .trackingUnstable }
        if weak >= 0.5 { return .depthWeak }
        return nil
    }

    // MARK: - 내부

    private func depthIsWeak(_ input: GuidanceInput) -> Bool {
        if input.depthMissing { return false } // 별도 경고(depthUnavailable)
        guard let r = input.depthValidRatio else { return false }
        return r < timing.weakDepthRatio
    }

    /// 추적이 정상일 때만 회전 속도를 쓴다. 초기화·재위치 추정 중에는 자세가 튀어
    /// 실제 회전이 아닌 큰 값이 나온다(실측: 초기화 중 553°/s).
    private mutating func recordRotation(_ input: GuidanceInput) {
        if input.tracking != .normal {
            fastRotationTimes.removeAll()
            return
        }
        if let speed = input.angularSpeed, speed >= timing.fastRotation {
            fastRotationTimes.append(input.time)
        }
        fastRotationTimes.removeAll { input.time - $0 > timing.fastRotationWindow }
    }

    private mutating func recordQuality(_ input: GuidanceInput) {
        quality.append((input.time, input.tracking.isDegraded,
                        input.depthMissing || depthIsWeak(input)))
        let cutoff = input.time - timing.qualityWindow
        if let firstKeep = quality.firstIndex(where: { $0.time >= cutoff }), firstKeep > 0 {
            quality.removeFirst(firstKeep)
        }
    }

    private func desiredKind(for input: GuidanceInput) -> GuidanceKind {
        var best: GuidanceKind?
        func consider(_ k: GuidanceKind) {
            if best == nil || k.priority > best!.priority { best = k }
        }

        switch input.tracking {
        case .relocalizing, .unavailable:
            if hasTrackedNormally { consider(.trackingLost) }
        case .excessiveMotion: consider(.moveSlower)
        case .insufficientFeatures: consider(.needTexture)
        case .normal, .initializing: break
        }
        if fastRotationTimes.count >= timing.fastRotationSamples { consider(.moveSlower) }
        switch input.coaching {
        case .slowDown: consider(.moveSlower)
        case .lowTexture: consider(.needTexture)
        case .turnOnLight: consider(.needLight)
        case .moveCloseToWall: consider(.moveCloser)
        case .moveAwayFromWall: consider(.moveBack)
        case .normal, .none: break
        }
        if input.tracking == .normal {
            if input.depthMissing { consider(.depthUnavailable) }
            else if depthIsWeak(input) {
                // 가까운 샘플이 많으면 원인은 '너무 가까움'(렌즈 가림, 벽에 붙음)
                if let near = input.depthTooNearRatio, near >= timing.tooNearRatio { consider(.moveBack) }
                else { consider(.moveCloser) }
            }
        }
        if let best { return best }

        if let extraSweepUntil, input.time < extraSweepUntil { return .extraSweep }
        let started = startedAt ?? input.time
        if !hasTrackedNormally || input.time - started < timing.startMinimum { return .start }
        return .continueSweep
    }
}
