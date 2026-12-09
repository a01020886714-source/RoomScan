import Testing
@testable import RoomScanCore

@Suite("실시간 촬영 안내")
struct GuidanceTests {
    /// 엔진이 한 번이라도 해당 안내를 표시했는지 (변경 이력 대신 현재·횟수로 판단하기 어려워 재생으로 확인)
    static func shown(in e: GuidanceEngine, includes kind: GuidanceKind) -> Bool {
        e.current == kind || e.shownKinds.contains(kind)
    }

    /// dt 간격으로 같은 입력을 반복하고 표시된 안내를 시간순으로 돌려준다.
    func run(_ engine: inout GuidanceEngine, from t0: Double, to t1: Double, dt: Double = 0.1,
             _ make: (Double) -> GuidanceInput) -> [GuidanceKind] {
        var shown: [GuidanceKind] = []
        var t = t0
        while t <= t1 + 1e-9 {
            if let k = engine.update(make(t)) { shown.append(k) }
            t += dt
        }
        return shown
    }

    @Test("시작 시 시작 안내를 보이고, 정상 추적이 이어지면 다음 벽 이동 안내로 바뀐다")
    func startThenContinue() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        #expect(e.current == .start)
        #expect(e.current?.message == "벽 한쪽에서 시작해 방 둘레를 천천히 훑어 주세요")
        let shown = run(&e, from: 0, to: 6) { GuidanceInput(time: $0, tracking: $0 < 1 ? .initializing : .normal, coaching: .normal, depthValidRatio: 0.8) }
        #expect(shown == [.continueSweep])
        #expect(e.current?.message == "방금 본 벽이 화면에 조금 남도록 다음 벽으로 이동하세요")
    }

    @Test("빠른 움직임 → '폰을 천천히 돌려 주세요'")
    func fastMotion() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 6) { GuidanceInput(time: $0, tracking: .normal) }
        let shown = run(&e, from: 6.1, to: 8) { GuidanceInput(time: $0, tracking: .excessiveMotion) }
        #expect(shown == [.moveSlower])
        #expect(e.current?.message == "폰을 천천히 돌려 주세요")
    }

    @Test("RoomPlan slowDown 코칭도 같은 안내")
    func coachingSlowDown() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 6) { GuidanceInput(time: $0, tracking: .normal) }
        let shown = run(&e, from: 6.1, to: 8) { GuidanceInput(time: $0, tracking: .normal, coaching: .slowDown) }
        #expect(shown == [.moveSlower])
    }

    @Test("추적 저하(재위치 추정) → '방금 본 벽을 다시 비춰 주세요'")
    func trackingLost() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 6) { GuidanceInput(time: $0, tracking: .normal) }
        let shown = run(&e, from: 6.1, to: 8) { GuidanceInput(time: $0, tracking: .relocalizing) }
        #expect(shown == [.trackingLost])
        #expect(e.current?.message == "방금 본 벽을 다시 비춰 주세요")
    }

    @Test("깊이 신호가 약하면 → '한 걸음 가까이 가서 다시 비춰 주세요'")
    func weakDepth() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 6) { GuidanceInput(time: $0, tracking: .normal, depthValidRatio: 0.8) }
        let shown = run(&e, from: 6.1, to: 8) { GuidanceInput(time: $0, tracking: .normal, depthValidRatio: 0.1) }
        #expect(shown == [.moveCloser])
        #expect(e.current?.message == "한 걸음 가까이 가서 다시 비춰 주세요")
    }

    @Test("짧은 신호 변화(온셋보다 짧음)는 무시한다")
    func ignoresBlips() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 6) { GuidanceInput(time: $0, tracking: .normal) }
        let shown = run(&e, from: 6.1, to: 10) { t in
            // 1초마다 0.3초씩만 빠른 움직임
            let blip = (t.truncatingRemainder(dividingBy: 1.0)) < 0.3
            return GuidanceInput(time: t, tracking: blip ? .excessiveMotion : .normal)
        }
        #expect(shown.isEmpty)
        #expect(e.current == .continueSweep)
    }

    @Test("경고는 팁보다 우선하고, 경고가 사라져도 최소 표시 시간 동안 유지한다")
    func priorityAndDwell() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 6) { GuidanceInput(time: $0, tracking: .normal) }
        // 1초간 빠른 움직임 → 경고 표시
        _ = run(&e, from: 6.1, to: 7.0) { GuidanceInput(time: $0, tracking: .excessiveMotion) }
        #expect(e.current == .moveSlower)
        let shownAt = e.currentSince
        // 정상으로 돌아와도 바로 바뀌지 않는다
        var switchedAt: Double?
        var t = 7.1
        while t < 12 {
            if e.update(GuidanceInput(time: t, tracking: .normal)) != nil, switchedAt == nil { switchedAt = t }
            t += 0.1
        }
        #expect(e.current == .continueSweep)
        #expect(try! #require(switchedAt) - shownAt >= 2.0 - 1e-6)
    }

    @Test("높은 우선순위 경고는 최소 표시 시간과 무관하게 교체한다")
    func preemption() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 6) { GuidanceInput(time: $0, tracking: .normal) }
        _ = run(&e, from: 6.1, to: 7.0) { GuidanceInput(time: $0, tracking: .normal, depthValidRatio: 0.1) }
        #expect(e.current == .moveCloser)
        let shown = run(&e, from: 7.1, to: 8.0) { GuidanceInput(time: $0, tracking: .relocalizing) }
        #expect(shown == [.trackingLost])
    }

    @Test("신호가 계속 같으면 같은 안내를 다시 내보내지 않는다")
    func noRepeat() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 6) { GuidanceInput(time: $0, tracking: .normal) }
        let shown = run(&e, from: 6.1, to: 30) { GuidanceInput(time: $0, tracking: .excessiveMotion) }
        #expect(shown == [.moveSlower])
    }

    @Test("완료 직전 추적 손실이 계속되면 추가 훑기를 권한다")
    func extraSweepTracking() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 20) { t in GuidanceInput(time: t, tracking: t > 14 ? .relocalizing : .normal) }
        #expect(e.extraSweepAdvice(at: 20) == .trackingUnstable)
    }

    @Test("완료 직전 깊이 부족이 계속되면 추가 훑기를 권한다")
    func extraSweepDepth() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 20) { t in GuidanceInput(time: t, tracking: .normal, depthValidRatio: t > 12 ? 0.1 : 0.9) }
        #expect(e.extraSweepAdvice(at: 20) == .depthWeak)
    }

    @Test("정상 스캔이면 추가 훑기를 권하지 않고, 추가 훑기 중엔 전용 안내를 보인다")
    func noExtraSweepWhenHealthy() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        _ = run(&e, from: 0, to: 20) { GuidanceInput(time: $0, tracking: .normal, depthValidRatio: 0.9) }
        #expect(e.extraSweepAdvice(at: 20) == nil)
        e.beginExtraSweep(at: 20)
        let shown = run(&e, from: 20.1, to: 24) { GuidanceInput(time: $0, tracking: .normal, depthValidRatio: 0.9) }
        #expect(shown.first == .extraSweep)
    }

    @Test("초기화 중 추적 불가는 '추적 손실'로 단정하지 않는다")
    func initializingIsNotLost() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        let shown = run(&e, from: 0, to: 3) { GuidanceInput(time: $0, tracking: .unavailable) }
        #expect(!shown.contains(.trackingLost))
        #expect(e.current == .start)
    }
}

@Suite("측정 신호 기반 안내")
struct MeasuredSignalGuidanceTests {
    func settle(_ e: inout GuidanceEngine) {
        var t = 0.0
        while t <= 6 { e.update(GuidanceInput(time: t, tracking: .normal, depthValidRatio: 0.9)); t += 0.1 }
    }

    @Test("ARKit이 추적 정상이어도 측정 회전 속도가 빠르면 '폰을 천천히 돌려 주세요'")
    func fastRotationMeasured() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        settle(&e)
        var t = 6.1
        while t <= 8 { e.update(GuidanceInput(time: t, tracking: .normal, depthValidRatio: 0.9, angularSpeed: 180)); t += 0.1 }
        #expect(e.current == .moveSlower)
    }

    @Test("0.3초 동안 휙 돌린 동작(130°/s)도 잡는다 — 실측 최대 138°/s, 지속 < 0.6초")
    func briefWhip() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        settle(&e)
        var t = 6.1
        while t <= 9 {
            let whip = t >= 6.5 && t < 6.8
            e.update(GuidanceInput(time: t, tracking: .normal, depthValidRatio: 0.9, angularSpeed: whip ? 130 : 30))
            t += 0.1
        }
        #expect(e.changeCount >= 3) // start → continueSweep → moveSlower …
        #expect(GuidanceTests.shown(in: e, includes: .moveSlower))
    }

    @Test("한 번 튄 측정값은 무시한다")
    func singleSpike() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        settle(&e)
        var t = 6.1
        var kinds: [GuidanceKind] = []
        while t <= 10 {
            let spike = abs(t - 7.0) < 0.05
            if let k = e.update(GuidanceInput(time: t, tracking: .normal, depthValidRatio: 0.9, angularSpeed: spike ? 150 : 30)) { kinds.append(k) }
            t += 0.1
        }
        #expect(kinds.isEmpty)
    }

    @Test("실측 '휙'(86–94°/s)이 0.2초 이어지면 잡고, 실측 평소 상위값(75°/s)은 무시한다")
    func measuredBoundary() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        settle(&e)
        var t = 6.1
        while t <= 9 {
            let whip = t >= 6.5 && t < 6.7
            e.update(GuidanceInput(time: t, tracking: .normal, depthValidRatio: 0.9, angularSpeed: whip ? 88 : 30))
            t += 0.1
        }
        #expect(e.shownKinds.contains(.moveSlower))

        var f = GuidanceEngine()
        f.begin(at: 0)
        settle(&f)
        t = 6.1
        while t <= 12 { f.update(GuidanceInput(time: t, tracking: .normal, depthValidRatio: 0.9, angularSpeed: 75)); t += 0.1 }
        #expect(!f.shownKinds.contains(.moveSlower))
    }

    @Test("추적이 정상이 아닐 때의 회전 속도는 무시한다 (초기화 중 자세 튐)")
    func ignoresRotationWhileNotNormal() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        var t = 0.0
        while t <= 1.0 {
            // 실측: 초기화 중 553°/s
            e.update(GuidanceInput(time: t, tracking: .initializing, angularSpeed: 553)); t += 0.1
        }
        #expect(!e.shownKinds.contains(.moveSlower))

        var f = GuidanceEngine()
        f.begin(at: 0)
        settle(&f)
        t = 6.1
        while t <= 8 { f.update(GuidanceInput(time: t, tracking: .relocalizing, angularSpeed: 300)); t += 0.1 }
        #expect(!f.shownKinds.contains(.moveSlower))
        #expect(f.current == .trackingLost)
    }

    @Test("보통 속도 회전은 안내를 바꾸지 않는다")
    func normalRotation() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        settle(&e)
        var t = 6.1
        while t <= 10 { e.update(GuidanceInput(time: t, tracking: .normal, depthValidRatio: 0.9, angularSpeed: 45)); t += 0.1 }
        #expect(e.current == .continueSweep)
    }

    @Test("깊이가 약하고 대부분 너무 가까우면 '물러나기', 아니면 '가까이'")
    func nearVsFar() {
        var e = GuidanceEngine()
        e.begin(at: 0)
        settle(&e)
        var t = 6.1
        while t <= 8 { e.update(GuidanceInput(time: t, tracking: .normal, depthValidRatio: 0.05, depthTooNearRatio: 0.9)); t += 0.1 }
        #expect(e.current == .moveBack)

        var f = GuidanceEngine()
        f.begin(at: 0)
        settle(&f)
        t = 6.1
        while t <= 8 { f.update(GuidanceInput(time: t, tracking: .normal, depthValidRatio: 0.1, depthTooNearRatio: 0.0)); t += 0.1 }
        #expect(f.current == .moveCloser)
    }
}
