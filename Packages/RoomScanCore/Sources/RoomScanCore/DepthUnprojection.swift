import simd

/// 한 프레임의 깊이·신뢰도·컬러 영상 접근. 앱에서는 CVPixelBuffer로, 테스트에서는 배열로 구현한다.
nonisolated public protocol DepthFrameSource {
    var depthWidth: Int { get }
    var depthHeight: Int { get }
    /// 미터 단위 깊이
    func depth(x: Int, y: Int) -> Float
    /// ARConfidenceLevel raw 값(0 low, 1 medium, 2 high). 신뢰도 맵이 없으면 nil.
    func confidence(x: Int, y: Int) -> UInt8?
    /// 정규화 영상 좌표(0...1)의 컬러
    func color(u: Float, v: Float) -> SIMD3<UInt8>
}

nonisolated public struct DepthSamplingConfig: Sendable, Equatable {
    /// 깊이 맵에서 몇 픽셀마다 한 점을 뽑을지
    public var stride: Int
    public var minDepth: Float
    public var maxDepth: Float
    /// 이 값 미만의 신뢰도는 버린다 (1 = medium)
    public var minConfidence: UInt8
    /// 프레임 전체에서 유효 깊이 비율이 이보다 낮으면 프레임을 채택하지 않는다
    public var minValidRatio: Float

    public init(stride: Int = 3, minDepth: Float = 0.2, maxDepth: Float = 5.0,
                minConfidence: UInt8 = 1, minValidRatio: Float = 0.15) {
        self.stride = Swift.max(1, stride)
        self.minDepth = minDepth
        self.maxDepth = maxDepth
        self.minConfidence = minConfidence
        self.minValidRatio = minValidRatio
    }
}

nonisolated public struct DepthFrameResult: Sendable {
    public var points: [ScanPoint]
    public var sampledPixels: Int
    public var validPixels: Int
    public var medianDepth: Float?
    /// 유효 깊이 비율이 너무 낮아 포인트를 버렸는지
    public var rejectedForLowConfidence: Bool

    public var validRatio: Float {
        sampledPixels == 0 ? 0 : Float(validPixels) / Float(sampledPixels)
    }
}

/// 매 틱 경량 측정용 깊이 품질 (포인트를 만들지 않음)
nonisolated public struct DepthQuality: Sendable, Equatable {
    /// 범위 안 + 신뢰도 충족 비율
    public var validRatio: Float
    /// 최소 깊이보다 가까운 비율 (렌즈 가림, 벽에 너무 붙음)
    public var tooNearRatio: Float
    public var samples: Int

    public init(validRatio: Float, tooNearRatio: Float, samples: Int) {
        self.validRatio = validRatio
        self.tooNearRatio = tooNearRatio
        self.samples = samples
    }
}

nonisolated public enum DepthUnprojection {
    /// 깊이 맵을 성기게(기본 8픽셀 간격, 256×192에서 768점) 훑어 품질만 잰다.
    public static func quality<S: DepthFrameSource>(_ source: S, stride step: Int = 8,
                                                    config: DepthSamplingConfig = DepthSamplingConfig()) -> DepthQuality {
        let w = source.depthWidth, h = source.depthHeight
        guard w > 0, h > 0 else { return DepthQuality(validRatio: 0, tooNearRatio: 0, samples: 0) }
        let step = Swift.max(1, step)
        var n = 0, valid = 0, near = 0
        var y = step / 2
        while y < h {
            var x = step / 2
            while x < w {
                n += 1
                let d = source.depth(x: x, y: y)
                if d.isFinite, d < config.minDepth {
                    near += 1
                } else if d.isFinite, d <= config.maxDepth,
                          (source.confidence(x: x, y: y) ?? config.minConfidence) >= config.minConfidence {
                    valid += 1
                }
                x += step
            }
            y += step
        }
        return DepthQuality(validRatio: Float(valid) / Float(n), tooNearRatio: Float(near) / Float(n), samples: n)
    }

    /// 깊이 맵을 격자 샘플링해 월드 좌표 컬러 포인트로 바꾼다.
    /// - Parameters:
    ///   - imageIntrinsics: `ARCamera.intrinsics` (capturedImage 해상도 기준)
    ///   - imageSize: `ARCamera.imageResolution`
    ///   - cameraToWorld: `ARCamera.transform` (센서 가로 방향 기준)
    public static func sample<S: DepthFrameSource>(
        _ source: S,
        imageIntrinsics: simd_float3x3,
        imageSize: SIMD2<Float>,
        cameraToWorld: simd_float4x4,
        config: DepthSamplingConfig = DepthSamplingConfig()
    ) -> DepthFrameResult {
        let w = source.depthWidth
        let h = source.depthHeight
        guard w > 0, h > 0, imageSize.x > 0, imageSize.y > 0 else {
            return DepthFrameResult(points: [], sampledPixels: 0, validPixels: 0,
                                    medianDepth: nil, rejectedForLowConfidence: true)
        }
        let depthSize = SIMD2(Float(w), Float(h))
        let k = PinholeIntrinsics(matrix: imageIntrinsics).scaled(from: imageSize, to: depthSize)
        let step = config.stride
        let start = step / 2

        var points: [ScanPoint] = []
        points.reserveCapacity((w / step + 1) * (h / step + 1))
        var depths: [Float] = []
        depths.reserveCapacity(points.capacity)
        var sampled = 0

        var y = start
        while y < h {
            var x = start
            while x < w {
                sampled += 1
                let d = source.depth(x: x, y: y)
                if d.isFinite, d >= config.minDepth, d <= config.maxDepth,
                   (source.confidence(x: x, y: y) ?? config.minConfidence) >= config.minConfidence {
                    let pixel = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                    let world = cameraToWorld.transformPoint(k.cameraPoint(pixel: pixel, depth: d))
                    let color = source.color(u: pixel.x / depthSize.x, v: pixel.y / depthSize.y)
                    points.append(ScanPoint(position: world, color: color))
                    depths.append(d)
                }
                x += step
            }
            y += step
        }

        let valid = points.count
        var median: Float?
        if !depths.isEmpty {
            depths.sort()
            median = depths[depths.count / 2]
        }
        let ratio = sampled == 0 ? 0 : Float(valid) / Float(sampled)
        let rejected = ratio < config.minValidRatio
        return DepthFrameResult(points: rejected ? [] : points, sampledPixels: sampled,
                                validPixels: valid, medianDepth: median,
                                rejectedForLowConfidence: rejected)
    }
}
