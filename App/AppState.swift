import Foundation
import Observation

enum Route: Hashable {
    case scan
    case result(UUID)
}

@Observable
final class AppRouter {
    var path: [Route] = []

    func startScan() { path = [.scan] }

    /// 스캔 화면을 결과 화면으로 바꾼다(뒤로 가면 홈).
    func showResult(_ id: UUID) { path = [.result(id)] }

    func popToRoot() { path = [] }
}

/// 저장된 스캔 목록. 파일 I/O는 메인 밖에서 한다.
@Observable
final class ScanLibrary {
    private(set) var scans: [ScanMetadata] = []
    private(set) var isLoaded = false
    let store: ScanStore

    init(store: ScanStore = ScanStore(root: ScanStore.defaultRoot())) {
        self.store = store
    }

    func reload() async {
        scans = await Self.list(store)
        isLoaded = true
    }

    func delete(_ id: UUID) async {
        await Self.delete(id, store)
        await reload()
    }

    @concurrent
    nonisolated static func list(_ store: ScanStore) async -> [ScanMetadata] {
        store.list()
    }

    @concurrent
    nonisolated static func delete(_ id: UUID, _ store: ScanStore) async {
        try? store.delete(id: id)
    }
}
