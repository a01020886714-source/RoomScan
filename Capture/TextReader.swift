import ARKit
import CoreVideo
import Vision
import simd

/// 글자 읽기용으로 복사한 프레임. ARKit 버퍼는 붙잡지 않는다(복사 후 바로 놓아 프레임 풀 고갈 방지).
///
/// `@unchecked Sendable` 근거: `luma`는 여기서 만든 버퍼이고 복사가 끝난 뒤 아무도 쓰지 않는다(읽기만).
nonisolated struct TextFrameInput: @unchecked Sendable {
    let luma: CVPixelBuffer
    let depth: [Float32]
    let confidence: [UInt8]?
    let depthSize: SIMD2<Int>
    let intrinsics: simd_float3x3
    let imageSize: SIMD2<Float>
    let cameraTransform: simd_float4x4
    /// 스캔 시작부터 초
    let time: Double

    /// 밝기 평면과 깊이만 복사한다(색은 글자 읽기에 필요 없다)
    init?(frame: ARFrame, time: Double) {
        guard let scene = frame.sceneDepth,
              let luma = Self.copyLuma(frame.capturedImage),
              let (depth, size) = Self.copyDepth(scene.depthMap) else { return nil }
        self.luma = luma
        self.depth = depth
        self.depthSize = size
        confidence = scene.confidenceMap.flatMap { Self.copyConfidence($0, size: size) }
        intrinsics = frame.camera.intrinsics
        imageSize = SIMD2(Float(frame.camera.imageResolution.width), Float(frame.camera.imageResolution.height))
        cameraTransform = frame.camera.transform
        self.time = time
    }

    static func copyLuma(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        guard CVPixelBufferGetPlaneCount(src) >= 1 else { return nil }
        CVPixelBufferLockBaseAddress(src, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(src, .readOnly) }
        let w = CVPixelBufferGetWidthOfPlane(src, 0), h = CVPixelBufferGetHeightOfPlane(src, 0)
        guard let srcBase = CVPixelBufferGetBaseAddressOfPlane(src, 0) else { return nil }
        let srcRow = CVPixelBufferGetBytesPerRowOfPlane(src, 0)
        var out: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_OneComponent8, attrs, &out) == kCVReturnSuccess,
              let dst = out else { return nil }
        CVPixelBufferLockBaseAddress(dst, [])
        defer { CVPixelBufferUnlockBaseAddress(dst, []) }
        guard let dstBase = CVPixelBufferGetBaseAddress(dst) else { return nil }
        let dstRow = CVPixelBufferGetBytesPerRow(dst)
        for y in 0..<h {
            memcpy(dstBase + y * dstRow, srcBase + y * srcRow, min(w, srcRow, dstRow))
        }
        return dst
    }

    static func copyDepth(_ buf: CVPixelBuffer) -> ([Float32], SIMD2<Int>)? {
        guard CVPixelBufferGetPixelFormatType(buf) == kCVPixelFormatType_DepthFloat32 else { return nil }
        CVPixelBufferLockBaseAddress(buf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        let w = CVPixelBufferGetWidth(buf), h = CVPixelBufferGetHeight(buf)
        guard let base = CVPixelBufferGetBaseAddress(buf) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(buf)
        var out = [Float32](repeating: 0, count: w * h)
        out.withUnsafeMutableBytes { dst in
            for y in 0..<h { memcpy(dst.baseAddress! + y * w * 4, base + y * row, w * 4) }
        }
        return (out, SIMD2(w, h))
    }

    static func copyConfidence(_ buf: CVPixelBuffer, size: SIMD2<Int>) -> [UInt8]? {
        guard CVPixelBufferGetWidth(buf) == size.x, CVPixelBufferGetHeight(buf) == size.y else { return nil }
        CVPixelBufferLockBaseAddress(buf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buf) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(buf)
        var out = [UInt8](repeating: 0, count: size.x * size.y)
        out.withUnsafeMutableBytes { dst in
            for y in 0..<size.y { memcpy(dst.baseAddress! + y * size.x, base + y * row, size.x) }
        }
        return out
    }
}

/// 스캔 중 프레임에서 제품 글자(브랜드·제품군·모델명)를 읽는다. 기기 안에서만 처리한다.
/// 제품 글자가 아닌 글자는 여기서 버리고 돌려주지 않는다.
nonisolated enum TextReader {
    struct Output: Sendable {
        var sightings: [TextSighting]
        var ms: Double
        /// 신뢰도를 넘은 인식 줄 수 · 그중 제품 글자가 든 줄 · 위치(깊이)를 못 잡아 버린 제품 글자 수
        var lines = 0
        var productLines = 0
        var noPosition = 0
        /// Vision 오류(있으면). 글자 내용은 들어 있지 않다
        var error: String?
    }

    /// Vision 인식 신뢰도가 이보다 낮은 줄은 버린다
    static let minConfidence: Float = 0.3
    /// 영상 높이 대비 이보다 작은 글자는 찾지 않는다(속도). 1m에서 약 1cm 글자
    static let minimumTextHeight: Float = 0.01

    @concurrent
    static func read(_ input: TextFrameInput) async -> Output {
        let clock = ContinuousClock()
        let start = clock.now
        let orientation = TextGeometry.orientation(cameraTransform: input.cameraTransform)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false // 모델명은 사전 낱말이 아니다
        request.recognitionLanguages = ["ko-KR", "en-US"]
        request.minimumTextHeight = minimumTextHeight
        let handler = VNImageRequestHandler(cvPixelBuffer: input.luma, orientation: orientation.cgOrientation, options: [:])
        var failure: String?
        do { try handler.perform([request]) } catch { failure = String(describing: error) }

        let depthConfidence = UInt8(ARConfidenceLevel.medium.rawValue)
        let depth = input.depth, confidence = input.confidence, width = input.depthSize.x
        func depthAt(_ x: Int, _ y: Int) -> Float? {
            let i = y * width + x
            let d = depth[i]
            guard d.isFinite, d >= 0.2, d <= 5, (confidence?[i] ?? depthConfidence) >= depthConfidence else { return nil }
            return d
        }

        var out: [TextSighting] = []
        var lines = 0, productLines = 0, noPosition = 0
        for observation in request.results ?? [] {
            guard let top = observation.topCandidates(1).first, top.confidence >= Self.minConfidence else { continue }
            lines += 1
            let found = ProductText.classify(top.string)
            guard !found.isEmpty else { continue }
            productLines += 1
            let box = observation.boundingBox
            let uv = TextGeometry.sensorPoint(vision: SIMD2(Float(box.midX), Float(box.midY)), orientation: orientation)
            guard let world = TextGeometry.worldPoint(sensor: uv, depthSize: input.depthSize, depth: depthAt,
                                                      imageIntrinsics: input.intrinsics, imageSize: input.imageSize,
                                                      cameraToWorld: input.cameraTransform) else {
                noPosition += found.count
                continue
            }
            for f in found {
                out.append(TextSighting(text: f.text, kind: f.kind, confidence: top.confidence,
                                        position: world, time: input.time))
            }
        }
        let elapsed = clock.now - start
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        return Output(sightings: out, ms: ms, lines: lines, productLines: productLines,
                      noPosition: noPosition, error: failure)
    }
}

extension TextGeometry.Orientation {
    nonisolated var cgOrientation: CGImagePropertyOrientation {
        switch self {
        case .up: .up
        case .right: .right
        case .left: .left
        case .down: .down
        }
    }
}
