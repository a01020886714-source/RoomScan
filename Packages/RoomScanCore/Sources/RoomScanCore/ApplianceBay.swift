import Foundation
import simd

/// 가전이 들어 있는 자리의 깊이: 앞면(둘레 장 앞면, 없으면 가전 앞면)에서 뒤 벽면까지.
/// 둘레 장 앞면은 `ApplianceOpening`에서 찾는다(가전이 장보다 튀어나와 있어도 장 앞면 기준).
///
/// 빌트인 가전은 앞면만 보여 제품 깊이를 잴 수 없다. 대신 자리 깊이는 교체 판정(설치 공간 깊이)에 바로 쓸 수 있다.
/// - 뒤 벽면: 가전 양옆 가까이에서 LiDAR로 벽면이 보이면 그 위치(`lidarWall`), 장·가전에 가려 안 보이면
///   RoomPlan 벽 평면(`roomPlanWall`, 추정).
/// - 앞면이 벽과 나란하지 않으면(`tiltDegrees`) 가전 가로 양 끝에서 깊이가 다르다(`minDepth`…`maxDepth`).
///   빌트인 장은 벽과 나란히 놓이므로, 벽이 추정일 때 기울기는 대개 추정 벽이 틀어진 만큼이다.
/// - 가려진 벽의 RoomPlan 추정은 크게 틀릴 수 있다. 실제 스캔(2009년 LG 양문형, 깊이 86.3cm)에서 앞면→추정 벽이
///   62cm로 나와 추정 벽이 24cm 넘게 앞에 있었다. `roomPlanWall`이면 참고용으로만 쓴다.
/// - 장 몸통 뒤판 두께는 모른다. 장 안쪽 실제 깊이는 이보다 1~2cm 작을 수 있다.
nonisolated public struct BayDepth: Codable, Sendable, Equatable {
    public enum FrontSource: String, Codable, Sendable {
        /// 가전 둘레 장 앞면
        case surround
        /// 둘레 장이 안 보여 가전 앞면을 썼다
        case applianceFront
    }

    public enum BackSource: String, Codable, Sendable {
        /// 가전 옆 벽면을 LiDAR로 봤다
        case lidarWall
        /// 벽이 가려 RoomPlan 벽 평면(추정)을 썼다
        case roomPlanWall
    }

    /// 가전 가운데에서 앞면→벽면 거리(m)
    public var depth: Float
    /// 가전 가로 양 끝에서의 깊이 중 작은 값·큰 값(m)
    public var minDepth: Float
    public var maxDepth: Float
    /// 앞면이 벽과 이루는 각(도). 둘레 장·가전 앞면 점이 모두 가로로 좁게만 보여 모르면 0
    public var tiltDegrees: Float
    public var frontFrom: FrontSource
    public var backFrom: BackSource
    public var wallID: UUID
    /// 길이 순 벽 번호(1 = 가장 긴 벽). 벽 앞 빈 공간·하우스트윈 정보 파일의 벽 번호와 같다
    public var wallNumber: Int
    public var frontPoints: Int
    /// 뒤 벽면으로 쓴 LiDAR 점 수(`roomPlanWall`이면 그 근처에서 찾은 점 수, 모자라서 안 씀)
    public var wallPoints: Int

    public init(depth: Float, minDepth: Float, maxDepth: Float, tiltDegrees: Float, frontFrom: FrontSource,
                backFrom: BackSource, wallID: UUID, wallNumber: Int, frontPoints: Int, wallPoints: Int) {
        self.depth = depth
        self.minDepth = minDepth
        self.maxDepth = maxDepth
        self.tiltDegrees = tiltDegrees
        self.frontFrom = frontFrom
        self.backFrom = backFrom
        self.wallID = wallID
        self.wallNumber = wallNumber
        self.frontPoints = frontPoints
        self.wallPoints = wallPoints
    }
}

nonisolated public enum ApplianceBay {
    public struct Options: Sendable {
        /// 가전 앞면 방향과 벽 안쪽 방향이 이 각도 안이어야 뒤 벽으로 본다(도)
        public var maxWallAngle: Float = 20
        /// 앞면에서 RoomPlan 벽까지 이 범위여야 뒤 벽으로 본다(m)
        public var wallDistance: ClosedRange<Float> = 0.15...1.2
        /// 가전 앞면 평면 두께(±m). 앞면이 벽과 몇 도 틀어져도 들어오게 넉넉히 둔다
        public var frontBand: Float = 0.06
        public var minFrontPoints = 80
        /// 뒤 벽면: 가전 양옆으로 이만큼까지 벽면 점을 찾는다(m)
        public var wallReach: Float = 0.6
        /// 뒤 벽면: RoomPlan 벽 평면에서 이 거리 안(±m)
        public var wallBand: Float = 0.05
        public var minWallPoints = 100
        /// 바닥·천장 점이 섞이지 않게 위아래에서 뺀다(m)
        public var edgeMargin: Float = 0.10
        /// 물체 상자 안 점은 벽면이 아니다
        public var objectMargin: Float = 0.05
        /// 앞면 점이 가로로 이만큼 퍼져야 기울기를 잰다(m)
        public var minTiltSpan: Float = 0.30
        public init() {}
    }

    /// 앞면을 잰 가전에 장 입구(`opening`)와 자리 깊이(`bay`)를 붙인다. 점이 없으면 그대로 돌려준다.
    public static func annotate(_ objects: [LayeredObject], points: [ScanPoint], structure: [StructurePrimitive],
                                floorHeight: Float?, options: Options = Options()) -> [LayeredObject] {
        guard !points.isEmpty, objects.contains(where: { $0.front != nil }) else { return objects }
        let walls = numberedWalls(structure)
        let boxes = structure.filter { $0.kind == .object }.map { ($0.transform.inverse, $0.dimensions * 0.5 + options.objectMargin) }
        return objects.map { o in
            guard o.isAppliance, o.front != nil else { return o }
            var u = o
            u.opening = ApplianceOpening.measure(o, points: points, floorHeight: floorHeight)
            u.bay = walls.isEmpty ? nil
                : measure(u, points: points, walls: walls, boxes: boxes, floorHeight: floorHeight, options: options)
            return u
        }
    }

    /// 벽 번호는 길이 순(벽 근거·벽 앞 빈 공간과 같다)
    static func numberedWalls(_ structure: [StructurePrimitive]) -> [(number: Int, wall: StructurePrimitive)] {
        structure.filter { $0.kind == .wall && $0.dimensions.x > 0.05 }
            .sorted { $0.dimensions.x > $1.dimensions.x }
            .enumerated().map { ($0.offset + 1, $0.element) }
    }

    static func measure(_ object: LayeredObject, points: [ScanPoint], walls: [(number: Int, wall: StructurePrimitive)],
                        boxes: [(simd_float4x4, SIMD3<Float>)], floorHeight: Float?, options o: Options) -> BayDepth? {
        guard let f = object.front else { return nil }
        let t = object.transform
        guard var ex = horizontal(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z)),
              var fz = horizontal(SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z)) else { return nil }
        // 장 입구와 같게: 앞에 서서 볼 때 오른쪽이 +ex
        if f.plane < 0 { fz = -fz; ex = -ex }
        let fc4 = t * SIMD4(f.center.x, f.center.y, f.plane, 1)
        let fc = SIMD3(fc4.x, fc4.y, fc4.z)

        // 뒤 벽: 앞면과 같은 쪽을 보고, 앞면 뒤에 있고, 가전 가로 위치를 지나는 가장 가까운 벽
        let roomCenter = walls.map(\.wall.transform.translation).reduce(.zero, +) / Float(walls.count)
        let minDot = cos(o.maxWallAngle * .pi / 180)
        var chosen: (number: Int, wall: StructurePrimitive, axis: SIMD3<Float>, inward: SIMD3<Float>, dist: Float)?
        for (number, w) in walls {
            let c = w.transform.translation
            guard let axis = horizontal(SIMD3(w.transform.columns.0.x, w.transform.columns.0.y, w.transform.columns.0.z)),
                  var inward = horizontal(SIMD3(w.transform.columns.2.x, w.transform.columns.2.y, w.transform.columns.2.z))
            else { continue }
            if simd_length(SIMD2(roomCenter.x - c.x, roomCenter.z - c.z)) > 1e-3, simd_dot(roomCenter - c, inward) < 0 {
                inward = -inward
            }
            guard simd_dot(inward, fz) >= minDot, abs(simd_dot(fc - c, axis)) <= w.dimensions.x / 2 + 0.05 else { continue }
            let dist = simd_dot(fc - c, inward)
            guard o.wallDistance.contains(dist) else { continue }
            if chosen == nil || dist < chosen!.dist { chosen = (number, w, axis, inward, dist) }
        }
        guard let wall = chosen else { return nil }
        let wc = wall.wall.transform.translation
        let wallBottom = wc.y - wall.wall.dimensions.y / 2
        let wallTop = wc.y + wall.wall.dimensions.y / 2
        let uFront = simd_dot(fc - wc, wall.axis)
        let hw = f.width / 2, hh = f.height / 2
        let floorY = floorHeight ?? wallBottom

        var wallD: [Float] = []
        var face: [(s: Float, d: Float)] = []
        for p in points {
            let r = p.position - wc
            let d = simd_dot(r, wall.inward)
            let s = simd_dot(r, wall.axis)
            // 뒤 벽면 후보: RoomPlan 벽 평면 가까이, 가전 양옆, 물체 상자 밖
            if abs(d) <= o.wallBand, abs(s - uFront) <= hw + o.wallReach,
               p.position.y >= wallBottom + o.edgeMargin, p.position.y <= wallTop - o.edgeMargin,
               !inside(p.position, boxes) {
                wallD.append(d)
                continue
            }
            let q = p.position - fc
            let lz = simd_dot(q, fz)
            guard abs(lz) <= o.frontBand, p.position.y >= floorY + o.edgeMargin / 2 else { continue }
            let lx = abs(simd_dot(q, ex)), ly = abs(q.y)
            if lx < hw - 0.03, ly < hh - 0.03 { face.append((s, d)) }
        }
        guard face.count >= o.minFrontPoints else { return nil }
        // 둘레 장 앞면이 보이면(장 입구) 가전 앞면에서 장이 들어간 만큼 뺀다. 가전이 튀어나와 있어도 장 앞면 기준이 된다
        // 가전 앞면 깊이를 벽을 따라 맞춘 직선(가전이 벽과 틀어져 있으면 끝마다 다르다)
        let line = fitLine(face)
        func frontD(at point: SIMD3<Float>) -> Float { line.0 * simd_dot(point - wc, wall.axis) + line.1 }
        let sides = object.opening?.faces ?? []
        let leftRight = sides.filter { $0.side == .left || $0.side == .right }
        // 양옆이 같은 장 줄이면 둘 다(가운데 깊이), 깊이가 다르면(키 큰 장 / 낮은 수납장) 섞지 않고 점이 많은 쪽
        let candidates = leftRight.isEmpty ? sides : leftRight
        let sameLine = candidates.count == 2 && abs(candidates[0].setback - candidates[1].setback) <= 0.02
        let used = sameLine ? candidates : candidates.max { $0.points < $1.points }.map { [$0] } ?? []
        let frontFrom: BayDepth.FrontSource = used.isEmpty ? .applianceFront : .surround
        // 장 앞면 깊이: 그쪽 가전 앞면 끝 깊이 − 튀어나온 길이(장 앞면은 가전 끝 옆에 있다)
        let fronts: [Float] = used.isEmpty ? [median(face.map(\.d))] : used.map { side in
            let edge = side.side == .left ? fc - ex * hw : side.side == .right ? fc + ex * hw : fc
            return frontD(at: edge) - side.setback
        }
        let back: Float
        let backFrom: BayDepth.BackSource
        if wallD.count >= o.minWallPoints {
            (back, backFrom) = (median(wallD), .lidarWall)
        } else {
            (back, backFrom) = (0, .roomPlanWall)
        }
        let depth = fronts.reduce(0, +) / Float(fronts.count) - back
        let slope = tilt(face, minSpan: o.minTiltSpan) ?? 0
        let spread = abs(slope) * hw
        return BayDepth(depth: depth, minDepth: depth - spread, maxDepth: depth + spread,
                        tiltDegrees: atan(slope) * 180 / .pi, frontFrom: frontFrom, backFrom: backFrom,
                        wallID: wall.wall.id, wallNumber: wall.number, frontPoints: face.count, wallPoints: wallD.count)
    }

    /// 벽을 따라 갈수록 앞면 깊이가 변하는 비율(d/s). 두 번 맞춰 다른 면(손잡이·옆판) 점은 뺀다
    /// 가로로 `minSpan`만큼 안 퍼졌으면 nil
    static func tilt(_ pts: [(s: Float, d: Float)], minSpan: Float) -> Float? {
        let ss = pts.map(\.s).sorted()
        guard ss.count >= 10, ss[ss.count * 9 / 10] - ss[ss.count / 10] >= minSpan else { return nil }
        func fit(_ v: [(s: Float, d: Float)]) -> (Float, Float)? {
            let n = Float(v.count)
            let ms = v.reduce(0) { $0 + $1.s } / n, md = v.reduce(0) { $0 + $1.d } / n
            let sxx = v.reduce(0) { $0 + ($1.s - ms) * ($1.s - ms) }
            guard sxx > 1e-6 else { return nil }
            let a = v.reduce(0) { $0 + ($1.s - ms) * ($1.d - md) } / sxx
            return (a, md - a * ms)
        }
        guard let (a0, b0) = fit(pts) else { return nil }
        let kept = pts.filter { abs($0.d - (a0 * $0.s + b0)) <= 0.02 }
        guard kept.count >= 10, let (a, _) = fit(kept) else { return a0 }
        return a
    }

    /// d = a·s + b. 가로로 안 퍼졌으면 기울기 0(가운데값)
    static func fitLine(_ pts: [(s: Float, d: Float)]) -> (Float, Float) {
        let mid = median(pts.map(\.d))
        guard let a = tilt(pts, minSpan: 0.10) else { return (0, mid) }
        let b = median(pts.map { $0.d - a * $0.s })
        return (a, b)
    }

    static func horizontal(_ v: SIMD3<Float>) -> SIMD3<Float>? {
        let h = SIMD3(v.x, 0, v.z)
        let l = simd_length(h)
        return l > 1e-4 ? h / l : nil
    }

    static func inside(_ p: SIMD3<Float>, _ boxes: [(simd_float4x4, SIMD3<Float>)]) -> Bool {
        boxes.contains { inv, half in
            let l = inv.transformPoint(p)
            return abs(l.x) <= half.x && abs(l.y) <= half.y && abs(l.z) <= half.z
        }
    }

    static func median(_ v: [Float]) -> Float {
        let s = v.sorted()
        return s.isEmpty ? 0 : s[s.count / 2]
    }
}
