import RoomPlan
import SwiftUI

struct RoomCaptureContainer: UIViewRepresentable {
    let captureView: RoomCaptureView

    func makeUIView(context: Context) -> RoomCaptureView { captureView }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

/// 스캔 화면 진입점. 컨트롤러(ARSession·RoomCaptureView 포함)는 화면이 처음 나타날 때 한 번만 만든다.
/// (init에서 만들면 부모가 다시 그려질 때마다 버려지는 세션 객체가 생긴다.)
/// 화면 이동은 부르는 쪽이 정한다: Room Scan 앱은 결과 화면으로, 하우스트윈 앱은 집 만들기로 간다.
struct ScanView: View {
    let store: ScanStore
    /// 저장을 마친 스캔 번호
    let onFinished: (UUID) -> Void
    /// 취소·버리기·저장 실패 후 돌아가기
    let onCancel: () -> Void
    @State private var controller: ScanCaptureController?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controller {
                ScanSessionView(controller: controller, onFinished: onFinished, onCancel: onCancel)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            if controller == nil { controller = ScanCaptureController(store: store) }
        }
    }
}

/// RoomCaptureView(RoomPlan 실시간 표면 미리보기·코칭) 위에
/// 한 줄 실시간 안내, 수집 상태, 완료 버튼을 얹는다.
private struct ScanSessionView: View {
    let controller: ScanCaptureController
    let onFinished: (UUID) -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            RoomCaptureContainer(captureView: controller.captureView)
                .ignoresSafeArea()

            ScanOverlay(model: controller, onCancel: cancel)
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            controller.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            controller.cancel()
        }
        .onChange(of: controller.phase) { _, phase in
            if case .finished(let id) = phase { onFinished(id) }
        }
        .sensoryFeedback(.warning, trigger: controller.warningCount)
        .alert(controller.extraSweepPrompt?.title ?? "",
               isPresented: Binding(get: { controller.extraSweepPrompt != nil },
                                    set: { if !$0 { controller.extraSweepPrompt = nil } }),
               presenting: controller.extraSweepPrompt) { _ in
            Button("추가로 훑기") { controller.continueExtraSweep() }
            Button("그대로 완료") { controller.finishAnyway() }
        } message: { advice in
            Text(advice.message)
        }
    }

    private func cancel() {
        controller.cancel()
        onCancel()
    }
}

/// 스캔 화면 위 안내·버튼이 읽는 상태. 실제 수집(ScanCaptureController)과
/// 개발용 화면 미리보기가 같은 화면을 그리도록 나눠 둔다.
protocol ScanLiveModel: AnyObject, Observable {
    var phase: ScanCaptureController.Phase { get }
    var guidance: GuidanceKind { get }
    var stats: ScanCaptureController.LiveStats { get }
    func requestFinish()
}

extension ScanCaptureController: ScanLiveModel {}

extension EnvironmentValues {
    /// 안내·버튼 칸을 반투명 대신 불투명하게 그린다(시연 영상을 크로마키로 합성할 때 배경색이 비치지 않게).
    @Entry var scanOverlayOpaque = false
}

/// 카메라 화면 위에 얹는 한 줄 안내, 수집 상태, 완료 버튼, 단계 카드.
struct ScanOverlay<Model: ScanLiveModel>: View {
    let model: Model
    let onCancel: () -> Void
    let opaque: Bool
    @State private var showDiagnostics: Bool

    init(model: Model, showDiagnostics: Bool = false, opaque: Bool = false, onCancel: @escaping () -> Void) {
        self.model = model
        self.onCancel = onCancel
        self.opaque = opaque
        _showDiagnostics = State(initialValue: showDiagnostics)
    }

    var body: some View {
        ZStack {
            VStack(spacing: 12) {
                GuidanceBanner(model: model)
                Spacer()
                if showDiagnostics { DiagnosticsPanel(model: model) }
                ScanControls(model: model, showDiagnostics: $showDiagnostics, onCancel: onCancel)
            }
            .padding()

            PhaseOverlay(model: model, onDiscard: onCancel)
        }
        .environment(\.scanOverlayOpaque, opaque)
    }
}

/// 실시간 한 줄 안내. guidance만 읽으므로 이 뷰만 다시 그려진다.
private struct GuidanceBanner<Model: ScanLiveModel>: View {
    let model: Model
    @Environment(\.scanOverlayOpaque) private var opaque

    var body: some View {
        let kind = model.guidance
        Label(kind.message, systemImage: kind.systemImage)
            .font(.headline)
            .multilineTextAlignment(.leading)
            .foregroundStyle(kind.isWarning ? Color.black : Color.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(kind.isWarning ? AnyShapeStyle(Color.yellow)
                        : opaque ? AnyShapeStyle(Color(white: 0.2)) : AnyShapeStyle(.ultraThinMaterial.opacity(0.9)),
                        in: RoundedRectangle(cornerRadius: 14))
            .environment(\.colorScheme, .dark)
            .contentTransition(.opacity)
            .animation(.easeInOut(duration: 0.25), value: kind)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct ScanControls<Model: ScanLiveModel>: View {
    let model: Model
    @Environment(\.scanOverlayOpaque) private var opaque
    @Binding var showDiagnostics: Bool
    let onCancel: () -> Void

    var body: some View {
        let stats = model.stats
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Label(Self.compact(stats.points), systemImage: "circle.grid.3x3.fill")
                Label(Self.time(stats.elapsed), systemImage: "timer")
                Spacer()
                Button {
                    showDiagnostics.toggle()
                } label: {
                    Image(systemName: showDiagnostics ? "stethoscope.circle.fill" : "stethoscope.circle")
                        .font(.title2)
                }
                .accessibilityLabel("진단 보기")
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.white)

            HStack(spacing: 12) {
                Button("취소", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                    .tint(.white)
                Button(action: model.requestFinish) {
                    Text("완료").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.phase != .running)
            }
        }
        .padding(14)
        .background(opaque ? Color(white: 0.1) : .black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
    }

    static func compact(_ n: Int) -> String {
        n >= 10_000 ? String(format: "포인트 %.1f만", Double(n) / 10_000) : "포인트 \(n)"
    }

    static func time(_ t: TimeInterval) -> String {
        String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }
}

/// 공유 ARSession 동시 수집 진단 (2Hz 갱신)
private struct DiagnosticsPanel<Model: ScanLiveModel>: View {
    let model: Model
    @Environment(\.scanOverlayOpaque) private var opaque

    var body: some View {
        let s = model.stats
        let d = s.diagnostics
        VStack(alignment: .leading, spacing: 3) {
            Text("추적 \(s.tracking.rawValue) · 대기 작업 \(s.pendingJobs)/\(ScanCaptureController.maxPendingJobs)")
            Text("관측 \(d.framesObserved) · 깊이 有 \(d.framesWithDepth) / 無 \(d.framesWithoutDepth)")
            Text("채택 \(d.framesAdopted) · 처리 \(d.framesProcessed) · 유효깊이 \(d.lastDepthValidRatio.map { String(format: "%.0f%%", $0 * 100) } ?? "-")")
            Text("거부 " + FrameRejection.allCases.compactMap { r in
                let n = d.rejections(r); return n > 0 ? "\(r.rawValue) \(n)" : nil
            }.joined(separator: " · "))
            Text("구성 \(d.configurationAfterRoomPlanStart ?? "확인 전")")
            if d.depthAugmentationApplied { Text("RoomPlan 구성에 sceneDepth 재적용함") }
            Text("깊이 \(d.depthResolution ?? "-") · 영상 \(d.imageResolution ?? "-")")
            if let n = d.textReads {
                Text("글자 \(n)회 · 줄 \(d.textLines ?? 0) · 제품 \(d.textProductLines ?? 0) · 위치X \(d.textNoPosition ?? 0)"
                     + (d.textErrors.map { " · 오류 \($0)" } ?? ""))
            }
            if let p = d.processingMs { Text("처리 \(p.compact)") }
            if let t = d.mainTickMs { Text("메인 틱 p95 \(String(format: "%.2f", t.p95))ms") }
            if let a = d.angularSpeedDegPerSec { Text(String(format: "회전 p50 %.0f · p95 %.0f · max %.0f °/s", a.p50, a.p95, a.max)) }
        }
        .font(.caption2.monospaced())
        .foregroundStyle(.green)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(opaque ? Color(white: 0.05) : .black.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct PhaseOverlay<Model: ScanLiveModel>: View {
    let model: Model
    @Environment(\.scanOverlayOpaque) private var opaque
    let onDiscard: () -> Void

    var body: some View {
        switch model.phase {
        case .finishing(let step):
            card {
                ProgressView().controlSize(.large).tint(.white)
                Text(step).font(.headline)
                Text("화면은 계속 반응합니다. 잠시 기다려 주세요.").font(.footnote).foregroundStyle(.secondary)
            }
        case .interrupted(let reason):
            card {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.yellow)
                Text("스캔이 중단됐습니다").font(.headline)
                Text(reason).font(.subheadline).multilineTextAlignment(.center)
                Text("지금까지 모은 구조와 포인트로 저장할 수 있습니다.").font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button("버리기", role: .destructive, action: onDiscard).buttonStyle(.bordered)
                    Button("지금까지 저장", action: model.requestFinish).buttonStyle(.borderedProminent)
                }
            }
        case .failed(let message):
            card {
                Image(systemName: "xmark.octagon.fill").font(.largeTitle).foregroundStyle(.red)
                Text("스캔을 저장하지 못했습니다").font(.headline)
                Text(message).font(.subheadline).multilineTextAlignment(.center)
                Button("돌아가기", action: onDiscard).buttonStyle(.borderedProminent)
            }
        default:
            EmptyView()
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            (opaque ? Color.clear : Color.black.opacity(0.55)).ignoresSafeArea()
            VStack(spacing: 12, content: content)
                .padding(24)
                .frame(maxWidth: 340)
                .background(opaque ? AnyShapeStyle(Color(white: 0.16)) : AnyShapeStyle(.regularMaterial),
                            in: RoundedRectangle(cornerRadius: 20))
                .environment(\.colorScheme, .dark)
        }
    }
}
