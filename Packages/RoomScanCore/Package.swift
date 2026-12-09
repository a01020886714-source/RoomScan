// swift-tools-version: 6.2
// RoomScanCore: 카메라·RoomPlan 프레임워크에 의존하지 않는 순수 계산과 저장 경계.
// 앱 타깃(RoomScan.xcodeproj)은 이 폴더의 Sources를 직접 컴파일하고,
// macOS에서 `swift test`로 같은 코드를 검증한다. 앱과 같은 동시성 설정을 쓴다.
import PackageDescription

let settings: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "RoomScanCore",
    platforms: [.macOS(.v15), .iOS(.v17)],
    products: [.library(name: "RoomScanCore", targets: ["RoomScanCore"])],
    targets: [
        .target(name: "RoomScanCore", swiftSettings: settings),
        .testTarget(name: "RoomScanCoreTests", dependencies: ["RoomScanCore"], swiftSettings: settings),
    ]
)
