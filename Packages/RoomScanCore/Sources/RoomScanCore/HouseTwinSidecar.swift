import Foundation
import simd

/// 하우스트윈용 RoomPlan.usdz와 함께 보내는 정보 파일(`RoomScan-housetwin.json`).
///
/// USDZ에는 RoomPlan 상자만 들어간다. 여기에는 Room Scan이 LiDAR로 더 알아낸 것과 모르는 것을 적는다.
/// - 기존 가전: 앞면 실측(LiDAR), 사용자가 숨기기를 원하는지. 하우스트윈은 물체 번호(o1, o2…)를 파일 순서로 붙이므로
///   RoomPlan id와 위치(`center`, USDZ와 같은 좌표)로 맞춘다. 크기는 하우스트윈 `scanned_mm`과 같은 꼴(모르면 null).
/// - 벽: 실제 벽면 위치(`surfaceOffset`)와 LiDAR로 본 구간(`seen`, 하우스트윈 `Wall.seen_m`과 같은 뜻).
/// - 모르는 값: 가려진 깊이, 못 본 벽 구간 등. 하우스트윈이 고객에게 물어볼 후보.
/// 좌표는 RoomPlan 월드(m, y 위), RoomPlan.usdz와 같다.
nonisolated public struct HouseTwinSidecar: Codable, Sendable, Equatable {
    public static let formatName = "roomscan.housetwin-sidecar"
    public static let currentFormatVersion = 1
    public static let fileName = "RoomScan-housetwin.json"

    public struct Scan: Codable, Sendable, Equatable {
        public var id: UUID
        public var createdAt: Date
        public var appVersion: String

        public init(id: UUID, createdAt: Date, appVersion: String) {
            self.id = id
            self.createdAt = createdAt
            self.appVersion = appVersion
        }
    }

    /// 하우스트윈 `scanned_mm`과 같은 꼴. 모르는 값은 키를 빼지 않고 null로 쓴다
    public struct Millimeters: Codable, Sendable, Equatable {
        public var w: Int?
        public var h: Int?
        public var d: Int?

        public init(w: Int?, h: Int?, d: Int?) {
            self.w = w
            self.h = h
            self.d = d
        }

        init(meters w: Float?, _ h: Float?, _ d: Float?) {
            func mm(_ v: Float?) -> Int? { v.map { Int(($0 * 1000).rounded()) } }
            self.init(w: mm(w), h: mm(h), d: mm(d))
        }

        enum CodingKeys: String, CodingKey { case w, h, d }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(w, forKey: .w)
            try c.encode(h, forKey: .h)
            try c.encode(d, forKey: .d)
        }
    }

    public struct Front: Codable, Sendable, Equatable {
        public var width: Float
        public var height: Float
        public var bottomAboveFloor: Float?
        public var topAboveFloor: Float?
        /// 앞면 가운데(월드)
        public var center: SIMD3<Float>
        public var method: FrontMeasure.Method
    }

    /// 가전이 들어 있는 자리 깊이(앞면 → 뒤 벽면, m). 제품 깊이가 아니라 설치 공간 깊이와 비교할 값
    public struct Bay: Codable, Sendable, Equatable {
        public var depth: Float
        /// 가전 가로 양 끝에서의 깊이(앞면이 벽과 틀어진 만큼 다르다)
        public var minDepth: Float
        public var maxDepth: Float
        public var tiltDegrees: Float
        /// `surround` 둘레 장 앞면 · `applianceFront` 가전 앞면
        public var frontFrom: BayDepth.FrontSource
        /// `lidarWall` 벽면을 LiDAR로 봄 · `roomPlanWall` 가려서 RoomPlan 벽(추정, 참고용: 20cm 넘게 틀릴 수 있어 판정에 쓰지 않는다)
        public var backFrom: BayDepth.BackSource
        public var wallNumber: Int

        init(_ b: BayDepth) {
            depth = b.depth
            minDepth = b.minDepth
            maxDepth = b.maxDepth
            tiltDegrees = b.tiltDegrees
            frontFrom = b.frontFrom
            backFrom = b.backFrom
            wallNumber = b.wallNumber
        }
    }

    public struct Appliance: Codable, Sendable, Equatable {
        public enum SizeSource: String, Codable, Sendable {
            /// 가로·높이는 LiDAR 앞면 실측
            case lidarFront
            /// RoomPlan 상자(옆 장까지 넓게 잡히는 일이 많다)
            case roomPlanBox
        }

        public var roomPlanID: UUID
        public var category: String
        public var confidence: String
        /// RoomPlan.usdz에 들어 있는지. 기존 가전은 임시로 골라도 남긴다
        public var inUSDZ: Bool
        /// 사용자가 임시로 골랐다 = 하우스트윈에서 숨기고 바꾸기를 원할 수 있다
        public var hideRequested: Bool
        /// RoomPlan 상자 가운데·방향·크기
        public var center: SIMD3<Float>
        public var yawDegrees: Float
        public var box: SIMD3<Float>
        public var front: Front?
        public var scannedMM: Millimeters
        public var sizeSource: SizeSource
        /// 스캔 중 읽은 브랜드·제품군·모델명. 카탈로그에서 제품을 찾는 단서(판정은 하우스트윈이)
        public var readText: ReadText?
        /// 자리 깊이. 못 쟀으면 null
        public var bay: Bay?
        /// 장 입구(둘레 장 앞면에서 잰 가로·높이, 장보다 튀어나온 길이, 쪽마다 틈). 둘레 장을 못 찾으면 null
        public var opening: ApplianceOpening?
        /// 가전 설치 칸 가로·높이·깊이와 값마다 확실한 정도(`measured`가 아니면 실측으로 확인). 앞면을 못 쟀으면 null
        public var slot: ApplianceSlot?

        enum CodingKeys: String, CodingKey {
            case roomPlanID, category, confidence, inUSDZ, hideRequested, center, yawDegrees, box, front
            case scannedMM = "scanned_mm"
            case sizeSource, readText, bay, opening, slot
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(roomPlanID, forKey: .roomPlanID)
            try c.encode(category, forKey: .category)
            try c.encode(confidence, forKey: .confidence)
            try c.encode(inUSDZ, forKey: .inUSDZ)
            try c.encode(hideRequested, forKey: .hideRequested)
            try c.encode(center, forKey: .center)
            try c.encode(yawDegrees, forKey: .yawDegrees)
            try c.encode(box, forKey: .box)
            try c.encodeIfPresent(front, forKey: .front)
            try c.encode(scannedMM, forKey: .scannedMM)
            try c.encode(sizeSource, forKey: .sizeSource)
            try c.encodeIfPresent(readText, forKey: .readText)
            try c.encode(bay, forKey: .bay)
            try c.encode(opening, forKey: .opening)
            try c.encode(slot, forKey: .slot)
        }
    }

    /// RoomPlan이 못 잡은 붙박이장 칸과 그 안의 가전 후보(LiDAR 앞면으로 나눔). RoomPlan.usdz에는 없다.
    /// 상자: 가운데·방향(yaw, RoomPlan 상자와 같은 방식)·크기(가로·높이·깊이). 깊이를 모르면 `depthKnown` false(60cm로 둠)
    public struct Cabinet: Codable, Sendable, Equatable {
        public var id: String
        /// `storage` 장 칸 · `recessSpace` 장 앞면보다 들어간 빈 공간(위·아래 장 사이 빈칸, 열린 칸) ·
        /// `applianceCandidate` 장 앞면에서 색이 다른 가전 후보 · 사용자가 고른 종류(정수기 등)
        public var kind: String
        /// 사용자가 직접 고른 종류. 없으면 null
        public var userCategory: String?
        /// 가전 후보일 때 크기로 짐작한 종류(정수기·오븐 …). 모르면 null
        public var guess: String?
        public var hideRequested: Bool
        public var center: SIMD3<Float>
        public var yawDegrees: Float
        public var box: SIMD3<Float>
        public var depthKnown: Bool
        public var scannedMM: Millimeters
        /// 파인 곳·다른 색 앞면·상판 높이·옆 틈(칸 로컬 x, 바닥에서 높이, m)
        public var info: CabinetInfo
        /// 냉장고·오븐 등으로 짐작한 가전 후보의 설치 칸(가전과 같은 방법으로 잼). 아니면 null
        public var slot: ApplianceSlot? = nil

        enum CodingKeys: String, CodingKey {
            case id, kind, userCategory, guess, hideRequested, center, yawDegrees, box, depthKnown, info, slot
            case scannedMM = "scanned_mm"
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(kind, forKey: .kind)
            try c.encode(userCategory, forKey: .userCategory)
            try c.encode(guess, forKey: .guess)
            try c.encode(hideRequested, forKey: .hideRequested)
            try c.encode(center, forKey: .center)
            try c.encode(yawDegrees, forKey: .yawDegrees)
            try c.encode(box, forKey: .box)
            try c.encode(depthKnown, forKey: .depthKnown)
            try c.encode(scannedMM, forKey: .scannedMM)
            try c.encode(info, forKey: .info)
            try c.encode(slot, forKey: .slot)
        }
    }

    public struct Wall: Codable, Sendable, Equatable {
        public var roomPlanID: UUID
        public var number: Int
        /// 벽 아래 가운데 줄 양 끝(월드 x, z)
        public var start: SIMD2<Float>
        public var end: SIMD2<Float>
        public var length: Float
        public var height: Float
        /// 실제 벽면이 RoomPlan 벽에서 방 안쪽(+)으로 떨어진 거리. 못 재면 null
        public var surfaceOffset: Float?
        /// `start`에서 잰, LiDAR로 본 구간들
        public var seen: [ClosedRange<Float>]
        public var seenRatio: Float
    }

    public struct Unknown: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            /// 가전 깊이(앞면만 보임)
            case applianceDepth
            /// 가전 앞면을 못 잼(옆 장과 경계가 없음, 레인지 등)
            case applianceFront
            /// 가전 모델명을 못 읽음(또는 한 번만 읽어 확실하지 않음)
            case applianceModel
            /// 설치 칸(장 입구) 가로·높이를 확실히 못 잼: 장 끝을 못 찾았거나 가전 앞면에 가려 보이지 않음
            case applianceOpening
            /// RoomPlan은 수납장으로 봤지만 가전 글자를 읽어 가전일 수 있음(target은 수납장 id).
            /// 장 앞면에서 색이 다른 앞면(target은 `cabinet:` id)도 여기
            case applianceCandidate
            /// 장 칸 깊이(열린 칸 안쪽까지 못 봄)
            case cabinetDepth
            /// 가전 후보 옆 틈이 점 간격보다 좁아 못 잼
            case cabinetGap
            /// 벽을 거의 못 봄
            case wallUnseen
            /// 벽 일부 구간을 못 봄
            case wallPartlySeen
            /// 실제 벽면이 RoomPlan 벽과 크게 다름(창 안쪽, 단차 등)
            case wallOffset
            case ceiling
            case floor
            /// LiDAR 점이 없어 모두 RoomPlan 추정
            case noPoints
        }

        public var kind: Kind
        /// 대상 id(`roomplan:<UUID>` 또는 벽 UUID). 방 전체면 null
        public var target: String?
        public var message: String
    }

    public var format = Self.formatName
    public var formatVersion = Self.currentFormatVersion
    public var units = "m"
    public var frame = "RoomPlan 월드 좌표(y 위), RoomPlan.usdz와 같음"
    public var scan: Scan
    public var floorHeight: Float?
    public var ceilingAboveFloor: Float?
    public var ceilingFromPoints: Bool
    public var alignment: AlignmentReport?
    public var appliances: [Appliance]
    public var cabinets: [Cabinet]
    public var walls: [Wall]
    public var unknowns: [Unknown]

    public struct Options: Sendable {
        /// 이보다 못 본 구간이 길면 '일부 못 봄'
        public var minUnseen: Float = 0.30
        /// 이보다 본 비율이 낮으면 '거의 못 봄'
        public var unseenRatio: Float = 0.10
        /// 이보다 벽면이 RoomPlan 벽에서 멀면 알린다
        public var largeOffset: Float = 0.05
        /// 이보다 짧은 벽(기둥 옆면 등)은 알리지 않는다
        public var minWallLength: Float = 0.5
        public init() {}
    }

    static func candidateMessage(_ obj: LayeredObject, _ hint: ApplianceHint) -> String {
        var why: [String] = hint.texts.isEmpty ? [] : ["\(hint.texts.prefix(3).joined(separator: "·")) 글자를 읽음"]
        if let f = hint.front {
            let at = f.bottomAboveFloor.map { String(format: "(바닥에서 %.0fcm)", $0 * 100) } ?? ""
            why.append(String(format: "어두운 앞면 %.0f×%.0fcm", f.width * 100, f.height * 100) + at)
        }
        if hint.reasons.contains(.builtInSize) { why.append("빌트인 표준 크기, 글자는 못 읽음(근거 약함)") }
        if hint.reasons.contains(.detector), let d = obj.detected {
            why.append("물체 인식 \(d.koreanName) \(d.count)회")
        }
        if hint.reasons.contains(.colorFront), let f = hint.front {
            why.removeAll { $0.hasPrefix("어두운 앞면") }
            why.append(String(format: "장 앞면에서 둘레 장과 색이 다른 앞면 %.0f×%.0fcm", f.width * 100, f.height * 100))
        }
        if hint.reasons.contains(.purifierSize) { why.append("바닥에 선 좁고 키 큰 크기") }
        let guess = hint.guess.map { " \(ObjectLayering.koreanName($0))일 수 있습니다." } ?? ""
        if obj.source == .cabinet {
            return "\(obj.displayName): \(why.joined(separator: ", "))." + guess + " 확인 전에는 종류를 정하지 않습니다(사용자가 고를 수 있음)."
        }
        return "\(ObjectLayering.koreanName(obj.category))(RoomPlan 분류)가 가전일 수 있음: \(why.joined(separator: ", "))." + guess
            + " 확인 전에는 수납장으로 둡니다."
    }

    public static func make(scan: Scan, objects: [LayeredObject], walls: [WallEvidence], floorHeight: Float?,
                            levels: StructureAnalysis.Levels?, alignment: AlignmentReport?, hasPoints: Bool,
                            options o: Options = Options()) -> HouseTwinSidecar {
        var unknowns: [Unknown] = []
        if !hasPoints {
            unknowns.append(Unknown(kind: .noPoints, target: nil,
                                    message: "LiDAR 점이 없어 모든 크기·위치가 RoomPlan 추정입니다."))
        }
        if floorHeight == nil {
            unknowns.append(Unknown(kind: .floor, target: nil, message: "바닥 높이를 찾지 못했습니다."))
        }
        var ceiling: Float?
        if let c = levels?.ceiling, let f = floorHeight { ceiling = c - f }
        if hasPoints, levels?.ceilingFromPoints != true {
            unknowns.append(Unknown(kind: .ceiling, target: nil,
                                    message: "천장을 LiDAR로 못 봤습니다. 천장 높이는 RoomPlan 벽 높이 추정입니다."))
        }

        let appliances = objects.filter(\.isAppliance).compactMap { obj -> Appliance? in
            guard let uuid = UUID(uuidString: String(obj.id.dropFirst("roomplan:".count))) else { return nil }
            let name = ObjectLayering.koreanName(obj.kind)
            let t = obj.transform
            let yaw = atan2(-t.columns.0.z, t.columns.0.x) * 180 / .pi
            var front: Front?
            if let f = obj.front {
                let c = t * SIMD4(f.center.x, f.center.y, f.plane, 1)
                front = Front(width: f.width, height: f.height, bottomAboveFloor: f.bottomAboveFloor,
                              topAboveFloor: f.topAboveFloor, center: SIMD3(c.x, c.y, c.z), method: f.method)
            }
            let size: Millimeters
            if ApplianceFront.frontCategories.contains(obj.kind) {
                // 앞면이 보이는 가전: 깊이는 장 안에 묻혀 모른다
                size = Millimeters(meters: front?.width ?? obj.dimensions.x, front?.height ?? obj.dimensions.y, nil)
                unknowns.append(Unknown(kind: .applianceDepth, target: obj.id,
                                        message: Self.depthMessage(name: name, box: obj.dimensions.z, bay: obj.bay)))
                if let slot = obj.slot, let message = Self.slotMessage(name: name, slot: slot) {
                    unknowns.append(Unknown(kind: .applianceOpening, target: obj.id, message: message))
                }
                if front == nil {
                    unknowns.append(Unknown(kind: .applianceFront, target: obj.id,
                                            message: String(format: "%@ 가로·높이: 옆 장과 경계가 보이지 않아 LiDAR로 못 쟀습니다(RoomPlan 상자 %.0f×%.0fcm).",
                                                            name, obj.dimensions.x * 100, obj.dimensions.y * 100)))
                }
            } else {
                // 레인지(쿡탑): 윗면이 보이므로 가로·깊이는 RoomPlan 상자, 높이(상판 아래 몸체)는 모른다
                size = Millimeters(meters: obj.dimensions.x, nil, obj.dimensions.z)
                unknowns.append(Unknown(kind: .applianceFront, target: obj.id,
                                        message: String(format: "%@ 높이: 윗면만 보여 모릅니다. 가로·깊이 %.0f×%.0fcm는 RoomPlan 상자 값입니다.",
                                                        name, obj.dimensions.x * 100, obj.dimensions.z * 100)))
            }
            if obj.readText?.confirmedModel == nil {
                let brand = obj.readText?.brands.first.map { " (\($0.text))" } ?? ""
                let message = if let once = obj.readText?.models.first {
                    "\(name)\(brand) 모델명: \(once.text)를 한 번만 읽어 확실하지 않습니다."
                } else {
                    "\(name)\(brand) 모델명: 스캔 중 읽지 못했습니다."
                }
                unknowns.append(Unknown(kind: .applianceModel, target: obj.id, message: message))
            }
            return Appliance(roomPlanID: uuid, category: obj.kind, confidence: obj.confidence,
                             inUSDZ: true, hideRequested: obj.layer == .temporary,
                             center: t.translation, yawDegrees: yaw, box: obj.dimensions, front: front,
                             scannedMM: size,
                             sizeSource: front == nil ? .roomPlanBox : .lidarFront, readText: obj.readText,
                             bay: obj.bay.map(Bay.init), opening: obj.opening, slot: obj.slot)
        }
        let cabinets = objects.filter { $0.cabinet != nil }
            .compactMap { obj -> Cabinet? in
                guard let info = obj.cabinet else { return nil }
                let t = obj.transform
                // RoomPlan 상자(싱크대장 등)에 붙인 근거면 RoomPlan 분류를 그대로 쓴다(상자는 RoomPlan.usdz에 있음)
                let kind = obj.userCategory ?? (obj.source == .roomPlan ? obj.category
                                                : obj.category == "storage" ? "storage"
                                                : obj.isSpace ? "recessSpace" : "applianceCandidate")
                // 장 칸 깊이는 열린 칸 안쪽까지 봤을 때만 안다. 가전 후보는 앞면만 보여 깊이를 모른다
                // 들어간 공간의 깊이는 앞면에서 안쪽 면까지 직접 잰 값이다
                let depthKnown = (info.depth != nil && obj.category == "storage")
                    || (obj.isSpace && info.parts.first?.depthAtLeast != true)
                if obj.isSpace, !depthKnown {
                    unknowns.append(Unknown(kind: .cabinetDepth, target: obj.id,
                                            message: String(format: "%@ 깊이: 안쪽 물건에 가려 %.0fcm 이상이라는 것만 압니다.",
                                                            obj.displayName, obj.dimensions.z * 100)))
                }
                if obj.source == .cabinet, obj.category == "storage", !depthKnown {
                    unknowns.append(Unknown(kind: .cabinetDepth, target: obj.id,
                                            message: "\(obj.displayName) 깊이: 열린 칸 안쪽까지 못 봐 모릅니다(상자는 60cm로 둠)."))
                }
                for g in info.gaps where g.width < g.resolution {
                    unknowns.append(Unknown(kind: .cabinetGap, target: obj.id,
                                            message: String(format: "%@ %@ 틈: %.0fcm 미만이라 점 간격(%.0fcm)으로는 못 잽니다.",
                                                            obj.displayName, g.side.koreanName, g.resolution * 100, g.resolution * 100)))
                }
                return Cabinet(id: obj.id, kind: kind, userCategory: obj.userCategory, guess: obj.applianceHint?.guess,
                               hideRequested: obj.layer == .temporary, center: t.translation,
                               yawDegrees: atan2(-t.columns.0.z, t.columns.0.x) * 180 / .pi, box: obj.dimensions,
                               depthKnown: depthKnown,
                               scannedMM: Millimeters(meters: obj.dimensions.x, obj.dimensions.y, depthKnown ? obj.dimensions.z : nil),
                               info: info, slot: obj.isAppliance ? nil : obj.slot)
            }
        for obj in objects {
            guard let hint = obj.applianceHint, obj.userCategory == nil else { continue }
            unknowns.append(Unknown(kind: .applianceCandidate, target: obj.id, message: Self.candidateMessage(obj, hint)))
            if !obj.isAppliance, let kind = obj.slotKind, let slot = obj.slot,
               let message = Self.slotMessage(name: ObjectLayering.koreanName(kind) + " 후보", slot: slot) {
                unknowns.append(Unknown(kind: .applianceOpening, target: obj.id, message: message))
            }
        }

        let wallItems = walls.map { w in
            Wall(roomPlanID: w.id, number: w.number, start: SIMD2(w.start.x, w.start.z), end: SIMD2(w.end.x, w.end.z),
                 length: w.length, height: w.height, surfaceOffset: w.offset, seen: w.seen, seenRatio: w.seenRatio)
        }
        if hasPoints {
            for w in walls where w.length >= o.minWallLength {
                let id = w.id.uuidString
                if w.seenRatio < o.unseenRatio {
                    unknowns.append(Unknown(kind: .wallUnseen, target: id,
                                            message: String(format: "벽 %d(%.2fm): LiDAR로 거의 못 봤습니다. 위치는 RoomPlan 추정입니다.",
                                                            w.number, w.length)))
                    continue
                }
                let gaps = w.unseen.filter { $0.upperBound - $0.lowerBound >= o.minUnseen }
                if !gaps.isEmpty {
                    let total = gaps.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
                    let list = gaps.map { String(format: "%.1f–%.1fm", $0.lowerBound, $0.upperBound) }.joined(separator: ", ")
                    unknowns.append(Unknown(kind: .wallPartlySeen, target: id,
                                            message: String(format: "벽 %d: %.1fm를 못 봤습니다(%@, 가구 뒤이거나 스캔 안 함).",
                                                            w.number, total, list)))
                }
                if let off = w.offset, abs(off) > o.largeOffset {
                    unknowns.append(Unknown(kind: .wallOffset, target: id,
                                            message: String(format: "벽 %d: 실제 벽면이 RoomPlan 벽보다 %.0fcm %@에 있습니다(창 안쪽·단차일 수 있음).",
                                                            w.number, abs(off) * 100, off > 0 ? "안쪽" : "바깥쪽")))
                }
            }
        }

        return HouseTwinSidecar(scan: scan, floorHeight: floorHeight, ceilingAboveFloor: ceiling,
                                ceilingFromPoints: levels?.ceilingFromPoints ?? false, alignment: alignment,
                                appliances: appliances, cabinets: cabinets, walls: wallItems, unknowns: unknowns)
    }

    /// 설치 칸 가로·높이 중 실측이 아닌 값 안내(깊이는 `applianceDepth`에 적는다). 모두 실측이면 nil
    static func slotMessage(name: String, slot: ApplianceSlot) -> String? {
        let parts = [("가로", slot.width), ("높이", slot.height)].filter { $0.1.certainty != .measured }
            .map { name, size in
                let value = size.low.map { String(format: "%.0f–%.0fcm", $0 * 100, size.value * 100) }
                    ?? String(format: "%.0fcm", size.value * 100)
                return "\(name) \(value) \(size.certainty.koreanName): \(size.reason ?? "")"
            }
        guard !parts.isEmpty else { return nil }
        return "\(name) 설치 칸 " + parts.joined(separator: " / ") + ". 실측으로 확인하세요."
    }

    /// 가전 깊이 안내. 자리 깊이를 쟀으면 함께 적는다(제품 깊이는 여전히 모른다)
    static func depthMessage(name: String, box: Float, bay: BayDepth?) -> String {
        let head = String(format: "%@ 깊이: 앞면만 보여 모릅니다(RoomPlan 상자 %.0fcm는 추정).", name, box * 100)
        guard let bay else { return head }
        let front = bay.frontFrom == .surround ? "둘레 장 앞면" : "가전 앞면"
        let range = bay.maxDepth - bay.minDepth >= 0.01
            ? String(format: ", 양 끝 %.0f–%.0fcm", bay.minDepth * 100, bay.maxDepth * 100) : ""
        let back = bay.backFrom == .lidarWall
            ? "뒤 벽면은 LiDAR로 봤습니다."
            : "뒤 벽은 가려져 RoomPlan 추정이라 참고용입니다(실제 스캔에서 20cm 넘게 틀린 적 있음). 판정에 쓰지 마세요."
        return head + String(format: " 자리 깊이(%@→벽 %d)는 %.0fcm%@입니다. %@", front, bay.wallNumber,
                             bay.depth * 100, range, back)
    }

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
