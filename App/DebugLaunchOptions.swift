#if DEBUG
import Foundation
import Observation
import RoomPlan
import SwiftUI
import Vision

/// 디버그 전용 실행 인자 (시뮬레이터에서 결과 화면·저장·다시 열기를 확인하기 위함)
/// - `-RoomScanSeedSynthetic YES` : 합성 테스트 방을 '테스트 데이터'로 표시해 저장 (이미 있으면 재사용)
/// - `-RoomScanOpenLatest YES`    : 실행 직후 가장 최근 스캔 결과 화면을 연다
/// - `-RoomScanOpenScan <UUID>`  : 실행 직후 그 스캔 결과 화면을 연다
/// - `-RoomScanShowTemporary YES`: 결과 화면에서 임시 물체를 켠 채로 연다
/// - `-RoomScanDisplayMode 구조`   : 결과 화면 첫 보기 모드 (통합/구조/포인트)
/// - `-RoomScanScanPreview YES`   : 카메라·LiDAR 없이 스캔 화면(안내·버튼)만 띄운다. 시뮬레이터에서도 '스캔 시작'이 눌린다
///   - `-RoomScanStartScan YES`         : 실행 직후 '스캔 시작'을 누른 것처럼 스캔 화면을 연다
///   - `-RoomScanPreviewGuidance moveSlower` : 안내 한 줄을 고정한다(없으면 실제 스캔 순서대로 바뀜)
///   - `-RoomScanPreviewPhase finishing` : running/finishing/interrupted/failed 중 단계 카드
///   - `-RoomScanPreviewDiagnostics YES` : 진단 칸을 펼친 채로 연다
///   - `-RoomScanPreviewAutoFinish 40`   : 40초 뒤 '완료'를 누른 것처럼 정리 단계로 넘어간다(손대지 않고 녹화)
///   - `-RoomScanPreviewResult <UUID>`   : 정리가 끝나면 열 결과 화면. `synthetic`이면 합성 테스트 방(없으면 가장 최근 스캔)
///   - `-RoomScanPreviewBackdrop green`  : 카메라 자리를 크로마키 초록(또는 black)으로 비우고 안내·버튼 칸을 불투명하게 그린다(영상 합성용)
///   - `-RoomScanPreviewOpaque YES`      : 배경과 상관없이 안내·버튼 칸을 불투명하게 그린다
enum DebugLaunchOptions {
    static var scanPreview: Bool { UserDefaults.standard.bool(forKey: "RoomScanScanPreview") }
    static var previewDiagnostics: Bool { UserDefaults.standard.bool(forKey: "RoomScanPreviewDiagnostics") }
    static var previewGuidance: GuidanceKind? {
        UserDefaults.standard.string(forKey: "RoomScanPreviewGuidance").flatMap(GuidanceKind.init(rawValue:))
    }
    static var previewAutoFinish: TimeInterval? {
        let t = UserDefaults.standard.double(forKey: "RoomScanPreviewAutoFinish")
        return t > 0 ? t : nil
    }
    /// 미리보기 정리가 끝나면 열 결과 화면
    static func previewResult(in scans: [ScanMetadata]) -> UUID? {
        switch UserDefaults.standard.string(forKey: "RoomScanPreviewResult") {
        case "synthetic": scans.first(where: \.isSynthetic)?.id ?? scans.first?.id
        case let value?: UUID(uuidString: value) ?? scans.first?.id
        case nil: scans.first?.id
        }
    }
    /// 크로마키 배경이면 반투명 칸에 배경색이 비치므로 불투명하게 그린다
    static var previewOpaque: Bool {
        UserDefaults.standard.bool(forKey: "RoomScanPreviewOpaque") || previewBackdrop == "green"
    }
    static var previewBackdrop: String? { UserDefaults.standard.string(forKey: "RoomScanPreviewBackdrop") }
    static var previewPhase: ScanCaptureController.Phase {
        switch UserDefaults.standard.string(forKey: "RoomScanPreviewPhase") {
        case "finishing": .finishing(PreviewScanModel.finishingSteps[2])
        case "interrupted": .interrupted("추적이 끊겨 RoomPlan 세션이 멈췄습니다.")
        case "failed": .failed("저장 공간이 부족합니다.")
        default: .running
        }
    }

    static var showTemporaryInitially: Bool { UserDefaults.standard.bool(forKey: "RoomScanShowTemporary") }
    /// `-RoomScanShowSpace YES`: 결과 화면을 열 때 벽 앞 빈 공간 시트를 바로 띄운다(시뮬레이터 화면 확인용)
    static var showSpaceInitially: Bool { UserDefaults.standard.bool(forKey: "RoomScanShowSpace") }
    /// `-RoomScanShowObjects YES`: 결과 화면을 열 때 물체 층 목록을 바로 띄운다(시뮬레이터 화면 확인용)
    static var showObjectsInitially: Bool { UserDefaults.standard.bool(forKey: "RoomScanShowObjects") }
    /// `-RoomScanShowInfo YES`: 결과 화면을 열 때 스캔 정보 시트를 바로 띄운다(시뮬레이터 화면 확인용)
    static var showInfoInitially: Bool { UserDefaults.standard.bool(forKey: "RoomScanShowInfo") }

    static var initialDisplayMode: DisplayMode {
        UserDefaults.standard.string(forKey: "RoomScanDisplayMode").flatMap(DisplayMode.init(rawValue:)) ?? .combined
    }

    static func apply(library: ScanLibrary, router: AppRouter) async {
        let defaults = UserDefaults.standard
        print("[RoomScan] debug launch seed=\(defaults.bool(forKey: "RoomScanSeedSynthetic")) openLatest=\(defaults.bool(forKey: "RoomScanOpenLatest"))")
        if defaults.bool(forKey: "RoomScanSeedSynthetic") {
            await seedSynthetic(library.store)
        }
        if defaults.bool(forKey: "RoomScanTextProbe") {
            await textProbe()
        }
        if let probe = defaults.string(forKey: "RoomScanExportProbe").flatMap(UUID.init(uuidString:)) {
            await exportProbe(probe, store: library.store)
        }
        await library.reload()
        if scanPreview, defaults.bool(forKey: "RoomScanStartScan") {
            router.startScan()
        } else if let id = defaults.string(forKey: "RoomScanOpenScan").flatMap(UUID.init(uuidString:)),
           library.scans.contains(where: { $0.id == id }) {
            router.showResult(id)
        } else if defaults.bool(forKey: "RoomScanOpenLatest"), let latest = library.scans.first {
            router.showResult(latest.id)
        }
    }

    /// `-RoomScanTextProbe YES`: 글자 그림을 만들어 여러 방식으로 읽고 Documents/TextProbe/log.txt에 남긴다.
    /// iOS 27 기기에서 제품 글자를 하나도 못 읽은 원인 확인용(시뮬레이터 iOS 27에서도 돈다)
    @concurrent
    nonisolated static func textProbe() async {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let out = docs.appending(path: "TextProbe")
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        var log: [String] = ["iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        let size = CGSize(width: 1920, height: 1440)
        let image = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            ("LG DIOS M871GBB" as NSString).draw(at: CGPoint(x: 200, y: 500),
                                                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 120), .foregroundColor: UIColor.black])
            ("삼성 비스포크 RF85C9" as NSString).draw(at: CGPoint(x: 200, y: 800),
                                                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 100), .foregroundColor: UIColor.black])
        }
        guard let cg = image.cgImage else { log.append("그림 실패"); return }
        // 앱과 같은 밝기 버퍼(OneComponent8)
        var gray: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, cg.width, cg.height, kCVPixelFormatType_OneComponent8, attrs, &gray)
        if let gray {
            CVPixelBufferLockBaseAddress(gray, [])
            let ctx = CGContext(data: CVPixelBufferGetBaseAddress(gray), width: cg.width, height: cg.height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(gray), space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)
            ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            CVPixelBufferUnlockBaseAddress(gray, [])
        }
        func legacy(_ name: String, languages: [String]?, handler: VNImageRequestHandler) {
            let r = VNRecognizeTextRequest()
            r.recognitionLevel = .accurate
            r.usesLanguageCorrection = false
            if let languages { r.recognitionLanguages = languages }
            r.minimumTextHeight = 0.01
            do {
                try handler.perform([r])
                let lines = (r.results ?? []).compactMap { $0.topCandidates(1).first.map { "\($0.string)(\(String(format: "%.2f", $0.confidence)))" } }
                log.append("\(name): \(lines.count)줄 \(lines)")
            } catch {
                log.append("\(name): 오류 \(error)")
            }
        }
        if let gray {
            legacy("옛 방식·밝기 버퍼·ko+en(앱과 같음)", languages: ["ko-KR", "en-US"],
                   handler: VNImageRequestHandler(cvPixelBuffer: gray, orientation: .up, options: [:]))
            legacy("옛 방식·밝기 버퍼·en", languages: ["en-US"],
                   handler: VNImageRequestHandler(cvPixelBuffer: gray, orientation: .up, options: [:]))
            legacy("옛 방식·밝기 버퍼·기본 언어", languages: nil,
                   handler: VNImageRequestHandler(cvPixelBuffer: gray, orientation: .up, options: [:]))
        }
        legacy("옛 방식·컬러 그림·ko+en", languages: ["ko-KR", "en-US"], handler: VNImageRequestHandler(cgImage: cg, options: [:]))
        do {
            let langs = try VNRecognizeTextRequest().supportedRecognitionLanguages()
            log.append("옛 방식 지원 언어: \(langs.count)개, ko-KR \(langs.contains("ko-KR"))")
        } catch { log.append("옛 방식 지원 언어 오류: \(error)") }
        if #available(iOS 18.0, *) {
            for (name, langs) in [("새 방식·ko+en", [Locale.Language(identifier: "ko-KR"), Locale.Language(identifier: "en-US")]),
                                  ("새 방식·기본 언어", [])] {
                var req = RecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = false
                if !langs.isEmpty { req.recognitionLanguages = langs }
                req.minimumTextHeightFraction = 0.01
                do {
                    guard let gray else { continue }
                    let obs = try await req.perform(on: gray, orientation: .up)
                    log.append("\(name)·밝기 버퍼: \(obs.count)줄 \(obs.compactMap { $0.topCandidates(1).first?.string })")
                } catch { log.append("\(name)·밝기 버퍼: 오류 \(error)") }
            }
        }
        try? log.joined(separator: "\n").write(to: out.appending(path: "log.txt"), atomically: true, encoding: .utf8)
    }

    /// `-RoomScanExportProbe <UUID>`: 저장된 room.json(CapturedRoom)을 여러 방식으로 다시 내보내
    /// Documents/ExportProbe/에 둔다. 하우스트윈 변환기가 읽는 형태를 고르기 위한 시험용.
    @concurrent
    nonisolated static func exportProbe(_ id: UUID, store: ScanStore) async {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let out = docs.appending(path: "ExportProbe")
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        var log: [String] = []
        do {
            let json = try Data(contentsOf: docs.appending(path: "Scans/\(id.uuidString)/room.json"))
            let room = try JSONDecoder().decode(CapturedRoom.self, from: json)
            for (name, option) in [("mesh", CapturedRoom.USDExportOptions.mesh), ("parametric", .parametric)] {
                do { try room.export(to: out.appending(path: "room-\(name).usdz"), exportOptions: option); log.append("\(name) ok") }
                catch { log.append("\(name) 실패: \(error)") }
            }
            do {
                let loaded = try store.load(id: id)
                let file = try ScanStore.decoder.decode(ObjectLayerFile.self, from: Data(contentsOf: docs.appending(path: "Scans/\(id.uuidString)/objects.json")))
                // 새 버전으로 아직 열지 않은 스캔은 objects.json에 앞면이 없으므로 여기서 잰다(결과 화면과 같게)
                let objects = ObjectEvidence.annotate(
                    ApplianceBay.annotate(
                        ApplianceFront.annotate(file.all, points: loaded.points, floorHeight: file.floorHeight),
                        points: loaded.points, structure: loaded.structure, floorHeight: file.floorHeight),
                    text: loaded.textSightings, detections: loaded.detections,
                    points: loaded.points, structure: loaded.structure, floorHeight: file.floorHeight)
                let ev = ResultModel.evidence(points: loaded.points, structure: loaded.structure)
                var alignment = loaded.metadata.alignment
                if alignment?.surfaceOffset == nil, !loaded.points.isEmpty {
                    alignment = StructureAnalysis.alignment(points: loaded.points, structure: loaded.structure)
                }
                let sidecar = HouseTwinSidecar.make(
                    scan: .init(id: id, createdAt: loaded.metadata.createdAt, appVersion: loaded.metadata.appVersion),
                    objects: objects, walls: ev.walls, floorHeight: file.floorHeight, levels: ev.levels,
                    alignment: alignment, hasPoints: ev.hasPoints)
                let made = try await HouseTwinExport.make(packageURL: docs.appending(path: "Scans/\(id.uuidString)"),
                                                          objects: objects, sidecar: sidecar)
                for src in made.urls {
                    let dest = out.appending(path: src.lastPathComponent)
                    try? fm.removeItem(at: dest)
                    try fm.copyItem(at: src, to: dest)
                }
                log.append("housetwin ok kept=\(made.kept) removed=\(made.removed) keptAppliances=\(made.keptAppliances)")
            } catch { log.append("housetwin 실패: \(error)") }
            do {
                let structure = try await StructureBuilder(options: [.beautifyObjects]).capturedStructure(from: [room])
                try structure.export(to: out.appending(path: "structure-mesh.usdz"), exportOptions: .mesh)
                log.append("structure ok rooms=\(structure.rooms.count) walls=\(structure.walls.count)")
            } catch { log.append("structure 실패: \(error)") }
        } catch {
            log.append("room.json 읽기 실패: \(error)")
        }
        try? log.joined(separator: "\n").write(to: out.appending(path: "log.txt"), atomically: true, encoding: .utf8)
    }

    @concurrent
    nonisolated static func seedSynthetic(_ store: ScanStore) async {
        guard !store.list().contains(where: \.isSynthetic) else { return }
        let structure = SyntheticRoom.structure()
        let points = VoxelGrid.downsample(SyntheticRoom.points(spacing: 0.02), voxelSize: 0.02)
        let analysis = StructureAnalysis.analyze(points: points, structure: structure)
        let metadata = ScanMetadata(name: "[테스트] 합성 방", deviceModel: DeviceSupport.modelIdentifier,
                                    outcome: .complete, isSynthetic: true, pointCount: analysis.points.count,
                                    voxelSize: 0.02, structure: StructureSummary(structure),
                                    clusters: analysis.clusters, alignment: analysis.alignment,
                                    notes: ["합성 테스트 데이터입니다. 실제 카메라·LiDAR로 수집하지 않았습니다."])
        do {
            let objects = ApplianceBay.annotate(
                ApplianceFront.annotate(
                    ObjectLayering.classify(structure: structure, clusters: analysis.clusters, floorHeight: analysis.floorHeight),
                    points: analysis.points, floorHeight: analysis.floorHeight),
                points: analysis.points, structure: structure, floorHeight: analysis.floorHeight)
            let saved = try store.save(ScanPackageContents(
                metadata: metadata, points: analysis.points, structure: structure,
                objects: ObjectLayerFile(floorHeight: analysis.floorHeight, objects: objects)))
            print("[RoomScan] 합성 테스트 스캔 저장: \(saved.id) points=\(saved.pointCount)")
        } catch {
            print("[RoomScan] 합성 테스트 스캔 저장 실패: \(error)")
        }
    }
}
/// 개발용 스캔 화면 미리보기의 가짜 상태. 카메라·LiDAR를 쓰지 않고 저장도 하지 않는다.
/// 안내 순서·문구·정리 단계는 실제 스캔(ScanCaptureController, GuidanceEngine)과 같게 흉내 낸다.
@Observable
final class PreviewScanModel: ScanLiveModel {
    /// ScanCaptureController.finish와 같은 순서·문구
    static let finishingSteps = ["프레임 수집을 마무리하는 중", "RoomPlan 세션을 닫는 중",
                                 "구조 정리 · 포인트 다운샘플링 중", "정렬 검증 · 물체 층 나누는 중",
                                 "로컬 패키지 저장 중"]
    /// 실제 스캔의 흔한 흐름: 시작 안내(최소 3초) → 다음 벽 안내 → 중간에 한 번 빨리 돌려 경고 → 다시 다음 벽
    static let script: [(at: TimeInterval, kind: GuidanceKind)] = [
        (0, .start), (4, .continueSweep), (21, .moveSlower), (24, .continueSweep),
    ]
    /// 실기기 스캔 평균에 가까운 속도(2–3분에 30만 점대)
    static let pointsPerSecond = 2_600
    static let pointCap = 360_000

    private(set) var phase: ScanCaptureController.Phase
    private(set) var guidance: GuidanceKind
    private(set) var stats = ScanCaptureController.LiveStats()
    @ObservationIgnored private let fixedGuidance: GuidanceKind?
    @ObservationIgnored private let autoFinish: TimeInterval?
    @ObservationIgnored private let resultID: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(phase: ScanCaptureController.Phase, guidance: GuidanceKind?, autoFinish: TimeInterval?, resultID: UUID?) {
        self.phase = phase
        self.fixedGuidance = guidance
        self.guidance = guidance ?? .start
        self.autoFinish = autoFinish
        self.resultID = resultID
    }

    func start() {
        guard task == nil else { return }
        stats.tracking = .normal
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                self.advance()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// 실제와 같은 정리 단계를 보여 준 뒤, 결과로 열 스캔이 있으면 finished로, 없으면 다시 스캔 중으로.
    func requestFinish() {
        switch phase {
        case .running, .interrupted: break
        default: return
        }
        Task { [weak self] in
            for step in Self.finishingSteps {
                self?.phase = .finishing(step)
                try? await Task.sleep(for: .milliseconds(900))
            }
            guard let self else { return }
            if let id = self.resultID { self.phase = .finished(id) } else { self.phase = .running }
        }
    }

    private func advance() {
        guard phase == .running else { return }
        var s = stats
        s.elapsed += 0.5
        s.points = min(s.points + Self.pointsPerSecond / 2 + Int.random(in: -300...300), Self.pointCap)
        s.pendingJobs = Int.random(in: 0...1)
        stats = s
        if fixedGuidance == nil, let kind = Self.script.last(where: { $0.at <= s.elapsed })?.kind, kind != guidance {
            guidance = kind
        }
        if let autoFinish, s.elapsed >= autoFinish { requestFinish() }
    }
}

/// 개발용 스캔 화면 미리보기. 카메라 자리는 비워 두고, 그 위 안내·버튼은 실제 스캔과 같은 ScanOverlay를 쓴다.
struct ScanPreviewView: View {
    let onFinished: (UUID) -> Void
    let onCancel: () -> Void
    @State private var model: PreviewScanModel

    init(resultID: UUID?, onFinished: @escaping (UUID) -> Void, onCancel: @escaping () -> Void) {
        self.onFinished = onFinished
        self.onCancel = onCancel
        _model = State(initialValue: PreviewScanModel(
            phase: DebugLaunchOptions.previewPhase, guidance: DebugLaunchOptions.previewGuidance,
            autoFinish: DebugLaunchOptions.previewAutoFinish, resultID: resultID))
    }

    var body: some View {
        ZStack {
            backdrop
            ScanOverlay(model: model, showDiagnostics: DebugLaunchOptions.previewDiagnostics,
                        opaque: DebugLaunchOptions.previewOpaque, onCancel: onCancel)
        }
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: model.phase) { _, phase in
            if case .finished(let id) = phase { onFinished(id) }
        }
    }

    @ViewBuilder private var backdrop: some View {
        switch DebugLaunchOptions.previewBackdrop {
        case "green": Color(red: 0, green: 1, blue: 0).ignoresSafeArea()
        case "black": Color.black.ignoresSafeArea()
        default:
            ZStack {
                LinearGradient(colors: [Color(white: 0.22), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                VStack(spacing: 10) {
                    Image(systemName: "camera.viewfinder").font(.system(size: 56))
                    Text("카메라·LiDAR 화면 자리\n(시뮬레이터 미리보기 · 저장 안 함)")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.white.opacity(0.35))
            }
        }
    }
}
#endif
