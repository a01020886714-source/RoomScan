import simd

/// 핀홀 카메라 내부 파라미터(픽셀 단위).
///
/// ARKit `ARCamera.intrinsics`는 `capturedImage`(예: 1920×1440) 해상도 기준이다.
/// LiDAR 깊이 맵(예: 256×192)의 픽셀을 역투영하려면 같은 비율로 축소해야 한다.
nonisolated public struct PinholeIntrinsics: Sendable, Equatable {
    public var fx: Float
    public var fy: Float
    public var cx: Float
    public var cy: Float

    public init(fx: Float, fy: Float, cx: Float, cy: Float) {
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
    }

    /// simd 3×3은 열 우선: columns.0 = (fx, 0, 0), columns.1 = (0, fy, 0), columns.2 = (cx, cy, 1)
    public init(matrix m: simd_float3x3) {
        self.init(fx: m.columns.0.x, fy: m.columns.1.y, cx: m.columns.2.x, cy: m.columns.2.y)
    }

    /// `source` 해상도 기준 파라미터를 `target` 해상도 기준으로 변환한다.
    /// 픽셀 중심을 (i + 0.5)로 표현하면 이 축소는 Apple 샘플처럼
    /// 영상 좌표로 올려 역투영하는 방식과 정확히 같다.
    public func scaled(from source: SIMD2<Float>, to target: SIMD2<Float>) -> PinholeIntrinsics {
        let sx = target.x / source.x
        let sy = target.y / source.y
        return PinholeIntrinsics(fx: fx * sx, fy: fy * sy, cx: cx * sx, cy: cy * sy)
    }

    /// 픽셀 좌표(영상 축: x 오른쪽, y 아래)와 광축 깊이(미터)를
    /// ARKit 카메라 좌표(x 오른쪽, y 위, -z 전방)로 역투영한다.
    @inline(__always)
    public func cameraPoint(pixel: SIMD2<Float>, depth: Float) -> SIMD3<Float> {
        let x = (pixel.x - cx) / fx * depth
        let y = (pixel.y - cy) / fy * depth
        return SIMD3(x, -y, -depth)
    }

    /// 카메라 좌표 → 픽셀 좌표 (검증용 역함수)
    public func project(cameraPoint p: SIMD3<Float>) -> SIMD2<Float> {
        let depth = -p.z
        return SIMD2(p.x / depth * fx + cx, -p.y / depth * fy + cy)
    }
}

nonisolated public enum YCbCr {
    /// BT.601 full range (ARKit capturedImage: 420YpCbCr8BiPlanarFullRange)
    @inline(__always)
    public static func rgb(y: UInt8, cb: UInt8, cr: UInt8) -> SIMD3<UInt8> {
        let yf = Float(y)
        let cbf = Float(cb) - 128
        let crf = Float(cr) - 128
        let r = yf + 1.402 * crf
        let g = yf - 0.344136 * cbf - 0.714136 * crf
        let b = yf + 1.772 * cbf
        return SIMD3(clampByte(r), clampByte(g), clampByte(b))
    }

    @inline(__always)
    static func clampByte(_ v: Float) -> UInt8 {
        UInt8(Swift.max(0, Swift.min(255, v.rounded())))
    }
}

extension simd_float4x4 {
    nonisolated public var translation: SIMD3<Float> {
        SIMD3(columns.3.x, columns.3.y, columns.3.z)
    }

    nonisolated public func transformPoint(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let r = self * SIMD4(p, 1)
        return SIMD3(r.x, r.y, r.z)
    }
}
