import Foundation

/// p50/p95/p99 계산용 고정 크기 표본 버퍼(링).
nonisolated public struct LatencyRecorder: Sendable {
    private var samples: [Double] = []
    private var next = 0
    private let capacity: Int
    public private(set) var count = 0
    public private(set) var maxValue: Double = 0

    public init(capacity: Int = 4096) {
        self.capacity = Swift.max(1, capacity)
        samples.reserveCapacity(self.capacity)
    }

    public mutating func record(_ value: Double) {
        count += 1
        maxValue = Swift.max(maxValue, value)
        if samples.count < capacity {
            samples.append(value)
        } else {
            samples[next] = value
            next = (next + 1) % capacity
        }
    }

    public func summary() -> LatencySummary? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        func pct(_ p: Double) -> Double {
            sorted[Swift.min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
        }
        return LatencySummary(count: count, p50: pct(0.5), p95: pct(0.95), p99: pct(0.99), max: maxValue)
    }
}

nonisolated public struct LatencySummary: Codable, Sendable, Equatable {
    public var count: Int
    public var p50: Double
    public var p95: Double
    public var p99: Double
    public var max: Double

    public var compact: String {
        String(format: "p50 %.1f · p95 %.1f · p99 %.1f · max %.1f ms (n=%d)", p50, p95, p99, max, count)
    }
}

nonisolated public enum FrameRejection: String, Codable, Sendable, CaseIterable {
    case tracking = "추적 불량"
    case noDepth = "깊이 없음"
    case lowConfidence = "낮은 깊이 신뢰도"
    case stationary = "자세 변화 없음"
    case backpressure = "대기 작업 상한"
    case pointCap = "포인트 상한"
    case format = "버퍼 형식"
}

nonisolated public struct TrackingEvent: Codable, Sendable, Equatable {
    public var t: Double
    public var state: TrackingSignal
}

/// 2Hz 신호 기록 (안내 판단 재현·임계값 조정용)
nonisolated public struct SignalSample: Codable, Sendable, Equatable {
    public var t: Double
    public var tracking: TrackingSignal
    public var coaching: CoachingSignal
    /// 직전 0.5초 최대 회전 속도(도/초)
    public var rotationMax: Float?
    /// 직전 0.5초 최소 유효 깊이 비율
    public var depthValidMin: Float?
    /// 직전 0.5초 최대 '너무 가까움' 비율
    public var depthNearMax: Float?
    public var depthMissing: Bool
    public var guidance: GuidanceKind

    public init(t: Double, tracking: TrackingSignal, coaching: CoachingSignal, rotationMax: Float?,
                depthValidMin: Float?, depthNearMax: Float?, depthMissing: Bool, guidance: GuidanceKind) {
        self.t = t; self.tracking = tracking; self.coaching = coaching; self.rotationMax = rotationMax
        self.depthValidMin = depthValidMin; self.depthNearMax = depthNearMax
        self.depthMissing = depthMissing; self.guidance = guidance
    }
}

nonisolated public struct GuidanceEvent: Codable, Sendable, Equatable {
    public var t: Double
    public var kind: GuidanceKind
}

/// 공유 ARSession 동시 수집 진단. 메타데이터로 저장되고 스캔 중 화면에도 표시된다.
nonisolated public struct CaptureDiagnostics: Codable, Sendable, Equatable {
    // 세션 구성
    public var appConfiguredSceneDepth = false
    public var configurationAfterRoomPlanStart: String?
    public var sceneDepthInConfigAfterRoomPlanStart: Bool?
    public var depthAugmentationApplied = false
    public var arSessionDelegateDescription: String?
    public var depthResolution: String?
    public var imageResolution: String?

    // 프레임 흐름
    public var framesObserved = 0
    public var framesWithDepth = 0
    public var framesWithoutDepth = 0
    public var framesAdopted = 0
    public var framesProcessed = 0
    public var rejections: [String: Int] = [:]
    public var lastDepthValidRatio: Float?
    public var maxPendingJobs = 0
    public var rawPointsAccepted = 0
    public var compactions = 0
    public var pointCapReached = false

    // 상태 기록
    public var trackingEvents: [TrackingEvent] = []
    public var guidanceEvents: [GuidanceEvent] = []
    /// 최대 1200개(10분) 유지
    public var signalTimeline: [SignalSample]?
    public var roomPlanUpdates = 0
    public var roomPlanInstructions: [String: Int] = [:]
    public var roomPlanEndError: String?
    public var interruptions = 0
    public var extraSweepOffered: ExtraSweepAdvice?
    public var extraSweepAccepted = false
    public var durationSeconds: Double = 0

    // 지연 시간
    public var processingMs: LatencySummary?
    public var frameAgeMs: LatencySummary?
    public var mainTickMs: LatencySummary?
    /// 측정 회전 속도 분포(도/초). 빠른 회전 안내 임계값(120°/s) 조정용
    public var angularSpeedDegPerSec: LatencySummary?
    public var postProcessingSeconds: Double?

    // 글자 읽기(제품 브랜드·모델명). 예전 파일에는 없다
    /// 글자를 읽은 프레임 수
    public var textReads: Int?
    /// 프레임 하나 읽는 시간(ms)
    public var textReadMs: LatencySummary?
    /// 읽은 제품 글자 수(저장 전, 가전 밖 글자 포함) · 저장한 수(가전 위)
    public var textSightingsRead: Int?
    public var textSightingsKept: Int?
    /// 단계별 수(글자 내용은 남기지 않는다): 인식한 줄 · 그중 제품 글자가 든 줄 · 깊이로 위치를 못 잡아 버린 제품 글자 ·
    /// 인식 오류. iOS 27 기기에서 제품 글자가 0개였을 때 어느 단계에서 빠지는지 보려고 둔다. 예전 파일에는 없다
    public var textLines: Int?
    public var textProductLines: Int?
    public var textNoPosition: Int?
    public var textErrors: Int?
    public var textLastError: String?

    // 가전 둘레 촘촘한 점. 예전 파일에는 없다
    /// 스캔 끝의 압축 복셀(m). 1cm보다 크면 가전 밖은 그만큼 성기다
    public var finalCompactionVoxel: Float?
    /// 저장한 점 중 가전 둘레(1cm) 점 수와 둘레 영역 수
    public var detailPoints: Int?
    public var detailRegions: Int?
    // 기기 안 물체 탐지. 예전 파일에는 없다
    /// 탐지기를 불러왔는지(앱에 모델 파일이 없으면 false)
    public var detectorLoaded: Bool?
    public var detectReads: Int?
    public var detectMs: LatencySummary?
    /// 찾은 수(집 물건 이름만)
    public var detectSightings: Int?

    // 모서리 번짐 지우기. 예전 파일에는 없다
    /// 가전 둘레에서 번짐으로 보고 덜어 낸 점 수(1cm로 합친 뒤)
    public var smearRemovedPoints: Int?
    /// 번짐 세기 시간(프레임당)과 센 칸 수
    public var smearVoteMs: LatencySummary?
    public var smearVoteCells: Int?

    public init() {}

    public mutating func reject(_ reason: FrameRejection) {
        rejections[reason.rawValue, default: 0] += 1
    }

    public func rejections(_ reason: FrameRejection) -> Int {
        rejections[reason.rawValue] ?? 0
    }

    public mutating func logTracking(_ state: TrackingSignal, at t: Double) {
        guard trackingEvents.last?.state != state else { return }
        if trackingEvents.count >= 300 { trackingEvents.removeFirst() }
        trackingEvents.append(TrackingEvent(t: t, state: state))
    }

    public mutating func logSignal(_ sample: SignalSample) {
        var timeline = signalTimeline ?? []
        if timeline.count >= 1200 { timeline.removeFirst() }
        timeline.append(sample)
        signalTimeline = timeline
    }

    public mutating func logGuidance(_ kind: GuidanceKind, at t: Double) {
        if guidanceEvents.count >= 300 { guidanceEvents.removeFirst() }
        guidanceEvents.append(GuidanceEvent(t: t, kind: kind))
    }

    /// 동시 깊이 수집이 실제로 이루어졌는지 한 줄 판정
    public var depthCaptureVerdict: String {
        if framesObserved == 0 { return "프레임을 받지 못함" }
        if framesWithDepth == 0 { return "RoomPlan 실행 중 sceneDepth 없음" }
        let pct = Double(framesWithDepth) / Double(framesObserved) * 100
        return String(format: "깊이 포함 프레임 %.0f%% (%d/%d)", pct, framesWithDepth, framesObserved)
    }
}
