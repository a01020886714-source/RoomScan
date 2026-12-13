import Foundation
import Testing
import simd
@testable import RoomScanCore

/// RoomPlan이 빌트인 오븐을 수납장(storage)으로 나눈 경우. 바닥 y = 0, 앞면은 상자 로컬 +z.
@Suite("수납장인데 가전일 수 있음")
struct ApplianceCandidateTests {
    let helper = ApplianceFrontTests()

    /// 키 큰 장(가로 62, 높이 210) 안에 검은 오븐 문 60×46(바닥에서 85–131cm)
    func tallCabinetWithOven(darkDoor: Bool = true) -> (LayeredObject, [ScanPoint]) {
        let cabinet = helper.object("storage", center: SIMD3(1, 1.05, 0.5), size: SIMD3(0.62, 2.1, 0.6))
        let door = (x: Float(-0.30)...Float(0.30), y: Float(-0.20)...Float(0.26))
        let pts = helper.face(of: cabinet, plane: 0.30, x: -1.0...1.0, y: -1.04...1.04) { x, y in
            darkDoor && door.x.contains(x) && door.y.contains(y) ? 40 : 200
        }
        return (cabinet, pts)
    }

    func sighting(_ text: String, _ kind: TextSighting.Kind, on o: LayeredObject, at l: SIMD3<Float>) -> TextSighting {
        let p = o.transform * SIMD4(l, 1)
        return TextSighting(text: text, kind: kind, confidence: 0.9, position: SIMD3(p.x, p.y, p.z), time: 0)
    }

    @Test("LG 글자 + 검은 문: 가전 후보(높음), 오븐으로 짐작, 문 크기를 잰다")
    func builtInOvenAsStorage() throws {
        let (cabinet, pts) = tallCabinetWithOven()
        let text = [sighting("LG", .brand, on: cabinet, at: SIMD3(0, 0.29, 0.30)),
                    sighting("LG", .brand, on: cabinet, at: SIMD3(0.01, 0.29, 0.30)),
                    sighting("DIOS", .series, on: cabinet, at: SIMD3(0.1, 0.29, 0.30))]
        let out = ApplianceCandidate.annotate([cabinet], sightings: text, points: pts, floorHeight: 0)
        let h = try #require(out[0].applianceHint)
        #expect(h.strength == .high)
        #expect(h.reasons == [.brandText, .seriesText, .darkFront])
        #expect(h.texts == ["LG", "DIOS"])
        #expect(h.guess == "oven")
        let f = try #require(h.front)
        // 오븐으로 잡힌 상자로 바로 잰 값과 같아야 한다(창을 옮겨 재도 치우침이 없게)
        var oven = cabinet
        oven.category = "oven"
        oven.transform.columns.3 = cabinet.transform * SIMD4(0, 0.03, 0, 1)
        oven.dimensions = SIMD3(0.5, 0.4, 0.6)
        let direct = try #require(ApplianceFront.measure(oven, points: pts, floorHeight: 0))
        #expect(abs(f.width - direct.width) <= 0.01 && abs(f.height - direct.height) <= 0.01, "\(f) vs \(direct)")
        #expect(abs(f.width - 0.60) <= 0.045)
        #expect(abs(f.height - 0.46) <= 0.03)
        #expect(abs((f.bottomAboveFloor ?? 0) - 0.85) <= 0.03)
        #expect(abs(f.center.y - direct.center.y - 0.03) <= 0.01, "수납장 상자 로컬 좌표로 되돌림")
        #expect(out[0].category == "storage")
        #expect(out[0].readText == nil, "글자 묶음은 ProductText가 붙인다")
    }

    @Test("LG 글자만, 앞면은 장과 같은 색: 가전 후보(보통)")
    func textOnly() throws {
        let (cabinet, pts) = tallCabinetWithOven(darkDoor: false)
        let text = [sighting("LG", .brand, on: cabinet, at: SIMD3(0, 0.29, 0.30))]
        #expect(ApplianceCandidate.annotate([cabinet], sightings: [], points: pts, floorHeight: 0)[0].applianceHint == nil)
        let h = try #require(ApplianceCandidate.annotate([cabinet], sightings: text, points: pts, floorHeight: 0)[0].applianceHint)
        #expect(h.strength == .medium)
        #expect(h.front == nil)
        #expect(h.reasons == [.brandText])
    }

    @Test("글자 없이 빌트인 크기(60×46) 검은 문: 가전 후보(낮음), 오븐으로 짐작")
    func darkWithoutText() throws {
        let (cabinet, pts) = tallCabinetWithOven()
        let h = try #require(ApplianceCandidate.annotate([cabinet], sightings: [], points: pts, floorHeight: 0)[0].applianceHint)
        #expect(h.strength == .low)
        #expect(h.reasons == [.darkFront, .builtInSize])
        #expect(h.texts.isEmpty)
        #expect(h.guess == "oven")
        #expect(abs((h.front?.bottomAboveFloor ?? 0) - 0.85) <= 0.03)
        let message = HouseTwinSidecar.candidateMessage(cabinet, h)
        #expect(message.hasPrefix("수납장(RoomPlan 분류)가 가전일 수 있음: 어두운 앞면"), "\(message)")
        #expect(message.contains("글자는 못 읽음") && message.contains("오븐"))
    }

    @Test("글자 없이 어두운 면이 빌트인 크기가 아니면(장 문·거울 반사 40cm) 후보로 보지 않는다")
    func darkDoorNotBuiltIn() {
        let cabinet = helper.object("storage", center: SIMD3(1, 1.05, 0.5), size: SIMD3(1.2, 2.1, 0.6))
        let pts = helper.face(of: cabinet, plane: 0.30, x: -1.0...1.0, y: -1.04...1.04) { x, y in
            (-0.2...0.2).contains(x) && (0.2...0.55).contains(y) ? 40 : 200
        }
        #expect(ApplianceCandidate.annotate([cabinet], sightings: [], points: pts, floorHeight: 0)[0].applianceHint == nil)
    }

    @Test("글자 없이 바닥에 붙은 60×82 검은 문: 식기세척기로 짐작")
    func dishwasherWithoutText() throws {
        let cabinet = helper.object("storage", center: SIMD3(1, 0.45, 0.5), size: SIMD3(1.8, 0.9, 0.6))
        let pts = helper.face(of: cabinet, plane: 0.30, x: -1.2...1.2, y: -0.45...0.6) { x, y in
            (-0.3...0.3).contains(x) && (-0.36...0.46).contains(y) ? 40 : 200
        }
        let h = try #require(ApplianceCandidate.annotate([cabinet], sightings: [], points: pts, floorHeight: 0)[0].applianceHint)
        #expect(h.strength == .low && h.guess == "dishwasher")
    }

    @Test("수납장 위 모델명은 버리고 후보로도 보지 않는다(공유기 라벨일 수 있다)")
    func modelOnly() {
        let (cabinet, pts) = tallCabinetWithOven(darkDoor: false)
        let text = [sighting("LSB7B04", .model, on: cabinet, at: SIMD3(0, 0.29, 0.30))]
        #expect(ApplianceCandidate.annotate([cabinet], sightings: text, points: pts, floorHeight: 0)[0].applianceHint == nil)
        #expect(ProductText.keepOnAppliances(text, objects: [cabinet]).isEmpty)
    }

    @Test("가전 상자와 수납장이 겹치면 글자는 가전 것: 수납장은 후보가 아니다")
    func applianceWins() {
        let (cabinet, pts) = tallCabinetWithOven()
        let oven = helper.object("oven", center: SIMD3(1, 1.08, 0.5), size: SIMD3(0.6, 0.5, 0.55))
        let text = [sighting("LG", .brand, on: cabinet, at: SIMD3(0, 0.0, 0.30))]
        let out = ApplianceCandidate.annotate(ProductText.annotate([cabinet, oven], sightings: text),
                                              sightings: text, points: pts, floorHeight: 0)
        #expect(out[0].applianceHint == nil)
        #expect(out[0].readText == nil)
        #expect(out[1].readText?.brands.first?.text == "LG")
    }

    @Test("수납장 위 글자도 저장하고 붙인다(다른 물체 위 글자는 버린다)")
    func keepOnStorage() {
        let (cabinet, _) = tallCabinetWithOven()
        let table = helper.object("table", center: SIMD3(4, 0.4, 3), size: SIMD3(1, 0.8, 1))
        let text = [sighting("LG", .brand, on: cabinet, at: SIMD3(0, 0.29, 0.30)),
                    sighting("LG", .brand, on: table, at: SIMD3(0, 0.4, 0))]
        let kept = ProductText.keepOnAppliances(text, objects: [cabinet, table])
        #expect(kept.count == 1)
        let out = ProductText.annotate([cabinet, table], sightings: kept)
        #expect(out[0].readText?.brands.first?.text == "LG")
        #expect(out[1].readText == nil)
    }

    @Test("조리대 위 밥솥(하부장 윗면보다 위)의 글자는 수납장 것이 아니다")
    func riceCookerOnCounter() {
        // 하부장 가로 120 · 높이 88, 밥솥 글자는 바닥에서 100cm(장 윗면 12cm 위, 상자 여유 15cm 안)
        let base = helper.object("storage", center: SIMD3(1, 0.44, 0.5), size: SIMD3(1.2, 0.88, 0.6))
        let text = [sighting("CUCKOO", .brand, on: base, at: SIMD3(0, 0.56, 0.1)),
                    sighting("LG", .brand, on: base, at: SIMD3(0.3, 0.56, 0.1))]
        #expect(ProductText.keepOnAppliances(text, objects: [base]).isEmpty)
        #expect(ApplianceCandidate.annotate([base], sightings: text, points: [], floorHeight: 0)[0].applianceHint == nil)
    }

    @Test("밥솥장 안 쿠쿠 글자: 글자는 남기지만 빌트인 가전 근거로는 쓰지 않는다")
    func riceCookerInCabinet() {
        let (cabinet, _) = tallCabinetWithOven(darkDoor: false)
        let text = [sighting("CUCKOO", .brand, on: cabinet, at: SIMD3(0, 0.29, 0.30))]
        #expect(ProductText.keepOnAppliances(text, objects: [cabinet]).count == 1)
        let out = ApplianceCandidate.annotate(ProductText.annotate([cabinet], sightings: text), sightings: text,
                                              points: [], floorHeight: 0)
        #expect(out[0].readText?.brands.first?.text == "CUCKOO")
        #expect(out[0].applianceHint == nil)
    }

    @Test("하우스트윈 파일: 후보는 unknowns에 알리고 appliances에는 넣지 않는다")
    func sidecar() throws {
        let (cabinet, pts) = tallCabinetWithOven()
        let text = [sighting("LG", .brand, on: cabinet, at: SIMD3(0, 0.29, 0.30))]
        let objects = ApplianceCandidate.annotate([cabinet], sightings: text, points: pts, floorHeight: 0)
        let scan = HouseTwinSidecar.Scan(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), appVersion: "1")
        let s = HouseTwinSidecar.make(scan: scan, objects: objects, walls: [], floorHeight: 0, levels: nil,
                                      alignment: nil, hasPoints: true)
        #expect(s.appliances.isEmpty)
        let u = try #require(s.unknowns.first { $0.kind == .applianceCandidate })
        #expect(u.target == cabinet.id)
        #expect(u.message.contains("LG") && u.message.contains("오븐"))

        let back = try JSONDecoder().decode(LayeredObject.self, from: JSONEncoder().encode(objects[0]))
        #expect(back == objects[0])
    }
}
