import SwiftUI

@main
struct RoomScanApp: App {
    @State private var router = AppRouter()
    @State private var library = ScanLibrary()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(router)
                .environment(library)
        }
    }
}

struct RootView: View {
    @Environment(AppRouter.self) private var router
    @Environment(ScanLibrary.self) private var library

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) {
            HomeView()
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .scan:
                        #if DEBUG
                        if DebugLaunchOptions.scanPreview {
                            ScanPreviewView(resultID: DebugLaunchOptions.previewResultID ?? library.scans.first?.id,
                                            onFinished: { router.showResult($0) },
                                            onCancel: { router.popToRoot() })
                        } else {
                            scanView
                        }
                        #else
                        scanView
                        #endif
                    case .result(let id): ResultView(scanID: id)
                    }
                }
        }
        .task {
            #if DEBUG
            await DebugLaunchOptions.apply(library: library, router: router)
            #endif
            if !library.isLoaded { await library.reload() }
        }
    }

    private var scanView: some View {
        ScanView(store: library.store,
                 onFinished: { id in
                     Task {
                         await library.reload()
                         router.showResult(id)
                     }
                 },
                 onCancel: { router.popToRoot() })
    }
}
