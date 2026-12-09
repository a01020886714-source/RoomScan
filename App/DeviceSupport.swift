import ARKit
import AVFoundation
import RoomPlan
import UIKit

enum DeviceSupport {
    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    static var roomPlanSupported: Bool { RoomCaptureSession.isSupported }
    static var sceneDepthSupported: Bool { ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) }
    static var isSupported: Bool { roomPlanSupported && sceneDepthSupported }

    /// 미지원 이유 (지원 기기면 nil)
    static var unsupportedReason: String? {
        if isSimulator {
            return "시뮬레이터에는 카메라와 LiDAR가 없어 스캔할 수 없습니다. 저장된 스캔 보기는 가능합니다."
        }
        switch (roomPlanSupported, sceneDepthSupported) {
        case (true, true): return nil
        case (false, false): return "이 기기는 RoomPlan과 LiDAR 깊이를 지원하지 않습니다. LiDAR가 있는 iPhone Pro / iPad Pro에서 실행해 주세요."
        case (false, true): return "이 기기는 RoomPlan을 지원하지 않습니다."
        case (true, false): return "이 기기는 LiDAR 깊이(sceneDepth)를 지원하지 않습니다."
        }
    }

    /// 예: iPhone16,1 (iPhone 15 Pro)
    nonisolated static var modelIdentifier: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim + " (Simulator)" }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

enum CameraPermission: Equatable {
    case notDetermined, authorized, denied, restricted

    static var current: CameraPermission {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: .authorized
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        @unknown default: .denied
        }
    }

    static func request() async -> CameraPermission {
        _ = await AVCaptureDevice.requestAccess(for: .video)
        return current
    }
}
