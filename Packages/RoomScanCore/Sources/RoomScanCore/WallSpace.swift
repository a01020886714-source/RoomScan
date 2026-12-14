import Foundation
import simd

/// 벽 앞 빈 공간 계산. "이 벽에 가로 W · 깊이 D · 높이 H 물건이 들어가는가"를 벽마다 구간으로 답한다.
///
/// 좌표: 벽 왼쪽 끝 바닥을 원점으로, `u`는 벽을 따라(0…길이), `v`는 벽에서 방 안쪽으로 잰 거리.
/// - 막는 것: 가구·가전(`fixed`), 확인 필요(`review`, 끌 수 있음), 문·개구부(높이 무관),
///   요청 높이보다 아래에서 시작하는 창, 벽 앞 띠(깊이 D)로 들어오는 다른 벽.
/// - 막지 않는 것: 임시 물체, 요청 높이 위에 떠 있는 물건(벽장 등), 벽 뒤(방 밖) 물건.
/// 회전된 물체는 바닥 사각형 네 꼭짓점의 범위로 잡으므로 실제보다 조금 넓게 막을 수 있다(안전한 쪽).
nonisolated public enum WallSpace {
    public struct Query: Sendable, Equatable {
        /// 물건 크기(m)
        public var width: Float
        public var depth: Float
        public var height: Float
        /// 확인 필요 덩어리도 막는 것으로 볼지
        public var reviewBlocks: Bool

        public init(width: Float, depth: Float, height: Float, reviewBlocks: Bool = true) {
            self.width = width
            self.depth = depth
            self.height = height
            self.reviewBlocks = reviewBlocks
        }
    }

    public enum BlockKind: Sendable, Equatable {
        case object(id: String, layer: ObjectLayer)
        case door, window, opening, wall
    }

    public struct Block: Sendable, Equatable {
        public var start: Float
        public var end: Float
        public var kind: BlockKind
        public var name: String
    }

    public struct Segment: Sendable, Equatable {
        public var start: Float
        public var end: Float
        public var length: Float { end - start }
    }

    public struct WallReport: Sendable, Equatable, Identifiable {
        public var id: UUID
        /// 1부터, 긴 벽 순
        public var number: Int
        public var length: Float
        public var height: Float
        /// 벽 왼쪽 끝 바닥(월드)
        public var origin: SIMD3<Float>
        /// 벽을 따라가는 단위 방향(수평)
        public var direction: SIMD3<Float>
        /// 방 안쪽 단위 방향(수평)
        public var inward: SIMD3<Float>
        public var blocks: [Block]
        /// 막힌 곳을 뺀 빈 구간
        public var free: [Segment]
        /// 빈 구간 중 요청 가로 이상이고 벽 높이도 충분한 곳
        public var fits: [Segment]

        public var longestFree: Float { free.map(\.length).max() ?? 0 }

        public func world(u: Float, v: Float = 0, y: Float = 0) -> SIMD3<Float> {
            origin + direction * u + inward * v + SIMD3(0, y, 0)
        }
    }

    /// 물체가 벽 앞 띠에 있다고 볼 최소 겹침. 벽에 붙은 물건의 뒷면이 벽보다 몇 cm 뒤로 잡혀도 앞에 있는 것으로 본다.
    static let behindTolerance: Float = 0.10
    /// 문·창·개구부가 이 벽에 속한다고 볼 벽 평면과의 거리
    static let openingPlaneTolerance: Float = 0.25
    /// 이보다 짧은 빈 구간은 버린다
    static let minFreeLength: Float = 0.05
    /// 벽 끝에서 이 거리 안에서 만나는 다른 벽은 모서리로 본다
    static let cornerTolerance: Float = 0.03

    public static func analyze(structure: [StructurePrimitive], objects: [LayeredObject],
                               floorHeight: Float?, query: Query) -> [WallReport] {
        let walls = structure.filter { $0.kind == .wall && $0.dimensions.x > 0.05 }
        guard !walls.isEmpty else { return [] }
        let floor = floorHeight ?? walls.map { $0.transform.translation.y - $0.dimensions.y * 0.5 }.min() ?? 0
        let roomCenter = walls.map(\.transform.translation).reduce(.zero, +) / Float(walls.count)

        let ordered = walls.sorted { $0.dimensions.x > $1.dimensions.x }
        return ordered.enumerated().map { index, wall in
            report(wall, number: index + 1, others: walls.filter { $0.id != wall.id },
                   openings: structure.filter { [.door, .window, .opening].contains($0.kind) },
                   objects: objects, floor: floor, roomCenter: roomCenter, query: query)
        }
    }

    static func report(_ wall: StructurePrimitive, number: Int, others: [StructurePrimitive],
                       openings: [StructurePrimitive], objects: [LayeredObject],
                       floor: Float, roomCenter: SIMD3<Float>, query: Query) -> WallReport {
        let t = wall.transform
        let center = t.translation
        let dir = horizontal(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z)) ?? SIMD3(1, 0, 0)
        var inward = SIMD3(-dir.z, 0, dir.x)
        if simd_dot(roomCenter - center, inward) < 0 { inward = -inward }
        let length = wall.dimensions.x
        let origin = SIMD3(center.x, floor, center.z) - dir * (length * 0.5)
        let wallTop = center.y + wall.dimensions.y * 0.5 - floor

        func local(_ p: SIMD3<Float>) -> (u: Float, v: Float) {
            let d = p - origin
            return (simd_dot(d, dir), simd_dot(d, inward))
        }

        var blocks: [Block] = []
        let depth = query.depth

        for o in objects where !o.isSpace {
            switch o.layer {
            case .temporary: continue
            case .review where !query.reviewBlocks: continue
            default: break
            }
            let half = o.dimensions * 0.5
            let bottom = o.bottomAboveFloor ?? (o.center.y - half.y - floor)
            guard bottom < query.height else { continue } // 위에 떠 있는 물건(벽장 등)은 아래 공간을 막지 않는다
            var us: [Float] = [], vs: [Float] = []
            for sx: Float in [-1, 1] {
                for sz: Float in [-1, 1] {
                    let p = o.transform.transformPoint(SIMD3(sx * half.x, 0, sz * half.z))
                    let l = local(p)
                    us.append(l.u); vs.append(l.v)
                }
            }
            guard let vMin = vs.min(), let vMax = vs.max(), let uMin = us.min(), let uMax = us.max(),
                  vMin <= depth, vMax >= -behindTolerance, uMax > 0, uMin < length else { continue }
            blocks.append(Block(start: max(0, uMin), end: min(length, uMax),
                                kind: .object(id: o.id, layer: o.layer), name: o.displayName))
        }

        for s in openings {
            let c = local(s.transform.translation)
            let sDir = horizontal(SIMD3(s.transform.columns.0.x, s.transform.columns.0.y, s.transform.columns.0.z)) ?? dir
            guard abs(c.v) <= openingPlaneTolerance, abs(simd_dot(sDir, dir)) > 0.9 else { continue }
            let bottom = s.transform.translation.y - s.dimensions.y * 0.5 - floor
            if s.kind == .window, bottom >= query.height { continue }
            let half = s.dimensions.x * 0.5
            guard c.u + half > 0, c.u - half < length else { continue }
            let kind: BlockKind = s.kind == .door ? .door : s.kind == .window ? .window : .opening
            let name = s.kind == .door ? "문" : s.kind == .window ? "창" : "개구부"
            blocks.append(Block(start: max(0, c.u - half), end: min(length, c.u + half), kind: kind, name: name))
        }

        // 다른 벽이 벽 앞 띠(0 < v ≤ 깊이)로 들어오면 그 구간을 막는다 (꺾인 벽, 튀어나온 기둥 벽)
        for w in others {
            let wc = w.transform.translation
            let wd = horizontal(SIMD3(w.transform.columns.0.x, w.transform.columns.0.y, w.transform.columns.0.z)) ?? dir
            let a = local(wc - wd * (w.dimensions.x * 0.5))
            let b = local(wc + wd * (w.dimensions.x * 0.5))
            // RoomPlan 벽은 두께 없는 면이다. 모서리에서 만나는 벽(끝에 닿음)은 막지 않고,
            // 중간에 닿는 벽(T자)은 길이 0 구간이어도 빈 곳을 둘로 나눈다.
            guard let span = clipToBand(a, b, vLow: 0.02, vHigh: depth),
                  span.upperBound > cornerTolerance, span.lowerBound < length - cornerTolerance else { continue }
            blocks.append(Block(start: max(0, span.lowerBound), end: min(length, span.upperBound),
                                kind: .wall, name: "다른 벽"))
        }

        blocks.sort { $0.start < $1.start }
        let free = freeSegments(length: length, blocks: blocks)
        let fits = wallTop + 0.01 >= query.height ? free.filter { $0.length + 0.001 >= query.width } : []
        return WallReport(id: wall.id, number: number, length: length, height: wallTop,
                          origin: origin, direction: dir, inward: inward,
                          blocks: blocks, free: free, fits: fits)
    }

    /// [0, length]에서 막힌 구간을 뺀 나머지
    static func freeSegments(length: Float, blocks: [Block]) -> [Segment] {
        var result: [Segment] = []
        var cursor: Float = 0
        for b in blocks.sorted(by: { $0.start < $1.start }) {
            if b.start - cursor >= minFreeLength { result.append(Segment(start: cursor, end: b.start)) }
            cursor = max(cursor, b.end)
        }
        if length - cursor >= minFreeLength { result.append(Segment(start: cursor, end: length)) }
        return result
    }

    /// 선분 a–b 중 vLow ≤ v ≤ vHigh 인 부분의 u 범위
    static func clipToBand(_ a: (u: Float, v: Float), _ b: (u: Float, v: Float),
                           vLow: Float, vHigh: Float) -> ClosedRange<Float>? {
        var t0: Float = 0, t1: Float = 1
        let dv = b.v - a.v
        if abs(dv) < 1e-6 {
            guard a.v >= vLow, a.v <= vHigh else { return nil }
        } else {
            var lo = (vLow - a.v) / dv, hi = (vHigh - a.v) / dv
            if lo > hi { swap(&lo, &hi) }
            t0 = max(t0, lo); t1 = min(t1, hi)
            guard t0 <= t1 else { return nil }
        }
        let u0 = a.u + (b.u - a.u) * t0, u1 = a.u + (b.u - a.u) * t1
        return min(u0, u1)...max(u0, u1)
    }

    static func horizontal(_ v: SIMD3<Float>) -> SIMD3<Float>? {
        let h = SIMD3(v.x, 0, v.z)
        let n = simd_length(h)
        return n > 1e-4 ? h / n : nil
    }
}

nonisolated public enum Measure {
    /// 두 점 사이 거리와 수평·수직 성분(m)
    public static func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> (total: Float, horizontal: Float, vertical: Float) {
        let d = b - a
        return (simd_length(d), simd_length(SIMD2(d.x, d.z)), abs(d.y))
    }
}
