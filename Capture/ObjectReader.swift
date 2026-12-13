import ARKit
import CoreML
import CoreVideo
import Vision
import simd

/// 물체 탐지용으로 복사한 프레임(컬러 전체 + 깊이). ARKit 버퍼는 붙잡지 않는다(프레임 풀 고갈 방지).
///
/// `@unchecked Sendable` 근거: `image`는 여기서 만든 복사본이고 복사가 끝난 뒤 아무도 쓰지 않는다(읽기만).
nonisolated struct DetectFrameInput: @unchecked Sendable {
    let image: CVPixelBuffer
    let depth: [Float32]
    let confidence: [UInt8]?
    let depthSize: SIMD2<Int>
    let intrinsics: simd_float3x3
    let imageSize: SIMD2<Float>
    let cameraTransform: simd_float4x4
    let time: Double

    init?(frame: ARFrame, time: Double) {
        guard let scene = frame.sceneDepth,
              let image = Self.copyBiPlanar(frame.capturedImage),
              let (depth, size) = TextFrameInput.copyDepth(scene.depthMap) else { return nil }
        self.image = image
        self.depth = depth
        depthSize = size
        confidence = scene.confidenceMap.flatMap { TextFrameInput.copyConfidence($0, size: size) }
        intrinsics = frame.camera.intrinsics
        imageSize = SIMD2(Float(frame.camera.imageResolution.width), Float(frame.camera.imageResolution.height))
        cameraTransform = frame.camera.transform
        self.time = time
    }

    /// 카메라 영상(YCbCr 두 평면)을 그대로 복사한다
    static func copyBiPlanar(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        guard CVPixelBufferGetPlaneCount(src) == 2 else { return nil }
        CVPixelBufferLockBaseAddress(src, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(src, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(src)
        var out: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, CVPixelBufferGetWidth(src), CVPixelBufferGetHeight(src), format, attrs, &out)
                == kCVReturnSuccess, let dst = out else { return nil }
        CVPixelBufferLockBaseAddress(dst, [])
        defer { CVPixelBufferUnlockBaseAddress(dst, []) }
        for plane in 0..<2 {
            guard let s = CVPixelBufferGetBaseAddressOfPlane(src, plane),
                  let d = CVPixelBufferGetBaseAddressOfPlane(dst, plane) else { return nil }
            let h = CVPixelBufferGetHeightOfPlane(src, plane)
            let sRow = CVPixelBufferGetBytesPerRowOfPlane(src, plane), dRow = CVPixelBufferGetBytesPerRowOfPlane(dst, plane)
            for y in 0..<h { memcpy(d + y * dRow, s + y * sRow, min(sRow, dRow)) }
        }
        return dst
    }
}

/// 스캔 중 프레임에서 집 물건(냉장고·오븐·의자·식탁·가방 …)을 찾는다. 기기 안 Core ML만 쓰고 영상은 보내지도
/// 저장하지도 않는다. 사람·동물 등 표(`ObjectDetection.labels`)에 없는 이름은 여기서 버린다.
///
/// 모델: Apple이 Core ML로 배포하는 YOLOv3(Int8, COCO 80종, 중복 상자 합치기 포함). 앱에 모델 파일이 없으면
/// 탐지만 건너뛰고 스캔은 그대로 한다(`load()`).
nonisolated enum ObjectReader {
    struct Output: Sendable {
        var sightings: [ObjectSighting]
        var ms: Double
    }

    static let modelName = "YOLOv3Int8LUT"
    /// 탐지 신뢰도가 이보다 낮으면 버린다
    static let minConfidence: Float = 0.35

    /// 모델을 메인 밖에서 불러 둔다. iOS 18 이상이고 앱에 모델이 들어 있을 때만 true(iOS 17에서는 건너뛴다).
    /// 처음 부를 때 62MB를 읽고 컴파일된 모델을 올리므로 메인에서 부르지 않는다
    @concurrent
    static func load() async -> Bool {
        if #available(iOS 18.0, *) { Loaded.model != nil } else { false }
    }

    @available(iOS 18.0, *)
    enum Loaded {
        /// 처음 쓸 때 한 번 불러온다(정적 상수는 스레드 안전하게 한 번만 초기화된다)
        static let model: CoreMLModelContainer? = {
            guard let url = Bundle.main.url(forResource: modelName, withExtension: "mlmodelc") else { return nil }
            let config = MLModelConfiguration()
            config.computeUnits = .all
            guard let ml = try? MLModel(contentsOf: url, configuration: config) else { return nil }
            return try? CoreMLModelContainer(model: ml)
        }()
    }

    @concurrent
    static func read(_ input: DetectFrameInput) async -> Output {
        guard #available(iOS 18.0, *) else { return Output(sightings: [], ms: 0) }
        return await detect(input)
    }

    @available(iOS 18.0, *)
    @concurrent
    static func detect(_ input: DetectFrameInput) async -> Output {
        let clock = ContinuousClock()
        let start = clock.now
        func elapsed() -> Double {
            let d = clock.now - start
            return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        }
        guard let model = Loaded.model else { return Output(sightings: [], ms: 0) }
        let orientation = TextGeometry.orientation(cameraTransform: input.cameraTransform)
        var request = CoreMLRequest(model: model)
        request.cropAndScaleAction = .scaleToFit
        guard let results = try? await request.perform(on: input.image, orientation: orientation.cgOrientation) else {
            return Output(sightings: [], ms: elapsed())
        }

        let depthConfidence = UInt8(ARConfidenceLevel.medium.rawValue)
        let depth = input.depth, confidence = input.confidence, width = input.depthSize.x
        func depthAt(_ x: Int, _ y: Int) -> Float? {
            let i = y * width + x
            let d = depth[i]
            guard d.isFinite, d >= 0.2, d <= 5, (confidence?[i] ?? depthConfidence) >= depthConfidence else { return nil }
            return d
        }
        func world(_ vision: SIMD2<Float>) -> SIMD3<Float>? {
            TextGeometry.worldPoint(sensor: TextGeometry.sensorPoint(vision: vision, orientation: orientation),
                                    depthSize: input.depthSize, depth: depthAt, imageIntrinsics: input.intrinsics,
                                    imageSize: input.imageSize, cameraToWorld: input.cameraTransform)
        }

        var out: [ObjectSighting] = []
        for case let o as RecognizedObjectObservation in results {
            guard let top = o.labels.first, top.confidence >= minConfidence,
                  ObjectDetection.labels[top.identifier] != nil else { continue }
            let r = o.boundingBox.cgRect
            let mid = SIMD2(Float(r.midX), Float(r.midY))
            // 상자 가운데 3×3 점(가운데 40%)의 월드 위치 중앙값: 가운데 한 점이 뒤 벽에 걸리는 일을 줄인다
            var pts: [SIMD3<Float>] = []
            for dy in [-0.2, 0, 0.2] as [Float] {
                for dx in [-0.2, 0, 0.2] as [Float] {
                    if let p = world(mid + SIMD2(dx * Float(r.width), dy * Float(r.height))) { pts.append(p) }
                }
            }
            guard pts.count >= 3 else { continue }
            func median(_ v: [Float]) -> Float { v.sorted()[v.count / 2] }
            let center = SIMD3(median(pts.map(\.x)), median(pts.map(\.y)), median(pts.map(\.z)))
            // 크기 근사: 상자 양 끝을 센서 영상으로 옮겨 가운데 깊이(카메라 앞 거리)로 m 환산
            let k = PinholeIntrinsics(matrix: input.intrinsics)
            let local = input.cameraTransform.inverse * SIMD4(center, 1)
            let z = -local.z
            func span(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
                let d = TextGeometry.sensorPoint(vision: b, orientation: orientation)
                    - TextGeometry.sensorPoint(vision: a, orientation: orientation)
                return simd_length(SIMD2(d.x * input.imageSize.x / k.fx, d.y * input.imageSize.y / k.fy)) * z
            }
            let size = SIMD2(span(SIMD2(Float(r.minX), mid.y), SIMD2(Float(r.maxX), mid.y)),
                             span(SIMD2(mid.x, Float(r.minY)), SIMD2(mid.x, Float(r.maxY))))
            out.append(ObjectSighting(label: top.identifier, confidence: top.confidence, position: center,
                                      size: z > 0 ? size : nil, time: input.time))
        }
        return Output(sightings: out, ms: elapsed())
    }
}
