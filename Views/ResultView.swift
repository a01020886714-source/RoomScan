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
    private var evidence = ScanEvidence.empty
    private var scanID: UUID?
    private var store: ScanStore?

    var layers: [String: ObjectLayer] {
        Dictionary(objects.map { ($0.id, $0.layer) }, uniquingKeysWith: { a, _ in a })
    }

    /// 층별 물체. 가전을 먼저 보여 준다(하우스트윈에서 바꿀 대상이라 가장 먼저 확인할 물체)
    func objects(in layer: ObjectLayer) -> [LayeredObject] {
        let items = objects.filter { $0.layer == layer }
        return items.filter(\.isAppliance) + items.filter { !$0.isAppliance }
    }

    func object(_ id: String) -> LayeredObject? { objects.first { $0.id == id } }

    /// 지금 층(직접 고른 층 포함)으로 벽 앞 빈 공간을 계산한다. 벽 수 × 물체 수 정도라 메인에서 바로 계산한다.
    func wallSpace(_ query: WallSpace.Query) -> [WallSpace.WallReport] {
        guard case .loaded(_, let content, _) = state else { return [] }
        return WallSpace.analyze(structure: content.structure, objects: objects, floorHeight: floorHeight, query: query)
    }

    func load(id: UUID, store: ScanStore) async {
        // 앞서 닫은 화면의 저장이 끝난 뒤 읽는다 (안 그러면 옛 층을 읽고 다음 저장에서 되돌린다)
        await LayerSaveQueue.shared.waitForPendingSaves(id)
        do {
            let loaded = try await Self.loadContent(id: id, store: store)
            scanID = id
            self.store = store
            objects = loaded.objects.all
            floorHeight = loaded.objects.floorHeight
            evidence = loaded.evidence
            state = .loaded(loaded.metadata, loaded.content, loaded.packageURL)
        } catch {
            state = .failed("스캔을 열지 못했습니다: \(error.localizedDescription)")
        }
    }

    func clearSaveError() { saveError = nil }

    /// 하우스트윈 정보 파일(모르는 값 포함). 지금 층(직접 고른 층 포함)으로 만든다
    func sidecar() -> HouseTwinSidecar? {
        guard case .loaded(let meta, _, _) = state else { return nil }
        return HouseTwinSidecar.make(scan: .init(id: meta.id, createdAt: meta.createdAt, appVersion: meta.appVersion),
                                     objects: objects, walls: evidence.walls, floorHeight: floorHeight,
                                     levels: evidence.levels, alignment: meta.alignment, hasPoints: evidence.hasPoints)
    }

    func setLayer(_ layer: ObjectLayer, for id: String) {
        guard let i = objects.firstIndex(where: { $0.id == id }), objects[i].layer != layer else { return }
        objects[i].layer = layer
        objects[i].decidedBy = .user
        persist()
    }

    /// 종류를 직접 고른다(정수기·냉장고 …). nil이면 원래 분류로 돌아간다
    func setKind(_ kind: String?, for id: String) {
        guard let i = objects.firstIndex(where: { $0.id == id }), objects[i].userCategory != kind else { return }
        objects[i].userCategory = kind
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
        var evidence: Evidence
    }

    typealias Evidence = ScanEvidence

    nonisolated static func evidence(points: [ScanPoint], structure: [StructurePrimitive]) -> Evidence {
        ScanEvidence.measure(points: points, structure: structure)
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
            let rules = CabinetFront.split(
                ObjectLayering.classify(structure: loaded.structure, clusters: a.clusters, floorHeight: a.floorHeight),
                points: a.points, structure: loaded.structure, floorHeight: a.floorHeight)
            // 덩어리 번호가 바뀌었으므로 RoomPlan 물체에 고른 층만 이어 간다
            let merged = ObjectLayering.merge(rules: rules, saved: saved.filter { $0.source == .roomPlan })
            let fronted = ApplianceBay.annotate(
                ApplianceFront.annotate(merged, points: a.points, floorHeight: a.floorHeight),
                points: a.points, structure: loaded.structure, floorHeight: a.floorHeight)
            let file = ObjectLayerFile(floorHeight: a.floorHeight,
                                       objects: ObjectEvidence.annotate(
                                           fronted, text: loaded.textSightings, detections: loaded.detections,
                                           points: a.points, structure: loaded.structure, floorHeight: a.floorHeight))
            do {
                metadata = try store.updateAnalysis(id: id, points: a.points, metadata: metadata, objects: file)
                return Loaded(metadata: metadata,
                              content: SceneContent(points: a.points, structure: surfaces, objects: file.all),
                              packageURL: loaded.packageURL, objects: file,
                              evidence: evidence(points: a.points, structure: loaded.structure))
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
        // 사용자가 직접 고른 덩어리는 나누지 않는다(나누면 id가 바뀌어 선택이 사라진다)
        let chosen = Set(saved.filter { $0.decidedBy == .user || $0.userCategory != nil }.map(\.id))
        let rules = CabinetFront.split(
            ObjectLayering.classify(structure: loaded.structure, clusters: metadata.clusters, floorHeight: floor),
            points: loaded.points, structure: loaded.structure, floorHeight: floor, keeping: chosen)
        // 가전 앞면·자리 깊이는 점에서 매번 다시 잰다(측정 방식이 바뀌면 예전 스캔에도 반영). 바뀌었을 때만 저장된다
        let merged = ObjectLayering.merge(rules: rules, saved: saved)
        let fronted = ApplianceBay.annotate(
            ApplianceFront.annotate(merged, points: loaded.points, floorHeight: floor),
            points: loaded.points, structure: loaded.structure, floorHeight: floor)
        let file = ObjectLayerFile(floorHeight: floor,
                                   objects: ObjectEvidence.annotate(
                                       fronted, text: loaded.textSightings, detections: loaded.detections,
                                       points: loaded.points, structure: loaded.structure, floorHeight: floor))
        if canWrite, loaded.objects != file {
            do {
                metadata = try store.saveObjects(file, for: id)
            } catch {
                notes.append("물체 층을 저장하지 못했습니다: \(error.localizedDescription)")
            }
        }
        metadata.notes += notes
        // 예전 판정(벽 근처 모든 점의 중앙 거리)은 벽 앞 장·가전 때문에 거짓 '어긋남'이 났다. 벽면 위치로 다시 판정해 보여 준다(저장은 안 함)
        if metadata.alignment != nil, metadata.alignment?.surfaceOffset == nil, !loaded.points.isEmpty, !walls.isEmpty {
            metadata.alignment = StructureAnalysis.alignment(points: loaded.points, structure: loaded.structure)
        }
        return Loaded(metadata: metadata,
                      content: SceneContent(points: loaded.points, structure: surfaces, objects: file.all),
                      packageURL: loaded.packageURL, objects: file,
                      evidence: evidence(points: loaded.points, structure: loaded.structure))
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
    @State private var showInfo: Bool = {
        #if DEBUG
        DebugLaunchOptions.showInfoInitially
        #else
        false
        #endif
    }()
    @State private var showObjects: Bool = {
        #if DEBUG
        DebugLaunchOptions.showObjectsInitially
        #else
        false
        #endif
    }()
    @State private var showCeiling = false
    @State private var showTemporary: Bool = {
        #if DEBUG
        DebugLaunchOptions.showTemporaryInitially
        #else
        false
        #endif
    }()
    @State private var selectedObjectID: String?
    @State private var kindTargetID: String?
    @State private var measuring = false
    @State private var measurePoints: [SIMD3<Float>] = []
    @State private var showSpace: Bool = {
        #if DEBUG
        DebugLaunchOptions.showSpaceInitially
        #else
        false
        #endif
    }()
    @State private var spaceQuery = WallSpace.Query(width: 0.6, depth: 0.6, height: 0.85)
    @State private var selectedWallID: UUID?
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
                                    onSelect: { selectedObjectID = $0 },
                                    selectedID: selectedObjectID,
                                    measuring: measuring, measurePoints: measurePoints,
                                    onMeasure: { p in measurePoints = measurePoints.count >= 2 ? [p] : measurePoints + [p] },
                                    wallOverlay: wallOverlay)
                    .ignoresSafeArea(edges: .bottom)
                    .overlay(alignment: .top) { legend(meta) }
                    .overlay(alignment: .bottom) {
                        if measuring { MeasureReadout(points: measurePoints) { measurePoints = [] } }
                    }
                    .confirmationDialog(selectedTitle, isPresented: selectionPresented, titleVisibility: .visible,
                                        presenting: selectedObjectID.flatMap(model.object)) { o in
                        ForEach(ObjectLayer.allCases) { layer in
                            Button(layer == o.layer ? "\(layer.title) (지금)" : "\(layer.title)로 바꾸기") {
                                model.setLayer(layer, for: o.id)
                            }
                        }
                        if !o.isSpace { Button("종류 바꾸기…") { kindTargetID = o.id } }
                    } message: { o in
                        Text(o.summary)
                    }
                    .confirmationDialog(kindTargetID.flatMap(model.object).map { "\($0.displayName) 종류" } ?? "",
                                        isPresented: Binding(get: { kindTargetID != nil }, set: { if !$0 { kindTargetID = nil } }),
                                        titleVisibility: .visible, presenting: kindTargetID.flatMap(model.object)) { o in
                        KindChoices(object: o) { model.setKind($0, for: o.id) }
                    }
                    .safeAreaInset(edge: .bottom) {
                        HStack(spacing: 12) {
                            Picker("보기", selection: $mode) {
                                ForEach(DisplayMode.allCases) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            Toggle(isOn: $measuring) {
                                Label("치수", systemImage: "ruler")
                            }
                            .toggleStyle(.button)
                            .labelStyle(.iconOnly)
                            .disabled(mode == .points || content.structure.isEmpty && content.objects.isEmpty)
                            .accessibilityLabel("치수 재기")
                            Button("공간", systemImage: "square.dashed") { showSpace = true }
                                .labelStyle(.iconOnly)
                                .disabled(!content.structure.contains { $0.kind == .wall })
                                .accessibilityLabel("벽 앞 빈 공간 찾기")
                        }
                        .padding()
                        .background(.bar)
                    }
                    .onChange(of: measuring) { _, on in if !on { measurePoints = [] } }
                    .onChange(of: mode) { _, m in if m == .points { measuring = false } }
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
                        ScanInfoSheet(metadata: meta, packageURL: url, objects: model.objects, sidecar: model.sidecar())
                            .presentationDetents([.medium, .large])
                    }
                    .sheet(isPresented: $showObjects) {
                        ObjectLayerSheet(model: model)
                            .presentationDetents([.medium, .large])
                    }
                    .sheet(isPresented: $showSpace) {
                        WallSpaceSheet(model: model, query: $spaceQuery, selectedWallID: $selectedWallID)
                            .presentationDetents([.fraction(0.45), .large])
                            .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.45)))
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

    /// 공간 시트가 열려 있을 때만 고른 벽을 3D에 강조한다
    private var wallOverlay: PointCloudSceneView.WallOverlay? {
        guard showSpace, let id = selectedWallID,
              let report = model.wallSpace(spaceQuery).first(where: { $0.id == id }) else { return nil }
        return .init(report: report, query: spaceQuery)
    }

    private var selectionPresented: Binding<Bool> {
        Binding(get: { selectedObjectID != nil }, set: { if !$0 { selectedObjectID = nil } })
    }

    private var selectedTitle: String {
        selectedObjectID.flatMap(model.object).map {
            "\($0.displayName)\($0.applianceHint == nil ? "" : "(가전일 수 있음)") · \($0.layer.title)"
        } ?? ""
    }

    @ViewBuilder
    private func legend(_ meta: ScanMetadata) -> some View {
        HStack(spacing: 10) {
            Text(meta.outcome.title).fontWeight(.semibold)
            if meta.isSynthetic { Text("테스트 데이터").foregroundStyle(.yellow) }
            if !model.objects.isEmpty {
                let fixed = model.objects(in: .fixed)
                let appliances = model.objects.filter(\.isAppliance).count
                Text("가전 \(appliances)").foregroundStyle(.teal)
                Text("가구 \(fixed.count - fixed.filter { $0.isAppliance || $0.isSpace }.count)").foregroundStyle(.purple)
                let candidates = model.objects.filter { $0.applianceHint != nil }.count
                if candidates > 0 { Text("가전 후보 \(candidates)").foregroundStyle(.teal.opacity(0.7)) }
                let spaces = model.objects.filter { $0.isSpace && (showTemporary || $0.layer != .temporary) }.count
                if spaces > 0 { Text("들어간 공간 \(spaces)").foregroundStyle(.white) }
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
    let objects: [LayeredObject]
    let sidecar: HouseTwinSidecar?
    @State private var houseTwin: HouseTwinExport.Output?
    @State private var exporting = false
    @State private var exportError: String?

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
                if let sidecar {
                    Section {
                        if sidecar.unknowns.isEmpty {
                            Text("없음").font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(Array(sidecar.unknowns.enumerated()), id: \.offset) { _, u in
                            Text(u.message).font(.footnote)
                        }
                    } header: {
                        Text("모르는 값 \(sidecar.unknowns.count)")
                    } footer: {
                        Text("스캔으로 알 수 없는 값입니다. 하우스트윈 정보 파일에 함께 넣어, 판정이 애매할 때만 고객에게 묻도록 합니다.")
                    }
                }
                Section("구조 (RoomPlan)") {
                    let s = metadata.structure
                    row("벽 · 바닥", "\(s.walls) · \(s.floors)")
                    row("문 · 창 · 개구부", "\(s.doors) · \(s.windows) · \(s.openings)")
                    row("분류된 물체", "\(s.objects)")
                }
                Section {
                    row("포인트", "\(metadata.pointCount.formatted()) (복셀 \(Int(metadata.voxelSize * 100))cm"
                        + (metadata.detailVoxelSize.map { ", 가전 둘레 \(Int(($0 * 100).rounded()))cm" } ?? "") + ")")
                    if let n = metadata.diagnostics.detailPoints {
                        row("가전 둘레 점", "\(n.formatted())개 · 둘레 \(metadata.diagnostics.detailRegions ?? 0)곳")
                    }
                    if let n = metadata.diagnostics.smearRemovedPoints {
                        row("모서리 번짐 지움", "\(n.formatted())개"
                            + (metadata.diagnostics.smearVoteMs.map { String(format: " · 프레임당 p95 %.1fms", $0.p95) } ?? ""))
                    }
                    if let v = metadata.diagnostics.finalCompactionVoxel {
                        row("스캔 중 압축 칸", String(format: "%.1f cm", v * 100))
                    }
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
                        if let s = a.surfaceOffset { row("벽면 위치 차이(벽 길이 가중)", String(format: "%.1f cm", s * 100)) }
                        if let m = a.medianDistance { row("벽 근처 점 중앙 거리", String(format: "%.1f cm", m * 100)) }
                        row("5cm 이내 비율", String(format: "%.0f%%", a.inlierRatio * 100))
                    } header: {
                        Text("좌표 정렬 검증")
                    } footer: {
                        Text("LiDAR로 본 실제 벽면이 RoomPlan 벽 평면과 같은 곳에 있는지로 판정합니다. 벽 앞 장·가전 점은 판정에서 뺍니다.")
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
                    if let n = d.textReads {
                        row("글자 읽기", "\(n)회 · 제품 글자 \(d.textSightingsRead ?? 0)개 중 가전 위 \(d.textSightingsKept ?? 0)개")
                        if let t = d.textReadMs { row("글자 읽기 시간", t.compact) }
                        if let lines = d.textLines {
                            row("글자 단계", "인식 줄 \(lines) · 제품 글자 줄 \(d.textProductLines ?? 0) · 위치 못 잡음 \(d.textNoPosition ?? 0)"
                                + (d.textErrors.map { " · 오류 \($0)" } ?? ""))
                        }
                        if let e = d.textLastError { row("글자 읽기 오류", e) }
                    }
                    if let loaded = d.detectorLoaded {
                        row("물체 인식", loaded ? "\(d.detectReads ?? 0)회 · 집 물건 \(d.detectSightings ?? 0)개" : "모델 없음(건너뜀)")
                        if let t = d.detectMs { row("물체 인식 시간", t.compact) }
                    }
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
                if metadata.structure.walls > 0 {
                    Section {
                        if let out = houseTwin {
                            ShareLink(items: out.urls) {
                                Label(out.urls.count > 1 ? "RoomPlan.usdz + 정보 파일 공유" : "RoomPlan.usdz 공유",
                                      systemImage: "square.and.arrow.up")
                            }
                            Text("물체 \(out.kept)개 포함 · 임시 물체 \(out.removed)개 제외").font(.footnote)
                            if out.keptAppliances > 0 {
                                Text("임시로 고른 기존 가전 \(out.keptAppliances)개는 남겼습니다. 하우스트윈에서 숨기고 새 가전을 넣을 수 있습니다.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        } else {
                            Button {
                                Task { await makeHouseTwin() }
                            } label: {
                                Label(exporting ? "만드는 중…" : "하우스트윈용 파일 만들기", systemImage: "shippingbox.and.arrow.backward")
                            }
                            .disabled(exporting)
                        }
                        if let exportError { Text(exportError).font(.footnote).foregroundStyle(.red) }
                    } header: {
                        Text("하우스트윈")
                    } footer: {
                        Text("UGScan과 같은 RoomPlan USDZ 형식입니다. 임시 물체로 고른 RoomPlan 물체는 빼되 기존 가전은 남기고, 원본 파일은 그대로 둡니다. LiDAR 덩어리는 이 파일에 들어가지 않습니다. 정보 파일(RoomScan-housetwin.json)에는 가전 앞면 실측, 벽을 본 구간, 모르는 값이 들어갑니다.")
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

    private func makeHouseTwin() async {
        exporting = true
        defer { exporting = false }
        do {
            houseTwin = try await HouseTwinExport.make(packageURL: packageURL, objects: objects, sidecar: sidecar)
            exportError = nil
        } catch {
            exportError = "만들지 못했습니다: \(error.localizedDescription)"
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

    /// LiDAR로 다시 잰 앞면 크기(가전만)
    var frontText: String? {
        guard let f = front else { return nil }
        var s = String(format: "앞면(LiDAR) %.0f × %.0f cm", f.width * 100, f.height * 100)
        if let b = f.bottomAboveFloor, let t = f.topAboveFloor {
            s += String(format: " · 바닥에서 %.0f–%.0f cm", b * 100, t * 100)
        }
        return s
    }

    /// 가전이 들어 있는 자리 깊이. 예: "자리 깊이 57cm (양 끝 56–59) · 벽 추정"
    var bayText: String? {
        guard let b = bay else { return nil }
        var s = String(format: "자리 깊이 %.0f cm", b.depth * 100)
        if b.maxDepth - b.minDepth >= 0.01 { s += String(format: " (양 끝 %.0f–%.0f)", b.minDepth * 100, b.maxDepth * 100) }
        s += b.backFrom == .lidarWall ? " · 벽 실측" : " · 벽 가려짐(참고용)"
        return s
    }

    /// 가전 설치 칸. 예: "설치 칸 103–110 × 190 × 56? cm · 가로 범위, 깊이 추정 → 실측 필요"
    /// ↓ 이하(가전 테두리에 가림) · ↑ 이상(장 끝 못 찾음) · ? 추정 · a–b 범위
    var slotText: String? {
        guard let s = slot else { return nil }
        func v(_ x: ApplianceSlot.Size) -> String {
            switch x.certainty {
            case .measured: String(format: "%.0f", x.value * 100)
            case .atMost: String(format: "%.0f↓", x.value * 100)
            case .atLeast: String(format: "%.0f↑", x.value * 100)
            case .estimated: String(format: "%.0f?", x.value * 100)
            case .range: String(format: "%.0f–%.0f", (x.low ?? x.value) * 100, x.value * 100)
            }
        }
        var text = "설치 칸 " + v(s.width) + " × " + v(s.height) + " × " + (s.depth.map(v) ?? "–") + " cm"
        let unsure = [("가로", s.width), ("높이", s.height)].filter { $0.1.certainty != .measured }
            .map { "\($0.0) \($0.1.certainty.koreanName)" }
            + (s.depth.map { $0.certainty == .measured ? [] : ["깊이 \($0.certainty.koreanName)"] } ?? ["깊이 모름"])
        if !unsure.isEmpty { text += " · " + unsure.joined(separator: ", ") + " → 실측 필요" }
        return text
    }

    /// 장 입구. 예: "장 입구 가로 102 · 높이 185 cm · 장보다 11 cm 튀어나옴"
    var openingText: String? {
        guard let o = opening else { return nil }
        var parts: [String] = []
        if let w = o.width { parts.append(String(format: "가로 %.0f", w * 100)) }
        if let h = o.height { parts.append(String(format: "높이 %.0f", h * 100)) }
        var s = parts.isEmpty ? "장 입구" : "장 입구 " + parts.joined(separator: " · ") + " cm"
        let sides = o.faces.filter { $0.side == .left || $0.side == .right }
        let setbacks = sides.map(\.setback)
        if let lo = setbacks.min(), let hi = setbacks.max(), hi - lo >= 0.02 {
            // 양옆 장 깊이가 다르면 쪽마다
            s += " · 장보다 튀어나옴 " + sides.map { String(format: "%@ %.0f", $0.side.koreanName, $0.setback * 100) }
                .joined(separator: ", ") + " cm"
        } else if let p = o.protrusion {
            s += abs(p) < 0.01 ? " · 장과 같은 면"
                : String(format: p > 0 ? " · 장보다 %.0f cm 튀어나옴" : " · 장보다 %.0f cm 들어감", abs(p) * 100)
        }
        // 옆 장이 가전 높이 일부에만 있으면(위는 거울·물건 등) 그 높이를 알린다
        if let f = front {
            for face in sides {
                guard let h = face.heightAboveFloor, h.upperBound - h.lowerBound < f.height * 0.7 else { continue }
                s += String(format: " · %@ 장은 바닥에서 %.0f–%.0f cm만", face.side.koreanName,
                            h.lowerBound * 100, h.upperBound * 100)
            }
        }
        let gaps = o.faces.filter { $0.gap >= 0.01 }
            .map { String(format: "%@ %.0f", $0.side.koreanName, $0.gap * 100) }
        if !gaps.isEmpty { s += " · 틈 " + gaps.joined(separator: ", ") + " cm" }
        return s
    }

    /// 스캔 중 읽은 제품 글자(가전만). 예: "읽은 글자: LG · DIOS · M873GBB031(3회)"
    var readTextLine: String? {
        guard let r = readText else { return nil }
        var parts = (r.brands.prefix(1) + r.series.prefix(2)).map(\.text)
        if let m = r.models.first { parts.append(m.count >= ProductText.confirmCount ? "\(m.text)(\(m.count)회)" : "\(m.text)?") }
        return parts.isEmpty ? nil : "읽은 글자: " + parts.joined(separator: " · ")
    }

    /// RoomPlan은 수납장으로 봤지만 가전 글자를 읽은 상자. 예: "가전일 수 있음: LG·DIOS 글자 · 어두운 앞면 60×46cm · 오븐?"
    var hintText: String? {
        guard let h = applianceHint else { return nil }
        var parts: [String] = h.texts.isEmpty ? [] : ["\(h.texts.prefix(3).joined(separator: "·")) 글자"]
        if let f = h.front { parts.append(String(format: "어두운 앞면 %.0f×%.0fcm", f.width * 100, f.height * 100)) }
        if h.reasons.contains(.builtInSize) { parts.append("빌트인 크기, 글자 못 읽음") }
        if h.reasons.contains(.colorFront), let f = h.front {
            parts.append(String(format: "장과 색이 다른 앞면 %.0f×%.0fcm", f.width * 100, f.height * 100))
        }
        if h.reasons.contains(.purifierSize) { parts.append("바닥에 선 좁고 키 큰 크기") }
        if h.reasons.contains(.detector), let d = detected { parts.append("물체 인식 \(d.koreanName) \(d.count)회") }
        if let g = h.guess { parts.append("\(ObjectLayering.koreanName(g))?") }
        return "가전일 수 있음: " + parts.joined(separator: " · ")
    }

    /// 기기 안 물체 탐지가 이 물체에서 본 이름. 예: "인식: 의자 4회" · 같은 이름이 적으면 "인식: 의자? 1회/3회"
    var detectedLine: String? {
        guard let d = detected else { return nil }
        let name = d.isConfirmed ? d.koreanName : d.koreanName + "?"
        return d.count == d.total ? "인식: \(name) \(d.count)회" : "인식: \(name) \(d.count)회/\(d.total)회"
    }

    /// 장 앞면으로 나눈 칸의 근거. 예: "상판 96cm", "파인 곳 56×68cm · 깊이 64cm (바닥에서 96cm)", "틈 왼쪽 2cm 미만"
    var cabinetLines: [String] {
        guard let c = cabinet else { return [] }
        var lines: [String] = []
        if let h = c.counterHeight { lines.append(String(format: "상판 높이 %.0f cm", h * 100)) }
        for p in c.parts where p.kind == .recess {
            let what = p.depth >= 0.35 ? "파인 곳(열린 칸)" : "들어간 곳"
            let hidden = p.depthAtLeast == true ? " 이상(안쪽 물건에 가림)" : ""
            lines.append(String(format: "%@ %.0f×%.0f cm · 깊이 %.0f cm%@ (바닥에서 %.0f cm)", what,
                                p.width * 100, p.height * 100, p.depth * 100, hidden, p.bottomAboveFloor * 100))
        }
        if category == "storage" {
            for p in c.parts where p.kind == .otherFront {
                lines.append(String(format: "색이 다른 앞면 %.0f×%.0f cm (바닥에서 %.0f cm)", p.width * 100, p.height * 100,
                                    p.bottomAboveFloor * 100))
            }
        }
        if !c.gaps.isEmpty {
            lines.append("옆 틈 " + c.gaps.map { g in
                g.width < g.resolution
                    ? String(format: "%@ %.0f cm 미만", g.side.koreanName, g.resolution * 100)
                    : String(format: "%@ %.0f cm(±%.0f)", g.side.koreanName, g.width * 100, g.resolution * 100)
            }.joined(separator: ", "))
        }
        lines.append(c.depth.map { String(format: "장 깊이 %.0f cm (열린 칸 안쪽까지 봄)", $0 * 100) }
                     ?? "장 깊이 모름 (상자는 60 cm로 둠)")
        return lines
    }

    /// 임시로 골랐지만 하우스트윈 파일에는 남는 기존 가전
    var isKeptAppliance: Bool { layer == .temporary && isAppliance }

    var summary: String {
        var lines = ["크기(가로×높이×깊이) \(sizeText)"]
        if userCategory != nil { lines.append("직접 고른 종류: \(ObjectLayering.koreanName(kind))") }
        if let hintText { lines.append(hintText) }
        lines += cabinetLines
        if let frontText { lines.append(frontText) }
        if let slotText { lines.append(slotText) }
        if let openingText { lines.append(openingText) }
        if let bayText { lines.append(bayText) }
        if let readTextLine { lines.append(readTextLine) }
        if let detectedLine { lines.append(detectedLine) }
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
                            ObjectLayerRow(object: o, onChange: { model.setLayer($0, for: o.id) },
                                           onKind: { model.setKind($0, for: o.id) })
                        }
                    } header: {
                        let appliances = items.filter(\.isAppliance).count
                        Text(appliances > 0 ? "\(layer.title) \(items.count) (가전 \(appliances))" : "\(layer.title) \(items.count)")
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

/// 종류 고르기 버튼들(3D 선택 창·물체 목록 공용). 고른 종류를 지우면 원래 분류로 돌아간다
private struct KindChoices: View {
    let object: LayeredObject
    let onKind: (String?) -> Void

    var body: some View {
        ForEach(ObjectLayering.userChoices, id: \.self) { kind in
            Button(kind == object.kind ? "\(ObjectLayering.koreanName(kind)) (지금)" : ObjectLayering.koreanName(kind)) {
                onKind(kind)
            }
        }
        if object.userCategory != nil {
            Button(object.source == .roomPlan ? "원래대로(\(ObjectLayering.koreanName(object.category)))" : "원래대로(자동 분류)") { onKind(nil) }
        }
    }
}

private struct ObjectLayerRow: View {
    let object: LayeredObject
    let onChange: (ObjectLayer) -> Void
    let onKind: (String?) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(object.displayName).font(.subheadline)
                    if object.isAppliance {
                        Text("가전").font(.caption2.weight(.semibold)).foregroundStyle(.teal)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .overlay(Capsule().stroke(.teal))
                    } else if object.applianceHint != nil {
                        Text("가전?").font(.caption2.weight(.semibold)).foregroundStyle(.teal)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .overlay(Capsule().stroke(.teal, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                    }
                }
                if let hint = object.hintText {
                    Text(hint).font(.caption.monospacedDigit()).foregroundStyle(.teal)
                }
                ForEach(object.cabinetLines, id: \.self) { line in
                    Text(line).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(object.sizeText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if let front = object.frontText {
                    Text(front).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if let slot = object.slotText {
                    Text(slot).font(.caption.monospacedDigit())
                        .foregroundStyle(object.slot?.needsMeasure == true ? .orange : .secondary)
                }
                if let opening = object.openingText {
                    Text(opening).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if let bay = object.bayText {
                    Text(bay).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if let read = object.readTextLine {
                    Text(read).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if let seen = object.detectedLine {
                    Text(seen).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if object.isKeptAppliance {
                    Text("기존 가전은 하우스트윈에서 숨기고 바꿀 수 있어요. 하우스트윈 파일에는 남깁니다.")
                        .font(.caption2).foregroundStyle(.orange)
                }
                Text(object.decidedBy == .user ? "직접 고른 층" : object.reason)
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Menu {
                    ForEach(ObjectLayer.allCases) { layer in
                        Button(layer.title) { onChange(layer) }
                    }
                } label: {
                    Text(object.layer.title).font(.caption)
                }
                .accessibilityLabel("\(object.displayName) 층 바꾸기, 지금 \(object.layer.title)")
                if !object.isSpace {
                    Menu {
                        KindChoices(object: object, onKind: onKind)
                    } label: {
                        Text("종류").font(.caption)
                    }
                    .accessibilityLabel("\(object.displayName) 종류 바꾸기")
                }
            }
        }
    }
}

/// 길이 표시: 1m 미만은 cm, 그 이상은 m
func lengthText(_ meters: Float) -> String {
    meters < 1 ? "\(Int((meters * 100).rounded())) cm" : String(format: "%.2f m", meters)
}

/// 치수 재기 안내와 결과. 벽·바닥·물체 상자의 면을 누른다(포인트는 면이 없어 잡히지 않음).
private struct MeasureReadout: View {
    let points: [SIMD3<Float>]
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            switch points.count {
            case 0: Text("벽·바닥·물체 상자에서 첫 점을 누르세요")
            case 1: Text("두 번째 점을 누르세요")
            default:
                let m = Measure.distance(points[0], points[1])
                VStack(alignment: .leading, spacing: 2) {
                    Text(lengthText(m.total)).font(.headline.monospacedDigit())
                    Text("수평 \(lengthText(m.horizontal)) · 높이 차 \(lengthText(m.vertical))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Button("지우기", action: onClear).font(.caption)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.bottom, 12)
    }
}

/// 물건 크기를 넣으면 벽마다 들어갈 수 있는 곳을 보여 준다. 벽을 고르면 3D에 강조된다.
private struct WallSpaceSheet: View {
    let model: ResultModel
    @Binding var query: WallSpace.Query
    @Binding var selectedWallID: UUID?

    var body: some View {
        let reports = model.wallSpace(query)
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        CentimeterField(title: "가로", value: $query.width)
                        CentimeterField(title: "깊이", value: $query.depth)
                        CentimeterField(title: "높이", value: $query.height)
                    }
                    Toggle("확인 필요 덩어리도 막힌 곳으로 보기", isOn: $query.reviewBlocks)
                        .font(.footnote)
                } header: {
                    Text("놓을 물건 크기 (cm)")
                } footer: {
                    Text("가구·가전과 문은 막힌 곳, 임시 물체는 빈 곳으로 봅니다. 창은 창 아래턱이 물건보다 낮을 때만 막습니다.")
                }
                Section {
                    ForEach(reports) { r in
                        Button { selectedWallID = r.id } label: {
                            WallSpaceRow(report: r, selected: r.id == selectedWallID)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("벽 \(reports.count)개 · 들어가는 벽 \(reports.filter { !$0.fits.isEmpty }.count)개")
                } footer: {
                    Text("벽을 고르면 3D에 파란 밑줄(벽), 초록 상자(들어가는 곳), 빨간 띠(막힌 곳)로 보입니다. 길이는 RoomPlan 벽 기준이며 몇 cm 오차가 있을 수 있습니다.")
                }
            }
            .navigationTitle("벽 앞 빈 공간")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if selectedWallID == nil || !reports.contains(where: { $0.id == selectedWallID }) {
                    selectedWallID = (reports.first { !$0.fits.isEmpty } ?? reports.first)?.id
                }
            }
        }
    }
}

private struct WallSpaceRow: View {
    let report: WallSpace.WallReport
    let selected: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("벽 \(report.number) · 길이 \(lengthText(report.length))").font(.subheadline)
                if report.fits.isEmpty {
                    Text("들어갈 곳 없음 · 가장 긴 빈 곳 \(lengthText(report.longestFree))")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(report.fits.enumerated()), id: \.offset) { _, f in
                        Text("들어감: 왼쪽 끝에서 \(lengthText(f.start))–\(lengthText(f.end)) (\(lengthText(f.length)))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.green)
                    }
                }
                if !report.blocks.isEmpty {
                    Text("막는 것: " + Self.names(report.blocks))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
        }
        .contentShape(Rectangle())
    }

    static func names(_ blocks: [WallSpace.Block]) -> String {
        var seen = Set<String>()
        return blocks.map(\.name).filter { seen.insert($0).inserted }.joined(separator: ", ")
    }
}

/// 미터 값을 cm 정수로 입력받는다
private struct CentimeterField: View {
    let title: String
    @Binding var value: Float

    var body: some View {
        let cm = Binding<Int>(get: { Int((value * 100).rounded()) },
                              set: { value = Float(min(max($0, 1), 1000)) / 100 })
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: cm, format: .number)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(cm.wrappedValue) 센티미터")
    }
}
