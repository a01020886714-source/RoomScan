import Foundation
import Testing
import simd
@testable import RoomScanCore

@Suite("제품 글자 읽기")
struct ProductTextTests {
    func kinds(_ line: String) -> [String] {
        ProductText.classify(line).map { "\($0.kind.rawValue):\($0.text)" }
    }

    @Test("브랜드·제품군·모델명만 남기고 나머지 글자는 버린다")
    func classify() {
        #expect(kinds("LG DIOS 오브제컬렉션") == ["brand:LG", "series:DIOS", "series:OBJET"])
        #expect(kinds("모델명: M873GBB031 / 정격 220V60Hz 1500W") == ["model:M873GBB031"])
        #expect(kinds("삼성 BESPOKE RF85C9101AP") == ["brand:SAMSUNG", "series:BESPOKE", "model:RF85C9101AP"])
        #expect(kinds("SK 매직 오븐") == ["brand:SK MAGIC"])
        #expect(kinds("Model No. DUE6BGL1E.") == ["model:DUE6BGL1E"])
        // 사람 이름·주소·날짜·전화번호·일반 낱말은 남지 않는다
        #expect(kinds("홍길동 서울시 강남구 2026-12-11 010-1234-5678 Welcome HOME") == [])
        // 정격 표기·짧은 낱말은 모델명이 아니다
        #expect(kinds("220V60HZ 2400KWH A1B2 60Hz") == [])
    }

    @Test("실측 오븐 사진: LG 로고가 'OLG'로 읽혀도 LG, 주의 스티커 부품 번호는 모델명이 아니다")
    func realOvenPhotos() {
        #expect(kinds("OLG") == ["brand:LG"])
        #expect(kinds("©LG DIOS") == ["brand:LG", "series:DIOS"])
        #expect(kinds("P/No. 3850W1W117L") == [])
        #expect(kinds("P/N: ABC123456") == [])
        #expect(kinds("Part No. MEZ65432101") == [])
        #expect(kinds("3850W1W117L") == [])
        // 로고 글자처럼 보여도 브랜드가 아니면 남기지 않는다
        #expect(kinds("OLGA") == [])
        // 설치 업체 스티커(전화번호·업체 이름)는 모두 버린다
        #expect(kinds("설치관련 문의 부천 빌트인 Business Partner 032-325-1655 pantos") == [])
    }

    @Test("세로로 든 아이폰: 세상 위쪽이 센서 영상 왼쪽 → 시계 방향으로 돌려 본다")
    func orientation() {
        // 카메라 x(센서 오른쪽)가 세상 아래, y(센서 위)가 세상 왼쪽인 자세
        var t = matrix_identity_float4x4
        t.columns.0 = SIMD4(0, -1, 0, 0)
        t.columns.1 = SIMD4(-1, 0, 0, 0)
        t.columns.2 = SIMD4(0, 0, -1, 0)
        #expect(TextGeometry.orientation(cameraTransform: t) == .right)
        #expect(TextGeometry.orientation(cameraTransform: matrix_identity_float4x4) == .up)
    }

    @Test("세로 영상의 위쪽 가운데는 센서 영상의 왼쪽 가운데, 오른쪽 가운데는 센서 위 가운데")
    func sensorPoint() {
        let top = TextGeometry.sensorPoint(vision: SIMD2(0.5, 1), orientation: .right)
        #expect(top == SIMD2(0, 0.5))
        let right = TextGeometry.sensorPoint(vision: SIMD2(1, 0.5), orientation: .right)
        #expect(right == SIMD2(0.5, 0))
        #expect(simd_distance(TextGeometry.sensorPoint(vision: SIMD2(0.2, 0.9), orientation: .up), SIMD2(0.2, 0.1)) < 1e-6)
        // 네 방향 모두 가운데는 가운데
        for o in [TextGeometry.Orientation.up, .right, .left, .down] {
            #expect(TextGeometry.sensorPoint(vision: SIMD2(0.5, 0.5), orientation: o) == SIMD2(0.5, 0.5))
        }
    }

    @Test("글자 위치는 깊이 맵 중앙값으로 월드에 놓는다 (구멍 난 칸은 건너뜀)")
    func worldPoint() throws {
        // 1920×1440 영상, 깊이 256×192, 정면 2m 벽. 카메라는 (0, 1.5, 0)에서 -z를 본다
        let k = simd_float3x3(SIMD3(1400, 0, 0), SIMD3(0, 1400, 0), SIMD3(960, 720, 1))
        var cam = matrix_identity_float4x4
        cam.columns.3 = SIMD4(0, 1.5, 0, 1)
        let p = try #require(TextGeometry.worldPoint(
            sensor: SIMD2(0.5, 0.5), depthSize: SIMD2(256, 192),
            depth: { x, _ in x % 3 == 0 ? nil : 2.0 },
            imageIntrinsics: k, imageSize: SIMD2(1920, 1440), cameraToWorld: cam))
        #expect(simd_distance(p, SIMD3(0, 1.5, -2)) < 0.02)
        #expect(TextGeometry.worldPoint(sensor: SIMD2(0.5, 0.5), depthSize: SIMD2(256, 192), depth: { _, _ in nil },
                                        imageIntrinsics: k, imageSize: SIMD2(1920, 1440), cameraToWorld: cam) == nil)
    }

    func appliance(_ category: String, at c: SIMD3<Float>, source: ObjectSource = .roomPlan) -> LayeredObject {
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(c, 1)
        return LayeredObject(id: "roomplan:\(UUID().uuidString)", source: source, category: category, layer: .fixed,
                             reason: "", transform: t, dimensions: SIMD3(0.6, 0.6, 0.6))
    }

    func seen(_ text: String, _ kind: TextSighting.Kind, at p: SIMD3<Float>, conf: Float = 0.9) -> TextSighting {
        TextSighting(text: text, kind: kind, confidence: conf, position: p, time: 0)
    }

    @Test("가전 위 글자만 저장하고, 가전마다 모아 붙인다. 두 번 이상 읽은 모델명만 확실")
    func annotate() throws {
        let oven = appliance("oven", at: SIMD3(0, 1, 0))
        let dw = appliance("dishwasher", at: SIMD3(2, 0.4, 0))
        let shelf = appliance("storage", at: SIMD3(4, 1, 0))
        let all = [
            seen("LG", .brand, at: SIMD3(0, 1.2, 0.32)),
            seen("M873GBB031", .model, at: SIMD3(0.1, 0.8, 0.31)),
            seen("M873GBB031", .model, at: SIMD3(0.1, 0.8, 0.30), conf: 0.7),
            seen("M873GBB03I", .model, at: SIMD3(0.1, 0.8, 0.30), conf: 0.4),
            seen("DUE6BGL1E", .model, at: SIMD3(2, 0.5, 0.3)),
            seen("A1B2C3D4E5", .model, at: SIMD3(4, 1, 0.3)), // 수납장 위(공유기 라벨 등)
            seen("SAMSUNG", .brand, at: SIMD3(9, 1, 9)),       // 가전 밖
        ]
        let kept = ProductText.keepOnAppliances(all, objects: [oven, dw, shelf])
        #expect(kept.count == 5)
        let out = ProductText.annotate([oven, dw, shelf], sightings: kept)
        let o = try #require(out[0].readText)
        #expect(o.brands.map(\.text) == ["LG"])
        #expect(o.models.map(\.text) == ["M873GBB031", "M873GBB03I"])
        #expect(o.models[0].count == 2 && o.models[0].confidence == 0.9)
        #expect(o.confirmedModel == "M873GBB031")
        #expect(out[1].readText?.confirmedModel == nil && out[1].readText?.models.first?.text == "DUE6BGL1E")
        #expect(out[2].readText == nil)
    }

    @Test("글자가 두 가전 상자에 걸리면 상자 가운데에 더 가까운 쪽")
    func nearestOwner() {
        let upper = appliance("oven", at: SIMD3(0, 1.3, 0))
        let lower = appliance("oven", at: SIMD3(0, 0.75, 0))
        let out = ProductText.annotate([upper, lower], sightings: [seen("LG", .brand, at: SIMD3(0, 0.95, 0.3))])
        #expect(out[0].readText == nil && out[1].readText != nil)
    }

    func meta(_ name: String) -> ScanMetadata {
        ScanMetadata(name: name, outcome: .pointsOnly, pointCount: 0, voxelSize: 0.02, structure: StructureSummary([]))
    }

    @Test("text.json으로 저장되고 다시 읽힌다. 없으면 빈 목록")
    func store() throws {
        let fs = InMemoryFileSystem()
        let store = ScanStore(root: URL(fileURLWithPath: "/scans"), fileSystem: fs)
        let text = [seen("LG", .brand, at: SIMD3(0, 1, 0))]
        let a = try store.save(ScanPackageContents(metadata: meta("a"), points: [], structure: [],
                                                   textSightings: text))
        #expect(a.files.contains(ScanStore.textFile))
        #expect(try store.load(id: a.id).textSightings == text)
        let b = try store.save(ScanPackageContents(metadata: meta("b"), points: [], structure: []))
        #expect(!b.files.contains(ScanStore.textFile))
        #expect(try store.load(id: b.id).textSightings.isEmpty)
    }

    @Test("정보 파일: 읽은 글자를 넣고, 모델명이 확실하지 않으면 모르는 값으로")
    func sidecar() {
        var oven = appliance("oven", at: SIMD3(0, 1, 0))
        oven.readText = ReadText(brands: [.init(text: "LG", count: 3, confidence: 0.9)], series: [],
                                 models: [.init(text: "M873GBB031", count: 1, confidence: 0.8)])
        var fridge = appliance("refrigerator", at: SIMD3(2, 1, 0))
        fridge.readText = ReadText(brands: [], series: [], models: [.init(text: "W821GBB453", count: 4, confidence: 0.9)])
        let dw = appliance("dishwasher", at: SIMD3(4, 0.4, 0))
        let s = HouseTwinSidecar.make(scan: .init(id: UUID(), createdAt: Date(), appVersion: ""),
                                      objects: [oven, fridge, dw], walls: [], floorHeight: 0, levels: nil,
                                      alignment: nil, hasPoints: true)
        #expect(s.appliances[0].readText?.brands.first?.text == "LG")
        let models = s.unknowns.filter { $0.kind == .applianceModel }.map(\.message)
        #expect(models == ["오븐 (LG) 모델명: M873GBB031를 한 번만 읽어 확실하지 않습니다.",
                           "식기세척기 모델명: 스캔 중 읽지 못했습니다."])
    }
}
