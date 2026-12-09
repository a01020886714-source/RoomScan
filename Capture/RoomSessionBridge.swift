import ARKit
import Foundation
import RoomPlan

/// RoomPlan 델리게이트 콜백은 어느 스레드에서 올지 문서화돼 있지 않다.
/// 비격리 프록시가 Sendable 값으로 바꾼 뒤 메인 액터로 넘긴다.
nonisolated enum RoomSessionEvent: Sendable {
    case started
    case instruction(CoachingSignal)
    case updated(CapturedRoom)
    case ended(CapturedRoomData, RoomEndError?)
}

nonisolated struct RoomEndError: Sendable, Equatable {
    var code: String
    var message: String

    init(_ error: any Error) {
        if let e = error as? RoomCaptureSession.CaptureError {
            code = "\(e)"
            message = switch e {
            case .worldTrackingFailure: "추적이 중단됐습니다."
            case .exceedSceneSizeLimit: "스캔 범위가 RoomPlan 한도를 넘었습니다."
            case .deviceTooHot: "기기 온도가 높아 스캔이 중단됐습니다."
            case .deviceNotSupported: "이 기기는 RoomPlan을 지원하지 않습니다."
            case .invalidARConfiguration: "AR 구성이 RoomPlan과 맞지 않습니다."
            case .internalError: "RoomPlan 내부 오류가 발생했습니다."
            @unknown default: e.localizedDescription
            }
        } else {
            code = String(describing: type(of: error))
            message = error.localizedDescription
        }
    }
}

nonisolated final class RoomSessionDelegateProxy: RoomCaptureSessionDelegate, Sendable {
    private let sink: @MainActor @Sendable (RoomSessionEvent) -> Void

    init(sink: @escaping @MainActor @Sendable (RoomSessionEvent) -> Void) {
        self.sink = sink
    }

    private func send(_ event: RoomSessionEvent) {
        let sink = self.sink
        Task { @MainActor in sink(event) }
    }

    func captureSession(_ session: RoomCaptureSession, didStartWith configuration: RoomCaptureSession.Configuration) {
        send(.started)
    }

    func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        let signal: CoachingSignal = switch instruction {
        case .moveCloseToWall: .moveCloseToWall
        case .moveAwayFromWall: .moveAwayFromWall
        case .slowDown: .slowDown
        case .turnOnLight: .turnOnLight
        case .lowTexture: .lowTexture
        case .normal: .normal
        @unknown default: .none
        }
        send(.instruction(signal))
    }

    func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        send(.updated(room))
    }

    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: (any Error)?) {
        send(.ended(data, error.map(RoomEndError.init)))
    }
}

/// RoomCaptureView가 끝난 뒤 자체 결과 화면/처리를 하지 않게 한다(후처리는 앱이 직접 수행).
/// RoomCaptureViewDelegate는 NSCoding을 요구한다.
nonisolated final class SuppressPresentationDelegate: NSObject, RoomCaptureViewDelegate, NSCoding, Sendable {
    override init() { super.init() }
    init?(coder: NSCoder) { super.init() }
    func encode(with coder: NSCoder) {}

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: (any Error)?) -> Bool {
        false
    }
}

extension TrackingSignal {
    init(_ state: ARCamera.TrackingState) {
        switch state {
        case .normal: self = .normal
        case .notAvailable: self = .unavailable
        case .limited(let reason):
            switch reason {
            case .initializing: self = .initializing
            case .excessiveMotion: self = .excessiveMotion
            case .insufficientFeatures: self = .insufficientFeatures
            case .relocalizing: self = .relocalizing
            @unknown default: self = .unavailable
            }
        }
    }
}
