import Foundation
import simd

/// 스캔 중 카메라 영상에서 읽은 제품 글자 한 번(브랜드·제품군·모델명).
///
/// 개인정보: 브랜드·제품군 사전에 있거나 모델명처럼 생긴 낱말만 남기고 나머지 글자는 읽은 즉시 버린다.
/// 저장할 때는 가전·수납장 상자 위에서 읽은 것만 남긴다(`keepOnAppliances`). 영상은 저장하지 않는다.
/// 수납장 위 글자는 RoomPlan이 빌트인 가전을 수납장으로 잘못 나눴을 때 가전 후보를 찾는 근거다.
nonisolated public struct TextSighting: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case brand, series, model
    }

    /// 정규화한 글자(대문자, 공백 없음, 한글 이름은 영문 표기로)
    public var text: String
    public var kind: Kind
    /// Vision 인식 신뢰도(0~1)
    public var confidence: Float
    /// 글자 가운데의 월드 위치(LiDAR 깊이로)
    public var position: SIMD3<Float>
    /// 스캔 시작부터 초
    public var time: Double

    public init(text: String, kind: Kind, confidence: Float, position: SIMD3<Float>, time: Double) {
        self.text = text
        self.kind = kind
        self.confidence = confidence
        self.position = position
        self.time = time
    }
}

/// 가전 하나에서 읽은 글자 모음. 같은 글자를 여러 프레임에서 읽을수록 믿을 만하다.
nonisolated public struct ReadText: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var text: String
        /// 읽은 프레임 수
        public var count: Int
        public var confidence: Float

        public init(text: String, count: Int, confidence: Float) {
            self.text = text
            self.count = count
            self.confidence = confidence
        }
    }

    public var brands: [Item]
    public var series: [Item]
    public var models: [Item]

    public init(brands: [Item], series: [Item], models: [Item]) {
        self.brands = brands
        self.series = series
        self.models = models
    }

    /// 두 번 이상 읽은 모델명(가장 많이 읽은 것)
    public var confirmedModel: String? {
        models.first { $0.count >= ProductText.confirmCount }?.text
    }
}

nonisolated public enum ProductText {
    /// 이만큼 여러 프레임에서 같은 모델명을 읽어야 확실하다고 본다
    public static let confirmCount = 2

    /// 브랜드(표기 → 정규 이름)
    static let brands: [String: String] = [
        "LG": "LG", "엘지": "LG", "SAMSUNG": "SAMSUNG", "삼성": "SAMSUNG",
        "BOSCH": "BOSCH", "보쉬": "BOSCH", "MIELE": "MIELE", "밀레": "MIELE",
        "SIEMENS": "SIEMENS", "지멘스": "SIEMENS", "ELECTROLUX": "ELECTROLUX", "일렉트로룩스": "ELECTROLUX",
        "WHIRLPOOL": "WHIRLPOOL", "월풀": "WHIRLPOOL", "SMEG": "SMEG", "스메그": "SMEG",
        "GAGGENAU": "GAGGENAU", "AEG": "AEG", "HAIER": "HAIER", "하이얼": "HAIER",
        "WINIA": "WINIA", "위니아": "WINIA", "DAEWOO": "DAEWOO", "대우": "DAEWOO",
        "CUCKOO": "CUCKOO", "쿠쿠": "CUCKOO", "CUCHEN": "CUCHEN", "쿠첸": "CUCHEN",
        "SKMAGIC": "SK MAGIC", "SK매직": "SK MAGIC", "COWAY": "COWAY", "코웨이": "COWAY",
        "RINNAI": "RINNAI", "린나이": "RINNAI", "HITACHI": "HITACHI", "PANASONIC": "PANASONIC",
        "TCL": "TCL", "CARRIER": "CARRIER", "캐리어": "CARRIER", "DYSON": "DYSON",
    ]

    /// 소형 가전만 만드는 브랜드(밥솥·정수기·청소기). 장 안에서 읽혀도 빌트인 대형 가전의 근거로 쓰지 않는다
    /// (밥솥장 안의 쿠쿠 밥솥 등)
    public static let smallApplianceBrands: Set<String> = ["CUCKOO", "CUCHEN", "COWAY", "DYSON"]

    /// 제품군(표기 → 정규 이름). 모델을 좁히는 데 쓴다
    static let series: [String: String] = [
        "DIOS": "DIOS", "디오스": "DIOS", "OBJET": "OBJET", "OBJETCOLLECTION": "OBJET", "오브제": "OBJET",
        "오브제컬렉션": "OBJET", "TROMM": "TROMM", "트롬": "TROMM", "STYLER": "STYLER", "스타일러": "STYLER",
        "WHISEN": "WHISEN", "휘센": "WHISEN", "PURICARE": "PURICARE", "퓨리케어": "PURICARE",
        "CORDZERO": "CORDZERO", "코드제로": "CORDZERO", "SIGNATURE": "SIGNATURE", "시그니처": "SIGNATURE",
        "BESPOKE": "BESPOKE", "비스포크": "BESPOKE", "ZIPEL": "ZIPEL", "지펠": "ZIPEL",
        "GRANDE": "GRANDE", "그랑데": "GRANDE", "INFINITE": "INFINITE", "인피니트": "INFINITE",
        "KIMCHIPLUS": "KIMCHI PLUS", "김치플러스": "KIMCHI PLUS", "DIMCHAE": "DIMCHAE", "딤채": "DIMCHAE",
    ]

    /// 전기 정격처럼 모델명과 닮은 낱말(220V60HZ, 1500W 등)
    static let ratingUnits = ["KWH", "KW", "HZ", "MM", "CM", "KG", "V", "W", "L", "A"]

    /// 부품 번호 앞에 붙는 표기. 그 뒤 낱말은 제품 모델명이 아니다(실측: 오븐 안쪽 주의 스티커 "P/No. 3850W1W117L")
    static let partNumberPrefixes: Set<String> = ["P/NO", "PNO", "P/N", "PN", "PART", "PARTNO", "부품번호"]
    /// 로고 그림이 글자로 읽히는 앞 글자(실측: LG 얼굴 로고 → "OLG")
    static let logoGlyphs: Set<Character> = ["O", "0", "©", "®", "@", "Q", "("]

    /// 인식한 한 줄에서 제품 글자만 골라낸다. 나머지 글자는 돌려주지 않는다(버린다).
    public static func classify(_ line: String) -> [(kind: TextSighting.Kind, text: String)] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:()[]{}|·•\"'"))
        let tokens = line.components(separatedBy: separators).filter { !$0.isEmpty }
        var out: [(TextSighting.Kind, String)] = []
        var i = 0
        while i < tokens.count {
            // 부품 번호 표기와 그 뒤 낱말은 건너뛴다
            let head = normalized(tokens[i]).replacingOccurrences(of: ".", with: "")
            if partNumberPrefixes.contains(head) || (i + 1 < tokens.count && head == "PART"
                && normalized(tokens[i + 1]).hasPrefix("NO")) {
                i += head == "PART" ? 3 : 2
                continue
            }
            // 두 낱말짜리 이름(SK 매직, OBJET COLLECTION)
            if i + 1 < tokens.count {
                let pair = normalized(tokens[i] + tokens[i + 1])
                if let b = brands[pair] { out.append((.brand, b)); i += 2; continue }
                if let s = series[pair] { out.append((.series, s)); i += 2; continue }
            }
            let t = normalized(tokens[i])
            if let b = brands[t] ?? logoBrand(t) {
                out.append((.brand, b))
            } else if let s = series[t] {
                out.append((.series, s))
            } else if isModel(t) {
                out.append((.model, t))
            }
            i += 1
        }
        return out
    }

    /// 로고 그림이 앞 글자로 붙어 읽힌 브랜드("OLG" → LG)
    static func logoBrand(_ t: String) -> String? {
        guard t.count >= 3, let first = t.first, logoGlyphs.contains(first) else { return nil }
        return brands[String(t.dropFirst())]
    }

    static func normalized(_ s: String) -> String {
        s.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: ".-/_™®©"))
    }

    /// 모델명처럼 생겼는가: 6~20자, 영문 대문자·숫자·하이픈, 글자와 숫자가 각각 2개 이상, 정격 표기가 아님.
    /// 숫자 4개로 시작하면 부품·관리 번호(3850W1W117L 등)로 본다. 가전 모델명은 영문으로 시작한다
    static func isModel(_ t: String) -> Bool {
        guard (6...20).contains(t.count), !t.prefix(4).allSatisfy(\.isNumber) else { return false }
        var letters = 0, digits = 0
        for c in t.unicodeScalars {
            switch c {
            case "A"..."Z": letters += 1
            case "0"..."9": digits += 1
            case "-": continue
            default: return false
            }
        }
        guard letters >= 2, digits >= 2 else { return false }
        return !isRating(t.replacingOccurrences(of: "-", with: ""))
    }

    /// 숫자+단위가 이어진 정격 표기인가(220V60HZ, 1500W, 2400KWH)
    static func isRating(_ t: String) -> Bool {
        var rest = Substring(t)
        var parts = 0
        while !rest.isEmpty {
            let number = rest.prefix { $0.isNumber || $0 == "." }
            guard !number.isEmpty else { return false }
            rest = rest.dropFirst(number.count)
            guard let unit = ratingUnits.first(where: { rest.hasPrefix($0) }) else { return false }
            rest = rest.dropFirst(unit.count)
            parts += 1
        }
        return parts > 0
    }

    /// 글자가 놓인 가전: 상자를 `margin`만큼 넓혀 그 안에 있는 가전 중 상자 크기 대비 가장 가까운 것
    static func owner(of p: SIMD3<Float>, in appliances: [LayeredObject], margin: Float) -> Int? {
        var best: (Int, Float)?
        for (i, o) in appliances.enumerated() {
            let l = o.transform.inverse.transformPoint(p)
            let half = o.dimensions * 0.5 + margin
            guard abs(l.x) <= half.x, abs(l.y) <= half.y, abs(l.z) <= half.z else { continue }
            let score = simd_length(l / half)
            if best == nil || score < best!.1 { best = (i, score) }
        }
        return best?.0
    }

    /// 글자를 붙일 수 있는 물체: 가전, 그리고 빌트인 가전이 숨어 있을 수 있는 RoomPlan 수납장
    static func carriesText(_ o: LayeredObject) -> Bool {
        o.isAppliance || (o.source == .roomPlan && o.category == "storage")
    }

    /// 글자 주인: 가전 상자가 먼저(가전과 위 장 상자가 겹치는 일이 많다), 가전에 안 걸리면 수납장.
    /// 수납장 위에서는 브랜드·제품군만 받는다. 모델명처럼 생긴 글자는 공유기 라벨·일련번호일 수 있다.
    /// 수납장은 높이로는 여유를 두지 않는다: 하부장 위(조리대)의 밥솥, 상부장 아래의 전자레인지 글자는
    /// 장에 들어 있는 가전이 아니라 장 위·아래에 놓인 물건이다
    static func carrier(of s: TextSighting, in objects: [LayeredObject], margin: Float) -> LayeredObject? {
        let p = s.position
        let appliances = objects.filter(\.isAppliance)
        if let i = owner(of: p, in: appliances, margin: margin) { return appliances[i] }
        guard s.kind != .model else { return nil }
        let storage = objects.filter { o in
            guard carriesText(o), !o.isAppliance else { return false }
            return abs(o.transform.inverse.transformPoint(p).y) <= o.dimensions.y / 2
        }
        return owner(of: p, in: storage, margin: margin).map { storage[$0] }
    }

    /// 저장 전에 가전 위 글자와 수납장 위 브랜드·제품군 글자만 남긴다(공유기 비밀번호 같은 다른 글자가 남지 않게).
    /// 글자는 이미 브랜드·제품군 사전과 모델명 모양으로 거른 것뿐이다
    public static func keepOnAppliances(_ sightings: [TextSighting], objects: [LayeredObject],
                                        margin: Float = 0.15) -> [TextSighting] {
        sightings.filter { carrier(of: $0, in: objects, margin: margin) != nil }
    }

    /// 가전·수납장마다 읽은 글자를 모아 붙인다. 읽은 글자가 없으면 nil로 둔다
    public static func annotate(_ objects: [LayeredObject], sightings: [TextSighting],
                                margin: Float = 0.15) -> [LayeredObject] {
        var byOwner: [String: [TextSighting]] = [:]
        for s in sightings {
            guard let o = carrier(of: s, in: objects, margin: margin) else { continue }
            byOwner[o.id, default: []].append(s)
        }
        return objects.map { o in
            guard carriesText(o) else { return o }
            var u = o
            u.readText = byOwner[o.id].map(group)
            return u
        }
    }

    static func group(_ list: [TextSighting]) -> ReadText {
        func items(_ kind: TextSighting.Kind) -> [ReadText.Item] {
            var acc: [String: ReadText.Item] = [:]
            for s in list where s.kind == kind {
                var item = acc[s.text] ?? ReadText.Item(text: s.text, count: 0, confidence: 0)
                item.count += 1
                item.confidence = max(item.confidence, s.confidence)
                acc[s.text] = item
            }
            return acc.values.sorted { ($0.count, $0.confidence, $1.text) > ($1.count, $1.confidence, $0.text) }
        }
        return ReadText(brands: items(.brand), series: items(.series), models: items(.model))
    }
}

/// 카메라 영상(가로로 누운 센서 영상)과 Vision 결과 좌표 사이의 변환
nonisolated public enum TextGeometry {
    /// 글자를 똑바로 세우려면 센서 영상을 어떻게 돌려 보여야 하는지(CGImagePropertyOrientation과 같은 뜻)
    public enum Orientation: Sendable, Equatable {
        /// 그대로(가로, 센서 위 = 세상 위)
        case up
        /// 시계 방향으로 90° 돌려 본다(세로로 든 아이폰)
        case right
        /// 반시계 방향으로 90°
        case left
        /// 180°
        case down
    }

    /// 카메라 자세에서 세상 위쪽이 센서 영상의 어느 쪽인지로 정한다
    public static func orientation(cameraTransform t: simd_float4x4) -> Orientation {
        // 카메라 좌표(x 센서 오른쪽, y 센서 위)에서 본 세상 위쪽
        let up = SIMD2(t.columns.0.y, t.columns.1.y)
        if abs(up.y) >= abs(up.x) { return up.y >= 0 ? .up : .down }
        return up.x < 0 ? .right : .left
    }

    /// Vision 정규 좌표(돌려 세운 영상, 왼쪽 아래 원점) → 센서 영상 정규 좌표(왼쪽 위 원점)
    public static func sensorPoint(vision p: SIMD2<Float>, orientation: Orientation) -> SIMD2<Float> {
        switch orientation {
        case .up: SIMD2(p.x, 1 - p.y)
        case .right: SIMD2(1 - p.y, 1 - p.x)
        case .left: SIMD2(p.y, p.x)
        case .down: SIMD2(1 - p.x, p.y)
        }
    }

    /// 센서 영상 정규 좌표의 월드 위치. 깊이 맵에서 둘레 5×5 칸의 유효 깊이 중앙값을 쓴다.
    /// `depth(x, y)`는 유효하지 않으면 nil을 돌려준다.
    public static func worldPoint(sensor uv: SIMD2<Float>, depthSize: SIMD2<Int>, depth: (Int, Int) -> Float?,
                                  imageIntrinsics: simd_float3x3, imageSize: SIMD2<Float>,
                                  cameraToWorld: simd_float4x4, radius: Int = 2) -> SIMD3<Float>? {
        let w = depthSize.x, h = depthSize.y
        guard w > 0, h > 0, (0...1).contains(uv.x), (0...1).contains(uv.y) else { return nil }
        let cx = min(w - 1, Int(uv.x * Float(w))), cy = min(h - 1, Int(uv.y * Float(h)))
        var values: [Float] = []
        for y in max(0, cy - radius)...min(h - 1, cy + radius) {
            for x in max(0, cx - radius)...min(w - 1, cx + radius) {
                if let d = depth(x, y) { values.append(d) }
            }
        }
        guard values.count >= 3 else { return nil }
        values.sort()
        let d = values[values.count / 2]
        let size = SIMD2(Float(w), Float(h))
        let k = PinholeIntrinsics(matrix: imageIntrinsics).scaled(from: imageSize, to: size)
        return cameraToWorld.transformPoint(k.cameraPoint(pixel: uv * size, depth: d))
    }
}
