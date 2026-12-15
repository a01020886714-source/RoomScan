import ARKit
import Foundation
import Observation
import RoomPlan

/// 단일 방 스캔 한 번의 수명 주기.
///
/// 핫패스: ARSession.currentFrame (100ms 틱, 메인) → 채택 판정(간격·추적·자세 변화·대기 작업 상한)
///        → FrameProcessor.process (@concurrent) → PointAccumulator (actor) → 메인에 카운트 반영
/// 곁가지: 1초에 한 번, 점 처리 작업이 밀려 있지 않을 때만 밝기·깊이를 복사해 TextReader(@concurrent)로 제품 글자를 읽는다.
///        한 번에 하나만, 바쁘면 건너뛴다(핫패스 우선).
/// ARSession의 delegate는 RoomPlan이 쓸 수 있으므로 앱은 설정하지 않고 폴링만 한다.
@Observable
final class ScanCaptureController {
    enum Phase: Equatable {
        case idle
        case running
        case interrupted(String)
        case finishing(String)
        case finished(UUID)
        case failed(String)
    }

    struct LiveStats: Equatable {
        var points = 0
        var elapsed: TimeInterval = 0
        var tracking: TrackingSignal = .initializing
        var pendingJobs = 0
        var diagnostics = CaptureDiagnostics()
    }

    // MARK: 관찰되는 상태 (UI)
    private(set) var phase: Phase = .idle
    private(set) var guidance: GuidanceKind = .start
    /// 경고 안내가 새로 표시될 때마다 증가 (햅틱 트리거)
    private(set) var warningCount = 0
    private(set) var stats = LiveStats()
    var extraSweepPrompt: ExtraSweepAdvice?

    // MARK: 세션
    @ObservationIgnored let arSession = ARSession()
    @ObservationIgnored let captureView: RoomCaptureView
    @ObservationIgnored private let presentationDelegate = SuppressPresentationDelegate()
    @ObservationIgnored private var sessionProxy: RoomSessionDelegateProxy?
    @ObservationIgnored private let store: ScanStore

    // MARK: 수집 상태 (관찰 안 함: 10Hz로 바뀌므로 stats로 2Hz만 내보낸다)
    @ObservationIgnored private let accumulator = PointAccumulator()
    @ObservationIgnored private var diag = CaptureDiagnostics()
    @ObservationIgnored private var engine = GuidanceEngine()
    @ObservationIgnored private var samplingTask: Task<Void, Never>?
    @ObservationIgnored private var startedAt: TimeInterval = 0
    @ObservationIgnored private var lastObservedTimestamp: TimeInterval = -1
    @ObservationIgnored private var lastAdoptionAttempt: TimeInterval = 0
    @ObservationIgnored private var lastAdoptedTransform: simd_float4x4?
    @ObservationIgnored private var currentTracking: TrackingSignal = .initializing
    @ObservationIgnored private var lastCoaching: CoachingSignal = .none
    @ObservationIgnored private var lastDepthRatio: Float?
    @ObservationIgnored private var lastDepthRatioTime: TimeInterval = 0
    @ObservationIgnored private var lastNearRatio: Float?
    @ObservationIgnored private var lastObservedTransform: simd_float4x4?
    @ObservationIgnored private var lastObservedTracking: TrackingSignal = .initializing
    @ObservationIgnored private var angularSpeed: Float?
    @ObservationIgnored private var angularSpeedRecorder = LatencyRecorder()
    @ObservationIgnored private var windowRotationMax: Float?
    @ObservationIgnored private var windowDepthValidMin: Float?
    @ObservationIgnored private var windowDepthNearMax: Float?
    @ObservationIgnored private var lastSignalLog: TimeInterval = 0
    @ObservationIgnored private var consecutiveNoDepth = 0
    @ObservationIgnored private var pendingJobs = 0
    @ObservationIgnored private var pointTotal = 0
    @ObservationIgnored private var pointCapReached = false
    @ObservationIgnored private var lastStatsPublish: TimeInterval = 0
    @ObservationIgnored private var lateDepthCheckDone = false
    @ObservationIgnored private var extraSweepOffered = false
    @ObservationIgnored private var latestLiveRoom: CapturedRoom?
    @ObservationIgnored private var roomEnd: (data: CapturedRoomData, error: RoomEndError?)?
    @ObservationIgnored private var endContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var processingLatency = LatencyRecorder()
    @ObservationIgnored private var frameAgeLatency = LatencyRecorder()
    @ObservationIgnored private var tickLatency = LatencyRecorder()
    @ObservationIgnored private var textSightings: [TextSighting] = []
    @ObservationIgnored private var textInFlight = false
    @ObservationIgnored private var lastTextAttempt: TimeInterval = 0
    @ObservationIgnored private var textReads = 0
    @ObservationIgnored private var textLatency = LatencyRecorder()
    @ObservationIgnored private var detections: [ObjectSighting] = []
    @ObservationIgnored private var detectInFlight = false
    /// 모델(62MB)은 스캔 시작 때 메인 밖에서 불러 둔다. 다 불러오기 전에는 탐지하지 않는다
    /// (실측: 처음 쓸 때 메인에서 불러 화면이 3.3초 멈췄다)
    @ObservationIgnored private var detectorReady = false
    @ObservationIgnored private var lastDetectAttempt: TimeInterval = 0
    @ObservationIgnored private var detectReads = 0
    @ObservationIgnored private var detectLatency = LatencyRecorder()
    /// 스캔 중 RoomPlan이 찾은 가전 둘레(점을 1cm로 남길 곳)
    @ObservationIgnored private var liveDetail: [DetailRegion] = []

    // MARK: 튜닝 값
    static let tickInterval: Duration = .milliseconds(100)
    static let adoptionInterval: TimeInterval = 0.3
    static let maxPendingJobs = 2
    static let minTranslation: Float = 0.03
    static let minRotationDegrees: Float = 3
    static let outputVoxel: Float = 0.02
    static let statsPublishInterval: TimeInterval = 0.5
    /// 제품 글자 읽기 간격과 한 스캔에서 모을 최대 개수
    static let textReadInterval: TimeInterval = 1.0
    static let maxTextSightings = 2000
    /// 물체 탐지 간격과 한 스캔에서 모을 최대 개수(글자 읽기와 0.5초 어긋나게 돌린다)
    static let detectInterval: TimeInterval = 1.0
    static let maxDetections = 2000
    /// 가전 둘레에서 모서리 번짐으로 보고 덜어 낸 점(확인용)
    static let smearFile = "smear-removed.ply"

    init(store: ScanStore) {
        self.store = store
        captureView = RoomCaptureView(frame: .zero, arSession: arSession)
        captureView.delegate = presentationDelegate
        let proxy = RoomSessionDelegateProxy { [weak self] event in self?.handle(event) }
        sessionProxy = proxy
        captureView.captureSession.delegate = proxy
    }

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - 시작 / 취소

    func start() {
        guard phase == .idle else { return }
        // 1) 앱이 구성한 하나의 ARWorldTrackingConfiguration에 sceneDepth를 켠다.
        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
            diag.appConfiguredSceneDepth = true
        }
        arSession.run(config)
        // 2) 같은 ARSession을 가진 RoomPlan 세션을 실행한다(코칭 유지).
        var roomConfig = RoomCaptureSession.Configuration()
        roomConfig.isCoachingEnabled = true
        captureView.captureSession.run(configuration: roomConfig)

        startedAt = uptime
        engine.begin(at: startedAt)
        guidance = .start
        diag.logGuidance(.start, at: 0)
        phase = .running
        startSampling()
        Task { [weak self] in
            let ready = await ObjectReader.load()
            self?.detectorReady = ready
        }
    }

    func cancel() {
        samplingTask?.cancel()
        samplingTask = nil
        if phase == .running {
            captureView.captureSession.stop(pauseARSession: true)
        }
        arSession.pause()
        if case .finishing = phase { return }
        phase = .idle
    }

    private func startSampling() {
        samplingTask?.cancel()
        samplingTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: Self.tickInterval)
            }
        }
    }

    // MARK: - 추가 훑기 / 완료

    func requestFinish() {
        switch phase {
        case .running:
            if !extraSweepOffered, let advice = engine.extraSweepAdvice(at: uptime) {
                extraSweepOffered = true
                diag.extraSweepOffered = advice
                extraSweepPrompt = advice
                return
            }
            Task { await finish() }
        case .interrupted:
            Task { await finish() }
        default:
            break
        }
    }

    func continueExtraSweep() {
        extraSweepPrompt = nil
        diag.extraSweepAccepted = true
        engine.beginExtraSweep(at: uptime)
    }

    func finishAnyway() {
        extraSweepPrompt = nil
        Task { await finish() }
    }

    // MARK: - 틱 (메인, 100ms)

    private func tick() {
        guard phase == .running else { return }
        let clock = ContinuousClock()
        let tickStart = clock.now
        defer { tickLatency.record(Self.milliseconds(clock.now - tickStart)) }

        let now = uptime
        let elapsed = now - startedAt
        if let frame = arSession.currentFrame, frame.timestamp != lastObservedTimestamp {
            // 회전 속도: 연속 관측 프레임의 카메라 전방 벡터 각도 / 시간.
            // 두 프레임 모두 추적 정상일 때만 잰다(초기화·재위치 추정 중 자세 튐 제외).
            let transform = frame.camera.transform
            let trackingNow = TrackingSignal(frame.camera.trackingState)
            let dt = frame.timestamp - lastObservedTimestamp
            if let last = lastObservedTransform, lastObservedTimestamp > 0, dt > 0, dt <= 0.5,
               trackingNow == .normal, lastObservedTracking == .normal {
                let speed = Self.rotationDegrees(from: last, to: transform) / Float(dt)
                angularSpeed = speed
                angularSpeedRecorder.record(Double(speed))
                windowRotationMax = max(windowRotationMax ?? 0, speed)
            } else {
                angularSpeed = nil
            }
            lastObservedTransform = transform
            lastObservedTracking = trackingNow
            lastObservedTimestamp = frame.timestamp
            diag.framesObserved += 1
            let tracking = TrackingSignal(frame.camera.trackingState)
            currentTracking = tracking
            diag.logTracking(tracking, at: elapsed)
            if let depthData = frame.sceneDepth {
                diag.framesWithDepth += 1
                consecutiveNoDepth = 0
                // 채택 여부와 무관하게 매 관측 프레임에서 깊이 품질을 잰다(가만히 있어도 안내 가능).
                if let q = FrameProcessor.measureQuality(depthData) {
                    lastDepthRatio = q.validRatio
                    lastNearRatio = q.tooNearRatio
                    lastDepthRatioTime = now
                    diag.lastDepthValidRatio = q.validRatio
                    windowDepthValidMin = min(windowDepthValidMin ?? 1, q.validRatio)
                    windowDepthNearMax = max(windowDepthNearMax ?? 0, q.tooNearRatio)
                }
            } else {
                diag.framesWithoutDepth += 1
                consecutiveNoDepth += 1
            }
            if diag.imageResolution == nil {
                let r = frame.camera.imageResolution
                diag.imageResolution = "\(Int(r.width))×\(Int(r.height))"
            }
            considerAdoption(frame, tracking: tracking, now: now)
            considerTextRead(frame, tracking: tracking, now: now, elapsed: elapsed)
            considerDetect(frame, tracking: tracking, now: now, elapsed: elapsed)
        }

        // RoomPlan 시작 후에도 깊이가 전혀 없으면 한 번 더 구성을 확인한다.
        if !lateDepthCheckDone, elapsed > 3, diag.framesObserved > 10, diag.framesWithDepth == 0 {
            lateDepthCheckDone = true
            inspectConfigurationAfterRoomPlanStart()
        }

        let ratio = now - lastDepthRatioTime < 1.5 ? lastDepthRatio : nil
        let fresh = now - lastDepthRatioTime < 1.5
        let input = GuidanceInput(time: now, tracking: currentTracking, coaching: lastCoaching,
                                  depthValidRatio: ratio, depthMissing: consecutiveNoDepth >= 5,
                                  depthTooNearRatio: fresh ? lastNearRatio : nil,
                                  angularSpeed: angularSpeed)
        if let kind = engine.update(input) {
            guidance = kind
            diag.logGuidance(kind, at: elapsed)
            if kind.isWarning { warningCount += 1 }
        }

        if now - lastSignalLog >= 0.5 {
            lastSignalLog = now
            diag.logSignal(SignalSample(t: elapsed, tracking: currentTracking, coaching: lastCoaching,
                                        rotationMax: windowRotationMax, depthValidMin: windowDepthValidMin,
                                        depthNearMax: windowDepthNearMax, depthMissing: input.depthMissing,
                                        guidance: guidance))
            windowRotationMax = nil
            windowDepthValidMin = nil
            windowDepthNearMax = nil
        }

        if now - lastStatsPublish >= Self.statsPublishInterval {
            lastStatsPublish = now
            publishStats(elapsed: elapsed)
        }
    }

    private func publishStats(elapsed: TimeInterval) {
        var d = diag
        d.processingMs = processingLatency.summary()
        d.frameAgeMs = frameAgeLatency.summary()
        d.mainTickMs = tickLatency.summary()
        d.angularSpeedDegPerSec = angularSpeedRecorder.summary()
        stats = LiveStats(points: pointTotal, elapsed: elapsed, tracking: currentTracking,
                          pendingJobs: pendingJobs, diagnostics: d)
    }

    private func considerAdoption(_ frame: ARFrame, tracking: TrackingSignal, now: TimeInterval) {
        guard now - lastAdoptionAttempt >= Self.adoptionInterval else { return }
        lastAdoptionAttempt = now

        guard tracking == .normal else { diag.reject(.tracking); return }
        guard let input = CapturedFrameInput(frame: frame) else { diag.reject(.noDepth); return }
        if let last = lastAdoptedTransform, !Self.movedEnough(from: last, to: input.cameraTransform) {
            diag.reject(.stationary)
            return
        }
        guard !pointCapReached else { diag.reject(.pointCap); return }
        guard pendingJobs < Self.maxPendingJobs else { diag.reject(.backpressure); return }

        pendingJobs += 1
        diag.maxPendingJobs = max(diag.maxPendingJobs, pendingJobs)
        diag.framesAdopted += 1
        frameAgeLatency.record((now - frame.timestamp) * 1000)
        lastAdoptedTransform = input.cameraTransform

        let accumulator = self.accumulator
        Task { [weak self] in
            let output = await FrameProcessor.process(input)
            var outcome: PointAccumulator.AddOutcome?
            if case .ok = output.status {
                // 카메라 위치도 넘겨 가전 둘레 모서리 번짐(다른 프레임이 뚫고 본 자리)을 센다
                outcome = await accumulator.add(output.points, origin: output.cameraPosition)
            }
            self?.completeJob(output, outcome: outcome)
        }
    }

    /// 제품 글자 읽기. 점 수집보다 뒤에 둔다: 점 처리 작업이 밀려 있으면 건너뛴다.
    private func considerTextRead(_ frame: ARFrame, tracking: TrackingSignal, now: TimeInterval, elapsed: TimeInterval) {
        guard !textInFlight, tracking == .normal, now - lastTextAttempt >= Self.textReadInterval,
              pendingJobs < Self.maxPendingJobs, textSightings.count < Self.maxTextSightings else { return }
        lastTextAttempt = now
        guard let input = TextFrameInput(frame: frame, time: elapsed) else { return }
        textInFlight = true
        Task { [weak self] in
            let output = await TextReader.read(input)
            self?.completeTextRead(output)
        }
    }

    private func completeTextRead(_ output: TextReader.Output) {
        textInFlight = false
        textReads += 1
        textLatency.record(output.ms)
        // 진단 패널에서 스캔 중에 바로 보이도록 단계별 수를 쌓는다
        diag.textReads = textReads
        diag.textLines = (diag.textLines ?? 0) + output.lines
        diag.textProductLines = (diag.textProductLines ?? 0) + output.productLines
        diag.textNoPosition = (diag.textNoPosition ?? 0) + output.noPosition
        if let error = output.error {
            diag.textErrors = (diag.textErrors ?? 0) + 1
            diag.textLastError = String(error.prefix(200))
        }
        textSightings.append(contentsOf: output.sightings.prefix(Self.maxTextSightings - textSightings.count))
    }

    /// 물체 탐지(기기 안 Core ML). 글자 읽기와 같은 조건이고, 글자 읽기가 돌고 있으면 다음 틱으로 미뤄
    /// 무거운 영상 작업이 한 번에 하나만 돌게 한다.
    private func considerDetect(_ frame: ARFrame, tracking: TrackingSignal, now: TimeInterval, elapsed: TimeInterval) {
        guard detectorReady, !detectInFlight, !textInFlight, tracking == .normal,
              now - lastDetectAttempt >= Self.detectInterval, now - lastTextAttempt >= Self.textReadInterval / 2,
              pendingJobs < Self.maxPendingJobs, detections.count < Self.maxDetections else { return }
        lastDetectAttempt = now
        guard let input = DetectFrameInput(frame: frame, time: elapsed) else { return }
        detectInFlight = true
        Task { [weak self] in
            let output = await ObjectReader.read(input)
            self?.completeDetect(output)
        }
    }

    private func completeDetect(_ output: ObjectReader.Output) {
        detectInFlight = false
        detectReads += 1
        detectLatency.record(output.ms)
        let kept = ObjectDetection.keepHousehold(output.sightings)
        detections.append(contentsOf: kept.prefix(Self.maxDetections - detections.count))
    }

    /// RoomPlan이 가전을 찾으면 그 둘레의 점은 압축해도 1cm로 남긴다(앞면 측정 정확도)
    private func updateLiveDetail(_ room: CapturedRoom) {
        let appliances = room.objects.filter { ApplianceFront.frontCategories.contains("\($0.category)") }
        let regions = appliances.map {
            DetailRegion(transform: $0.transform, size: $0.dimensions, margin: DetailRegion.defaultMargin)
        }
        guard regions != liveDetail else { return }
        liveDetail = regions
        let accumulator = self.accumulator
        Task { await accumulator.setDetail(regions) }
    }

    private func completeJob(_ output: FrameProcessingOutput, outcome: PointAccumulator.AddOutcome?) {
        pendingJobs -= 1
        processingLatency.record(output.processingMs)
        diag.depthResolution = output.depthSize
        switch output.status {
        case .ok:
            diag.framesProcessed += 1
        case .lowConfidence:
            diag.reject(.lowConfidence)
        case .unsupportedFormat(let detail):
            diag.reject(.format)
            if diag.depthResolution != nil { diag.depthResolution! += " (\(detail))" }
        }
        switch outcome {
        case .accepted(let total)?:
            pointTotal = total
            diag.rawPointsAccepted += output.points.count
        case .capReached(let total)?:
            pointTotal = total
            pointCapReached = true
            diag.pointCapReached = true
        case nil:
            break
        }
    }

    static func movedEnough(from a: simd_float4x4, to b: simd_float4x4) -> Bool {
        if simd_distance(a.translation, b.translation) >= minTranslation { return true }
        return rotationDegrees(from: a, to: b) >= minRotationDegrees
    }

    /// 두 카메라 자세의 전방(-z) 벡터 사이 각도(도)
    static func rotationDegrees(from a: simd_float4x4, to b: simd_float4x4) -> Float {
        let fa = simd_normalize(-SIMD3(a.columns.2.x, a.columns.2.y, a.columns.2.z))
        let fb = simd_normalize(-SIMD3(b.columns.2.x, b.columns.2.y, b.columns.2.z))
        return acos(min(1, max(-1, simd_dot(fa, fb)))) * 180 / .pi
    }

    static func milliseconds(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    // MARK: - RoomPlan 이벤트

    private func handle(_ event: RoomSessionEvent) {
        switch event {
        case .started:
            inspectConfigurationAfterRoomPlanStart()
        case .instruction(let signal):
            lastCoaching = signal
            diag.roomPlanInstructions[signal.rawValue, default: 0] += 1
        case .updated(let room):
            latestLiveRoom = room
            diag.roomPlanUpdates += 1
            updateLiveDetail(room)
        case .ended(let data, let error):
            roomEnd = (data, error)
            diag.roomPlanEndError = error.map { "\($0.code): \($0.message)" }
            if let c = endContinuation {
                endContinuation = nil
                c.resume()
            } else if phase == .running {
                // 사용자가 완료를 누르지 않았는데 끝남 = 추적 중단·과열 등
                samplingTask?.cancel()
                samplingTask = nil
                diag.interruptions += 1
                publishStats(elapsed: uptime - startedAt)
                phase = .interrupted(error?.message ?? "RoomPlan 세션이 예기치 않게 종료됐습니다.")
            }
        }
    }

    /// RoomPlan이 ARSession을 어떤 구성으로 돌리는지 기록하고, sceneDepth가 빠졌으면 깊이만 더한다.
    private func inspectConfigurationAfterRoomPlanStart() {
        diag.arSessionDelegateDescription = arSession.delegate.map { String(describing: type(of: $0)) } ?? "nil"
        guard let config = arSession.configuration else {
            diag.configurationAfterRoomPlanStart = "nil"
            return
        }
        diag.configurationAfterRoomPlanStart = Self.describe(config)
        guard let world = config as? ARWorldTrackingConfiguration else { return }
        let hasDepth = world.frameSemantics.contains(.sceneDepth)
        diag.sceneDepthInConfigAfterRoomPlanStart = hasDepth
        if !hasDepth, ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth),
           let copy = world.copy() as? ARWorldTrackingConfiguration {
            copy.frameSemantics.insert(.sceneDepth)
            arSession.run(copy) // 리셋 옵션 없이: 추적·앵커 유지
            diag.depthAugmentationApplied = true
            diag.configurationAfterRoomPlanStart = Self.describe(copy) + " (깊이 추가 재적용)"
        }
    }

    static func describe(_ config: ARConfiguration) -> String {
        var parts = [String(describing: type(of: config))]
        parts.append("sceneDepth=\(config.frameSemantics.contains(.sceneDepth) ? "on" : "off")")
        parts.append("smoothed=\(config.frameSemantics.contains(.smoothedSceneDepth) ? "on" : "off")")
        if let world = config as? ARWorldTrackingConfiguration {
            parts.append("reconstruction=\(world.sceneReconstruction.rawValue)")
            parts.append("planes=\(world.planeDetection.rawValue)")
        }
        let v = config.videoFormat
        parts.append("video=\(Int(v.imageResolution.width))×\(Int(v.imageResolution.height))@\(v.framesPerSecond)")
        return parts.joined(separator: " · ")
    }

    // MARK: - 완료 후처리 (메인을 막지 않음)

    private func finish() async {
        switch phase {
        case .running, .interrupted: break
        default: return
        }
        let clock = ContinuousClock()
        let postStart = clock.now
        phase = .finishing("프레임 수집을 마무리하는 중")
        samplingTask?.cancel()
        samplingTask = nil
        diag.durationSeconds = uptime - startedAt

        // 처리 중인 프레임을 최대 3초 기다린다.
        var waited = 0
        while pendingJobs > 0, waited < 60 {
            try? await Task.sleep(for: .milliseconds(50))
            waited += 1
        }

        if roomEnd == nil {
            phase = .finishing("RoomPlan 세션을 닫는 중")
            captureView.captureSession.stop(pauseARSession: false)
            await waitForRoomEnd(timeout: .seconds(15))
        }
        arSession.pause()

        phase = .finishing("구조 정리 · 포인트 다운샘플링 중")
        let accStats = await accumulator.stats()
        diag.compactions = accStats.compactions
        diag.pointCapReached = accStats.capReached
        diag.finalCompactionVoxel = accStats.currentCompactionVoxel
        diag.smearVoteMs = accStats.carveMs
        diag.smearVoteCells = accStats.voteCells
        // 최종 구조를 먼저 만들어 가전 둘레를 정한 뒤 점을 합친다(가전 둘레 1cm, 나머지 2cm)
        let buildOutcome = await Self.buildRoom(roomEnd?.data)

        var notes: [String] = []
        var room: CapturedRoom?
        switch buildOutcome {
        case .built(let r):
            room = r
        case .failed(let message):
            notes.append("RoomBuilder 실패: \(message)")
            if let live = latestLiveRoom {
                room = live
                notes.append("스캔 중 마지막으로 받은 실시간 구조를 사용했습니다.")
            }
        case .noData:
            if let live = latestLiveRoom {
                room = live
                notes.append("RoomPlan 종료 데이터가 없어 실시간 구조를 사용했습니다.")
            }
        }
        if let e = roomEnd?.error { notes.append("RoomPlan 종료 오류: \(e.message)") }
        if diag.pointCapReached { notes.append("포인트 상한에 도달해 이후 프레임은 버렸습니다.") }

        let structure = room.map(StructurePrimitive.primitives(from:)) ?? []
        let detail = DetailRegion.appliances(in: structure) + liveDetail
        let final = await accumulator.finalizeSplit(voxelSize: Self.outputVoxel, detail: detail)
        let points = final.points
        diag.smearRemovedPoints = final.removed.count
        diag.detailRegions = detail.count
        diag.detailPoints = await Self.countInside(points, detail)
        let hasStructure = !structure.isEmpty
        guard hasStructure || !points.isEmpty else {
            phase = .failed(diag.framesWithDepth == 0
                ? "구조와 깊이 포인트를 모두 얻지 못했습니다. 이 스캔에서 깊이 프레임이 오지 않았습니다."
                : "구조와 포인트를 모두 얻지 못했습니다. 밝은 곳에서 벽을 따라 천천히 다시 스캔해 주세요.")
            return
        }
        if !hasStructure { notes.append("RoomPlan 구조를 얻지 못해 포인트만 저장했습니다.") }
        if points.isEmpty { notes.append("깊이 포인트를 얻지 못해 구조만 저장했습니다.") }

        phase = .finishing("정렬 검증 · 물체 층 나누는 중")
        let analysis = await Self.analyze(points: points, structure: structure)

        phase = .finishing("로컬 패키지 저장 중")
        let exported = await Self.export(room)
        notes += exported.notes

        diag.processingMs = processingLatency.summary()
        diag.frameAgeMs = frameAgeLatency.summary()
        diag.mainTickMs = tickLatency.summary()
        diag.angularSpeedDegPerSec = angularSpeedRecorder.summary()
        let (objects, text) = await Self.measureObjects(analysis: analysis, structure: structure, sightings: textSightings,
                                                        detections: detections)
        diag.postProcessingSeconds = Self.milliseconds(clock.now - postStart) / 1000
        diag.textReads = textReads
        diag.textReadMs = textLatency.summary()
        diag.textSightingsRead = textSightings.count
        diag.textSightingsKept = text.count
        diag.detectorLoaded = detectorReady
        diag.detectReads = detectReads
        diag.detectMs = detectLatency.summary()
        diag.detectSightings = detections.count

        let outcome: ScanOutcome = hasStructure ? (points.isEmpty ? .structureOnly : .complete) : .pointsOnly
        var metadata = ScanMetadata(
            name: Self.defaultName(),
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            deviceModel: DeviceSupport.modelIdentifier,
            outcome: outcome,
            pointCount: analysis.points.count,
            voxelSize: Self.outputVoxel,
            structure: StructureSummary(structure),
            clusters: analysis.clusters,
            alignment: hasStructure && !points.isEmpty ? analysis.alignment : nil,
            diagnostics: diag,
            notes: notes)
        metadata.detailVoxelSize = detail.isEmpty ? nil : DetailRegion.detailVoxel
        var extraFiles = exported.extraFiles
        // 덜어 낸 번짐 점은 확인용으로 따로 남긴다(지운 게 맞았는지 같은 스캔으로 비교)
        if !final.removed.isEmpty { extraFiles[Self.smearFile] = PointCloudPLY.encode(final.removed) }
        // 프레임별 카메라 위치·가전 둘레 점: 번짐 기준을 실제 스캔으로 다시 맞춰 보는 데 쓴다(기기 안에만)
        if let replay = final.replay { extraFiles[SmearReplay.fileName] = replay }
        let contents = ScanPackageContents(metadata: metadata, points: analysis.points, structure: structure,
                                           capturedRoomJSON: exported.json, extraFiles: extraFiles,
                                           objects: ObjectLayerFile(floorHeight: analysis.floorHeight, objects: objects),
                                           textSightings: text, detections: detections)
        do {
            let saved = try await Self.save(contents, to: store)
            phase = .finished(saved.id)
        } catch {
            phase = .failed("저장하지 못했습니다: \(error.localizedDescription)")
        }
    }

    private func waitForRoomEnd(timeout: Duration) async {
        guard roomEnd == nil else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            endContinuation = c
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, let pending = self.endContinuation else { return }
                self.endContinuation = nil
                self.diag.roomPlanEndError = (self.diag.roomPlanEndError ?? "") + " RoomPlan 종료 대기 시간 초과"
                pending.resume()
            }
        }
    }

    enum BuildOutcome: Sendable {
        case built(CapturedRoom)
        case failed(String)
        case noData
    }

    @concurrent
    nonisolated static func countInside(_ points: [ScanPoint], _ regions: [DetailRegion]) async -> Int {
        guard !regions.isEmpty else { return 0 }
        return points.reduce(0) { n, p in regions.contains { $0.contains(p.position) } ? n + 1 : n }
    }

    @concurrent
    nonisolated static func buildRoom(_ data: CapturedRoomData?) async -> BuildOutcome {
        guard let data else { return .noData }
        do {
            let builder = RoomBuilder(options: [.beautifyObjects])
            return .built(try await builder.capturedRoom(from: data))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// 물체 층 나누기 → 가전 앞면·자리 깊이·장 입구 → 제품 글자 → 가전 후보. 점을 여러 번 훑으니 메인 밖에서
    @concurrent
    nonisolated static func measureObjects(analysis: AnalysisResult, structure: [StructurePrimitive],
                                           sightings: [TextSighting],
                                           detections: [ObjectSighting]) async -> ([LayeredObject], [TextSighting]) {
        let classified = ApplianceBay.annotate(
            ApplianceFront.annotate(
                CabinetFront.split(
                    ObjectLayering.classify(structure: structure, clusters: analysis.clusters, floorHeight: analysis.floorHeight),
                    points: analysis.points, structure: structure, floorHeight: analysis.floorHeight),
                points: analysis.points, floorHeight: analysis.floorHeight),
            points: analysis.points, structure: structure, floorHeight: analysis.floorHeight)
        // 가전·수납장 위에서 읽은 글자만 저장한다(다른 글자는 개인정보일 수 있다)
        let text = ProductText.keepOnAppliances(sightings, objects: classified)
        // 글자 → 물체 탐지 → 가전 후보(빌트인 오븐을 수납장으로 본 경우 등)
        let objects = ObjectEvidence.annotate(classified, text: text, detections: detections,
                                              points: analysis.points, structure: structure,
                                              floorHeight: analysis.floorHeight)
        return (objects, text)
    }

    @concurrent
    nonisolated static func analyze(points: [ScanPoint], structure: [StructurePrimitive]) async -> AnalysisResult {
        StructureAnalysis.analyze(points: points, structure: structure)
    }

    struct ExportedRoom: Sendable {
        var json: Data?
        var extraFiles: [String: Data] = [:]
        var notes: [String] = []
    }

    @concurrent
    nonisolated static func export(_ room: CapturedRoom?) async -> ExportedRoom {
        guard let room else { return ExportedRoom() }
        var result = ExportedRoom()
        do {
            result.json = try JSONEncoder().encode(room)
        } catch {
            result.notes.append("CapturedRoom JSON 인코딩 실패: \(error.localizedDescription)")
        }
        let tmp = FileManager.default.temporaryDirectory.appending(path: "room-\(UUID().uuidString).usdz")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try room.export(to: tmp, exportOptions: .parametric)
            result.extraFiles["room.usdz"] = try Data(contentsOf: tmp)
        } catch {
            result.notes.append("USDZ 내보내기 실패: \(error.localizedDescription)")
        }
        return result
    }

    @concurrent
    nonisolated static func save(_ contents: ScanPackageContents, to store: ScanStore) async throws -> ScanMetadata {
        try store.save(contents)
    }

    static func defaultName() -> String {
        Date.now.formatted(.dateTime.year().month().day().hour().minute()) + " 스캔"
    }
}
