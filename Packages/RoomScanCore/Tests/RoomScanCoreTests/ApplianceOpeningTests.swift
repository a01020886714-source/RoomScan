import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 바닥 y = 0, 뒤 벽 z = 0(방 안쪽 +z). 냉장고 앞면 z = 0.80, 가로 92·높이 180cm, 가운데 x = 0.
/// 실제 집(2009년 LG 양문형)처럼 냉장고가 장보다 11cm 튀어나오고 양옆·위에 틈이 있다.
@Suite("가전 장 입구")
struct ApplianceOpeningTests {
    func fridge() -> LayeredObject {
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(0, 0.9, 0.4, 1)
        let front = FrontMeasure(width: 0.92, height: 1.80, bottomAboveFloor: 0, topAboveFloor: 1.80,
                                 center: SIMD2(0, 0), plane: 0.40, method: .outline, pointCount: 5000)
        return LayeredObject(id: "roomplan:\(UUID().uuidString)", source: .roomPlan, category: "refrigerator",
                             layer: .fixed, reason: "", transform: t, dimensions: SIMD3(0.92, 1.8, 0.8), front: front)
    }

    func plane(x: ClosedRange<Float>, y: ClosedRange<Float>, z: (Float, Float) -> Float) -> [ScanPoint] {
        var out: [ScanPoint] = []
        for px in stride(from: x.lowerBound, through: x.upperBound, by: 0.02) {
            for py in stride(from: y.lowerBound, through: y.upperBound, by: 0.02) {
                out.append(ScanPoint(position: SIMD3(px, py, z(px, py)), color: SIMD3(repeating: 200)))
            }
        }
        return out
    }

    /// 들쭉날쭉한 점(창·물건): 깊이가 한 면에 모이지 않는다
    func clutter(x: ClosedRange<Float>, y: ClosedRange<Float>, z: ClosedRange<Float>) -> [ScanPoint] {
        var seed: UInt32 = 12345
        func rand() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) / Float(1 << 24)
        }
        return (0..<3000).map { _ in
            ScanPoint(position: SIMD3(x.lowerBound + rand() * (x.upperBound - x.lowerBound),
                                      y.lowerBound + rand() * (y.upperBound - y.lowerBound),
                                      z.lowerBound + rand() * (z.upperBound - z.lowerBound)),
                      color: SIMD3(repeating: 60))
        }
    }

    var fridgeFront: [ScanPoint] { plane(x: -0.46...0.46, y: 0.02...1.80) { _, _ in 0.80 } }
    /// 틈 안쪽으로 보이는 냉장고 옆면·안쪽(장 앞면보다 깊다)
    var gapInside: [ScanPoint] {
        plane(x: -0.50...(-0.47), y: 0.1...1.7) { _, y in 0.3 + 0.2 * y / 1.7 }
            + plane(x: 0.47...0.50, y: 0.1...1.7) { _, y in 0.3 + 0.2 * y / 1.7 }
    }
    func sideCabinets(right: Bool = true) -> [ScanPoint] {
        plane(x: -1.0...(-0.51), y: 0.05...2.3) { _, _ in 0.69 }
            + (right ? plane(x: 0.51...0.9, y: 0.05...2.3) { _, _ in 0.69 } : [])
    }
    func upperCabinet(tilt: Float = 0) -> [ScanPoint] {
        plane(x: -0.51...0.51, y: 1.85...2.3) { x, _ in 0.64 + tan(tilt * .pi / 180) * x }
    }
    var floor: [ScanPoint] { plane(x: -1.0...0.9, y: 0...0) { _, _ in 0 }.flatMap { p in
        stride(from: Float(0.85), through: 1.4, by: 0.05).map { z in ScanPoint(position: SIMD3(p.position.x, 0, z), color: p.color) }
    } }

    func measure(_ points: [ScanPoint]) -> ApplianceOpening? {
        ApplianceOpening.measure(fridge(), points: points, floorHeight: 0)
    }

    @Test("장보다 튀어나온 냉장고: 튀어나온 길이, 양옆·위 틈, 장 입구 가로·높이")
    func protrudingFridge() throws {
        let o = try #require(measure(fridgeFront + gapInside + sideCabinets() + upperCabinet() + floor))
        let left = try #require(o.face(.left)), right = try #require(o.face(.right)), top = try #require(o.face(.top))
        #expect(abs(left.setback - 0.11) <= 0.01 && abs(right.setback - 0.11) <= 0.01)
        #expect(abs(left.gap - 0.05) <= 0.015 && abs(right.gap - 0.05) <= 0.015)
        #expect(abs(top.setback - 0.16) <= 0.01 && abs(top.gap - 0.05) <= 0.015)
        #expect(o.face(.bottom) == nil)
        #expect(abs((o.width ?? 0) - 1.02) <= 0.03)
        #expect(abs((o.height ?? 0) - 1.85) <= 0.02)
        #expect(abs((o.protrusion ?? 0) - 0.11) <= 0.01)
    }

    @Test("위 장이 냉장고와 5° 틀어져도 가운데에서 잰다")
    func tiltedUpperCabinet() throws {
        let o = try #require(measure(fridgeFront + sideCabinets() + upperCabinet(tilt: 5)))
        let top = try #require(o.face(.top))
        #expect(abs(top.setback - 0.16) <= 0.01)
    }

    @Test("한쪽이 창·물건처럼 들쭉날쭉하면 장으로 보지 않고 입구 가로를 말하지 않는다")
    func clutterSide() throws {
        let o = try #require(measure(fridgeFront + sideCabinets(right: false)
                                     + clutter(x: 0.47...0.80, y: 0.1...1.7, z: 0.35...0.65)))
        #expect(o.face(.left) != nil && o.face(.right) == nil)
        #expect(o.width == nil)
    }

    @Test("오른쪽이 아래는 수납장, 위는 거울·물건이면 수납장 높이만 장으로 쓴다(실제 부엌)")
    func lowerCabinetOnly() throws {
        // 오른쪽: 바닥~90cm 수납장(냉장고 앞면보다 17cm 안쪽, 틈 4cm), 그 위는 거울 반사·물건으로 들쭉날쭉
        let right = plane(x: 0.50...0.85, y: 0.05...0.9) { _, _ in 0.63 }
            + clutter(x: 0.47...0.85, y: 0.95...1.8, z: 0.30...0.62)
        let o = try #require(measure(fridgeFront + plane(x: -1.0...(-0.51), y: 0.05...2.3) { _, _ in 0.69 }
                                     + right + upperCabinet()))
        let r = try #require(o.face(.right))
        #expect(abs(r.setback - 0.17) <= 0.01 && abs(r.gap - 0.04) <= 0.015)
        let h = try #require(r.heightAboveFloor)
        #expect(h.lowerBound < 0.2 && h.upperBound > 0.75 && h.upperBound < 1.1)
        #expect(abs((o.face(.left)?.setback ?? 0) - 0.11) <= 0.01)
        #expect(abs((o.width ?? 0) - 1.01) <= 0.03)
        // 자리 깊이는 깊이가 다른 두 장을 섞지 않는다(점이 많은 왼쪽 키 큰 장: 80 − 11 = 69cm)
        var wall = matrix_identity_float4x4
        wall.columns.3 = SIMD4(0, 1.2, 0, 1)
        let structure = [StructurePrimitive(kind: .wall, category: "wall", transform: wall, dimensions: SIMD3(3, 2.4, 0))]
        let bay = try #require(ApplianceBay.annotate([fridge()], points: fridgeFront + plane(x: -1.0...(-0.51), y: 0.05...2.3) { _, _ in 0.69 }
                                                     + right + upperCabinet(), structure: structure, floorHeight: 0)[0].bay)
        #expect(abs(bay.depth - 0.69) <= 0.01)
    }

    @Test("빌트인처럼 장과 같은 면이면 튀어나온 길이 0, 틈 0")
    func flush() throws {
        let o = try #require(measure(plane(x: -1.0...0.9, y: 0.02...2.3) { _, _ in 0.80 }))
        #expect(abs(o.protrusion ?? 1) <= 0.01)
        #expect(o.faces.allSatisfy { $0.gap <= 0.01 })
    }

    @Test("둘레에 장이 없으면 nil, 자리 깊이는 장 앞면 기준")
    func bayUsesCabinetFace() throws {
        #expect(measure(fridgeFront) == nil)
        var wall = matrix_identity_float4x4
        wall.columns.3 = SIMD4(0, 1.2, 0, 1)
        let structure = [StructurePrimitive(kind: .wall, category: "wall", transform: wall, dimensions: SIMD3(3, 2.4, 0))]
        let o = ApplianceBay.annotate([fridge()], points: fridgeFront + sideCabinets() + upperCabinet(),
                                      structure: structure, floorHeight: 0)[0]
        let bay = try #require(o.bay)
        // 냉장고 앞면 80cm − 튀어나온 11cm = 장 앞면 69cm
        #expect(bay.frontFrom == .surround && abs(bay.depth - 0.69) <= 0.01)
        #expect(abs((o.opening?.protrusion ?? 0) - 0.11) <= 0.01)
    }

    @Test("하우스트윈 정보 파일: 장 입구, 못 찾은 쪽은 모르는 값")
    func sidecar() throws {
        let both = ApplianceBay.annotate([fridge()], points: fridgeFront + sideCabinets() + upperCabinet(),
                                         structure: [], floorHeight: 0)[0]
        let one = ApplianceBay.annotate([fridge()], points: fridgeFront + sideCabinets(right: false),
                                        structure: [], floorHeight: 0)[0]
        let s = HouseTwinSidecar.make(scan: .init(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), appVersion: "1"),
                                      objects: [both, one], walls: [], floorHeight: 0, levels: nil,
                                      alignment: nil, hasPoints: true)
        #expect(abs((s.appliances[0].opening?.width ?? 0) - 1.02) <= 0.03)
        let unknown = s.unknowns.filter { $0.kind == .applianceOpening }
        #expect(unknown.map(\.target) == [one.id])
        #expect(unknown.first?.message.contains("오른쪽 장 끝") == true)
        let json = String(decoding: try HouseTwinSidecar.encoder.encode(s), as: UTF8.self)
        #expect(json.contains("\"protrusion\""))
        #expect(try HouseTwinSidecar.decoder.decode(HouseTwinSidecar.self, from: Data(json.utf8)) == s)
    }
}
