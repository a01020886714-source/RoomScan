import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 바닥 y = 0. 가전 상자는 y축으로 돌린 RoomPlan 상자, 앞면은 상자 로컬 +z.
@Suite("가전 앞면 다시 재기")
struct ApplianceFrontTests {
    func object(_ category: String, center: SIMD3<Float>, size: SIMD3<Float>, yaw: Float = 0.6,
                layer: ObjectLayer = .fixed) -> LayeredObject {
        var t = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        t.columns.3 = SIMD4(center, 1)
        return LayeredObject(id: "roomplan:\(UUID().uuidString)", source: .roomPlan, category: category,
                             layer: layer, reason: "", transform: t, dimensions: size,
                             bottomAboveFloor: center.y - size.y / 2, topAboveFloor: center.y + size.y / 2)
    }

    /// 상자 로컬 앞면(z = plane) 위 격자 점. `color(x, y)`가 nil이면 점을 두지 않는다.
    func face(of o: LayeredObject, plane: Float, x: ClosedRange<Float>, y: ClosedRange<Float>,
              spacing: Float = 0.02, color: (Float, Float) -> UInt8?) -> [ScanPoint] {
        var out: [ScanPoint] = []
        for lx in stride(from: x.lowerBound, through: x.upperBound, by: spacing) {
            for ly in stride(from: y.lowerBound, through: y.upperBound, by: spacing) {
                guard let c = color(lx, ly) else { continue }
                let p = o.transform * SIMD4(lx, ly, plane, 1)
                out.append(ScanPoint(position: SIMD3(p.x, p.y, p.z), color: SIMD3(c, c, c)))
            }
        }
        return out
    }

    @Test("장에 묻힌 검은 오븐 문: 밝기 경계로 실제 문 크기를 잰다 (RoomPlan 상자는 넓게 잡힘)")
    func builtInOven() throws {
        // 실측과 비슷하게: 상자 76×55, 실제 문 60×46, 문은 상자 가운데에서 오른쪽으로 9cm, 아래로 10cm 비켜 있음
        let oven = object("oven", center: SIMD3(1, 1.165, 0.5), size: SIMD3(0.76, 0.55, 0.58))
        let door = (x: Float(-0.21)...Float(0.39), y: Float(-0.33)...Float(0.13))
        let pts = face(of: oven, plane: 0.29, x: -1.0...1.0, y: -1.1...1.1) { x, y in
            door.x.contains(x) && door.y.contains(y) ? 50 : 200
        }
        let f = try #require(ApplianceFront.measure(oven, points: pts, floorHeight: 0))
        #expect(f.method == .contrast)
        #expect(abs(f.width - 0.60) <= 0.025)
        #expect(abs(f.height - 0.46) <= 0.025)
        #expect(abs(f.center.x - 0.09) <= 0.02 && abs(f.center.y + 0.10) <= 0.02)
        #expect(abs((f.bottomAboveFloor ?? 0) - 0.835) <= 0.025)
        #expect(abs(f.plane - 0.29) <= 0.015)
    }

    @Test("홀로 선 냉장고: 점이 있는 범위로 잰다, 앞 바닥 점은 자른다")
    func freestandingFridge() throws {
        let fridge = object("refrigerator", center: SIMD3(-1, 0.9, 2), size: SIMD3(1.0, 1.8, 0.7))
        var pts = face(of: fridge, plane: 0.35, x: -0.45...0.45, y: -0.9...0.88) { _, _ in 180 }
        // 냉장고 앞 바닥 띠 (앞면 평면 근처 바닥)
        for lx in stride(from: Float(-0.7), through: 0.7, by: 0.02) {
            for lz in stride(from: Float(0.32), through: 0.38, by: 0.02) {
                let p = fridge.transform * SIMD4(lx, -0.9, lz, 1)
                pts.append(ScanPoint(position: SIMD3(p.x, p.y, p.z), color: SIMD3(120, 120, 120)))
            }
        }
        let f = try #require(ApplianceFront.measure(fridge, points: pts, floorHeight: 0))
        // 바닥 띠(회색)와 밝기가 달라 밝기 경계로 잴 수도 있다. 어느 쪽이든 크기는 같아야 한다
        #expect(abs(f.width - 0.90) <= 0.025)
        #expect(abs(f.height - 1.78) <= 0.025)
        #expect(abs(f.bottomAboveFloor ?? 1) <= 0.025)
    }

    @Test("옆에 듬성한 다른 면이 이어져도 촘촘한 앞면만 잰다")
    func sparseNeighbour() throws {
        let fridge = object("refrigerator", center: SIMD3(0, 0.9, 0), size: SIMD3(0.96, 1.8, 0.66), yaw: 0)
        let pts = face(of: fridge, plane: 0.3, x: -1.2...0.48, y: -0.9...0.88) { x, y in
            // 냉장고(-0.5…0.48)는 2cm마다, 왼쪽 옆판은 8cm마다만 점
            if x >= -0.5 { return 175 }
            let ix = Int(((x + 1.2) / 0.02).rounded()), iy = Int(((y + 0.9) / 0.02).rounded())
            return ix % 4 == 0 && iy % 4 == 0 ? 165 : nil
        }
        let f = try #require(ApplianceFront.measure(fridge, points: pts, floorHeight: 0))
        #expect(abs(f.width - 0.98) <= 0.03)
    }

    @Test("바닥과 색이 같은 홀로 선 냉장고는 윤곽으로 잰다")
    func outlineOnly() throws {
        let fridge = object("refrigerator", center: SIMD3(-1, 0.9, 2), size: SIMD3(1.0, 1.8, 0.7))
        let pts = face(of: fridge, plane: 0.35, x: -0.45...0.45, y: -0.9...0.88) { _, _ in 180 }
        let f = try #require(ApplianceFront.measure(fridge, points: pts, floorHeight: 0))
        #expect(f.method == .outline)
        #expect(abs(f.width - 0.90) <= 0.025)
        #expect(abs(f.height - 1.78) <= 0.025)
    }

    @Test("옆 장과 같은 면·같은 색으로 이어지면 경계를 모르므로 재지 않는다")
    func flushSameColour() {
        let dw = object("dishwasher", center: SIMD3(0, 0.41, 0), size: SIMD3(0.6, 0.82, 0.57))
        let pts = face(of: dw, plane: 0.285, x: -1.2...1.2, y: -0.41...0.5) { _, _ in 200 }
        #expect(ApplianceFront.measure(dw, points: pts, floorHeight: 0) == nil)
    }

    @Test("가전 앞면만 잰다: 수납장·레인지(쿡탑)는 그대로, 점이 없으면 그대로")
    func annotateOnlyAppliances() {
        let oven = object("oven", center: SIMD3(0, 1.2, 0), size: SIMD3(0.6, 0.6, 0.55), yaw: 0)
        let storage = object("storage", center: SIMD3(2, 0.45, 0), size: SIMD3(1, 0.9, 0.6), yaw: 0)
        let stove = object("stove", center: SIMD3(4, 0.92, 0), size: SIMD3(0.6, 0.05, 0.5), yaw: 0)
        let pts = face(of: oven, plane: 0.275, x: -0.8...0.8, y: -0.8...0.8) { x, y in
            abs(x) < 0.29 && abs(y) < 0.29 ? 40 : 210
        }
        let out = ApplianceFront.annotate([oven, storage, stove], points: pts, floorHeight: 0)
        #expect(out[0].front != nil)
        #expect(out[1].front == nil && out[2].front == nil)
        #expect(ApplianceFront.annotate([oven], points: [], floorHeight: 0)[0].front == nil)
        #expect(oven.isAppliance && stove.isAppliance && !storage.isAppliance)
    }

    @Test("앞면 측정값은 objects.json에 저장되고, 예전 파일(앞면 없음)도 읽힌다")
    func codable() throws {
        var oven = object("oven", center: SIMD3(0, 1.2, 0), size: SIMD3(0.6, 0.6, 0.55))
        oven.front = FrontMeasure(width: 0.6, height: 0.46, bottomAboveFloor: 0.86, topAboveFloor: 1.32,
                                  center: SIMD2(0.1, -0.08), plane: 0.27, method: .contrast, pointCount: 4000)
        let data = try JSONEncoder().encode(oven)
        #expect(try JSONDecoder().decode(LayeredObject.self, from: data) == oven)

        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "front")
        let old = try JSONDecoder().decode(LayeredObject.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.front == nil)
    }

    @Test("앞면이 RoomPlan 상자와 4.6° 틀어진 냉장고: 돌려 맞춰 끝까지 잰다(실측: 안 돌리면 91cm를 78cm로)")
    func yawedFridge() throws {
        let fridge = object("refrigerator", center: SIMD3(0, 0.9, 1), size: SIMD3(1.0, 1.8, 0.72))
        let k = tan(Float(4.6) * .pi / 180)
        var pts: [ScanPoint] = []
        for lx in stride(from: Float(-0.456), through: 0.456, by: 0.01) {
            for ly in stride(from: Float(-0.88), through: 0.88, by: 0.02) {
                let p = fridge.transform * SIMD4(lx, ly, 0.33 + k * lx, 1)
                pts.append(ScanPoint(position: SIMD3(p.x, p.y, p.z), color: SIMD3(repeating: 180)))
            }
        }
        let f = try #require(ApplianceFront.measure(fridge, points: pts, floorHeight: 0))
        #expect(abs(f.width - 0.912) <= 0.02)
        #expect(abs((f.yawDegrees ?? 0) - 4.6) <= 0.5)
    }

    @Test("장보다 14cm 튀어나온 냉장고: 아래가 어둡고 점이 듬성해도 윤곽으로 바닥까지 잰다(실측: 밝기로 146cm)")
    func proudFridgeWithLightGradient() throws {
        // 냉장고 앞면 92×178, 상자 로컬 z = 0.25. 둘레 장 앞면은 14cm 들어간 z = 0.11, 장은 어둡다(밝기 110).
        // 냉장고는 위가 밝고(215) 아래로 갈수록 어둡고(130), 아래 30cm는 점이 1/4
        let fridge = object("refrigerator", center: SIMD3(0, 0.89, 1), size: SIMD3(0.96, 1.80, 0.5))
        var pts: [ScanPoint] = []
        for lx in stride(from: Float(-0.70), through: 0.70, by: 0.01) {
            for ly in stride(from: Float(-0.89), through: 1.10, by: 0.01) {
                let onFridge = abs(lx) <= 0.46 && ly <= 0.89
                let h = ly + 0.89
                if onFridge {
                    if h < 0.30, Int((lx + 1) * 100) % 4 != 0 { continue }
                    let lum = UInt8(130 + 85 * min(1, h / 1.0))
                    let p = fridge.transform * SIMD4(lx, ly, 0.25, 1)
                    pts.append(ScanPoint(position: SIMD3(p.x, p.y, p.z), color: SIMD3(repeating: lum)))
                } else {
                    let p = fridge.transform * SIMD4(lx, ly, 0.11, 1)
                    pts.append(ScanPoint(position: SIMD3(p.x, p.y, p.z), color: SIMD3(repeating: 110)))
                }
            }
        }
        let f = try #require(ApplianceFront.measure(fridge, points: pts, floorHeight: 0))
        #expect(f.method == .outline)
        #expect(abs(f.height - 1.78) <= 0.03, "\(f.height)")
        #expect(abs(f.width - 0.92) <= 0.03, "\(f.width)")
        #expect((f.bottomAboveFloor ?? 1) <= 0.03)
    }

    @Test("오븐 옆 깊은 틈은 어두워도 점이 듬성해 문에 넣지 않는다(실측: 틈까지 넣어 67cm)")
    func darkGapBesideOven() throws {
        let oven = object("oven", center: SIMD3(1, 1.165, 0.5), size: SIMD3(0.70, 0.55, 0.58))
        // 문 x −0.30…0.30, 오른쪽 0.30…0.35는 깊은 틈(어둡고 점이 1/6), 그 밖은 밝은 장
        var pts = face(of: oven, plane: 0.29, x: -0.9...0.9, y: -0.6...0.6, spacing: 0.01) { x, y in
            if x > 0.30 && x < 0.35 { return nil }
            return abs(x) <= 0.30 && abs(y) <= 0.23 ? 20 : 200
        }
        pts += face(of: oven, plane: 0.29, x: 0.305...0.345, y: -0.23...0.23, spacing: 0.04) { _, _ in 25 }
        let f = try #require(ApplianceFront.measure(oven, points: pts, floorHeight: 0))
        #expect(f.method == .contrast)
        #expect(abs(f.width - 0.60) <= 0.02)
    }
}
