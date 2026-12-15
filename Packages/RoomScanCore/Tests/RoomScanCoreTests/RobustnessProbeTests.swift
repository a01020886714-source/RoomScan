import Foundation
import Testing
import simd
@testable import RoomScanCore

/// RoomPlan 상자가 스캔마다 조금씩 다르게 잡혀도 '들어간 공간'이 흔들리지 않는지 실제 스캔으로 미리 본다(개발용).
/// `ROOMSCAN_ROBUST=<Scans 폴더>` 를 주면 스캔마다 RoomPlan 수납장 상자를 일부러 바꿔(밀기·넓히기·합치기·나누기·빼기·가전 끼우기)
/// 원래 결과와 비교해 출력한다. 없으면 건너뛴다. 실제 집 데이터는 저장소에 넣지 않는다.
@Suite("들어간 공간 흔들림 확인(환경 변수 있을 때만)")
struct RobustnessProbeTests {
    typealias Edit = (String, ([LayeredObject]) -> [LayeredObject])

    nonisolated static func box(_ o: LayeredObject, transform t: simd_float4x4? = nil, dimensions d: SIMD3<Float>? = nil,
                    id: String? = nil, category: String? = nil) -> LayeredObject {
        var b = LayeredObject(id: id ?? o.id, source: o.source, category: category ?? o.category, layer: o.layer, reason: o.reason,
                              transform: t ?? o.transform, dimensions: d ?? o.dimensions)
        let floorY = o.center.y - o.dimensions.y / 2 - (o.bottomAboveFloor ?? 0)
        b.bottomAboveFloor = b.center.y - b.dimensions.y / 2 - floorY
        b.topAboveFloor = b.center.y + b.dimensions.y / 2 - floorY
        return b
    }

    nonisolated static func moved(_ o: LayeredObject, local: SIMD3<Float>) -> LayeredObject {
        var t = o.transform
        let w = o.transform * SIMD4(local, 0)
        t.columns.3 += SIMD4(w.x, w.y, w.z, 0)
        return box(o, transform: t)
    }

    nonisolated static func isStorage(_ o: LayeredObject) -> Bool { o.source == .roomPlan && o.category == "storage" }
    nonisolated static func isUpper(_ o: LayeredObject) -> Bool { isStorage(o) && (o.bottomAboveFloor ?? 0) > 1.0 }
    nonisolated static func isLower(_ o: LayeredObject) -> Bool {
        isStorage(o) && (o.bottomAboveFloor ?? 1) <= 0.15 && (o.topAboveFloor ?? 0) < 1.2
    }

    nonisolated static func each(_ objs: [LayeredObject], where f: (LayeredObject) -> Bool, _ g: (LayeredObject) -> [LayeredObject]) -> [LayeredObject] {
        objs.flatMap { f($0) ? g($0) : [$0] }
    }

    static let edits: [Edit] = [
        ("가로 +3cm 밀기", { each($0, where: isStorage) { [moved($0, local: SIMD3(0.03, 0, 0))] } }),
        ("가로 -3cm 밀기", { each($0, where: isStorage) { [moved($0, local: SIMD3(-0.03, 0, 0))] } }),
        ("앞으로 3cm", { each($0, where: isStorage) { [moved($0, local: SIMD3(0, 0, 0.03))] } }),
        ("뒤로 3cm", { each($0, where: isStorage) { [moved($0, local: SIMD3(0, 0, -0.03))] } }),
        ("가로 6% 넓게", { each($0, where: isStorage) { [box($0, dimensions: $0.dimensions * SIMD3(1.06, 1, 1))] } }),
        ("가로 6% 좁게", { each($0, where: isStorage) { [box($0, dimensions: $0.dimensions * SIMD3(0.94, 1, 1))] } }),
        ("2도 돌리기", { each($0, where: isStorage) { o in
            [box(o, transform: o.transform * simd_float4x4(simd_quatf(angle: 2 * .pi / 180, axis: SIMD3(0, 1, 0))))] } }),
        ("윗장 밑면 4cm 아래", { each($0, where: isUpper) { o in
            [box(o, transform: moved(o, local: SIMD3(0, -0.02, 0)).transform, dimensions: o.dimensions + SIMD3(0, 0.04, 0))] } }),
        ("윗장 밑면 4cm 위", { each($0, where: isUpper) { o in
            [box(o, transform: moved(o, local: SIMD3(0, 0.02, 0)).transform, dimensions: o.dimensions - SIMD3(0, 0.04, 0))] } }),
        ("아랫장 윗면 3cm 위", { each($0, where: isLower) { o in
            [box(o, transform: moved(o, local: SIMD3(0, 0.015, 0)).transform, dimensions: o.dimensions + SIMD3(0, 0.03, 0))] } }),
        ("아랫장 둘로 나누기", { each($0, where: { isLower($0) && $0.dimensions.x >= 1.2 }) { o in
            let h = o.dimensions * SIMD3(0.5, 1, 1)
            return [box(moved(o, local: SIMD3(-o.dimensions.x / 4, 0, 0)), dimensions: h, id: o.id + "-a"),
                    box(moved(o, local: SIMD3(o.dimensions.x / 4, 0, 0)), dimensions: h, id: o.id + "-b")] } }),
        ("아랫장에 식기세척기", { objs in
            objs + objs.filter { isLower($0) && $0.dimensions.x >= 1.2 }.map { o in
                box(moved(o, local: SIMD3(o.dimensions.x / 2 - 0.35, -(o.dimensions.y - 0.82) / 2, 0)),
                    dimensions: SIMD3(0.6, 0.82, o.dimensions.z - 0.02), id: o.id + "-dw", category: "dishwasher") } }),
        ("위·아래 장 한 상자로", { objs in
            var out = objs
            for (lower, upper) in CabinetFront.stackedPairs(objs.filter { $0.source == .roomPlan })
            where out.contains(where: { $0.id == lower.id }) && out.contains(where: { $0.id == upper.id }) {
                let top = upper.topAboveFloor ?? 0, bottom = lower.bottomAboveFloor ?? 0
                let d = SIMD3(lower.dimensions.x, top - bottom, lower.dimensions.z)
                let m = moved(lower, local: SIMD3(0, (top - bottom - lower.dimensions.y) / 2, 0))
                out.removeAll { $0.id == lower.id || $0.id == upper.id }
                out.append(box(m, dimensions: d))
            }
            return out
        }),
        ("윗장 빼기", { objs in
            let uppers = Set(CabinetFront.stackedPairs(objs.filter { $0.source == .roomPlan }).map(\.1.id))
            return objs.filter { !uppers.contains($0.id) }
        }),
    ]

    nonisolated static func volume(_ o: LayeredObject) -> Float { o.dimensions.x * o.dimensions.y * o.dimensions.z }

    nonisolated static func iou(_ a: LayeredObject, _ b: LayeredObject) -> Float {
        let inter = CabinetFront.volumeShare(a, in: b) * volume(a)
        return inter / Swift.max(volume(a) + volume(b) - inter, 1e-6)
    }

    nonisolated static func label(_ s: LayeredObject) -> String {
        String(format: "%.0f×%.0f d%.0f @%.0f %@", s.dimensions.x * 100, s.dimensions.y * 100, s.dimensions.z * 100,
               (s.bottomAboveFloor ?? 0) * 100, s.id.contains("~") ? "띠" : "장안")
    }

    @Test("RoomPlan 상자를 바꿔도 공간이 그대로인지", .enabled(if: ProcessInfo.processInfo.environment["ROOMSCAN_ROBUST"] != nil))
    func robustness() throws {
        let root = URL(filePath: ProcessInfo.processInfo.environment["ROOMSCAN_ROBUST"]!, directoryHint: .isDirectory)
        let store = ScanStore(root: root)
        var report = ""
        var bad = 0, total = 0
        for meta in store.list() {
            let loaded = try store.load(id: meta.id)
            guard let file = loaded.objects, !loaded.points.isEmpty else { continue }
            let rules = ObjectLayering.classify(structure: loaded.structure, clusters: meta.clusters, floorHeight: file.floorHeight)
            func run(_ objs: [LayeredObject]) -> [LayeredObject] {
                CabinetFront.split(objs, points: loaded.points, structure: loaded.structure, floorHeight: file.floorHeight).filter(\.isSpace)
            }
            let base = run(rules)
            let name = meta.id.uuidString.prefix(8)
            report += "\n[rob] \(name) 기준 \(base.map(Self.label).joined(separator: " | "))"
            let only = ProcessInfo.processInfo.environment["ROOMSCAN_ROBUST_ONLY"]
            for (title, edit) in Self.edits where only == nil || only == title {
                let changed = edit(rules)
                guard changed.count != rules.count || zip(changed, rules).contains(where: { $0.0.transform != $0.1.transform || $0.0.dimensions != $0.1.dimensions || $0.0.category != $0.1.category }) else { continue }
                let got = run(changed)
                var notes: [String] = []
                var used = Set<Int>()
                for b in base {
                    let best = got.indices.filter { !used.contains($0) }.max { Self.iou(b, got[$0]) < Self.iou(b, got[$1]) }
                    total += 1
                    guard let i = best, Self.iou(b, got[i]) >= 0.5 else { notes.append("잃음 \(Self.label(b))"); bad += 1; continue }
                    used.insert(i)
                    let g = got[i]
                    let dh = abs(g.dimensions.y - b.dimensions.y), dd = abs(g.dimensions.z - b.dimensions.z)
                    let db = abs((g.bottomAboveFloor ?? 0) - (b.bottomAboveFloor ?? 0))
                    if dh > 0.05 || dd > 0.06 || db > 0.04 {
                        notes.append("흔들림 \(Self.label(b)) → \(Self.label(g))"); bad += 1
                    }
                }
                for (i, g) in got.enumerated() where !used.contains(i) { notes.append("새로 \(Self.label(g))"); bad += 1 }
                if !notes.isEmpty { report += "\n[rob]   \(title): " + notes.joined(separator: ", ") }
            }
        }
        print(report + "\n[rob] 문제 \(bad) / 비교 \(total)")
    }
}
