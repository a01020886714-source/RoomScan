import Foundation
import Testing
import simd
@testable import RoomScanCore

@Suite("기기 안 물체 탐지 → 물체 판단")
struct ObjectDetectionTests {
    let helper = ApplianceFrontTests()

    func lidar(_ n: Int, center: SIMD3<Float>, size: SIMD3<Float>, layer: ObjectLayer = .review,
               decidedBy: LayerDecision = .rule) -> LayeredObject {
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(center, 1)
        return LayeredObject(id: "lidar:\(n)", source: .lidar, category: "unclassified", layer: layer,
                             decidedBy: decidedBy, reason: "규칙으로 정하지 못함", transform: t, dimensions: size)
    }

    func seen(_ label: String, at p: SIMD3<Float>, conf: Float = 0.8) -> ObjectSighting {
        ObjectSighting(label: label, confidence: conf, position: p, time: 0)
    }

    @Test("표: 사람·동물은 집 물건 표에 없어 저장하지 않는다")
    func keepHousehold() {
        let s = [seen("person", at: .zero), seen("dog", at: .zero), seen("chair", at: .zero), seen("refrigerator", at: .zero)]
        #expect(ObjectDetection.keepHousehold(s).map(\.label) == ["chair", "refrigerator"])
    }

    @Test("확인 필요 덩어리: 여행가방으로 3번 보면 임시, 의자로 보면 고정(이유를 남김)")
    func reviewClusterGetsLayer() {
        let bag = lidar(1, center: SIMD3(0, 0.3, 0), size: SIMD3(0.5, 0.6, 0.3))
        let chair = lidar(2, center: SIMD3(3, 0.4, 0), size: SIMD3(0.5, 0.8, 0.5))
        let s = [seen("suitcase", at: SIMD3(0, 0.3, 0)), seen("suitcase", at: SIMD3(0.05, 0.35, 0)),
                 seen("suitcase", at: SIMD3(0, 0.25, 0)), seen("chair", at: SIMD3(3, 0.4, 0)), seen("chair", at: SIMD3(3, 0.5, 0))]
        let out = ObjectDetection.annotate([bag, chair], sightings: s)
        #expect(out[0].layer == .temporary && out[0].detected?.count == 3)
        #expect(out[0].reason.contains("여행가방 3회"))
        #expect(out[1].layer == .fixed && out[1].detected?.koreanName == "의자")
    }

    @Test("한 번만 봤거나 이름이 엇갈리면 층을 바꾸지 않는다")
    func weakEvidenceKeepsReview() {
        let a = lidar(1, center: .zero, size: SIMD3(0.5, 0.5, 0.5))
        let b = lidar(2, center: SIMD3(3, 0, 0), size: SIMD3(0.5, 0.5, 0.5))
        let s = [seen("suitcase", at: .zero),
                 seen("chair", at: SIMD3(3, 0, 0)), seen("chair", at: SIMD3(3, 0, 0)),
                 seen("suitcase", at: SIMD3(3, 0, 0)), seen("sofa", at: SIMD3(3, 0, 0))]
        let out = ObjectDetection.annotate([a, b], sightings: s)
        #expect(out[0].layer == .review && out[0].detected?.count == 1)
        #expect(out[1].layer == .review, "의자 2/4 = 50% < 60%")
    }

    @Test("사용자가 고른 층과 RoomPlan 물체 층은 바꾸지 않는다(근거만 붙임)")
    func neverOverrides() {
        let user = lidar(1, center: .zero, size: SIMD3(0.5, 0.5, 0.5), layer: .fixed, decidedBy: .user)
        let table = helper.object("table", center: SIMD3(3, 0.4, 0), size: SIMD3(1.2, 0.75, 0.8))
        let s = [seen("suitcase", at: .zero), seen("suitcase", at: .zero),
                 seen("diningtable", at: SIMD3(3, 0.4, 0)), seen("diningtable", at: SIMD3(3, 0.45, 0))]
        let out = ObjectDetection.annotate([user, table], sightings: s)
        #expect(out[0].layer == .fixed && out[0].detected?.label == "suitcase")
        #expect(out[1].layer == table.layer && out[1].category == "table" && out[1].detected?.koreanName == "식탁·테이블")
    }

    @Test("실측 C360B6A7: 빌트인 오븐 15cm 아래 수납장에 떨어진 오븐 탐지는 오븐 상자로 간다(수납장을 가전 후보로 잘못 보지 않게)")
    func sameKindBoxWins() {
        // 오븐 상자(바닥 위 0.85–1.37m)와 바로 아래 수납장(0–0.85m)
        let oven = helper.object("oven", center: SIMD3(0, 1.11, 0), size: SIMD3(0.63, 0.52, 0.6))
        let below = helper.object("storage", center: SIMD3(0, 0.425, 0), size: SIMD3(0.7, 0.85, 0.63))
        let s = (0..<6).map { _ in seen("oven", at: SIMD3(0, 0.69, 0.28)) } + [seen("oven", at: SIMD3(0, 1.1, 0.3))]
        let out = ObjectEvidence.annotate([oven, below], text: [], detections: s, points: [], floorHeight: 0)
        #expect(out[0].detected?.count == 7)
        #expect(out[1].detected == nil && out[1].applianceHint == nil)
    }

    @Test("덩어리 크기가 그 물건일 수 없으면 층을 바꾸지 않는다(컵 놓인 2.6m 덩어리, 냉장고 옆 24cm 틈)")
    func sizeMustFit() {
        let shelf = lidar(1, center: SIMD3(0, 1.2, 0), size: SIMD3(2.59, 0.56, 1.17))
        let slit = lidar(2, center: SIMD3(3, 1.0, 0), size: SIMD3(0.24, 2.12, 0.44))
        let s = (0..<4).map { _ in seen("cup", at: SIMD3(0, 1.2, 0)) } + (0..<3).map { _ in seen("refrigerator", at: SIMD3(3, 1.0, 0)) }
        let out = ObjectDetection.annotate([shelf, slit], sightings: s)
        #expect(out[0].layer == .review && out[0].detected?.label == "cup")
        #expect(out[1].layer == .review && out[1].detected?.label == "refrigerator")
    }

    @Test("수납장을 탐지기가 오븐으로 여러 번 보면 가전 후보(글자 없어도 보통, 어두운 앞면까지 있으면 높음)")
    func detectorMakesCandidate() throws {
        let (cabinet, pts) = ApplianceCandidateTests().tallCabinetWithOven()
        let p = cabinet.transform * SIMD4(0, 0.03, 0.30, 1)
        let s = [seen("oven", at: SIMD3(p.x, p.y, p.z)), seen("oven", at: SIMD3(p.x, p.y, p.z))]
        let out = ObjectEvidence.annotate([cabinet], text: [], detections: s, points: pts, floorHeight: 0)
        let h = try #require(out[0].applianceHint)
        #expect(h.reasons == [.detector, .darkFront] && h.strength == .high && h.guess == "oven")
        let noPoints = ObjectEvidence.annotate([cabinet], text: [], detections: s, points: [], floorHeight: 0)
        #expect(noPoints[0].applianceHint?.strength == .medium)
        let message = HouseTwinSidecar.candidateMessage(out[0], h)
        #expect(message.contains("물체 인식 오븐 2회"))
    }

    @Test("실측 B311A866: 장 앞면으로 나눈 칸을 냉장고로 여러 번 보면 가전 후보. 크기가 안 맞거나 들어간 공간이면 아님")
    func cabinetPartBecomesCandidate() throws {
        func part(_ id: String, category: String = "storage", size: SIMD3<Float>) -> LayeredObject {
            var t = matrix_identity_float4x4
            t.columns.3 = SIMD4(0, size.y / 2, 0, 1)
            return LayeredObject(id: id, source: .cabinet, category: category, layer: .review,
                                 reason: "장 앞면 칸", transform: t, dimensions: size)
        }
        let fridge = Array(repeating: seen("refrigerator", at: SIMD3(0, 1.0, 0.31)), count: 3)
        let tall = ObjectEvidence.annotate([part("cabinet:1-1", size: SIMD3(1.22, 2.0, 0.6))],
                                           text: [], detections: fridge, points: [], floorHeight: 0)
        let h = try #require(tall[0].applianceHint)
        #expect(h.reasons == [.detector] && h.strength == .medium && h.guess == "refrigerator")
        // 냉장고라기엔 낮은 칸(서랍장)
        let low = ObjectEvidence.annotate([part("cabinet:1-2", size: SIMD3(1.2, 0.8, 0.6))],
                                          text: [], detections: fridge.map { var s = $0; s.position.y = 0.4; return s },
                                          points: [], floorHeight: 0)
        #expect(low[0].applianceHint == nil)
        let space = ObjectEvidence.annotate([part("cabinet:1-3", category: LayeredObject.spaceCategory, size: SIMD3(0.6, 1.5, 0.5))],
                                            text: [], detections: fridge.map { var s = $0; s.position.y = 0.75; return s },
                                            points: [], floorHeight: 0)
        #expect(space[0].applianceHint == nil)
    }

    @Test("저장·읽기: detections.json이 스캔과 같이 남고 다시 읽힌다")
    func storeRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "det-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScanStore(root: root)
        let s = [ObjectSighting(label: "chair", confidence: 0.7, position: SIMD3(1, 2, 3), size: SIMD2(0.5, 0.8), time: 1.5)]
        let meta = ScanMetadata(name: "t", deviceModel: "t", outcome: .complete, pointCount: 0, voxelSize: 0.02,
                                structure: StructureSummary([]), clusters: [])
        let saved = try store.save(ScanPackageContents(metadata: meta, points: [], structure: [], detections: s))
        #expect(try store.load(id: saved.id).detections == s)
    }
}
