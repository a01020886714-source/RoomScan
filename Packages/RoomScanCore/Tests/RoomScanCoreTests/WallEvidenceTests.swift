import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 합성 방(4×3×2.5m): 벽 0 = z −1.5(4m), 1 = z +1.5(4m), 2 = x −2(3m), 3 = x +2(3m)
@Suite("벽 근거 (실제 벽면 위치·본 구간)")
struct WallEvidenceTests {
    let structure = SyntheticRoom.structure()
    var walls: [StructurePrimitive] { structure.filter { $0.kind == .wall } }

    func evidence(_ points: [ScanPoint]) -> [UUID: WallEvidence] {
        Dictionary(uniqueKeysWithValues: WallEvidenceAnalysis.analyze(points: points, structure: structure).map { ($0.id, $0) })
    }

    @Test("맞는 방: 벽면은 RoomPlan 벽 위, 모든 벽을 다 봤다")
    func aligned() throws {
        let ev = evidence(SyntheticRoom.points())
        #expect(ev.count == 4)
        for w in ev.values {
            #expect(abs(try #require(w.offset)) < 0.01)
            #expect(w.seenRatio > 0.95)
        }
        #expect(ev.values.sorted { $0.number < $1.number }.map(\.length) == [4, 4, 3, 3])
    }

    @Test("점이 방 안쪽으로 밀리면 +, 바깥으로 밀리면 −")
    func offsetSign() throws {
        let ev = evidence(SyntheticRoom.points(offset: SIMD3(0.1, 0, 0)))
        // x −2 벽은 점이 +x(방 안쪽)로, x +2 벽은 +x(방 바깥)로 갔다
        #expect(abs(try #require(ev[walls[2].id]?.offset) - 0.1) < 0.01)
        #expect(abs(try #require(ev[walls[3].id]?.offset) + 0.1) < 0.01)
        #expect(abs(try #require(ev[walls[0].id]?.offset)) < 0.01)
    }

    @Test("벽 앞에 빽빽한 장 앞면이 있어도 그 뒤 벽면을 벽으로 본다 (예전 판정은 거짓 '어긋남')")
    func clutterInFront() throws {
        var pts = SyntheticRoom.points()
        // 벽 0(z −1.5) 앞 20cm에 2×2m 장 앞면, 벽보다 점이 더 많다
        for x in stride(from: Float(-1.0), through: 1.0, by: 0.025) {
            for y in stride(from: Float(0.2), through: 2.2, by: 0.025) {
                pts.append(ScanPoint(position: SIMD3(x, y, -1.3), color: SIMD3(90, 90, 90)))
            }
        }
        let ev = evidence(pts)
        #expect(abs(try #require(ev[walls[0].id]?.offset)) < 0.01)
        let report = StructureAnalysis.alignment(points: pts, structure: structure)
        #expect(report.verdict == .aligned)
        #expect((report.surfaceOffset ?? 1) < 0.01)
    }

    @Test("통째로 어긋나면 '어긋남'")
    func misaligned() {
        let report = StructureAnalysis.alignment(points: SyntheticRoom.points(offset: SIMD3(0.1, 0, 0.1)), structure: structure)
        #expect(report.verdict == .misaligned)
        #expect(abs((report.surfaceOffset ?? 0) - 0.1) < 0.01)
    }

    @Test("가려진 구간은 못 본 구간으로 남는다")
    func occluded() throws {
        // 벽 0의 x 0.5…1.7(벽 시작 −2에서 2.5…3.7m)을 지운다
        let pts = SyntheticRoom.points().filter { p in
            !(abs(p.position.z + 1.5) < 0.05 && p.position.x > 0.5 && p.position.x < 1.7)
        }
        let w = try #require(evidence(pts)[walls[0].id])
        let gaps = w.unseen.filter { $0.upperBound - $0.lowerBound > 0.3 }
        #expect(gaps.count == 1)
        let g = try #require(gaps.first)
        // 벽 시작이 어느 쪽 끝이든 1.2m 안팎 구간
        #expect(abs((g.upperBound - g.lowerBound) - 1.2) <= 0.15)
        #expect(abs(w.seenRatio - 0.7) < 0.05)
    }

    @Test("예전 metadata.json(벽면 위치 없음)도 읽힌다")
    func oldAlignmentDecodes() throws {
        let json = #"{"wallCount":4,"nearWallPoints":100,"inlierRatio":0.9,"medianDistance":0.01,"verdict":"aligned"}"#
        let r = try JSONDecoder().decode(AlignmentReport.self, from: Data(json.utf8))
        #expect(r.surfaceOffset == nil && r.verdict == .aligned)
    }
}

@Suite("하우스트윈 정보 파일")
struct HouseTwinSidecarTests {
    let scan = HouseTwinSidecar.Scan(id: UUID(), createdAt: Date(timeIntervalSince1970: 1_800_000_000), appVersion: "1.0")

    func object(_ category: String, layer: ObjectLayer = .fixed, front: FrontMeasure? = nil,
                source: ObjectSource = .roomPlan) -> LayeredObject {
        var t = simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0)))
        t.columns.3 = SIMD4(1, 1.1, 0.5, 1)
        return LayeredObject(id: source == .roomPlan ? "roomplan:\(UUID().uuidString)" : "lidar:1", source: source,
                             category: category, layer: layer, reason: "", transform: t,
                             dimensions: SIMD3(0.76, 0.55, 0.58), front: front)
    }

    func wall(seen: [ClosedRange<Float>], offset: Float? = 0.01, length: Float = 3) -> WallEvidence {
        WallEvidence(id: UUID(), number: 1, length: length, height: 2.4, start: .zero, end: SIMD3(length, 0, 0),
                     inward: SIMD3(0, 0, 1), offset: offset, surfacePoints: 1000, seen: seen)
    }

    @Test("기존 가전: 앞면 실측으로 scanned_mm, 깊이는 모름, 임시로 고르면 숨기기 원함")
    func appliance() throws {
        let front = FrontMeasure(width: 0.62, height: 0.46, bottomAboveFloor: 0.86, topAboveFloor: 1.32,
                                 center: SIMD2(0.11, -0.08), plane: 0.275, method: .contrast, pointCount: 4000)
        let s = HouseTwinSidecar.make(scan: scan, objects: [object("oven", layer: .temporary, front: front),
                                                            object("stove"), object("storage"),
                                                            object("refrigerator", source: .lidar)],
                                      walls: [], floorHeight: 0, levels: nil, alignment: nil, hasPoints: true)
        #expect(s.appliances.count == 2)
        let oven = try #require(s.appliances.first { $0.category == "oven" })
        #expect(oven.hideRequested && oven.inUSDZ && oven.sizeSource == .lidarFront)
        #expect(oven.scannedMM == .init(w: 620, h: 460, d: nil))
        #expect(abs(oven.yawDegrees - 90) < 0.01)
        // 앞면 가운데: 상자 로컬 (0.11, −0.08, 0.275)을 90° 돌려 (1, 1.1, 0.5)로 옮긴 곳
        let c = try #require(oven.front?.center)
        #expect(simd_distance(c, SIMD3(1 + 0.275, 1.1 - 0.08, 0.5 - 0.11)) < 0.001)
        let stove = try #require(s.appliances.first { $0.category == "stove" })
        // 쿡탑은 윗면이 보인다: 가로·깊이는 알고 높이를 모른다
        #expect(!stove.hideRequested && stove.sizeSource == .roomPlanBox && stove.scannedMM == .init(w: 760, h: nil, d: 580))
        #expect(s.unknowns.filter { $0.kind == .applianceDepth }.map(\.target) == [s.appliances[0].roomPlanID].map { "roomplan:\($0.uuidString)" })
        #expect(s.unknowns.filter { $0.kind == .applianceFront }.map(\.message).allSatisfy { $0.contains("윗면만") })
    }

    @Test("벽: 거의 못 봄 / 일부 못 봄 / 벽면이 RoomPlan과 크게 다름 / 짧은 벽은 조용히")
    func walls() {
        let walls = [wall(seen: [0...0.2]), wall(seen: [0...1, 1.8...3]), wall(seen: [0...3], offset: -0.12),
                     wall(seen: [], length: 0.3), wall(seen: [0...3])]
        let s = HouseTwinSidecar.make(scan: scan, objects: [], walls: walls, floorHeight: 0,
                                      levels: .init(floor: 0, ceiling: 2.4, floorFromPoints: true, ceilingFromPoints: true),
                                      alignment: nil, hasPoints: true)
        #expect(s.unknowns.map(\.kind) == [.wallUnseen, .wallPartlySeen, .wallOffset])
        #expect(s.unknowns[1].message.contains("0.8m") && s.unknowns[1].message.contains("1.0–1.8m"))
        #expect(s.unknowns[2].message.contains("12cm 바깥쪽"))
        #expect(s.ceilingAboveFloor == 2.4 && s.walls.count == 5)
    }

    @Test("LiDAR 점이 없으면 그렇다고만 적고 벽 판정은 하지 않는다")
    func noPoints() {
        let s = HouseTwinSidecar.make(scan: scan, objects: [], walls: [wall(seen: [])], floorHeight: nil,
                                      levels: nil, alignment: nil, hasPoints: false)
        #expect(s.unknowns.map(\.kind) == [.noPoints, .floor])
    }

    @Test("JSON: 하우스트윈 이름(scanned_mm), 본 구간은 [시작, 끝], 다시 읽으면 같다")
    func json() throws {
        let s = HouseTwinSidecar.make(scan: scan, objects: [object("refrigerator")], walls: [wall(seen: [0...1.5])],
                                      floorHeight: 0, levels: nil, alignment: nil, hasPoints: true)
        let data = try HouseTwinSidecar.encoder.encode(s)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"scanned_mm\"") && text.contains("\"format\" : \"roomscan.housetwin-sidecar\""))
        #expect(text.contains("\"d\" : null"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let seen = try #require(((root["walls"] as? [[String: Any]])?.first?["seen"]) as? [[Double]])
        #expect(seen == [[0, 1.5]])
        #expect(try HouseTwinSidecar.decoder.decode(HouseTwinSidecar.self, from: data) == s)
    }
}
