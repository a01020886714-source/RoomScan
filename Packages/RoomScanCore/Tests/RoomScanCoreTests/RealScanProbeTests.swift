import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 실제 스캔 폴더로 가전 앞면·자리 깊이를 확인한다(개발용).
/// `ROOMSCAN_REAL_SCANS=<Scans 폴더>` 를 주면 그 안 스캔마다 값을 출력한다. 없으면 건너뛴다.
/// 실제 집 데이터는 저장소에 넣지 않는다(TestData/는 git 제외).
@Suite("실제 스캔 확인(환경 변수 있을 때만)")
struct RealScanProbeTests {
    @Test("장 앞면 칸 출력", .enabled(if: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"] != nil))
    func cabinets() throws {
        let root = URL(filePath: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"]!, directoryHint: .isDirectory)
        let store = ScanStore(root: root)
        for meta in store.list() {
            let loaded = try store.load(id: meta.id)
            guard let file = loaded.objects, !loaded.points.isEmpty else { continue }
            let rules = ObjectLayering.classify(structure: loaded.structure, clusters: meta.clusters, floorHeight: file.floorHeight)
            let clock = ContinuousClock()
            var split: [LayeredObject] = []
            let took = clock.measure {
                split = CabinetFront.split(rules, points: loaded.points, structure: loaded.structure, floorHeight: file.floorHeight)
            }
            let all = ObjectEvidence.annotate(split, text: loaded.textSightings, detections: loaded.detections,
                                              points: loaded.points, floorHeight: file.floorHeight)
            print("[cab] \(meta.id.uuidString.prefix(8)) 물체 \(rules.count)→\(all.count) \(took)")
            // `ROOMSCAN_DUMP=<폴더>`: 나눈 결과를 스캔마다 JSON으로 남긴다(그림으로 사진과 대조할 때)
            if let dump = ProcessInfo.processInfo.environment["ROOMSCAN_DUMP"] {
                let url = URL(filePath: dump, directoryHint: .isDirectory).appending(path: "\(meta.id.uuidString).json")
                try JSONEncoder().encode(ObjectLayerFile(floorHeight: file.floorHeight, objects: all)).write(to: url)
            }
            for o in all where o.cabinet != nil {
                var line = String(format: "[cab]  %@ %@ 상자 %.0f×%.0f×%.0f 바닥 %.0f–%.0f", o.displayName, o.layer.rawValue,
                                  o.dimensions.x * 100, o.dimensions.y * 100, o.dimensions.z * 100,
                                  (o.bottomAboveFloor ?? 0) * 100, (o.topAboveFloor ?? 0) * 100)
                if let c = o.cabinet {
                    line += String(format: " | 장 가로 %.0f 깊이 %@", c.runWidth * 100, c.depth.map { String(format: "%.0f", $0 * 100) } ?? "-")
                    if let h = c.counterHeight { line += String(format: " 상판 %.0f", h * 100) }
                    for p in c.parts {
                        line += String(format: "\n[cab]     %@ x %.0f…%.0f 바닥 %.0f–%.0f (%.0f×%.0f) 깊이 %.0f", p.kind.rawValue,
                                       p.left * 100, p.right * 100, p.bottomAboveFloor * 100, p.topAboveFloor * 100,
                                       p.width * 100, p.height * 100, p.depth * 100) + (p.depthAtLeast == true ? " 이상" : "")
                    }
                    for g in c.gaps { line += String(format: "\n[cab]     틈 %@ %.1fcm (점 간격 %.1f)", g.side.rawValue, g.width * 100, g.resolution * 100) }
                }
                if let h = o.applianceHint { line += "\n[cab]     hint \(h.reasons.map(\.rawValue)) \(h.strength.rawValue) guess \(h.guess ?? "-")" }
                if let d = o.detected { line += "\n[cab]     인식 \(d.label) \(d.count)/\(d.total)" }
                print(line)
            }
            for o in all where o.source == .lidar {
                print(String(format: "[cab]  남은 %@ %@ %.0f×%.0f×%.0f %@", o.displayName, o.layer.rawValue,
                             o.dimensions.x * 100, o.dimensions.y * 100, o.dimensions.z * 100, o.reason))
            }
        }
    }

    @Test("가전 앞면·자리 깊이 출력",
          .enabled(if: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"] != nil))
    func probe() throws {
        let root = URL(filePath: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"]!, directoryHint: .isDirectory)
        let store = ScanStore(root: root)
        for meta in store.list() {
            let loaded = try store.load(id: meta.id)
            guard let file = loaded.objects, !loaded.points.isEmpty else { continue }
            let fronted = ApplianceFront.annotate(file.all, points: loaded.points, floorHeight: file.floorHeight)
            let bayed = ApplianceBay.annotate(fronted, points: loaded.points, structure: loaded.structure,
                                              floorHeight: file.floorHeight)
            for o in bayed where o.isAppliance {
                var line = "\(meta.id.uuidString.prefix(8)) \(o.category)"
                if let f = o.front { line += String(format: " front %.1f×%.1f %@", f.width * 100, f.height * 100, f.method.rawValue) }
                if let b = o.bay {
                    line += String(format: " bay %.1fcm (%.1f–%.1f, tilt %.1f°) front=%@ back=%@ wall%d frontPts=%d wallPts=%d",
                                   b.depth * 100, b.minDepth * 100, b.maxDepth * 100, b.tiltDegrees,
                                   b.frontFrom.rawValue, b.backFrom.rawValue, b.wallNumber, b.frontPoints, b.wallPoints)
                }
                if let op = o.opening {
                    line += "\n   opening"
                    for f in op.faces {
                        line += String(format: " %@: setback %.1f gap %.1f (n%d)", f.side.rawValue, f.setback * 100, f.gap * 100, f.points)
                        if let h = f.heightAboveFloor { line += String(format: "[%.0f–%.0fcm]", h.lowerBound * 100, h.upperBound * 100) }
                    }
                    line += String(format: " | width %@ height %@ protrusion %@",
                                   op.width.map { String(format: "%.1f", $0 * 100) } ?? "-",
                                   op.height.map { String(format: "%.1f", $0 * 100) } ?? "-",
                                   op.protrusion.map { String(format: "%.1f", $0 * 100) } ?? "-")
                }
                print("[probe]", line)
            }
            // 모서리 번짐을 덜어 낸 스캔이면, 덜어 내기 전(점 + 덜어 낸 점)과 앞면 가로·높이를 비교한다
            if let data = try? Data(contentsOf: loaded.packageURL.appending(path: "smear-removed.ply")),
               let removed = try? PointCloudPLY.decode(data), !removed.isEmpty {
                let before = ApplianceFront.annotate(file.all, points: loaded.points + removed, floorHeight: file.floorHeight)
                for (o, b) in zip(fronted, before) where o.isAppliance {
                    func text(_ f: FrontMeasure?) -> String {
                        f.map { String(format: "%.1f×%.1f", $0.width * 100, $0.height * 100) } ?? "-"
                    }
                    print("[smear] \(meta.id.uuidString.prefix(8)) \(o.category) 덜어 낸 점 \(removed.count): 전 \(text(b.front)) → 후 \(text(o.front))")
                }
            }
            // 프레임 기록이 있으면 번짐 기준을 바꿔 가며 다시 센다(저장된 점 + 덜어 낸 점이 원래 점)
            if let data = try? Data(contentsOf: loaded.packageURL.appending(path: SmearReplay.fileName)),
               let frames = try? SmearReplay.decode(data) {
                let removed = (try? Data(contentsOf: loaded.packageURL.appending(path: "smear-removed.ply")))
                    .flatMap { try? PointCloudPLY.decode($0) } ?? []
                let raw = loaded.points + removed
                let regions = DetailRegion.appliances(in: loaded.structure)
                print("[replay] \(meta.id.uuidString.prefix(8)) 프레임 \(frames.count) 점 \(frames.reduce(0) { $0 + $1.points.count })")
                let variants: [(String, FreeSpaceVotes.Options)] = [
                    ("끔", { var o = FreeSpaceVotes.Options(); o.minFree = .max; return o }()),
                    ("기본", .init()),
                    ("배수1", { var o = FreeSpaceVotes.Options(); o.freeRatio = 1; return o }()),
                    ("배수1·여유6", { var o = FreeSpaceVotes.Options(); o.freeRatio = 1; o.margin = 0.06; return o }()),
                    ("배수0.5", { var o = FreeSpaceVotes.Options(); o.freeRatio = 0.5; return o }()),
                    ("여유3", { var o = FreeSpaceVotes.Options(); o.margin = 0.03; return o }()),
                    ("배수1·여유6·최소2", { var o = FreeSpaceVotes.Options(); o.freeRatio = 1; o.margin = 0.06; o.minFree = 2; return o }()),
                    ("배수1·여유6·끝50", { var o = FreeSpaceVotes.Options(); o.freeRatio = 1; o.margin = 0.06; o.reach = 0.5; return o }()),
                    ("배수1·여유6·각0", { var o = FreeSpaceVotes.Options(); o.freeRatio = 1; o.margin = 0.06; o.minCos = 0; return o }()),
                ]
                for (name, opt) in variants {
                    var votes = FreeSpaceVotes(options: opt)
                    for f in frames {
                        votes.add(f.points.map { ScanPoint(position: $0, color: .zero) }, origin: f.origin, regions: regions)
                    }
                    let split = votes.split(raw, regions: regions)
                    let objs = ApplianceFront.annotate(file.all, points: split.kept, floorHeight: file.floorHeight)
                    var line = "[replay]   \(name): 지움 \(split.removed.count)"
                    for o in objs where o.isAppliance && o.front != nil {
                        line += String(format: " · %@ %.1f×%.1f", o.category, o.front!.width * 100, o.front!.height * 100)
                        // 앞면 띠(±2cm) 점 중 지운 비율: 진짜 앞면을 깎는지
                        let t = o.transform, plane = o.front!.plane
                        let inv = t.inverse
                        func onFace(_ p: SIMD3<Float>) -> Bool {
                            let l = inv * SIMD4(p, 1)
                            return abs(l.z - plane) <= 0.02 && abs(l.x - o.front!.center.x) <= o.front!.width / 2 - 0.03
                                && abs(l.y - o.front!.center.y) <= o.front!.height / 2 - 0.03
                        }
                        let faceRemoved = split.removed.filter { onFace($0.position) }.count
                        let faceAll = faceRemoved + split.kept.filter { onFace($0.position) }.count
                        line += String(format: "(앞면 안쪽 지움 %.1f%%)", Float(faceRemoved) / Float(Swift.max(1, faceAll)) * 100)
                    }
                    print(line)
                }
            }
            // 물체 인식: 저장된 탐지로 다시 붙여 물체마다 이름·층·가전 후보를 본다
            if !loaded.detections.isEmpty {
                // 결과 화면처럼 규칙으로 다시 나눈 뒤(예전 버전이 정한 층을 지움) 사용자 선택만 잇는다
                let rules = ObjectLayering.classify(structure: loaded.structure, clusters: meta.clusters, floorHeight: file.floorHeight)
                let merged = ObjectLayering.merge(rules: rules, saved: file.all)
                let seen = ObjectEvidence.annotate(merged, text: loaded.textSightings, detections: loaded.detections,
                                                   points: loaded.points, floorHeight: file.floorHeight)
                for o in seen where o.detected != nil || o.applianceHint != nil {
                    let d = o.detected
                    print("[detect]", meta.id.uuidString.prefix(8), o.source.rawValue, o.category, o.layer.rawValue,
                          String(format: "%.2f×%.2f×%.2f", o.dimensions.x, o.dimensions.y, o.dimensions.z),
                          d.map { "\($0.label) \($0.count)/\($0.total)\($0.isConfirmed ? " 확정" : "")" } ?? "-",
                          o.applianceHint.map { "후보 \($0.strength.rawValue) \($0.reasons.map(\.rawValue))" } ?? "")
                }
            }
            // 가전 후보: 실제 가전을 수납장으로 바꿔 두고 규칙이 다시 찾는지 본다(RoomPlan이 빌트인을 수납장으로 본 경우 흉내)
            let text = loaded.textSightings
            for target in file.all where target.isAppliance && ApplianceFront.frontCategories.contains(target.category) {
                let relabeled = file.all.map { o -> LayeredObject in
                    guard o.id == target.id else { return o }
                    var u = o
                    u.category = "storage"
                    return u
                }
                let start = Date()
                let out = ApplianceCandidate.annotate(ProductText.annotate(relabeled, sightings: text), sightings: text,
                                                      points: loaded.points, floorHeight: file.floorHeight)
                let ms = Date().timeIntervalSince(start) * 1000
                var line = "\(meta.id.uuidString.prefix(8)) \(target.category)→storage: "
                if let h = out.first(where: { $0.id == target.id })?.applianceHint {
                    line += "\(h.strength.rawValue) \(h.reasons.map(\.rawValue)) \(h.texts) guess=\(h.guess ?? "-")"
                    if let f = h.front { line += String(format: " dark front %.1f×%.1f [%.0f–%.0fcm]", f.width * 100, f.height * 100,
                                                        (f.bottomAboveFloor ?? 0) * 100, (f.topAboveFloor ?? 0) * 100) }
                } else {
                    line += "후보 아님"
                }
                let others = out.filter { $0.id != target.id && $0.applianceHint != nil }.map(\.category)
                line += String(format: " | 다른 후보 %@ | %.0fms", others.description, ms)
                print("[candidate]", line)
            }
        }
    }

    /// 프레임마다 냉장고(튀어나온 앞면) 가로 끝을 따로 재고 카메라 거리·각도와 같이 출력한다.
    /// 깊이 지도가 앞쪽 물체를 둘레로 번지게 하면(앞 물체 부풀기) 멀수록 끝이 바깥으로 나간다.
    @Test("앞면 끝 프레임별", .enabled(if: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"] != nil))
    func edgePerFrame() throws {
        let root = URL(filePath: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"]!, directoryHint: .isDirectory)
        let store = ScanStore(root: root)
        for meta in store.list() {
            let loaded = try store.load(id: meta.id)
            guard let file = loaded.objects,
                  let data = try? Data(contentsOf: loaded.packageURL.appending(path: SmearReplay.fileName)),
                  let frames = try? SmearReplay.decode(data) else { continue }
            let measured = ApplianceFront.annotate(file.all, points: loaded.points, floorHeight: file.floorHeight)
            for o in measured where o.category == "refrigerator" {
                guard let f = o.front else { continue }
                let yaw = (f.yawDegrees ?? 0) * .pi / 180
                let c = cos(yaw), sn = sin(yaw)
                let inv = o.transform.inverse
                // 상자 로컬 → 돌린 좌표(앞면 측정과 같게)
                func rot(_ w: SIMD3<Float>) -> SIMD3<Float> {
                    let l = inv.transformPoint(w)
                    return SIMD3(l.x * c + l.z * sn, l.y, -l.x * sn + l.z * c)
                }
                let planeR = -f.center.x * sn + f.plane * c
                let cxR = f.center.x * c + f.plane * sn
                let lo0 = cxR - f.width / 2, hi0 = cxR + f.width / 2
                print(String(format: "[edge] %@ fridge 전체 %.1f (%.1f…%.1f) plane %.3f", String(meta.id.uuidString.prefix(8)),
                             f.width * 100, lo0 * 100, hi0 * 100, planeR))
                var rows: [(Float, Float, Float, Float, Float)] = []
                for fr in frames {
                    let cam = rot(fr.origin)
                    let pts = fr.points.map(rot).filter {
                        abs($0.z - planeR) <= 0.04 && abs($0.y - f.center.y) <= f.height * 0.3
                    }
                    guard pts.count >= 200 else { continue }
                    // 1cm 칸, 가운데에서 바깥으로 3칸 넘게 비면 끝
                    let bin: Float = 0.01
                    var occ = Set<Int>()
                    for p in pts { occ.insert(Int(((p.x - cxR) / bin).rounded(.down))) }
                    func walk(_ dir: Int) -> Float? {
                        var k = 0, last = 0, gap = 0
                        while gap <= 3 && abs(k) < 80 {
                            if occ.contains(k) { last = k; gap = 0 } else { gap += 1 }
                            k += dir
                        }
                        guard abs(k) < 80 else { return nil }
                        return Float(dir > 0 ? last + 1 : last) * bin + cxR
                    }
                    guard let l = walk(-1), let r = walk(1) else { continue }
                    let dist = cam.z - planeR
                    rows.append((dist, cam.x - cxR, l, r, Float(pts.count)))
                }
                for (d, x, l, r, n) in rows {
                    print(String(format: "[edge]   거리 %.2f 옆 %+.2f 왼끝 %+.1f 오른끝 %+.1f 가로 %.1f 점 %.0f",
                                 d, x, (l - lo0) * 100, (r - hi0) * 100, (r - l) * 100, n))
                }
                // 거리 구간별 평균 가로
                for band in [(0.0, 1.0), (1.0, 1.5), (1.5, 2.0), (2.0, 3.0), (3.0, 9.0)] as [(Float, Float)] {
                    let sel = rows.filter { $0.0 >= band.0 && $0.0 < band.1 }
                    guard !sel.isEmpty else { continue }
                    let w = sel.map { ($0.3 - $0.2) * 100 }.sorted()
                    print(String(format: "[edge]   거리 %.1f–%.1f m: %d프레임 가로 중앙 %.1f (왼끝 %+.1f 오른끝 %+.1f)", band.0, band.1,
                                 sel.count, w[w.count / 2],
                                 ApplianceFront.median(sel.map { ($0.2 - lo0) * 100 }), ApplianceFront.median(sel.map { ($0.3 - hi0) * 100 })))
                }
            }
        }
    }

    /// 가로 끝 평면 두께별 냉장고·오븐 앞면 가로·높이(사양 냉장고 91.2×178.5, 오븐 59.5×45.9)
    @Test("가로 끝 두께 비교", .enabled(if: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"] != nil))
    func edgeBandSweep() throws {
        let root = URL(filePath: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"]!, directoryHint: .isDirectory)
        let store = ScanStore(root: root)
        let bands: [Float] = [0.04, 0.03, 0.025, 0.02, 0.015, 0.01]
        for meta in store.list() {
            let loaded = try store.load(id: meta.id)
            guard let file = loaded.objects, !loaded.points.isEmpty else { continue }
            for o in file.all where o.category == "refrigerator" || o.category == "oven" {
                var line = "[band] \(meta.id.uuidString.prefix(8)) \(o.category)"
                for b in bands {
                    var opt = ApplianceFront.Options()
                    opt.edgeBand = b
                    if let f = ApplianceFront.measure(o, points: loaded.points, floorHeight: file.floorHeight, options: opt) {
                        line += String(format: " | ±%.1f: %.0f×%.0f %@", b * 100, f.width * 100, f.height * 100, f.method == .contrast ? "c" : "o")
                    } else {
                        line += String(format: " | ±%.1f: -", b * 100)
                    }
                }
                print(line)
            }
        }
    }

    /// 프레임 기록의 점을 모두 쌓아(같은 자리 여러 번 = 여러 점) 가로 방향 밀도를 보고, 가운데 밀도의 몇 %에서 끝을 잡으면
    /// 사양과 맞는지 본다. 저장된 점(1cm 칸마다 한 점)으로 같은 문턱을 쓴 값도 같이 출력한다.
    @Test("가로 끝 누적 밀도", .enabled(if: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"] != nil))
    func edgeDensity() throws {
        let root = URL(filePath: ProcessInfo.processInfo.environment["ROOMSCAN_REAL_SCANS"]!, directoryHint: .isDirectory)
        let store = ScanStore(root: root)
        for meta in store.list() {
            let loaded = try store.load(id: meta.id)
            guard let file = loaded.objects,
                  let data = try? Data(contentsOf: loaded.packageURL.appending(path: SmearReplay.fileName)),
                  let frames = try? SmearReplay.decode(data) else { continue }
            let measured = ApplianceFront.annotate(file.all, points: loaded.points, floorHeight: file.floorHeight)
            for o in measured where o.category == "refrigerator" || o.category == "oven" {
                guard let f = o.front else { continue }
                let yaw = (f.yawDegrees ?? 0) * .pi / 180
                let c = cos(yaw), sn = sin(yaw)
                let inv = o.transform.inverse
                func rot(_ w: SIMD3<Float>) -> SIMD3<Float> {
                    let l = inv.transformPoint(w)
                    return SIMD3(l.x * c + l.z * sn, l.y, -l.x * sn + l.z * c)
                }
                let planeR = -f.center.x * sn + f.plane * c
                let cxR = f.center.x * c + f.plane * sn
                let bin: Float = 0.005
                func profile(_ pts: [SIMD3<Float>], band: Float) -> [Int: Int] {
                    var h: [Int: Int] = [:]
                    for p in pts where abs(p.z - planeR) <= band && abs(p.y - f.center.y) <= f.height * 0.3 {
                        h[Int(((p.x - cxR) / bin).rounded(.down)), default: 0] += 1
                    }
                    return h
                }
                func edges(_ h: [Int: Int], _ t: Float) -> (Float, Float)? {
                    let core = (-Int(f.width * 0.25 / bin)...Int(f.width * 0.25 / bin)).map { h[$0] ?? 0 }.sorted()
                    let ref = Float(core[core.count / 2])
                    guard ref > 0 else { return nil }
                    // 3칸 평균
                    func d(_ k: Int) -> Float { Float((h[k - 1] ?? 0) + (h[k] ?? 0) + (h[k + 1] ?? 0)) / 3 }
                    var r = 0; while d(r + 1) >= ref * t && r < 200 { r += 1 }
                    var l = 0; while d(l - 1) >= ref * t && l > -200 { l -= 1 }
                    return (Float(l) * bin, Float(r + 1) * bin)
                }
                let raw = frames.flatMap { $0.points.map(rot) }
                let saved = loaded.points.map { rot($0.position) }
                for band in [0.04, 0.02] as [Float] {
                    let hr = profile(raw, band: band), hs = profile(saved, band: band)
                    var line = String(format: "[dens] %@ %@ 띠±%.0f 현재 %.1f |", String(meta.id.uuidString.prefix(8)), o.category, band * 100, f.width * 100)
                    for t in [0.2, 0.3, 0.4, 0.5, 0.6] as [Float] {
                        let a = edges(hr, t), b = edges(hs, t)
                        line += String(format: " %.0f%%: 누적 %.1f 저장 %.1f |", t * 100,
                                       a.map { ($0.1 - $0.0) * 100 } ?? -1, b.map { ($0.1 - $0.0) * 100 } ?? -1)
                    }
                    print(line)
                }
            }
        }
    }
}
