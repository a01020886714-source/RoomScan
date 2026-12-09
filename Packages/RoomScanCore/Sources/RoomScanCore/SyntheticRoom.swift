import Foundation
import simd

/// 합성 테스트 방. 단위 테스트와 시뮬레이터 결과 화면 확인에만 쓴다(실제 스캔 아님).
/// 4m × 3m × 2.5m 방, 벽 4개·바닥 1개, RoomPlan 분류 물체(테이블) 1개,
/// RoomPlan이 분류하지 않은 0.5m 상자 1개(LiDAR 점만 존재).
nonisolated public enum SyntheticRoom {
    public static let width: Float = 4
    public static let depth: Float = 3
    public static let height: Float = 2.5
    public static let unclassifiedBoxCenter = SIMD3<Float>(-1.0, 0.25, -0.6)
    public static let unclassifiedBoxSize: Float = 0.5

    static func rotationY(_ angle: Float) -> simd_float4x4 {
        simd_float4x4(simd_quatf(angle: angle, axis: SIMD3(0, 1, 0)))
    }

    static func translated(_ m: simd_float4x4, _ t: SIMD3<Float>) -> simd_float4x4 {
        var r = m
        r.columns.3 = SIMD4(t, 1)
        return r
    }

    /// 결정적 의사 난수(LCG)
    struct Random {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) / Float(1 << 24)
        }
        mutating func symmetric(_ amplitude: Float) -> Float { (next() * 2 - 1) * amplitude }
    }

    public static func structure() -> [StructurePrimitive] {
        let hw = width / 2, hd = depth / 2, hh = height / 2
        let id = matrix_identity_float4x4
        func wall(_ rot: simd_float4x4, _ t: SIMD3<Float>, _ w: Float) -> StructurePrimitive {
            StructurePrimitive(kind: .wall, category: "wall", confidence: "high",
                               transform: translated(rot, t), dimensions: SIMD3(w, height, 0))
        }
        let floorRot = simd_float4x4(simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0)))
        return [
            wall(id, SIMD3(0, hh, -hd), width),
            wall(rotationY(.pi), SIMD3(0, hh, hd), width),
            wall(rotationY(.pi / 2), SIMD3(-hw, hh, 0), depth),
            wall(rotationY(-.pi / 2), SIMD3(hw, hh, 0), depth),
            StructurePrimitive(kind: .floor, category: "floor", confidence: "high",
                               transform: translated(floorRot, .zero), dimensions: SIMD3(width, depth, 0)),
            StructurePrimitive(kind: .object, category: "table", confidence: "high",
                               transform: translated(id, SIMD3(1.0, 0.375, 0.5)), dimensions: SIMD3(1.0, 0.75, 0.6)),
        ]
    }

    /// 표면 위에 `spacing` 간격으로 점을 뿌린다. `offset`으로 전체를 옮기면 정렬 실패를 흉내 낼 수 있다.
    /// `ceilingDrop`: 천장 점을 벽 윗변보다 이만큼 낮춘다(실기기에서 관찰된 어긋남 재현).
    public static func points(spacing: Float = 0.05, noise: Float = 0.005,
                              offset: SIMD3<Float> = .zero, seed: UInt64 = 7,
                              ceilingDrop: Float = 0) -> [ScanPoint] {
        var rng = Random(state: seed)
        var out: [ScanPoint] = []
        let hw = width / 2, hd = depth / 2

        func grid(_ a: ClosedRange<Float>, _ b: ClosedRange<Float>, color: SIMD3<UInt8>,
                  _ make: (Float, Float) -> SIMD3<Float>) {
            var u = a.lowerBound
            while u <= a.upperBound {
                var v = b.lowerBound
                while v <= b.upperBound {
                    let jitter = SIMD3(rng.symmetric(noise), rng.symmetric(noise), rng.symmetric(noise))
                    out.append(ScanPoint(position: make(u, v) + jitter + offset, color: color))
                    v += spacing
                }
                u += spacing
            }
        }

        let wallColor = SIMD3<UInt8>(214, 208, 196)
        grid(-hw...hw, 0...height, color: wallColor) { SIMD3($0, $1, -hd) }
        grid(-hw...hw, 0...height, color: wallColor) { SIMD3($0, $1, hd) }
        grid(-hd...hd, 0...height, color: SIMD3(200, 196, 186)) { SIMD3(-hw, $1, $0) }
        grid(-hd...hd, 0...height, color: SIMD3(200, 196, 186)) { SIMD3(hw, $1, $0) }
        grid(-hw...hw, -hd...hd, color: SIMD3(150, 112, 80)) { SIMD3($0, 0, $1) }
        grid(-hw...hw, -hd...hd, color: SIMD3(240, 240, 236)) { SIMD3($0, height - ceilingDrop, $1) }
        // 테이블 상판 (RoomPlan 분류 물체)
        grid(0.5...1.5, 0.2...0.8, color: SIMD3(120, 84, 60)) { SIMD3($0, 0.75, $1) }
        // 분류되지 않은 상자: 윗면 + 앞·옆면
        let c = unclassifiedBoxCenter, s = unclassifiedBoxSize / 2
        let boxColor = SIMD3<UInt8>(60, 110, 190)
        grid((c.x - s)...(c.x + s), (c.z - s)...(c.z + s), color: boxColor) { SIMD3($0, c.y + s, $1) }
        grid((c.x - s)...(c.x + s), (c.y - s)...(c.y + s), color: boxColor) { SIMD3($0, $1, c.z + s) }
        grid((c.z - s)...(c.z + s), (c.y - s)...(c.y + s), color: boxColor) { SIMD3(c.x + s, $1, $0) }
        return out
    }
}
