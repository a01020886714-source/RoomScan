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

    nonisolated static func slotLine(_ o: LayeredObject) -> String {
        guard let s = o.slot else { return "칸 없음(앞면 못 잼)" }
        func v(_ x: ApplianceSlot.Size?) -> String {
            guard let x else { return "–" }
            if x.certainty == .range { return String(format: "%.0f–%.0f", (x.low ?? 0) * 100, x.value * 100) }
            return String(format: "%.0f", x.value * 100) + (x.certainty == .measured ? "" : x.certainty == .atMost ? "↓" : x.certainty == .atLeast ? "↑" : "?")
        }
        let faces = (o.opening?.faces ?? []).map { String(format: "%@%.0f%@/%.1f", String($0.side.rawValue.prefix(1)), $0.gap * 100,
                                                                     $0.narrowestGap.map { String(format: "(%.0f)", $0 * 100) } ?? "", $0.setback * 100) }
        return "\(v(s.width))×\(v(s.height))×\(v(s.depth)) 바닥\(s.bottomAboveFloor.map { String(format: "%.0f", $0 * 100) } ?? "-")"
            + " [앞 \(o.front.map { String(format: "%.0f×%.0f@%.0f", $0.width * 100, $0.height * 100, ($0.bottomAboveFloor ?? -1) * 100) } ?? "-") \(faces.joined(separator: " "))]"
    }

    /// `ROOMSCAN_SLOTS=<Scans 폴더>`: 가전 설치 칸을 스캔마다 출력하고, 가전 RoomPlan 상자를 바꿔도 같은지 본다
    @Test("가전 설치 칸: 가전 상자를 바꿔도 같은지", .enabled(if: ProcessInfo.processInfo.environment["ROOMSCAN_SLOTS"] != nil))
    func slots() throws {
        let root = URL(filePath: ProcessInfo.processInfo.environment["ROOMSCAN_SLOTS"]!, directoryHint: .isDirectory)
        let store = ScanStore(root: root)
        // 가전과 가전 후보(냉장고로 짐작한 장 칸 등) 모두. 지금 코드로 처음부터 다시 나눈 뒤 상자를 바꿔 다시 잰다
        let isFront = { (o: LayeredObject) in o.slotKind != nil }
        let edits: [Edit] = [
            ("그대로", { $0 }),
            ("옆 +3cm", { Self.each($0, where: isFront) { [Self.moved($0, local: SIMD3(0.03, 0, 0))] } }),
            ("옆 −3cm", { Self.each($0, where: isFront) { [Self.moved($0, local: SIMD3(-0.03, 0, 0))] } }),
            ("앞 +3cm", { Self.each($0, where: isFront) { [Self.moved($0, local: SIMD3(0, 0, 0.03))] } }),
            ("뒤 −3cm", { Self.each($0, where: isFront) { [Self.moved($0, local: SIMD3(0, 0, -0.03))] } }),
            ("위 +3cm", { Self.each($0, where: isFront) { [Self.moved($0, local: SIMD3(0, 0.03, 0))] } }),
            ("넓게 +8%", { Self.each($0, where: isFront) { [Self.box($0, dimensions: $0.dimensions * SIMD3(1.08, 1.05, 1))] } }),
            ("좁게 −8%", { Self.each($0, where: isFront) { [Self.box($0, dimensions: $0.dimensions * SIMD3(0.92, 0.95, 1))] } }),
            ("2도 돌림", { Self.each($0, where: isFront) { o in
                [Self.box(o, transform: o.transform * simd_float4x4(simd_quatf(angle: 2 * .pi / 180, axis: SIMD3(0, 1, 0))))] } }),
        ]
        var shaky = 0, total = 0
        for meta in store.list() {
            let loaded = try store.load(id: meta.id)
            guard let file = loaded.objects, !loaded.points.isEmpty else { continue }
            let floor = file.floorHeight
            func measure(_ objs: [LayeredObject]) -> [LayeredObject] {
                let cleared = objs.map { o -> LayeredObject in
                    guard isFront(o) else { return o }
                    var u = o; u.front = nil; u.opening = nil; u.bay = nil; return u
                }
                return ApplianceCandidate.measureSlots(
                    ApplianceBay.annotate(ApplianceFront.annotate(cleared, points: loaded.points, floorHeight: floor),
                                          points: loaded.points, structure: loaded.structure, floorHeight: floor),
                    points: loaded.points, structure: loaded.structure, floorHeight: floor)
            }
            let rules = CabinetFront.split(
                ObjectLayering.classify(structure: loaded.structure, clusters: meta.clusters, floorHeight: floor),
                points: loaded.points, structure: loaded.structure, floorHeight: floor)
            let all = ObjectEvidence.annotate(
                ApplianceBay.annotate(ApplianceFront.annotate(rules, points: loaded.points, floorHeight: floor),
                                      points: loaded.points, structure: loaded.structure, floorHeight: floor),
                text: loaded.textSightings, detections: loaded.detections,
                points: loaded.points, structure: loaded.structure, floorHeight: floor)
            func run(_ objs: [LayeredObject]) -> [LayeredObject] { measure(objs).filter(isFront) }
            let base = run(all)
            // `ROOMSCAN_SLOT_DUMP=<폴더>`: 가전 앞면 둘레 점을 앞면 기준 좌표(x 오른쪽, y 위, z 방 쪽)로 남긴다
            if let dir = ProcessInfo.processInfo.environment["ROOMSCAN_SLOT_DUMP"] {
                for o in base {
                    guard let f = o.front else { continue }
                    let t = o.transform
                    var ex = simd_normalize(SIMD3(t.columns.0.x, 0, t.columns.0.z)), fz = simd_normalize(SIMD3(t.columns.2.x, 0, t.columns.2.z))
                    if f.plane < 0 { fz = -fz; ex = -ex }
                    let c4 = t * SIMD4(f.center.x, f.center.y, f.plane, 1)
                    let fc = SIMD3(c4.x, c4.y, c4.z)
                    var csv = "x,y,z,r,g,b\n"
                    for p in loaded.points {
                        let q = p.position - fc
                        let x = simd_dot(q, ex), z = simd_dot(q, fz)
                        guard abs(x) < f.width / 2 + 0.5, z > -0.6, z < 0.3, abs(q.y) < f.height / 2 + 0.6 else { continue }
                        csv += String(format: "%.4f,%.4f,%.4f,%d,%d,%d\n", x, q.y, z, Int(p.color.x), Int(p.color.y), Int(p.color.z))
                    }
                    let fy = (f.bottomAboveFloor ?? 0) + f.height / 2
                    try csv.write(to: URL(filePath: dir).appending(path: "\(meta.id.uuidString.prefix(8))-\(o.kind)-w\(Int(f.width * 100))-h\(Int(f.height * 100))-cy\(Int(fy * 100)).csv"), atomically: true, encoding: .utf8)
                }
            }
            for (k, o) in base.enumerated() {
                var line = "[slot] \(meta.id.uuidString.prefix(8)) \(o.isAppliance ? o.kind : "후보:" + (o.slotKind ?? "")) \(Self.slotLine(o))"
                for (title, edit) in edits.dropFirst() where ProcessInfo.processInfo.environment["ROOMSCAN_SLOT_DUMP"] == nil {
                    let other = run(edit(all))
                    guard k < other.count else { continue }
                    let a = o.slot, b = other[k].slot
                    func d(_ x: ApplianceSlot.Size?, _ y: ApplianceSlot.Size?) -> Bool {
                        switch (x, y) {
                        case (nil, nil): false
                        case let (x?, y?): abs(x.value - y.value) > 0.03 || x.certainty != y.certainty
                        default: true
                        }
                    }
                    total += 1
                    let differs = (a == nil) != (b == nil) || d(a?.width, b?.width) || d(a?.height, b?.height) || d(a?.depth, b?.depth)
                    if differs { shaky += 1; line += "\n[slot]    흔들림 \(title): \(Self.slotLine(other[k]))" }
                }
                print(line)
                if let s = o.slot { for r in [s.width.reason, s.height.reason, s.depth?.reason].compactMap({ $0 }) { print("[slot]    · \(r)") } }
            }
        }
        print("[slot] 흔들림 \(shaky)/\(total)")
    }
}
