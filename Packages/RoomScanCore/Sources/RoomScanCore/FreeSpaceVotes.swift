import simd

/// 모서리 번짐 지우기: 다른 프레임이 '뚫고 지나가 뒤를 본' 자리의 점은 허공에 찍힌 점이다.
///
/// 실측(냉장고, 실제 가로 90.7–91.2cm): 비스듬히 본 쪽 모서리 바깥에 앞면 깊이 그대로 8–10cm 폭의 점이 붙어
/// 101cm로 쟀다. 스캔마다 붙는 쪽이 달라(오른쪽·왼쪽·없음) 실제 물건이 아니다. 깊이 차·밀도로는 진짜 앞면과
/// 가를 수 없어서, 프레임마다 카메라에서 찍힌 점까지의 빛줄기를 따라 '비어 있음'을 세고
/// (빛줄기가 지나간 칸에는 아무것도 없었다), 찍힌 횟수보다 비어 있다고 본 횟수가 훨씬 많은 칸의 점을 버린다.
///
/// - 칸: `voxel`(2cm). 찍힘은 모든 점으로 센다(칸 수만큼 메모리). 비어 있음은 `regions` 안에 찍힌 빛줄기만
///   센다(가전 둘레만: 앞면 측정이 필요한 곳이고, 방 전체를 세면 메모리가 너무 크다).
/// - 거리는 빛줄기가 아니라 가전 상자 앞뒤 축으로 잰다: 끝점보다 `margin`(4cm) 넘게, `reach`(30cm)까지 앞인 칸만 센다.
///   빛줄기로 재면 비스듬한 빛줄기는 '4cm 앞'이 면에서 1–2cm라 진짜 앞면 칸을 비었다고 센다
///   (실측 첫 판: 앞면 점의 12%, 뒤 장 점의 20%를 지움). 앞뒤 축과 `minCos`보다 눕은 빛줄기는 세지 않는다.
nonisolated public struct FreeSpaceVotes: Sendable {
    public struct Options: Sendable, Equatable {
        public var voxel: Float = 0.02
        /// 찍힌 점 앞 이 거리 안은 세지 않는다. 실측 재생(87770EAC): 4cm면 냉장고 앞면 안쪽 점 6.7%를 지웠고
        /// 6cm에서 0.8%, 가로·높이는 같았다(93×178)
        public var margin: Float = 0.06
        public var reach: Float = 0.30
        /// 버리려면 비어 있다고 본 횟수가 이 이상이고
        public var minFree: Int = 3
        /// 찍힌 횟수의 이 배보다 많아야 한다(진짜 모서리를 스치는 빛줄기 몇 개로는 지우지 않게).
        /// 여유 6cm와 함께 1배: 실측 재생에서 2배·4cm보다 앞면을 덜 지우고 번짐은 같게 덜어 냈다
        public var freeRatio: Float = 1
        /// 칸 수 상한(메모리). 넘으면 새 칸은 세지 않는다
        public var maxCells = 2_000_000
        /// 빛줄기와 상자 앞뒤 축 사이 cos가 이보다 작으면(72°보다 눕으면) 세지 않는다
        public var minCos: Float = 0.3
        public init() {}
    }

    struct Cell { var hit: UInt16 = 0; var free: UInt16 = 0 }

    public let options: Options
    private var cells: [Int64: Cell] = [:]
    public private(set) var full = false

    public init(options: Options = Options()) {
        self.options = options
    }

    public var cellCount: Int { cells.count }

    @inline(__always)
    func key(_ p: SIMD3<Float>) -> Int64 {
        let q = (p / options.voxel).rounded(.down)
        let x = Int64(Int32(clamping: Int(q.x))) & 0x1F_FFFF
        let y = Int64(Int32(clamping: Int(q.y))) & 0x1F_FFFF
        let z = Int64(Int32(clamping: Int(q.z))) & 0x1F_FFFF
        return x | (y << 21) | (z << 42)
    }

    @inline(__always)
    private mutating func bump(_ k: Int64, free: Bool) {
        if var c = cells[k] {
            if free { c.free &+= c.free < .max ? 1 : 0 } else { c.hit &+= c.hit < .max ? 1 : 0 }
            cells[k] = c
        } else {
            guard cells.count < options.maxCells else { full = true; return }
            cells[k] = free ? Cell(hit: 0, free: 1) : Cell(hit: 1, free: 0)
        }
    }

    /// 한 프레임의 점. `origin`: 그 프레임의 카메라 위치(월드). 찍힘은 모두, 비어 있음은 `regions` 안 점의 빛줄기만
    public mutating func add(_ points: [ScanPoint], origin: SIMD3<Float>, regions: [DetailRegion]) {
        // 한 프레임에서 같은 칸은 한 번만 센다(가까이서 보면 한 칸에 점이 여럿 찍힌다)
        var hitThisFrame = Set<Int64>()
        var freeThisFrame = Set<Int64>()
        hitThisFrame.reserveCapacity(points.count)
        for p in points {
            let k = key(p.position)
            if hitThisFrame.insert(k).inserted { bump(k, free: false) }
        }
        guard !regions.isEmpty else { return }
        let step = options.voxel / 2
        for p in points {
            guard let region = regions.first(where: { $0.contains(p.position) }) else { continue }
            let ray = p.position - origin
            let length = simd_length(ray)
            guard length > options.margin else { continue }
            let dir = ray / length
            let c = abs(simd_dot(dir, region.normal))
            guard c >= options.minCos else { continue }
            // 앞뒤 축으로 margin…reach 앞 = 빛줄기로 margin/c…reach/c
            var s = options.margin / c
            let end = Swift.min(options.reach / c, length)
            while s <= end {
                let k = key(p.position - dir * s)
                if !hitThisFrame.contains(k), freeThisFrame.insert(k).inserted { bump(k, free: true) }
                s += step
            }
        }
    }

    /// 다른 프레임이 뚫고 지나간 칸의 점인가
    public func isFreeSpace(_ p: SIMD3<Float>) -> Bool {
        guard let c = cells[key(p)] else { return false }
        return Int(c.free) >= options.minFree && Float(c.free) > options.freeRatio * Float(c.hit)
    }

    /// `regions` 안에서 허공 칸의 점을 덜어 낸다. (남길 점, 버린 점)
    public func split(_ points: [ScanPoint], regions: [DetailRegion]) -> (kept: [ScanPoint], removed: [ScanPoint]) {
        guard !regions.isEmpty, !cells.isEmpty else { return (points, []) }
        var kept: [ScanPoint] = [], removed: [ScanPoint] = []
        kept.reserveCapacity(points.count)
        for p in points {
            if isFreeSpace(p.position), regions.contains(where: { $0.contains(p.position) }) {
                removed.append(p)
            } else {
                kept.append(p)
            }
        }
        return (kept, removed)
    }
}
