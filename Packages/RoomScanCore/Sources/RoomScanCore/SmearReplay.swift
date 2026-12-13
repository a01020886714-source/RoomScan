import Foundation
import simd

/// 모서리 번짐 기준을 실제 스캔으로 다시 맞춰 보기 위한 기록: 프레임마다 카메라 위치와 가전 둘레 안 점(월드).
/// 스캔 뒤에는 프레임별 빛줄기가 남지 않아 `FreeSpaceVotes` 기준을 바꿔 다시 셀 수 없기 때문에 따로 남긴다.
///
/// 형식(리틀 엔디언): "RSR1", 이어서 프레임마다 Float32 카메라 x y z · UInt32 점 수 n · n × Float32 x y z.
/// 색은 남기지 않는다(번짐 세기에 필요 없음). 기기 안 스캔 폴더에만 저장한다.
nonisolated public struct SmearReplay: Sendable {
    public struct Frame: Sendable {
        public var origin: SIMD3<Float>
        public var points: [SIMD3<Float>]
    }

    public static let magic = Array("RSR1".utf8)
    public static let fileName = "smear-frames.bin"

    public private(set) var frames: [Frame] = []
    public private(set) var pointCount = 0
    public let maxPoints: Int
    public private(set) var truncated = false

    public init(maxPoints: Int = 2_000_000) {
        self.maxPoints = maxPoints
    }

    public mutating func append(origin: SIMD3<Float>, points: [SIMD3<Float>]) {
        guard !points.isEmpty else { return }
        guard pointCount + points.count <= maxPoints else { truncated = true; return }
        frames.append(Frame(origin: origin, points: points))
        pointCount += points.count
    }

    public func encode() -> Data {
        var d = Data(Self.magic)
        d.reserveCapacity(4 + frames.count * 16 + pointCount * 12)
        func put(_ v: Float) { withUnsafeBytes(of: v.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        for f in frames {
            put(f.origin.x); put(f.origin.y); put(f.origin.z)
            put(UInt32(f.points.count))
            for p in f.points { put(p.x); put(p.y); put(p.z) }
        }
        return d
    }

    public static func decode(_ data: Data) throws -> [Frame] {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, Array(bytes[0..<4]) == magic else { throw CocoaError(.fileReadCorruptFile) }
        var o = 4
        func u32() throws -> UInt32 {
            guard o + 4 <= bytes.count else { throw CocoaError(.fileReadCorruptFile) }
            let v = UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24
            o += 4
            return v
        }
        func f32() throws -> Float { Float(bitPattern: try u32()) }
        var out: [Frame] = []
        while o < bytes.count {
            let origin = SIMD3(try f32(), try f32(), try f32())
            let n = Int(try u32())
            guard o + n * 12 <= bytes.count else { throw CocoaError(.fileReadCorruptFile) }
            var pts: [SIMD3<Float>] = []
            pts.reserveCapacity(n)
            for _ in 0..<n { pts.append(SIMD3(try f32(), try f32(), try f32())) }
            out.append(Frame(origin: origin, points: pts))
        }
        return out
    }
}
