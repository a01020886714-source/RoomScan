#if DEBUG
import Foundation
import RoomPlan

/// 디버그 전용 실행 인자 (시뮬레이터에서 결과 화면·저장·다시 열기를 확인하기 위함)
/// - `-RoomScanSeedSynthetic YES` : 합성 테스트 방을 '테스트 데이터'로 표시해 저장 (이미 있으면 재사용)
/// - `-RoomScanOpenLatest YES`    : 실행 직후 가장 최근 스캔 결과 화면을 연다
/// - `-RoomScanOpenScan <UUID>`  : 실행 직후 그 스캔 결과 화면을 연다
/// - `-RoomScanShowTemporary YES`: 결과 화면에서 임시 물체를 켠 채로 연다
/// - `-RoomScanDisplayMode 구조`   : 결과 화면 첫 보기 모드 (통합/구조/포인트)
enum DebugLaunchOptions {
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
        if let probe = defaults.string(forKey: "RoomScanExportProbe").flatMap(UUID.init(uuidString:)) {
            await exportProbe(probe, store: library.store)
        }
        await library.reload()
        if let id = defaults.string(forKey: "RoomScanOpenScan").flatMap(UUID.init(uuidString:)),
           library.scans.contains(where: { $0.id == id }) {
            router.showResult(id)
        } else if defaults.bool(forKey: "RoomScanOpenLatest"), let latest = library.scans.first {
            router.showResult(latest.id)
        }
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
                let objects = ApplianceCandidate.annotate(
                    ProductText.annotate(
                        ApplianceBay.annotate(
                            ApplianceFront.annotate(file.all, points: loaded.points, floorHeight: file.floorHeight),
                            points: loaded.points, structure: loaded.structure, floorHeight: file.floorHeight),
                        sightings: loaded.textSightings),
                    sightings: loaded.textSightings, points: loaded.points, floorHeight: file.floorHeight)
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
#endif
