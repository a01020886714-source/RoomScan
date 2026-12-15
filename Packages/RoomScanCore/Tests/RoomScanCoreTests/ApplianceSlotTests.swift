import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 가전 설치 칸: 이미 잰 앞면·장 입구·자리 깊이에서 칸 크기와 값마다 확실한 정도를 모은다.
/// 실제 스캔 값을 본떴다(냉장고 92×178, 양옆·위 장이 15cm 안쪽 / 오븐 62×46, 둘레 장과 같은 면·틈 0).
@Suite("가전 설치 칸")
struct ApplianceSlotTests {
    typealias Face = ApplianceOpening.Face

    func front(_ w: Float, _ h: Float, bottom: Float) -> FrontMeasure {
        FrontMeasure(width: w, height: h, bottomAboveFloor: bottom, topAboveFloor: bottom + h,
                     center: .zero, plane: 0.4, method: .outline, pointCount: 5000)
    }

    func bay(_ d: Float, lidar: Bool) -> BayDepth {
        BayDepth(depth: d, minDepth: d, maxDepth: d, tiltDegrees: 0, frontFrom: .surround,
                 backFrom: lidar ? .lidarWall : .roomPlanWall, wallID: UUID(), wallNumber: 1,
                 frontPoints: 1000, wallPoints: lidar ? 500 : 0)
    }

    func opening(_ faces: [Face], width: Float?, height: Float?) -> ApplianceOpening {
        ApplianceOpening(faces: faces, width: width, height: height, protrusion: faces.map(\.setback).max())
    }

    @Test("냉장고: 양옆·위 장 끝이 보이고 벽도 보이면 모두 실측")
    func fridgeMeasured() throws {
        let op = opening([Face(side: .left, setback: 0.14, gap: 0.10, points: 4000),
                          Face(side: .right, setback: 0.16, gap: 0, points: 3000),
                          Face(side: .top, setback: 0.15, gap: 0.11, points: 3000)], width: 1.02, height: 1.89)
        let s = try #require(ApplianceSlot(front: front(0.92, 1.78, bottom: 0), opening: op, bay: bay(0.70, lidar: true)))
        // 오른쪽 틈 0이어도 냉장고가 16cm 튀어나와 장 끝은 냉장고 옆에서 보인다
        #expect(s.width == .init(value: 1.02, certainty: .measured))
        #expect(s.height == .init(value: 1.89, certainty: .measured))
        #expect(s.depth?.certainty == .measured)
        #expect(s.bottomAboveFloor == 0)
        #expect(!s.needsMeasure)
    }

    @Test("빌트인 오븐: 둘레 장과 같은 면·틈 0이면 칸 끝이 가려 이하")
    func ovenCovered() throws {
        let op = opening([Face(side: .left, setback: -0.019, gap: 0, points: 2000),
                          Face(side: .right, setback: -0.028, gap: 0.07, points: 300),
                          Face(side: .top, setback: 0.003, gap: 0, points: 5000),
                          Face(side: .bottom, setback: -0.001, gap: 0, points: 4000)], width: 0.69, height: 0.47)
        let s = try #require(ApplianceSlot(front: front(0.62, 0.47, bottom: 0.93), opening: op, bay: bay(0.61, lidar: false)))
        // 장이 오븐보다 2–3cm 나와 있어도 같은 면: 오른쪽 틈 7cm가 보여도 재단 끝은 오븐 테두리 뒤
        #expect(s.width.certainty == .atMost && s.width.reason?.contains("왼쪽·오른쪽") == true)
        #expect(abs(s.width.value - 0.69) < 1e-5)
        #expect(s.height.certainty == .atMost && s.height.reason?.contains("위·아래") == true)
        #expect(s.depth?.certainty == .estimated)
        #expect(abs((s.bottomAboveFloor ?? 0) - 0.93) < 1e-5)
        #expect(s.needsMeasure)
    }

    @Test("장 끝 경계가 흐리면(틈에 번진 점) 좁게 본 값과 넓게 본 값 사이 범위")
    func blurredEdge() throws {
        var right = Face(side: .right, setback: 0.18, gap: 0.16, points: 2000)
        right.narrowestGap = 0.03
        let op = opening([Face(side: .left, setback: 0.14, gap: 0.10, points: 4000), right,
                          Face(side: .top, setback: 0.16, gap: 0.12, points: 3000)], width: nil, height: nil)
        let s = try #require(ApplianceSlot(front: front(0.94, 1.78, bottom: 0), opening: op, bay: nil))
        #expect(s.width.certainty == .range && abs(s.width.value - 1.20) < 1e-5 && abs((s.width.low ?? 0) - 1.07) < 1e-5)
        #expect(s.width.reason?.contains("오른쪽") == true && s.width.reason?.contains("왼쪽") == false)
        #expect(s.height == .init(value: 1.90, certainty: .measured))
    }

    @Test("바닥에 서는 냉장고는 앞면 아래가 10cm 떠 보여도 칸 바닥은 바닥")
    func floorStanding() throws {
        let op = opening([Face(side: .top, setback: 0.15, gap: 0.13, points: 3000)], width: nil, height: nil)
        let f = front(0.92, 1.69, bottom: 0.10)
        let fridge = try #require(ApplianceSlot(front: f, opening: op, bay: nil, kind: "refrigerator"))
        #expect(fridge.height.certainty == .measured && abs(fridge.height.value - 1.92) < 1e-5 && fridge.bottomAboveFloor == 0)
        // 오븐은 떠 있을 수 있어 아래 장 끝을 찾아야 한다
        let oven = try #require(ApplianceSlot(front: f, opening: op, bay: nil, kind: "oven"))
        #expect(oven.height.certainty == .atLeast && oven.height.reason?.contains("아래") == true)
    }

    @Test("한쪽 장만 찾으면 가로는 적어도 앞면 + 찾은 쪽 틈, 위 장이 없으면 높이는 적어도 가전 위까지")
    func partial() throws {
        let op = opening([Face(side: .left, setback: 0.11, gap: 0.05, points: 3000)], width: nil, height: nil)
        let s = try #require(ApplianceSlot(front: front(0.92, 1.80, bottom: 0), opening: op, bay: nil))
        #expect(abs(s.width.value - 0.97) < 1e-5 && s.width.certainty == .atLeast)
        #expect(s.width.reason?.contains("오른쪽 장 끝") == true)
        #expect(abs(s.height.value - 1.80) < 1e-5 && s.height.certainty == .atLeast)
        #expect(s.depth == nil && s.needsMeasure)
    }

    @Test("둘레 장을 하나도 못 찾으면 가전 앞면 크기 이상")
    func noSurround() throws {
        let s = try #require(ApplianceSlot(front: front(0.60, 0.85, bottom: 0), opening: nil, bay: nil))
        #expect(s.width == .init(value: 0.60, certainty: .atLeast, reason: s.width.reason))
        #expect(s.width.reason?.contains("왼쪽·오른쪽") == true)
        #expect(abs(s.height.value - 0.85) < 1e-5 && s.height.certainty == .atLeast)
        #expect(ApplianceSlot(front: nil, opening: nil, bay: nil) == nil)
    }

    @Test("하우스트윈 정보 파일: 칸을 싣고, 실측이 아닌 가로·높이는 모르는 값에 적는다")
    func sidecar() throws {
        func object(_ kind: String, _ f: FrontMeasure, _ op: ApplianceOpening?) -> LayeredObject {
            var t = matrix_identity_float4x4
            t.columns.3 = SIMD4(0, 1, 0.4, 1)
            var o = LayeredObject(id: "roomplan:\(UUID().uuidString)", source: .roomPlan, category: kind,
                                  layer: .fixed, reason: "", transform: t, dimensions: SIMD3(0.7, 0.6, 0.6), front: f)
            o.opening = op
            return o
        }
        let fridge = object("refrigerator", front(0.92, 1.78, bottom: 0),
                            opening([Face(side: .left, setback: 0.14, gap: 0.10, points: 4000),
                                     Face(side: .right, setback: 0.16, gap: 0.01, points: 3000),
                                     Face(side: .top, setback: 0.15, gap: 0.11, points: 3000)], width: 1.03, height: 1.89))
        let oven = object("oven", front(0.62, 0.46, bottom: 0.93),
                          opening([Face(side: .left, setback: 0.006, gap: 0, points: 600),
                                   Face(side: .top, setback: 0.007, gap: 0, points: 2000),
                                   Face(side: .bottom, setback: 0.001, gap: 0, points: 2000)], width: nil, height: 0.46))
        let s = HouseTwinSidecar.make(scan: .init(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), appVersion: "1"),
                                      objects: [fridge, oven], walls: [], floorHeight: 0, levels: nil,
                                      alignment: nil, hasPoints: true)
        #expect(s.appliances.map { $0.slot?.width.certainty } == [.measured, .atMost])
        #expect(s.appliances[1].slot?.height.certainty == .atMost)
        let unknown = s.unknowns.filter { $0.kind == .applianceOpening }
        #expect(unknown.map(\.target) == [oven.id])
        let message = try #require(unknown.first?.message)
        #expect(message.contains("가로 62cm 이하") && message.contains("오른쪽 장 끝은 못 찾음"))
        #expect(message.contains("높이 46cm 이하"))
        let json = String(decoding: try HouseTwinSidecar.encoder.encode(s), as: UTF8.self)
        #expect(json.contains("\"slot\"") && json.contains("\"atMost\""))
        #expect(try HouseTwinSidecar.decoder.decode(HouseTwinSidecar.self, from: Data(json.utf8)) == s)
    }

    @Test("실측 B311A866: RoomPlan이 수납장으로 잡아 장 칸이 된 냉장고 후보도 설치 칸을 재고 하우스트윈 파일 장 칸에 싣는다")
    func candidateSlot() throws {
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(0, 1, 0.3, 1)
        var part = LayeredObject(id: "cabinet:1-1", source: .cabinet, category: "storage", layer: .review,
                                 reason: "장 앞면 칸", transform: t, dimensions: SIMD3(1.22, 2.0, 0.6),
                                 front: front(0.99, 1.99, bottom: 0))
        part.cabinet = CabinetInfo(run: 1, index: 1, runWidth: 1.22, depth: nil, parts: [], counterHeight: nil, gaps: [])
        // 짐작 없는 장 칸은 설치 칸을 재지 않는다
        #expect(part.slotKind == nil && part.slot == nil)
        part.applianceHint = ApplianceHint(reasons: [.detector], strength: .medium, texts: [], guess: "refrigerator", front: nil)
        var top = Face(side: .top, setback: 0.196, gap: 0.11, points: 900)
        top.narrowestGap = 0
        part.opening = opening([top], width: nil, height: 2.10)
        #expect(part.slotKind == "refrigerator")
        let slot = try #require(part.slot)
        #expect(slot.width.certainty == .atLeast && abs(slot.width.value - 0.99) < 1e-5)
        #expect(slot.height.certainty == .range && slot.depth == nil && slot.needsMeasure)
        // 사용자가 다른 종류를 고르면 짐작은 쓰지 않는다
        var chosen = part
        chosen.userCategory = "waterPurifier"
        #expect(chosen.slotKind == nil)

        let s = HouseTwinSidecar.make(scan: .init(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), appVersion: "1"),
                                      objects: [part], walls: [], floorHeight: 0, levels: nil,
                                      alignment: nil, hasPoints: true)
        #expect(s.appliances.isEmpty)
        #expect(s.cabinets.first?.slot == slot && s.cabinets.first?.guess == "refrigerator")
        let message = try #require(s.unknowns.first { $0.kind == .applianceOpening && $0.target == part.id }?.message)
        #expect(message.hasPrefix("냉장고 후보") && message.contains("가로 99cm 이상"))
        let json = try HouseTwinSidecar.encoder.encode(s)
        #expect(try HouseTwinSidecar.decoder.decode(HouseTwinSidecar.self, from: json) == s)
    }
}
