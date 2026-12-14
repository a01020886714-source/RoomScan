import Foundation
import simd

/// 스캔에서 찾은 물체를 공간 판단에 어떻게 쓸지 나눈 층.
/// 구조(벽·바닥·문·창)는 따로 있고, 여기서는 물체만 나눈다.
nonisolated public enum ObjectLayer: String, Codable, Sendable, CaseIterable, Identifiable {
    /// 집에 남는 가구·가전. 공간 판단에 쓴다.
    case fixed
    /// 박스·스티로폼처럼 치울 수 있는 가벼운 물건. 공간 판단에서 뺀다.
    case temporary
    /// 규칙으로 정하지 못한 LiDAR 덩어리. 공간 판단에 쓰되 사람이 확인한다.
    case review

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fixed: "가구·가전"
        case .temporary: "임시 물체"
        case .review: "확인 필요"
        }
    }
}

nonisolated public enum ObjectSource: String, Codable, Sendable {
    /// RoomPlan이 분류한 물체 상자
    case roomPlan
    /// RoomPlan이 분류하지 않은 LiDAR 점 덩어리
    case lidar
    /// RoomPlan이 못 잡은 붙박이장을 LiDAR 앞면으로 나눈 칸·그 안의 가전 후보(`CabinetFront`)
    case cabinet
}

nonisolated public enum LayerDecision: String, Codable, Sendable {
    case rule, user
}

/// 층이 붙은 물체 하나. RoomPlan 물체는 회전된 상자, LiDAR 덩어리는 축 정렬 상자다.
nonisolated public struct LayeredObject: Codable, Sendable, Equatable, Identifiable {
    /// `roomplan:<UUID>` 또는 `lidar:<덩어리 번호>`
    public var id: String
    public var source: ObjectSource
    /// RoomPlan 분류명(table, chair, storage …). LiDAR 덩어리는 `unclassified`
    public var category: String
    public var confidence: String
    public var layer: ObjectLayer
    public var decidedBy: LayerDecision
    /// 규칙이 이 층을 고른 이유
    public var reason: String
    public var transform: simd_float4x4
    /// 로컬 축 기준 크기(m): x 가로, y 높이, z 깊이
    public var dimensions: SIMD3<Float>
    /// 바닥에서 물체 아래·위까지 높이(m). 바닥을 모르면 nil
    public var bottomAboveFloor: Float?
    public var topAboveFloor: Float?
    public var pointCount: Int?
    /// LiDAR로 다시 잰 앞면(가전만). 못 쟀으면 nil
    public var front: FrontMeasure?
    /// 스캔 중 이 가전 위에서 읽은 브랜드·제품군·모델명(가전만)
    public var readText: ReadText?
    /// 가전이 들어 있는 자리 깊이(앞면 → 뒤 벽면). 앞면을 못 쟀거나 뒤 벽을 못 찾으면 nil
    public var bay: BayDepth?
    /// 가전이 들어 있는 장 입구(둘레 장 앞면·옆 틈·튀어나온 길이). 둘레 장을 못 찾으면 nil
    public var opening: ApplianceOpening?
    /// RoomPlan 수납장인데 가전 글자를 읽어 가전일 수 있다는 근거(수납장만). 없으면 nil
    public var applianceHint: ApplianceHint?
    /// 기기 안 물체 탐지기로 본 이름(가장 많이 본 것). 못 봤으면 nil
    public var detected: DetectedLabel?
    /// 장 앞면으로 나눈 칸의 근거(파인 곳·다른 색 앞면·틈). 장 칸·가전 후보만
    public var cabinet: CabinetInfo?
    /// 사용자가 3D·목록에서 고른 종류(정수기·냉장고 …). 규칙이 다시 돌아도 남는다
    public var userCategory: String?

    public init(id: String, source: ObjectSource, category: String, confidence: String = "",
                layer: ObjectLayer, decidedBy: LayerDecision = .rule, reason: String,
                transform: simd_float4x4, dimensions: SIMD3<Float>,
                bottomAboveFloor: Float? = nil, topAboveFloor: Float? = nil, pointCount: Int? = nil,
                front: FrontMeasure? = nil, readText: ReadText? = nil, bay: BayDepth? = nil,
                opening: ApplianceOpening? = nil, applianceHint: ApplianceHint? = nil, detected: DetectedLabel? = nil) {
        self.id = id
        self.source = source
        self.category = category
        self.confidence = confidence
        self.layer = layer
        self.decidedBy = decidedBy
        self.reason = reason
        self.transform = transform
        self.dimensions = dimensions
        self.bottomAboveFloor = bottomAboveFloor
        self.topAboveFloor = topAboveFloor
        self.pointCount = pointCount
        self.front = front
        self.readText = readText
        self.bay = bay
        self.opening = opening
        self.applianceHint = applianceHint
        self.detected = detected
    }

    public var center: SIMD3<Float> { transform.translation }

    /// 판단에 쓰는 종류: 사용자가 고른 종류가 있으면 그것, 없으면 RoomPlan·규칙 분류
    public var kind: String { userCategory ?? category }

    /// 집에 설치된 가전(빌트인일 수 있음). 임시 물체로 바꿔도 하우스트윈에는 기존 가전으로 남긴다.
    /// RoomPlan이 가전으로 분류했거나, 사용자가 가전 종류로 골랐을 때
    public var isAppliance: Bool {
        ObjectLayering.applianceCategories.contains(kind) && (source == .roomPlan || userCategory != nil)
    }

    /// 장 앞면보다 들어간 빈 공간(`CabinetFront`). 물건이 아니라 비어 있는 부피라 공간을 막지 않는다
    public static let spaceCategory = "recessSpace"
    public var isSpace: Bool { category == Self.spaceCategory }

    /// 화면에 보일 이름
    public var displayName: String {
        if isSpace {
            return String(format: "들어간 공간 %.0f×%.0f cm", dimensions.x * 100, dimensions.y * 100)
        }
        if let userCategory { return ObjectLayering.koreanName(userCategory) }
        switch source {
        case .roomPlan: return ObjectLayering.koreanName(category)
        case .lidar: return "미분류 덩어리 #\(id.dropFirst("lidar:".count))"
        case .cabinet:
            let number = cabinet.map { "\($0.run)-\($0.index)" } ?? String(id.dropFirst("cabinet:".count))
            if category == "storage" {
                // 들어간 띠로 위아래가 나뉜 조각: "-p2" …
                let piece = id.range(of: "-p", options: .backwards).map { " · \(id[$0.upperBound...])번째 조각" } ?? ""
                return "수납장 칸 \(number)" + piece
            }
            return "가전 후보 \(number)" + (applianceHint?.guess.map { " (\(ObjectLayering.koreanName($0))?)" } ?? "")
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, source, category, confidence, layer, decidedBy, reason, transform, dimensions
        case bottomAboveFloor, topAboveFloor, pointCount, front, readText, bay, opening, applianceHint, detected
        case cabinet, userCategory
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        source = try c.decode(ObjectSource.self, forKey: .source)
        category = try c.decode(String.self, forKey: .category)
        confidence = try c.decodeIfPresent(String.self, forKey: .confidence) ?? ""
        layer = try c.decode(ObjectLayer.self, forKey: .layer)
        decidedBy = try c.decode(LayerDecision.self, forKey: .decidedBy)
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
        let m = try c.decode([Float].self, forKey: .transform)
        guard let t = simd_float4x4(columnMajor: m) else {
            throw DecodingError.dataCorruptedError(forKey: .transform, in: c, debugDescription: "transform must have 16 values")
        }
        transform = t
        dimensions = try c.decode(SIMD3<Float>.self, forKey: .dimensions)
        bottomAboveFloor = try c.decodeIfPresent(Float.self, forKey: .bottomAboveFloor)
        topAboveFloor = try c.decodeIfPresent(Float.self, forKey: .topAboveFloor)
        pointCount = try c.decodeIfPresent(Int.self, forKey: .pointCount)
        front = try c.decodeIfPresent(FrontMeasure.self, forKey: .front)
        readText = try c.decodeIfPresent(ReadText.self, forKey: .readText)
        bay = try c.decodeIfPresent(BayDepth.self, forKey: .bay)
        opening = try c.decodeIfPresent(ApplianceOpening.self, forKey: .opening)
        applianceHint = try c.decodeIfPresent(ApplianceHint.self, forKey: .applianceHint)
        detected = try c.decodeIfPresent(DetectedLabel.self, forKey: .detected)
        cabinet = try c.decodeIfPresent(CabinetInfo.self, forKey: .cabinet)
        userCategory = try c.decodeIfPresent(String.self, forKey: .userCategory)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(source, forKey: .source)
        try c.encode(category, forKey: .category)
        try c.encode(confidence, forKey: .confidence)
        try c.encode(layer, forKey: .layer)
        try c.encode(decidedBy, forKey: .decidedBy)
        try c.encode(reason, forKey: .reason)
        try c.encode(transform.columnMajor, forKey: .transform)
        try c.encode(dimensions, forKey: .dimensions)
        try c.encodeIfPresent(bottomAboveFloor, forKey: .bottomAboveFloor)
        try c.encodeIfPresent(topAboveFloor, forKey: .topAboveFloor)
        try c.encodeIfPresent(pointCount, forKey: .pointCount)
        try c.encodeIfPresent(front, forKey: .front)
        try c.encodeIfPresent(readText, forKey: .readText)
        try c.encodeIfPresent(bay, forKey: .bay)
        try c.encodeIfPresent(opening, forKey: .opening)
        try c.encodeIfPresent(applianceHint, forKey: .applianceHint)
        try c.encodeIfPresent(detected, forKey: .detected)
        try c.encodeIfPresent(cabinet, forKey: .cabinet)
        try c.encodeIfPresent(userCategory, forKey: .userCategory)
    }
}

/// `objects.json`: 다른 서비스가 공간 판단에 쓸 물체 목록.
/// `objects`(가구·가전 + 확인 필요)만 공간을 차지하는 것으로 보고, `temporary`는 따로 둔다.
/// 원본 RoomPlan 결과(room.json, room.usdz)는 바꾸지 않는다.
nonisolated public struct ObjectLayerFile: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var rulesVersion: Int
    public var units: String
    /// 바닥 높이(ARSession 월드 y, m)
    public var floorHeight: Float?
    public var objects: [LayeredObject]
    public var temporary: [LayeredObject]

    public init(floorHeight: Float?, objects all: [LayeredObject]) {
        formatVersion = Self.currentFormatVersion
        rulesVersion = ObjectLayering.rulesVersion
        units = "m"
        self.floorHeight = floorHeight
        objects = all.filter { $0.layer != .temporary }
        temporary = all.filter { $0.layer == .temporary }
    }

    /// 원래 순서(RoomPlan 물체 → LiDAR 덩어리)로 합친 전체 목록
    public var all: [LayeredObject] {
        (objects + temporary).sorted { ObjectLayering.order($0) < ObjectLayering.order($1) }
    }
}

nonisolated public enum ObjectLayering {
    /// 규칙을 바꾸면 올린다. 저장된 규칙 결과는 다시 열 때 새 규칙으로 바뀌고, 사용자가 고른 층은 남는다.
    /// 2: 키 큰 수납장 위에 얹힌 작은 덩어리를 임시 물체로
    /// 3: RoomPlan이 못 잡은 붙박이장을 앞면으로 칸·가전 후보로 나눔, 사용자가 고른 종류
    public static let rulesVersion = 3

    /// 기존 가전으로 보는 RoomPlan 분류. TV는 옮길 수 있어 넣지 않는다.
    public static let applianceCategories: Set<String> = ["refrigerator", "oven", "dishwasher", "washerDryer", "stove",
                                                          "waterPurifier", "microwave"]

    /// 사용자가 고를 수 있는 종류(가전 먼저). 고른 종류를 지우면 원래 분류로 돌아간다
    public static let userChoices = ["refrigerator", "waterPurifier", "oven", "microwave", "dishwasher",
                                     "washerDryer", "stove", "storage", "table", "chair", "sofa", "bed"]

    public struct Rules: Sendable {
        /// 바닥에서 이만큼 안에서 시작하면 바닥에 놓인 것으로 본다
        public var floorContact: Float = 0.15
        /// 임시 물체로 볼 LiDAR 덩어리의 최대 높이·최대 가로(깊이)
        public var temporaryMaxTop: Float = 1.2
        public var temporaryMaxSide: Float = 1.2
        /// 이보다 낮은 '의자'는 오인식 의심(실측: 스티로폼 근처 0.54m 의자)
        public var lowChairHeight: Float = 0.6
        /// 이보다 작은 '수납장'은 상자로 본다
        public var smallStorageSide: Float = 0.5
        public var smallStorageHeight: Float = 0.6
        /// 낮고 좁은 '테이블'은 상자로 본다(거실 테이블은 넓어서 남는다)
        public var smallTableHeight: Float = 0.35
        public var smallTableFootprint: Float = 0.3
        /// 이 분류의 RoomPlan 물체 위에 얹힌 작은 덩어리는 임시 물체로 본다.
        /// 냉장고·레인지 같은 가전 위(전자레인지 등)와 테이블 위(모니터·밥솥 등)는 가전일 수 있어 넣지 않는다.
        public var supportCategories: Set<String> = ["storage"]
        /// 받침 윗면이 바닥에서 이보다 높아야 한다. 조리대(약 0.9m) 위는 가전일 수 있고,
        /// 1.5m 넘는 장 위(벽에 단 장 포함)는 대개 박스·보관품이다.
        public var supportMinTop: Float = 1.5
        /// 덩어리 아랫면과 받침 윗면의 높이 차 허용 (RoomPlan 상자·정렬 오차)
        public var restingGap: Float = 0.12
        /// 받침 바닥 범위 밖으로 이만큼까지는 얹힌 것으로 본다
        public var restingMargin: Float = 0.10
        /// 얹힌 물건으로 볼 최대 가로·깊이, 최대 높이
        public var restingMaxSide: Float = 0.8
        public var restingMaxHeight: Float = 0.6

        public init() {}
    }

    public static func classify(structure: [StructurePrimitive], clusters: [GeometryCluster],
                                floorHeight: Float?, rules: Rules = Rules()) -> [LayeredObject] {
        let objects = structure.filter { $0.kind == .object }
        return objects.map { classify($0, floorHeight: floorHeight, rules: rules) }
            + clusters.map { classify($0, floorHeight: floorHeight, supports: objects, rules: rules) }
    }

    public static func classify(_ object: StructurePrimitive, floorHeight: Float?, rules: Rules = Rules()) -> LayeredObject {
        let d = object.dimensions
        let footprint = d.x * d.z
        let size = sizeText(d)
        let name = koreanName(object.category)
        var layer = ObjectLayer.fixed
        var reason = "RoomPlan 분류: \(name)"
        switch object.category {
        case "chair" where d.y < rules.lowChairHeight:
            layer = .temporary
            reason = String(format: "의자로 보기엔 낮음 (높이 %.2fm). 상자 등을 의자로 잘못 본 것일 수 있음", d.y)
        case "storage" where Swift.max(d.x, d.z) <= rules.smallStorageSide && d.y <= rules.smallStorageHeight:
            layer = .temporary
            reason = "수납장으로 보기엔 작음 (\(size)). 상자일 수 있음"
        case "table" where d.y < rules.smallTableHeight && footprint < rules.smallTableFootprint:
            layer = .temporary
            reason = "테이블로 보기엔 작고 낮음 (\(size)). 상자일 수 있음"
        default:
            break
        }
        let bottom = object.transform.translation.y - d.y / 2
        return LayeredObject(id: "roomplan:\(object.id.uuidString)", source: .roomPlan, category: object.category,
                             confidence: object.confidence, layer: layer, reason: reason,
                             transform: object.transform, dimensions: d,
                             bottomAboveFloor: floorHeight.map { bottom - $0 },
                             topAboveFloor: floorHeight.map { bottom + d.y - $0 })
    }

    /// `supports`: 위에 물건이 얹혀 있을 수 있는 RoomPlan 물체(분류·높이는 `rules`가 거른다)
    public static func classify(_ cluster: GeometryCluster, floorHeight: Float?,
                                supports: [StructurePrimitive] = [], rules: Rules = Rules()) -> LayeredObject {
        let b = cluster.bounds
        let s = b.size
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(b.center, 1)
        let bottom = floorHeight.map { b.min.y - $0 }
        let top = floorHeight.map { b.max.y - $0 }
        let layer: ObjectLayer
        let reason: String
        if let bottom, let top {
            if bottom > rules.floorContact, let floorHeight,
               let support = support(of: cluster, among: supports, floorHeight: floorHeight, rules: rules) {
                layer = .temporary
                reason = String(format: "%@(윗면 %.2fm) 위에 얹힌 작은 물건 (%@)", koreanName(support.category),
                                support.transform.translation.y + support.dimensions.y / 2 - floorHeight, sizeText(s))
            } else if bottom > rules.floorContact {
                layer = .review
                reason = String(format: "바닥에서 %.2fm 떠 있음 (벽걸이·가구 위 물건일 수 있음)", bottom)
            } else if bottom < -rules.floorContact {
                layer = .review
                reason = String(format: "바닥보다 %.2fm 아래에 있음 (바닥 추정이나 좌표를 확인해야 함)", -bottom)
            } else if top <= rules.temporaryMaxTop, Swift.max(s.x, s.z) <= rules.temporaryMaxSide {
                layer = .temporary
                reason = "바닥에 놓인 작고 낮은 덩어리 (\(sizeText(s)))"
            } else {
                layer = .review
                reason = "크거나 높은 덩어리 (\(sizeText(s))). 붙어 있는 물건이 한 덩어리로 묶였을 수 있음"
            }
        } else {
            layer = .review
            reason = "바닥 높이를 알 수 없어 판단하지 않음"
        }
        return LayeredObject(id: "lidar:\(cluster.id)", source: .lidar, category: "unclassified",
                             layer: layer, reason: reason, transform: t, dimensions: s,
                             bottomAboveFloor: bottom, topAboveFloor: top, pointCount: cluster.pointCount)
    }

    /// 덩어리가 키 큰 받침 가구 윗면에 얹혀 있으면 그 가구. 받침의 로컬 축(회전)으로 판단한다.
    static func support(of cluster: GeometryCluster, among supports: [StructurePrimitive], floorHeight: Float,
                        rules: Rules) -> StructurePrimitive? {
        let b = cluster.bounds
        let s = b.size
        guard Swift.max(s.x, s.z) <= rules.restingMaxSide, s.y <= rules.restingMaxHeight else { return nil }
        return supports.first { f in
            let top = f.transform.translation.y + f.dimensions.y / 2
            guard rules.supportCategories.contains(f.category), top - floorHeight >= rules.supportMinTop,
                  abs(b.min.y - top) <= rules.restingGap else { return false }
            let l = f.transform.inverse.transformPoint(b.center)
            return abs(l.x) <= f.dimensions.x / 2 + rules.restingMargin && abs(l.z) <= f.dimensions.z / 2 + rules.restingMargin
        }
    }

    /// 사용자가 고른 층·종류는 유지하고, 나머지는 지금 규칙 결과를 쓴다. 사라진 물체의 선택은 버린다.
    public static func merge(rules: [LayeredObject], saved: [LayeredObject]) -> [LayeredObject] {
        let userChoices = Dictionary(saved.filter { $0.decidedBy == .user }.map { ($0.id, $0.layer) },
                                     uniquingKeysWith: { _, last in last })
        let kinds = Dictionary(saved.compactMap { o in o.userCategory.map { (o.id, $0) } },
                               uniquingKeysWith: { _, last in last })
        return rules.map { o in
            var u = o
            u.userCategory = kinds[o.id]
            guard let layer = userChoices[o.id] else { return u }
            u.layer = layer
            u.decidedBy = .user
            return u
        }
    }

    static func order(_ o: LayeredObject) -> Int {
        switch o.source {
        case .roomPlan: 0
        // 장 칸은 그 장이 들어 있던 덩어리 자리에(칸 순서대로)
        case .cabinet: 1 + (o.cabinet?.run ?? 0) * 1000 + (o.cabinet?.index ?? 0) * 10 + (o.category == "storage" ? 0 : 1)
        case .lidar: 1 + (Int(o.id.dropFirst("lidar:".count)) ?? 0) * 1000
        }
    }

    static func sizeText(_ s: SIMD3<Float>) -> String {
        String(format: "가로 %.2f · 높이 %.2f · 깊이 %.2fm", s.x, s.y, s.z)
    }

    public static func koreanName(_ category: String) -> String {
        switch category {
        case "storage": "수납장"
        case "recessSpace": "들어간 공간"
        case "table": "테이블"
        case "chair": "의자"
        case "sofa": "소파"
        case "bed": "침대"
        case "refrigerator": "냉장고"
        case "stove": "레인지"
        case "oven": "오븐"
        case "dishwasher": "식기세척기"
        case "microwave": "전자레인지"
        case "waterPurifier": "정수기"
        case "toaster": "토스터"
        case "washerDryer": "세탁기·건조기"
        case "sink": "싱크대"
        case "bathtub": "욕조"
        case "toilet": "변기"
        case "fireplace": "벽난로"
        case "television": "TV"
        case "stairs": "계단"
        case "unclassified": "미분류 덩어리"
        default: category
        }
    }
}

extension simd_float4x4 {
    nonisolated var columnMajor: [Float] {
        [columns.0, columns.1, columns.2, columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }

    nonisolated init?(columnMajor m: [Float]) {
        guard m.count == 16 else { return nil }
        self.init(columns: (SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                            SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])))
    }
}
