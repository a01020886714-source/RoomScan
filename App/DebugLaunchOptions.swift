#if DEBUG
import Foundation

/// 디버그 전용 실행 인자 (시뮬레이터에서 결과 화면·저장·다시 열기를 확인하기 위함)
/// - `-RoomScanSeedSynthetic YES` : 합성 테스트 방을 '테스트 데이터'로 표시해 저장 (이미 있으면 재사용)
/// - `-RoomScanOpenLatest YES`    : 실행 직후 가장 최근 스캔 결과 화면을 연다
/// - `-RoomScanOpenScan <UUID>`  : 실행 직후 그 스캔 결과 화면을 연다
/// - `-RoomScanShowTemporary YES`: 결과 화면에서 임시 물체를 켠 채로 연다
/// - `-RoomScanDisplayMode 구조`   : 결과 화면 첫 보기 모드 (통합/구조/포인트)
enum DebugLaunchOptions {
    static var showTemporaryInitially: Bool { UserDefaults.standard.bool(forKey: "RoomScanShowTemporary") }

    static var initialDisplayMode: DisplayMode {
        UserDefaults.standard.string(forKey: "RoomScanDisplayMode").flatMap(DisplayMode.init(rawValue:)) ?? .combined
    }

    static func apply(library: ScanLibrary, router: AppRouter) async {
        let defaults = UserDefaults.standard
        print("[RoomScan] debug launch seed=\(defaults.bool(forKey: "RoomScanSeedSynthetic")) openLatest=\(defaults.bool(forKey: "RoomScanOpenLatest"))")
        if defaults.bool(forKey: "RoomScanSeedSynthetic") {
            await seedSynthetic(library.store)
        }
        await library.reload()
        if let id = defaults.string(forKey: "RoomScanOpenScan").flatMap(UUID.init(uuidString:)),
           library.scans.contains(where: { $0.id == id }) {
            router.showResult(id)
        } else if defaults.bool(forKey: "RoomScanOpenLatest"), let latest = library.scans.first {
            router.showResult(latest.id)
        }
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
            let objects = ObjectLayering.classify(structure: structure, clusters: analysis.clusters,
                                                  floorHeight: analysis.floorHeight)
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
