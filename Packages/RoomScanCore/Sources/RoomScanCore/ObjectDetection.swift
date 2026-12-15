import Foundation
import simd

/// 스캔 중 영상에서 물체 탐지기(기기 안 Core ML)로 찾은 물체 한 번: 이름·신뢰도·월드 위치.
///
/// 개인정보: 영상은 저장하지 않는다. 사람·동물처럼 집 물건이 아닌 이름은 기기에서 바로 버리고
/// `ObjectDetection.labels` 표에 있는 이름만 남긴다.
nonisolated public struct ObjectSighting: Codable, Sendable, Equatable {
    /// 탐지기 이름(예: "refrigerator", "chair", "diningtable")
    public var label: String
    public var confidence: Float
    /// 상자 가운데의 월드 위치(LiDAR 깊이로)
    public var position: SIMD3<Float>
    /// 상자 가로·세로(m, 가운데 깊이로 잰 근사)
    public var size: SIMD2<Float>?
    /// 스캔 시작부터 초
    public var time: Double

    public init(label: String, confidence: Float, position: SIMD3<Float>, size: SIMD2<Float>? = nil, time: Double) {
        self.label = label
        self.confidence = confidence
        self.position = position
        self.size = size
        self.time = time
    }
}

/// 한 물체에 붙은 탐지 결과(가장 많이 본 이름)
nonisolated public struct DetectedLabel: Codable, Sendable, Equatable {
    public var label: String
    /// 그 이름으로 본 프레임 수
    public var count: Int
    /// 이 물체에 붙은 탐지 전체 수(다른 이름 포함)
    public var total: Int
    /// 그 이름 탐지의 가장 높은 신뢰도
    public var confidence: Float

    public init(label: String, count: Int, total: Int, confidence: Float) {
        self.label = label
        self.count = count
        self.total = total
        self.confidence = confidence
    }

    public var kind: ObjectDetection.Kind? { ObjectDetection.labels[label]?.kind }
    public var koreanName: String { ObjectDetection.labels[label]?.korean ?? label }
    /// 같은 이름이 이만큼 이상, 이 비율 이상이면 믿는다
    public var isConfirmed: Bool {
        count >= ObjectDetection.minCount && Float(count) >= ObjectDetection.minShare * Float(total)
    }
}

nonisolated public enum ObjectDetection {
    /// 이름 → 판단. 앱이 실행 중에 AI를 부르지 않고 이 표로 정한다(항상 같은 결과, 시험 가능)
    public enum Kind: String, Codable, Sendable {
        /// 가전(냉장고·오븐·전자레인지·TV …)
        case appliance
        /// 가구(의자·식탁·소파·침대)
        case furniture
        /// 설비(싱크대·변기)
        case fixture
        /// 치울 수 있는 물건(가방·화분·병 …)
        case temporary
    }

    public struct Entry: Sendable {
        public var kind: Kind
        public var korean: String
        /// 같은 뜻의 RoomPlan 분류(있으면)
        public var roomPlan: String?
        /// 그 물건으로 볼 수 있는 덩어리 크기: 가장 긴 변(m)
        public var extent: ClosedRange<Float>
        /// 바닥 방향 두 변 중 긴 변의 최소(m). 냉장고 옆 좁은 틈·패널을 냉장고로 보지 않게
        public var minWidth: Float = 0
        /// 이 이름을 먼저 붙일 RoomPlan 분류(같은 물건 상자가 옆 상자보다 우선)
        public var owners: [String] { roomPlan.map { $0 == "oven" ? ["oven", "stove"] : [$0] } ?? [] }

        public init(kind: Kind, korean: String, roomPlan: String?, extent: ClosedRange<Float>, minWidth: Float = 0) {
            self.kind = kind
            self.korean = korean
            self.roomPlan = roomPlan
            self.extent = extent
            self.minWidth = minWidth
        }

        /// 덩어리 크기가 이 물건일 수 있는지
        public func fits(_ dimensions: SIMD3<Float>) -> Bool {
            extent.contains(dimensions.max()) && Swift.max(dimensions.x, dimensions.z) >= minWidth
        }
    }

    /// 탐지기(COCO 80종) 이름 중 집 물건만. 표에 없는 이름(사람·동물·차 …)은 저장하지 않는다
    public static let labels: [String: Entry] = [
        "refrigerator": Entry(kind: .appliance, korean: "냉장고", roomPlan: "refrigerator", extent: 1.0...2.3, minWidth: 0.45),
        "oven": Entry(kind: .appliance, korean: "오븐", roomPlan: "oven", extent: 0.35...1.0, minWidth: 0.35),
        "microwave": Entry(kind: .appliance, korean: "전자레인지", roomPlan: nil, extent: 0.3...0.75),
        "toaster": Entry(kind: .appliance, korean: "토스터", roomPlan: nil, extent: 0.15...0.5),
        "tvmonitor": Entry(kind: .appliance, korean: "TV·모니터", roomPlan: "television", extent: 0.3...2.2),
        "sink": Entry(kind: .fixture, korean: "싱크대", roomPlan: "sink", extent: 0.3...3.0),
        "toilet": Entry(kind: .fixture, korean: "변기", roomPlan: "toilet", extent: 0.4...0.95),
        "chair": Entry(kind: .furniture, korean: "의자", roomPlan: "chair", extent: 0.6...1.3),
        "sofa": Entry(kind: .furniture, korean: "소파", roomPlan: "sofa", extent: 1.0...3.5),
        "bed": Entry(kind: .furniture, korean: "침대", roomPlan: "bed", extent: 1.8...2.5),
        "diningtable": Entry(kind: .furniture, korean: "식탁·테이블", roomPlan: "table", extent: 0.6...2.8),
        "bench": Entry(kind: .furniture, korean: "벤치", roomPlan: nil, extent: 0.8...2.2),
        "suitcase": Entry(kind: .temporary, korean: "여행가방", roomPlan: nil, extent: 0.3...1.0),
        "backpack": Entry(kind: .temporary, korean: "배낭", roomPlan: nil, extent: 0.2...0.8),
        "handbag": Entry(kind: .temporary, korean: "가방", roomPlan: nil, extent: 0.15...0.8),
        "pottedplant": Entry(kind: .temporary, korean: "화분", roomPlan: nil, extent: 0.1...2.0),
        "laptop": Entry(kind: .temporary, korean: "노트북", roomPlan: nil, extent: 0.15...0.6),
        "bottle": Entry(kind: .temporary, korean: "병", roomPlan: nil, extent: 0.05...0.5),
        "cup": Entry(kind: .temporary, korean: "컵", roomPlan: nil, extent: 0.05...0.4),
        "bowl": Entry(kind: .temporary, korean: "그릇", roomPlan: nil, extent: 0.05...0.5),
        "book": Entry(kind: .temporary, korean: "책", roomPlan: nil, extent: 0.1...0.5),
        "vase": Entry(kind: .temporary, korean: "꽃병", roomPlan: nil, extent: 0.1...0.8),
        "clock": Entry(kind: .temporary, korean: "시계", roomPlan: nil, extent: 0.1...0.6),
        "umbrella": Entry(kind: .temporary, korean: "우산", roomPlan: nil, extent: 0.2...1.2),
        "keyboard": Entry(kind: .temporary, korean: "키보드", roomPlan: nil, extent: 0.2...0.6),
    ]

    /// 믿으려면 같은 이름으로 이만큼 이상 보고
    public static let minCount = 2
    /// 그 물체에 붙은 탐지 중 이 비율 이상이어야 한다
    public static let minShare: Float = 0.6
    /// 상자 바깥 여유(m)
    public static let margin: Float = 0.10
    /// 같은 물건 상자에 먼저 붙일 때 여유(m)
    public static let sameMargin: Float = 0.30

    /// 표에 있는 이름만 남긴다(저장 전)
    public static func keepHousehold(_ sightings: [ObjectSighting]) -> [ObjectSighting] {
        sightings.filter { labels[$0.label] != nil }
    }

    /// 물체마다 탐지 결과를 붙이고, 규칙이 '확인 필요'로 남긴 LiDAR 덩어리는 믿을 만한 이름이면 층을 정한다.
    /// RoomPlan 물체의 분류·층과 사용자가 고른 층은 바꾸지 않는다(근거로만 붙인다).
    public static func annotate(_ objects: [LayeredObject], sightings: [ObjectSighting]) -> [LayeredObject] {
        var byOwner: [String: [ObjectSighting]] = [:]
        for s in sightings {
            guard let entry = labels[s.label] else { continue }
            // 같은 물건 상자(오븐이면 오븐·레인지 상자)가 가까이 있으면 그 상자에 붙인다. 탐지 상자 가운데 깊이는
            // 물건 가장자리 아래 장에 맞기도 한다(실측: 빌트인 오븐 탐지 6번이 오븐 15cm 아래 수납장에 떨어짐)
            let same = objects.indices.filter { objects[$0].source == .roomPlan && entry.owners.contains(objects[$0].category) }
            let i = ProductText.owner(of: s.position, in: same.map { objects[$0] }, margin: sameMargin).map { same[$0] }
                ?? ProductText.owner(of: s.position, in: objects, margin: margin)
            guard let i else { continue }
            byOwner[objects[i].id, default: []].append(s)
        }
        return objects.map { o in
            var u = o
            guard let list = byOwner[o.id] else { u.detected = nil; return u }
            let groups = Dictionary(grouping: list, by: \.label)
            let best = groups.max { a, b in
                a.value.count < b.value.count
                    || (a.value.count == b.value.count && (a.value.map(\.confidence).max() ?? 0) < (b.value.map(\.confidence).max() ?? 0))
            }!
            let d = DetectedLabel(label: best.key, count: best.value.count, total: list.count,
                                  confidence: best.value.map(\.confidence).max() ?? 0)
            u.detected = d
            // 덩어리 크기가 그 물건일 수 있을 때만 층을 정한다(컵 몇 개 보인 2.6m 덩어리를 치울 물건으로 빼지 않게)
            if o.source == .lidar, o.layer == .review, o.decidedBy == .rule, d.isConfirmed, let kind = d.kind,
               labels[d.label]?.fits(o.dimensions) == true {
                u.layer = kind == .temporary ? .temporary : .fixed
                u.reason = "물체 인식: \(d.koreanName) \(d.count)회(\(kind == .temporary ? "치울 수 있는 물건" : "공간을 차지하는 물건"))"
            }
            return u
        }
    }
}

nonisolated public enum ObjectEvidence {
    /// 물체 근거를 한 번에 붙인다: 제품 글자 → 물체 탐지 → 가전 후보(글자·탐지·어두운 앞면) → 후보 설치 칸.
    /// 스캔 저장·결과 화면·디버그 확인이 같은 순서를 쓰도록 한 곳에 둔다.
    /// `structure`(벽)가 없으면 후보의 자리 깊이는 재지 않는다.
    public static func annotate(_ objects: [LayeredObject], text: [TextSighting], detections: [ObjectSighting],
                                points: [ScanPoint], structure: [StructurePrimitive] = [], floorHeight: Float?) -> [LayeredObject] {
        let read = ProductText.annotate(objects, sightings: text)
        let detected = ObjectDetection.annotate(read, sightings: detections)
        let candidates = CabinetFront.strengthen(
            ApplianceCandidate.annotate(detected, sightings: text, points: points, floorHeight: floorHeight))
        return ApplianceCandidate.measureSlots(candidates, points: points, structure: structure, floorHeight: floorHeight)
    }
}
