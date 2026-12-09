import SwiftUI

@Observable
final class ResultModel {
    enum State {
        case loading
        case loaded(ScanMetadata, SceneContent, URL)
        case failed(String)
    }

    private(set) var state: State = .loading
    /// 층이 붙은 물체. 사용자가 층을 바꾸면 여기서 바뀌고 objects.json에 저장된다.
    private(set) var objects: [LayeredObject] = []
    private(set) var saveError: String?
    private var floorHeight: Float?
    private var scanID: UUID?
    private var store: ScanStore?

    var layers: [String: ObjectLayer] {
        Dictionary(objects.map { ($0.id, $0.layer) }, uniquingKeysWith: { a, _ in a })
    }

    func objects(in layer: ObjectLayer) -> [LayeredObject] { objects.filter { $0.layer == layer } }

    func object(_ id: String) -> LayeredObject? { objects.first { $0.id == id } }

    func load(id: UUID, store: ScanStore) async {
        // 앞서 닫은 화면의 저장이 끝난 뒤 읽는다 (안 그러면 옛 층을 읽고 다음 저장에서 되돌린다)
        await LayerSaveQueue.shared.waitForPendingSaves(id)
        do {
            let loaded = try await Self.loadContent(id: id, store: store)
            scanID = id
            self.store = store
            objects = loaded.objects.all
            floorHeight = loaded.objects.floorHeight
            state = .loaded(loaded.metadata, loaded.content, loaded.packageURL)
        } catch {
            state = .failed("스캔을 열지 못했습니다: \(error.localizedDescription)")
        }
    }

    func clearSaveError() { saveError = nil }

    func setLayer(_ layer: ObjectLayer, for id: String) {
        guard let i = objects.firstIndex(where: { $0.id == id }), objects[i].layer != layer else { return }
        objects[i].layer = layer
        objects[i].decidedBy = .user
        persist()
    }

    /// 저장은 스캔마다 순서대로 한 번에 하나씩 (빠르게 여러 번 바꿔도 마지막 선택이 남는다)
    private func persist() {
        guard let scanID, let store else { return }
        let file = ObjectLayerFile(floorHeight: floorHeight, objects: objects)
        LayerSaveQueue.shared.enqueue(scanID) { [weak self] in
            do {
                try await Self.saveObjects(file, id: scanID, store: store)
                self?.saveError = nil
            } catch {
                self?.saveError = "물체 층을 저장하지 못했습니다: \(error.localizedDescription)"
            }
        }
    }

    @concurrent
    nonisolated static func saveObjects(_ file: ObjectLayerFile, id: UUID, store: ScanStore) async throws {
        try store.saveObjects(file, for: id)
    }

    struct Loaded: Sendable {
        var metadata: ScanMetadata
        var content: SceneContent
        var packageURL: URL
        var objects: ObjectLayerFile
    }

    /// 파일 읽기·PLY 디코딩·물체 층 나누기·SceneKit 버퍼 준비 (메인 밖)
    /// - 예전 방식으로 분석된 스캔은 한 번 다시 분석해 저장한다(room.json·room.usdz는 그대로).
    ///   저장하지 못하면 다시 분석한 결과를 버리고 이전 분석으로 보여 준다.
    /// - 읽지 못하는 objects.json은 덮어쓰지 않고 따로 보관한 뒤 규칙으로 다시 나눈다. 보관도 못 하면 쓰지 않는다.
    @concurrent
    nonisolated static func loadContent(id: UUID, store: ScanStore) async throws -> Loaded {
        let loaded = try store.load(id: id)
        let surfaces = loaded.structure.filter { $0.kind.isSurface }
        var notes: [String] = []
        var canWrite = true
        if let readError = loaded.objectsReadError {
            do {
                let kept = try store.preserveUnreadableObjects(for: id)
                notes.append("objects.json을 읽지 못해 \(kept)로 보관하고 규칙으로 다시 나눴습니다.")
            } catch {
                canWrite = false
                notes.append("objects.json을 읽지 못했습니다(\(readError)). 직접 고른 층을 지키려고 덮어쓰지 않았습니다.")
            }
        }
        let saved = loaded.objects?.all ?? []

        if canWrite, loaded.metadata.needsReanalysis, !loaded.points.isEmpty, !loaded.structure.isEmpty {
            let a = StructureAnalysis.analyze(points: loaded.points, structure: loaded.structure)
            var metadata = loaded.metadata
            metadata.clusters = a.clusters
            metadata.alignment = a.alignment
            metadata.analysisVersion = ScanMetadata.currentAnalysisVersion
            metadata.notes += notes + ["새 분석(5cm 덩어리 나누기·물체 층)으로 다시 분석했습니다. RoomPlan 원본(room.json·room.usdz)은 그대로입니다."]
            let rules = ObjectLayering.classify(structure: loaded.structure, clusters: a.clusters, floorHeight: a.floorHeight)
            // 덩어리 번호가 바뀌었으므로 RoomPlan 물체에 고른 층만 이어 간다
            let file = ObjectLayerFile(floorHeight: a.floorHeight,
                                       objects: ObjectLayering.merge(rules: rules, saved: saved.filter { $0.source == .roomPlan }))
            do {
                metadata = try store.updateAnalysis(id: id, points: a.points, metadata: metadata, objects: file)
                return Loaded(metadata: metadata,
                              content: SceneContent(points: a.points, structure: surfaces, objects: file.all),
                              packageURL: loaded.packageURL, objects: file)
            } catch {
                notes.append("새 분석 결과를 저장하지 못해 이전 분석으로 보여 줍니다(\(error.localizedDescription)). 덩어리 층을 바꿔도 다음에 열 때 다시 분석하면서 사라질 수 있습니다.")
                canWrite = false
            }
        }

        var metadata = loaded.metadata
        var floor = loaded.objects?.floorHeight
        let walls = loaded.structure.filter { $0.kind == .wall }
        if floor == nil, !walls.isEmpty {
            // 점이 없으면(구조만) 벽 아래 높이를 쓴다 — 새 스캔 저장과 같은 방식
            floor = StructureAnalysis.estimatedLevels(points: loaded.points, walls: walls).floor
        }
        let rules = ObjectLayering.classify(structure: loaded.structure, clusters: metadata.clusters, floorHeight: floor)
        let file = ObjectLayerFile(floorHeight: floor, objects: ObjectLayering.merge(rules: rules, saved: saved))
        if canWrite, loaded.objects != file {
            do {
                metadata = try store.saveObjects(file, for: id)
            } catch {
                notes.append("물체 층을 저장하지 못했습니다: \(error.localizedDescription)")
            }
        }
        metadata.notes += notes
        return Loaded(metadata: metadata,
                      content: SceneContent(points: loaded.points, structure: surfaces, objects: file.all),
                      packageURL: loaded.packageURL, objects: file)
    }
}

/// 스캔별 물체 층 저장 대기열. 결과 화면이 닫혀도 남아서, 같은 스캔을 다시 열 때 앞선 저장이 끝난 뒤 읽게 한다.
final class LayerSaveQueue {
    static let shared = LayerSaveQueue()
    private var tails: [UUID: Task<Void, Never>] = [:]

    func enqueue(_ id: UUID, _ work: @escaping @MainActor () async -> Void) {
        let previous = tails[id]
        tails[id] = Task {
            await previous?.value
            await work()
        }
    }

    func waitForPendingSaves(_ id: UUID) async {
        await tails[id]?.value
    }
}

struct ResultView: View {
    let scanID: UUID
    @State private var model = ResultModel()
    @State private var mode: DisplayMode = {
        #if DEBUG
        DebugLaunchOptions.initialDisplayMode
        #else
        .combined
        #endif
    }()
    @State private var showInfo = false
    @State private var showObjects = false
    @State private var showCeiling = false
    @State private var showTemporary: Bool = {
        #if DEBUG
        DebugLaunchOptions.showTemporaryInitially
        #else
        false
        #endif
    }()
    @State private var selectedObjectID: String?
    @Environment(ScanLibrary.self) private var library

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView("스캔을 여는 중…")
            case .failed(let message):
                ContentUnavailableView("열 수 없음", systemImage: "exclamationmark.triangle", description: Text(message))
            case .loaded(let meta, let content, let url):
                PointCloudSceneView(content: content, mode: mode, showCeiling: showCeiling,
                                    layers: model.layers, showTemporary: showTemporary,
                                    onSelect: { selectedObjectID = $0 })
                    .ignoresSafeArea(edges: .bottom)
                    .overlay(alignment: .top) { legend(meta) }
                    .confirmationDialog(selectedTitle, isPresented: selectionPresented, titleVisibility: .visible,
                                        presenting: selectedObjectID.flatMap(model.object)) { o in
                        ForEach(ObjectLayer.allCases) { layer in
                            Button(layer == o.layer ? "\(layer.title) (지금)" : "\(layer.title)로 바꾸기") {
                                model.setLayer(layer, for: o.id)
                            }
                        }
                    } message: { o in
                        Text(o.summary)
                    }
                    .safeAreaInset(edge: .bottom) {
                        Picker("보기", selection: $mode) {
                            ForEach(DisplayMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding()
                        .background(.bar)
                    }
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            if content.ceiling.count > 0, mode != .structure {
                                Toggle(isOn: $showCeiling) {
                                    Label("천장", systemImage: showCeiling ? "house.fill" : "house")
                                }
                                .accessibilityLabel("천장 포인트 보기")
                            }
                            if !model.objects.isEmpty, mode != .points {
                                Toggle(isOn: $showTemporary) {
                                    Label("임시 물체", systemImage: showTemporary ? "shippingbox.fill" : "shippingbox")
                                }
                                .accessibilityLabel("임시 물체 보기")
                            }
                            Button("물체", systemImage: "list.bullet.rectangle") { showObjects = true }
                                .disabled(model.objects.isEmpty)
                            Button("정보", systemImage: "info.circle") { showInfo = true }
                        }
                    }
                    .sheet(isPresented: $showInfo) {
                        ScanInfoSheet(metadata: meta, packageURL: url)
                            .presentationDetents([.medium, .large])
                    }
                    .sheet(isPresented: $showObjects) {
                        ObjectLayerSheet(model: model)
                            .presentationDetents([.medium, .large])
                    }
                    .navigationTitle(meta.name)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scanID) { await model.load(id: scanID, store: library.store) }
        .alert("저장 실패", isPresented: Binding(get: { model.saveError != nil },
                                              set: { if !$0 { model.clearSaveError() } })) {
            Button("확인") {}
        } message: {
            Text(model.saveError ?? "")
        }
    }

    private var selectionPresented: Binding<Bool> {
        Binding(get: { selectedObjectID != nil }, set: { if !$0 { selectedObjectID = nil } })
    }

    private var selectedTitle: String {
        selectedObjectID.flatMap(model.object).map { "\($0.displayName) · \($0.layer.title)" } ?? ""
    }

    @ViewBuilder
    private func legend(_ meta: ScanMetadata) -> some View {
        HStack(spacing: 10) {
            Text(meta.outcome.title).fontWeight(.semibold)
            if meta.isSynthetic { Text("테스트 데이터").foregroundStyle(.yellow) }
            if !model.objects.isEmpty {
                Text("가구 \(model.objects(in: .fixed).count)").foregroundStyle(.purple)
                Text("임시 \(model.objects(in: .temporary).count)").foregroundStyle(.yellow)
                Text("확인 \(model.objects(in: .review).count)").foregroundStyle(.orange)
            }
            if let a = meta.alignment { AlignmentBadge(report: a) }
        }
        .font(.caption)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.top, 8)
    }
}

struct AlignmentBadge: View {
    let report: AlignmentReport

    var body: some View {
        switch report.verdict {
        case .aligned: Label("정렬 확인", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .misaligned: Label("정렬 어긋남", systemImage: "xmark.circle").foregroundStyle(.red)
        case .insufficientOverlap: Label("정렬 판단 불가", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        case .noStructure: EmptyView()
        }
    }
}

private struct ScanInfoSheet: View {
    let metadata: ScanMetadata
    let packageURL: URL

    var body: some View {
        NavigationStack {
            List {
                Section("개요") {
                    row("상태", metadata.outcome.title)
                    row("생성", metadata.createdAt.formatted(date: .abbreviated, time: .shortened))
                    row("기기", metadata.deviceModel)
                    row("스캔 ID", metadata.id.uuidString)
                    if metadata.isSynthetic { row("데이터", "합성 테스트 데이터 (실제 스캔 아님)") }
                }
                Section("구조 (RoomPlan)") {
                    let s = metadata.structure
                    row("벽 · 바닥", "\(s.walls) · \(s.floors)")
                    row("문 · 창 · 개구부", "\(s.doors) · \(s.windows) · \(s.openings)")
                    row("분류된 물체", "\(s.objects)")
                }
                Section {
                    row("포인트", "\(metadata.pointCount.formatted()) (복셀 \(Int(metadata.voxelSize * 100))cm)")
                    row("미분류 기하", "\(metadata.clusters.count)개")
                    ForEach(metadata.clusters.prefix(8)) { c in
                        let s = c.bounds.size
                        row("  #\(c.id)", String(format: "%.2f×%.2f×%.2f m · %d점", s.x, s.y, s.z, c.pointCount))
                    }
                } header: {
                    Text("LiDAR 포인트")
                } footer: {
                    Text("미분류 기하는 RoomPlan 구조·물체에 속하지 않는 LiDAR 점 덩어리입니다. 가려진 영역은 수집되지 않았을 수 있으며 전체 방 수집률은 계산하지 않습니다.")
                }
                if let a = metadata.alignment {
                    Section {
                        row("판정", a.verdict.title)
                        row("벽 근처 표본", "\(a.nearWallPoints)점 / 벽 \(a.wallCount)개")
                        if let m = a.medianDistance { row("벽까지 중앙 거리", String(format: "%.1f cm", m * 100)) }
                        row("5cm 이내 비율", String(format: "%.0f%%", a.inlierRatio * 100))
                    } header: {
                        Text("좌표 정렬 검증")
                    } footer: {
                        Text("LiDAR 포인트와 RoomPlan 벽 평면이 같은 공간에 놓였는지 확인합니다.")
                    }
                }
                Section("수집 진단") {
                    let d = metadata.diagnostics
                    row("동시 깊이 수집", d.depthCaptureVerdict)
                    row("관측 · 채택 · 처리", "\(d.framesObserved) · \(d.framesAdopted) · \(d.framesProcessed)")
                    ForEach(FrameRejection.allCases, id: \.self) { r in
                        if d.rejections(r) > 0 { row("거부: \(r.rawValue)", "\(d.rejections(r))") }
                    }
                    row("앱 구성 sceneDepth", d.appConfiguredSceneDepth ? "on" : "off")
                    row("RoomPlan 시작 후 구성", d.configurationAfterRoomPlanStart ?? "-")
                    row("깊이 재적용", d.depthAugmentationApplied ? "예" : "아니오")
                    row("ARSession delegate", d.arSessionDelegateDescription ?? "-")
                    row("깊이 · 영상 해상도", "\(d.depthResolution ?? "-") · \(d.imageResolution ?? "-")")
                    row("추적 상태 변화", "\(d.trackingEvents.count)회")
                    row("안내 전환", "\(d.guidanceEvents.count)회")
                    row("RoomPlan 갱신", "\(d.roomPlanUpdates)회")
                    if let e = d.roomPlanEndError { row("RoomPlan 종료 오류", e) }
                    if let p = d.processingMs { row("프레임 처리", p.compact) }
                    if let f = d.frameAgeMs { row("채택 시 프레임 나이", f.compact) }
                    if let t = d.mainTickMs { row("메인 틱", t.compact) }
                    if let a = d.angularSpeedDegPerSec {
                        row("회전 속도", String(format: "p50 %.0f · p95 %.0f · max %.0f °/s", a.p50, a.p95, a.max))
                    }
                    row("최대 대기 작업", "\(d.maxPendingJobs)")
                    row("압축 · 상한 도달", "\(d.compactions)회 · \(d.pointCapReached ? "예" : "아니오")")
                    row("스캔 시간", String(format: "%.0f초", d.durationSeconds))
                    if let s = d.postProcessingSeconds { row("후처리", String(format: "%.1f초", s)) }
                    if let a = d.extraSweepOffered { row("추가 훑기 제안", "\(a.title) · \(d.extraSweepAccepted ? "수락" : "완료 선택")") }
                }
                if !metadata.notes.isEmpty {
                    Section("메모") {
                        ForEach(metadata.notes, id: \.self) { Text($0).font(.footnote) }
                    }
                }
                Section("로컬 패키지") {
                    ForEach(metadata.files, id: \.self) { Text($0).font(.footnote.monospaced()) }
                    ShareLink(items: metadata.files.map { packageURL.appending(path: $0) }) {
                        Label("파일 공유", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .navigationTitle("스캔 정보")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.footnote)
    }
}

extension AlignmentReport.Verdict {
    var title: String {
        switch self {
        case .aligned: "정렬됨"
        case .misaligned: "어긋남"
        case .insufficientOverlap: "겹치는 표본 부족"
        case .noStructure: "구조 없음"
        }
    }
}

extension LayeredObject {
    var sizeText: String {
        String(format: "%.2f × %.2f × %.2f m", dimensions.x, dimensions.y, dimensions.z)
    }

    var summary: String {
        var lines = ["크기(가로×높이×깊이) \(sizeText)"]
        if decidedBy == .user { lines.append("직접 고른 층") } else { lines.append(reason) }
        return lines.joined(separator: "\n")
    }
}

/// 층별 물체 목록. 층을 바꾸면 objects.json에 바로 저장된다.
private struct ObjectLayerSheet: View {
    let model: ResultModel

    var body: some View {
        NavigationStack {
            List {
                ForEach(ObjectLayer.allCases) { layer in
                    let items = model.objects(in: layer)
                    Section {
                        if items.isEmpty {
                            Text("없음").font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(items) { o in
                            ObjectLayerRow(object: o) { model.setLayer($0, for: o.id) }
                        }
                    } header: {
                        Text("\(layer.title) \(items.count)")
                    } footer: {
                        Text(Self.footer(layer))
                    }
                }
            }
            .navigationTitle("물체 층")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    static func footer(_ layer: ObjectLayer) -> String {
        switch layer {
        case .fixed: "집에 남는 가구·가전입니다. 공간 판단(objects.json의 objects)에 들어갑니다."
        case .temporary: "박스·스티로폼처럼 치울 수 있는 물건입니다. 공간 판단에서 빠지고 objects.json의 temporary에 따로 남습니다. 3D에서는 기본으로 숨깁니다."
        case .review: "규칙으로 정하지 못한 LiDAR 덩어리입니다. 공간 판단에 들어가니 실제 물건을 보고 층을 골라 주세요."
        }
    }
}

private struct ObjectLayerRow: View {
    let object: LayeredObject
    let onChange: (ObjectLayer) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(object.displayName).font(.subheadline)
                Text(object.sizeText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text(object.decidedBy == .user ? "직접 고른 층" : object.reason)
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                ForEach(ObjectLayer.allCases) { layer in
                    Button(layer.title) { onChange(layer) }
                }
            } label: {
                Text(object.layer.title).font(.caption)
            }
            .accessibilityLabel("\(object.displayName) 층 바꾸기, 지금 \(object.layer.title)")
        }
    }
}
