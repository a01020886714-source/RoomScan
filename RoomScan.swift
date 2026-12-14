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
                        ScanView(store: library.store,
                                 onFinished: { id in
                                     Task {
                                         await library.reload()
                                         router.showResult(id)
                                     }
                                 },
                                 onCancel: { router.popToRoot() })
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
}
