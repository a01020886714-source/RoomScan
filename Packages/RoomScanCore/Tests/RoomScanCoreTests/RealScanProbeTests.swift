import Foundation
import Testing
import simd
@testable import RoomScanCore

/// 실제 스캔 폴더로 가전 앞면·자리 깊이를 확인한다(개발용).
/// `ROOMSCAN_REAL_SCANS=<Scans 폴더>` 를 주면 그 안 스캔마다 값을 출력한다. 없으면 건너뛴다.
/// 실제 집 데이터는 저장소에 넣지 않는다(TestData/는 git 제외).
@Suite("실제 스캔 확인(환경 변수 있을 때만)")
struct RealScanProbeTests {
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
}
