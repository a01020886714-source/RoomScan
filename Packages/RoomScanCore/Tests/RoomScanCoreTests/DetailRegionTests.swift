import Foundation
import Testing
import simd
@testable import RoomScanCore

@Suite("가전 둘레 촘촘한 점")
struct DetailRegionTests {
    func oven(yaw: Float = 0.4) -> StructurePrimitive {
        var t = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        t.columns.3 = SIMD4(1, 1.1, 0.5, 1)
        return StructurePrimitive(kind: .object, category: "oven", transform: t, dimensions: SIMD3(0.76, 0.55, 0.58))
    }

    /// 상자 로컬 앞면(z = 0.29) 위 촘촘한 원시 점(2.5mm). 실제 오븐(LG MZ385EBT) 앞면 59.5×45.9cm가
    /// 상자 가운데에서 오른쪽 6cm, 아래 4cm에 있고 둘레는 흰 장
    func rawFront(_ o: StructurePrimitive) -> [ScanPoint] {
        var out: [ScanPoint] = []
        let door = (x: Float(0.06 - 0.2975)...Float(0.06 + 0.2975), y: Float(-0.04 - 0.2295)...Float(-0.04 + 0.2295))
        for lx in stride(from: Float(-0.62), through: 0.62, by: 0.0025) {
            for ly in stride(from: Float(-0.52), through: 0.52, by: 0.0025) {
                let dark = door.x.contains(lx) && door.y.contains(ly)
                let c: UInt8 = dark ? 35 : 215
                out.append(ScanPoint(position: o.transform.transformPoint(SIMD3(lx, ly, 0.29)), color: SIMD3(c, c, c)))
            }
        }
        return out
    }

    func layered(_ o: StructurePrimitive) -> LayeredObject {
        LayeredObject(id: "roomplan:\(o.id.uuidString)", source: .roomPlan, category: o.category, layer: .fixed,
                      reason: "", transform: o.transform, dimensions: o.dimensions)
    }

    @Test("둘레 영역: 상자를 여유만큼 넓히고 돌린 상자도 맞게 판단한다")
    func contains() {
        let o = oven()
        let r = DetailRegion.appliances(in: [o, StructurePrimitive(kind: .object, category: "storage",
                                                                   transform: matrix_identity_float4x4,
                                                                   dimensions: SIMD3(1, 1, 1))])
        #expect(r.count == 1)
        #expect(r[0].contains(o.transform.transformPoint(SIMD3(0.38 + 0.29, 0, 0))))
        #expect(!r[0].contains(o.transform.transformPoint(SIMD3(0.38 + 0.31, 0, 0))))
    }

    @Test("둘레 안은 1cm, 밖은 2cm로 합친다")
    func mixedDownsample() {
        var pts: [ScanPoint] = []
        for x in stride(from: Float(0), to: 1, by: 0.0025) {
            for y in stride(from: Float(0), to: 1, by: 0.0025) {
                pts.append(ScanPoint(position: SIMD3(x + 0.0001, y + 0.0001, 0), color: SIMD3(100, 100, 100)))
            }
        }
        // 왼쪽 절반만 촘촘하게
        let region = DetailRegion(transform: {
            var t = matrix_identity_float4x4; t.columns.3 = SIMD4(0.25, 0.5, 0, 1); return t
        }(), size: SIMD3(0.5, 1, 0.1), margin: 0)
        let out = VoxelGrid.downsample(pts, voxelSize: 0.02, detail: [region])
        let left = out.filter { $0.position.x < 0.5 }.count, right = out.count - left
        #expect(left == 50 * 100)   // 0.5m×1m를 1cm 칸으로
        #expect(right == 25 * 50)   // 0.5m×1m를 2cm 칸으로
        #expect(VoxelGrid.downsample(pts, voxelSize: 0.02, detail: []).count == 50 * 50)
    }

    @Test("스캔 중 압축 칸이 커져도 가전 둘레는 1cm로 남는다")
    func accumulatorKeepsDetail() async {
        let o = oven(yaw: 0)
        let raw = rawFront(o)
        let acc = PointAccumulator(limits: .init(softCap: 20_000, hardCap: 400_000, compactionVoxel: 0.01))
        await acc.setDetail(DetailRegion.appliances(in: [o]))
        for chunk in stride(from: 0, to: raw.count, by: 15_000) {
            _ = await acc.add(Array(raw[chunk..<min(raw.count, chunk + 15_000)]))
        }
        let stats = await acc.stats()
        #expect(stats.compactions > 0)
        let kept = await acc.finalize(voxelSize: 0.02, detail: DetailRegion.appliances(in: [o]))
        // 앞면 창(1.24×1.04m) 중 둘레 영역(1.36×1.15m를 넘지 않음)은 1cm: 약 124×104칸
        #expect(kept.count > 11_000)
    }

    @Test("실제 오븐 크기 재현: 2cm 점은 가로가 1cm 넘게 틀리고, 1cm 점은 1cm 안")
    func ovenAccuracy() throws {
        let o = oven()
        let raw = rawFront(o)
        let coarse = VoxelGrid.downsample(raw, voxelSize: 0.02)
        let fine = VoxelGrid.downsample(raw, voxelSize: 0.02, detail: DetailRegion.appliances(in: [o]))
        let c = try #require(ApplianceFront.measure(layered(o), points: coarse, floorHeight: 0))
        let f = try #require(ApplianceFront.measure(layered(o), points: fine, floorHeight: 0))
        #expect(abs(f.width - 0.595) <= 0.01 && abs(f.height - 0.459) <= 0.01)
        // 2cm 점보다 나쁘지 않아야 한다
        #expect(abs(f.width - 0.595) <= abs(c.width - 0.595) + 0.001)
        #expect(abs(f.height - 0.459) <= abs(c.height - 0.459) + 0.001)
    }
}
