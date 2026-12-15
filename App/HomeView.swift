import SwiftUI

struct HomeView: View {
    @Environment(AppRouter.self) private var router
    @Environment(ScanLibrary.self) private var library
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var permission = CameraPermission.current
    @State private var isRequesting = false

    private let unsupportedReason = DeviceSupport.unsupportedReason

    var body: some View {
        List {
            Section {
                SupportStatusRow(unsupportedReason: unsupportedReason, permission: permission)
                if permission == .denied || permission == .restricted {
                    Button("설정에서 카메라 허용하기", systemImage: "gear") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }

            Section {
                Button(action: startScan) {
                    Label(isRequesting ? "카메라 권한 확인 중…" : "스캔 시작", systemImage: "viewfinder")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canStart || isRequesting)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                Text("벽 한쪽에서 시작해 방 둘레를 한 번 천천히 훑습니다. 완료하면 RoomPlan 구조와 LiDAR 컬러 포인트가 한 스캔으로 이 기기에 저장됩니다. 카메라·깊이 데이터는 기기 밖으로 나가지 않습니다.")
            }

            Section("저장된 스캔") {
                if library.scans.isEmpty {
                    Text(library.isLoaded ? "아직 저장된 스캔이 없습니다." : "불러오는 중…")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(library.scans) { scan in
                        NavigationLink(value: Route.result(scan.id)) {
                            ScanRow(scan: scan)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { library.scans[$0].id }
                        Task { for id in ids { await library.delete(id) } }
                    }
                }
            }
        }
        .navigationTitle("Room Scan")
        .refreshable { await library.reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { permission = CameraPermission.current }
        }
    }

    private var canStart: Bool {
        if isScanPreview { return true }
        return unsupportedReason == nil && permission != .denied && permission != .restricted
    }

    /// 개발용 스캔 화면 미리보기(카메라 없이 안내·버튼만)
    private var isScanPreview: Bool {
        #if DEBUG
        DebugLaunchOptions.scanPreview
        #else
        false
        #endif
    }

    private func startScan() {
        guard canStart else { return }
        if isScanPreview {
            router.startScan()
            return
        }
        if permission == .authorized {
            router.startScan()
            return
        }
        isRequesting = true
        Task {
            permission = await CameraPermission.request()
            isRequesting = false
            if permission == .authorized { router.startScan() }
        }
    }
}

private struct SupportStatusRow: View {
    let unsupportedReason: String?
    let permission: CameraPermission

    var body: some View {
        if let unsupportedReason {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("LiDAR 기기가 필요합니다").font(.headline)
                    Text(unsupportedReason).font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        } else {
            switch permission {
            case .denied, .restricted:
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("카메라 권한이 꺼져 있습니다").font(.headline)
                        Text("스캔하려면 설정 > Room Scan > 카메라를 켜 주세요.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "camera.badge.ellipsis").foregroundStyle(.red)
                }
            default:
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("이 기기는 실내 스캔을 지원합니다").font(.headline)
                        Text("RoomPlan 구조 + LiDAR 깊이 동시 수집")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                }
            }
        }
    }
}

private struct ScanRow: View {
    let scan: ScanMetadata

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(scan.name).font(.body.weight(.semibold))
                if scan.isSynthetic {
                    Text("테스트 데이터").font(.caption2.weight(.bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.yellow.opacity(0.3), in: Capsule())
                }
            }
            Text("\(scan.outcome.title) · 벽 \(scan.structure.walls) · 물체 \(scan.structure.objects) · 포인트 \(scan.pointCount.formatted())")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
