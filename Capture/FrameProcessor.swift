import ARKit
import CoreVideo
import simd

/// 채택된 ARFrame에서 꺼낸 것. ARFrame 자체는 붙잡지 않는다(ARKit 프레임 풀 고갈 방지).
///
/// `@unchecked Sendable` 근거: ARKit이 넘겨준 CVPixelBuffer는 이후 쓰지 않는 읽기 전용 버퍼이고,
/// 여기서는 read-only 잠금으로만 읽는다. 동시에 처리 중인 프레임은 컨트롤러가 최대 2개로 제한한다.
nonisolated struct CapturedFrameInput: @unchecked Sendable {
    let depthMap: CVPixelBuffer
    let confidenceMap: CVPixelBuffer?
    let capturedImage: CVPixelBuffer
    let intrinsics: simd_float3x3
    let imageResolution: CGSize
    let cameraTransform: simd_float4x4
    let timestamp: TimeInterval

    init?(frame: ARFrame) {
        guard let depth = frame.sceneDepth else { return nil }
        depthMap = depth.depthMap
        confidenceMap = depth.confidenceMap
        capturedImage = frame.capturedImage
        intrinsics = frame.camera.intrinsics
        imageResolution = frame.camera.imageResolution
        cameraTransform = frame.camera.transform
        timestamp = frame.timestamp
    }
}

nonisolated struct FrameProcessingOutput: Sendable {
    enum Status: Sendable { case ok, lowConfidence, unsupportedFormat(String) }
    var status: Status
    var points: [ScanPoint]
    var validRatio: Float
    var processingMs: Double
    var depthSize: String
    /// 이 프레임의 카메라 위치(월드). 모서리 번짐 세기에 쓴다
    var cameraPosition: SIMD3<Float> = .zero
}

/// CVPixelBuffer 위의 `DepthFrameSource`. 잠금은 호출자가 관리한다.
nonisolated struct PixelBufferFrameSource: DepthFrameSource {
    let depthWidth: Int
    let depthHeight: Int
    let depthBase: UnsafeRawPointer
    let depthRowBytes: Int
    let confBase: UnsafeRawPointer?
    let confRowBytes: Int
    let yBase: UnsafeRawPointer
    let yRowBytes: Int
    let yWidth: Int
    let yHeight: Int
    let cbcrBase: UnsafeRawPointer
    let cbcrRowBytes: Int
    let cbcrWidth: Int
    let cbcrHeight: Int

    func depth(x: Int, y: Int) -> Float {
        depthBase.loadUnaligned(fromByteOffset: y * depthRowBytes + x * 4, as: Float32.self)
    }

    func confidence(x: Int, y: Int) -> UInt8? {
        confBase?.load(fromByteOffset: y * confRowBytes + x, as: UInt8.self)
    }

    func color(u: Float, v: Float) -> SIMD3<UInt8> {
        let px = min(max(Int(u * Float(yWidth)), 0), yWidth - 1)
        let py = min(max(Int(v * Float(yHeight)), 0), yHeight - 1)
        let luma = yBase.load(fromByteOffset: py * yRowBytes + px, as: UInt8.self)
        let cx = min(px / 2, cbcrWidth - 1)
        let cy = min(py / 2, cbcrHeight - 1)
        let o = cy * cbcrRowBytes + cx * 2
        let cb = cbcrBase.load(fromByteOffset: o, as: UInt8.self)
        let cr = cbcrBase.load(fromByteOffset: o + 1, as: UInt8.self)
        return YCbCr.rgb(y: luma, cb: cb, cr: cr)
    }
}

nonisolated enum FrameProcessor {
    static let sampling = DepthSamplingConfig(stride: 3, minDepth: 0.2, maxDepth: 5.0,
                                              minConfidence: UInt8(ARConfidenceLevel.medium.rawValue),
                                              minValidRatio: 0.15)

    /// 깊이 → 월드 좌표 컬러 포인트. 협력 스레드 풀에서 실행된다(메인 스레드를 막지 않음).
    @concurrent
    static func process(_ input: CapturedFrameInput) async -> FrameProcessingOutput {
        let clock = ContinuousClock()
        let start = clock.now
        func ms() -> Double {
            let d = clock.now - start
            return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        }

        let depth = input.depthMap
        let image = input.capturedImage
        let depthSize = "\(CVPixelBufferGetWidth(depth))×\(CVPixelBufferGetHeight(depth))"
        let depthFormat = CVPixelBufferGetPixelFormatType(depth)
        let imageFormat = CVPixelBufferGetPixelFormatType(image)
        guard depthFormat == kCVPixelFormatType_DepthFloat32,
              imageFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || imageFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(image) == 2
        else {
            return FrameProcessingOutput(status: .unsupportedFormat("depth \(depthFormat) image \(imageFormat)"),
                                         points: [], validRatio: 0, processingMs: ms(), depthSize: depthSize)
        }
        var conf = input.confidenceMap
        if let c = conf, CVPixelBufferGetPixelFormatType(c) != kCVPixelFormatType_OneComponent8 { conf = nil }

        CVPixelBufferLockBaseAddress(depth, .readOnly)
        CVPixelBufferLockBaseAddress(image, .readOnly)
        if let conf { CVPixelBufferLockBaseAddress(conf, .readOnly) }
        defer {
            CVPixelBufferUnlockBaseAddress(depth, .readOnly)
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
            if let conf { CVPixelBufferUnlockBaseAddress(conf, .readOnly) }
        }

        guard let depthBase = CVPixelBufferGetBaseAddress(depth),
              let yBase = CVPixelBufferGetBaseAddressOfPlane(image, 0),
              let cbcrBase = CVPixelBufferGetBaseAddressOfPlane(image, 1)
        else {
            return FrameProcessingOutput(status: .unsupportedFormat("no base address"), points: [],
                                         validRatio: 0, processingMs: ms(), depthSize: depthSize)
        }

        let source = PixelBufferFrameSource(
            depthWidth: CVPixelBufferGetWidth(depth),
            depthHeight: CVPixelBufferGetHeight(depth),
            depthBase: UnsafeRawPointer(depthBase),
            depthRowBytes: CVPixelBufferGetBytesPerRow(depth),
            confBase: conf.flatMap { CVPixelBufferGetBaseAddress($0) }.map { UnsafeRawPointer($0) },
            confRowBytes: conf.map { CVPixelBufferGetBytesPerRow($0) } ?? 0,
            yBase: UnsafeRawPointer(yBase),
            yRowBytes: CVPixelBufferGetBytesPerRowOfPlane(image, 0),
            yWidth: CVPixelBufferGetWidthOfPlane(image, 0),
            yHeight: CVPixelBufferGetHeightOfPlane(image, 0),
            cbcrBase: UnsafeRawPointer(cbcrBase),
            cbcrRowBytes: CVPixelBufferGetBytesPerRowOfPlane(image, 1),
            cbcrWidth: CVPixelBufferGetWidthOfPlane(image, 1),
            cbcrHeight: CVPixelBufferGetHeightOfPlane(image, 1))

        let result = DepthUnprojection.sample(
            source,
            imageIntrinsics: input.intrinsics,
            imageSize: SIMD2(Float(input.imageResolution.width), Float(input.imageResolution.height)),
            cameraToWorld: input.cameraTransform,
            config: sampling)

        return FrameProcessingOutput(status: result.rejectedForLowConfidence ? .lowConfidence : .ok,
                                     points: result.points, validRatio: result.validRatio,
                                     processingMs: ms(), depthSize: depthSize,
                                     cameraPosition: SIMD3(input.cameraTransform.columns.3.x,
                                                           input.cameraTransform.columns.3.y,
                                                           input.cameraTransform.columns.3.z))
    }
}

/// 매 틱 깊이 품질 측정용 (컬러 불필요)
nonisolated struct DepthOnlySource: DepthFrameSource {
    let depthWidth: Int
    let depthHeight: Int
    let depthBase: UnsafeRawPointer
    let depthRowBytes: Int
    let confBase: UnsafeRawPointer?
    let confRowBytes: Int

    func depth(x: Int, y: Int) -> Float {
        depthBase.loadUnaligned(fromByteOffset: y * depthRowBytes + x * 4, as: Float32.self)
    }

    func confidence(x: Int, y: Int) -> UInt8? {
        confBase?.load(fromByteOffset: y * confRowBytes + x, as: UInt8.self)
    }

    func color(u: Float, v: Float) -> SIMD3<UInt8> { .zero }
}

extension FrameProcessor {
    /// 메인 틱에서 호출: 256×192 깊이 맵을 8픽셀 간격(768점)으로만 읽는다.
    nonisolated static func measureQuality(_ depthData: ARDepthData) -> DepthQuality? {
        let depth = depthData.depthMap
        guard CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32 else { return nil }
        var conf = depthData.confidenceMap
        if let c = conf, CVPixelBufferGetPixelFormatType(c) != kCVPixelFormatType_OneComponent8 { conf = nil }
        CVPixelBufferLockBaseAddress(depth, .readOnly)
        if let conf { CVPixelBufferLockBaseAddress(conf, .readOnly) }
        defer {
            CVPixelBufferUnlockBaseAddress(depth, .readOnly)
            if let conf { CVPixelBufferUnlockBaseAddress(conf, .readOnly) }
        }
        guard let base = CVPixelBufferGetBaseAddress(depth) else { return nil }
        let source = DepthOnlySource(
            depthWidth: CVPixelBufferGetWidth(depth), depthHeight: CVPixelBufferGetHeight(depth),
            depthBase: UnsafeRawPointer(base), depthRowBytes: CVPixelBufferGetBytesPerRow(depth),
            confBase: conf.flatMap { CVPixelBufferGetBaseAddress($0) }.map { UnsafeRawPointer($0) },
            confRowBytes: conf.map { CVPixelBufferGetBytesPerRow($0) } ?? 0)
        return DepthUnprojection.quality(source, stride: 8, config: sampling)
    }
}
