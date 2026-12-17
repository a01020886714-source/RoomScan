import Foundation
import RoomPlan

/// 하우스트윈이 읽는 USDZ 만들기.
///
/// 하우스트윈 변환기(blender-worker/converter.py)는 UGScan이 내보낸 RoomPlan USDZ를 기준으로 만들어져 있다.
/// - 최상위 프림 이름이 숫자를 포함하면(`room6030…`) 파일 전체를 물체 하나로 읽는다.
///   RoomPlan은 최상위 이름을 파일 이름에서 따오므로 `RoomPlan.usdz`로 내보낸다(UGScan과 같은 `/RoomPlan`).
/// - 벽을 두께 있는 상자(`.mesh`)로 기대한다(두께로 벽 가운데 줄·면을 계산). `.parametric`은 두께가 0이 된다.
/// - 스캔한 물체를 모두 장애물로 본다. 그래서 임시 물체(박스·스티로폼 등)는 빼고 내보낸다.
///   단, 집에 있던 가전(냉장고·오븐 등)은 임시로 골라도 남긴다. 빼면 그 자리가 빈 공간으로 나와
///   하우스트윈에서 "기존 가전을 숨기고 새 가전을 넣는" 판단을 할 수 없다(숨기기는 하우스트윈 hidden_objects).
/// 원본 room.json·room.usdz는 바꾸지 않는다.
nonisolated enum HouseTwinExport {
    struct Output: Sendable {
        var url: URL
        /// 정보 파일(RoomScan-housetwin.json). 만들 정보가 없으면 nil
        var sidecarURL: URL?
        var urls: [URL] { [url] + (sidecarURL.map { [$0] } ?? []) }
        var removed: Int
        var kept: Int
        /// 임시로 골랐지만 기존 가전이라 남긴 물체 수
        var keptAppliances: Int
    }

    enum ExportError: LocalizedError {
        case noRoom
        case badJSON

        var errorDescription: String? {
            switch self {
            case .noRoom: "이 스캔에는 RoomPlan 구조(room.json)가 없습니다."
            case .badJSON: "room.json 형식을 읽지 못했습니다."
            }
        }
    }

    static let fileName = "RoomPlan.usdz"

    /// room.json의 `objects`에서 `removing`에 든 물체를 뺀 JSON
    static func filteredRoomJSON(_ data: Data, removing ids: Set<UUID>) throws -> (data: Data, removed: Int, kept: Int) {
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let objects = root["objects"] as? [[String: Any]] else { throw ExportError.badJSON }
        let kept = objects.filter { o in
            guard let s = o["identifier"] as? String, let id = UUID(uuidString: s) else { return true }
            return !ids.contains(id)
        }
        root["objects"] = kept
        return (try JSONSerialization.data(withJSONObject: root), objects.count - kept.count, kept.count)
    }

    /// 뺄 RoomPlan 물체: 임시 물체 층이면서 가전이 아닌 것
    static func temporaryRoomPlanIDs(_ objects: [LayeredObject]) -> Set<UUID> {
        Set(objects.compactMap { o in
            guard o.source == .roomPlan, o.layer == .temporary, !o.isAppliance else { return nil }
            return UUID(uuidString: String(o.id.dropFirst("roomplan:".count)))
        })
    }

    /// 임시로 골랐지만 남기는 기존 가전 수
    static func keptApplianceCount(_ objects: [LayeredObject]) -> Int {
        objects.filter { $0.layer == .temporary && $0.isAppliance }.count
    }

    /// 저장된 스캔 하나로 하우스트윈 파일(USDZ + 정보 파일)을 만든다.
    /// 물체 층은 objects.json(스캔 저장 때 가전 앞면·자리 깊이·글자·물체 인식까지 붙인 것) 그대로 쓴다.
    /// 하우스트윈 앱이 스캔을 마친 바로 뒤에 부른다(결과 화면을 거치지 않음).
    @concurrent
    static func make(scanID id: UUID, store: ScanStore) async throws -> Output {
        let loaded = try store.load(id: id)
        let file = loaded.objects
        let objects = file?.all ?? []
        let evidence = ScanEvidence.measure(points: loaded.points, structure: loaded.structure)
        var alignment = loaded.metadata.alignment
        if alignment != nil, alignment?.surfaceOffset == nil, !loaded.points.isEmpty {
            alignment = StructureAnalysis.alignment(points: loaded.points, structure: loaded.structure)
        }
        let sidecar = HouseTwinSidecar.make(
            scan: .init(id: id, createdAt: loaded.metadata.createdAt, appVersion: loaded.metadata.appVersion),
            objects: objects, walls: evidence.walls, floorHeight: file?.floorHeight, levels: evidence.levels,
            alignment: alignment, hasPoints: evidence.hasPoints)
        return try await make(packageURL: loaded.packageURL, objects: objects, sidecar: sidecar)
    }

    /// 새 임시 폴더에 `RoomPlan.usdz`를 만든다
    @concurrent
    static func make(packageURL: URL, objects: [LayeredObject], sidecar: HouseTwinSidecar? = nil) async throws -> Output {
        let roomURL = packageURL.appending(path: "room.json")
        guard FileManager.default.fileExists(atPath: roomURL.path) else { throw ExportError.noRoom }
        let filtered = try filteredRoomJSON(Data(contentsOf: roomURL), removing: temporaryRoomPlanIDs(objects))
        var sidecar = sidecar
        var json = filtered.data
        // 맞붙은 하부장 윗면을 LiDAR 상판 높이로 맞춘다(바꾼 값은 정보 파일 adjustments에 남는다)
        if let groups = sidecar?.joinedGroups, !groups.isEmpty {
            let leveled = try HouseTwinSidecar.levelCounters(roomJSON: json, groups: groups)
            json = leveled.data
            let earlier = sidecar?.adjustments ?? []
            sidecar?.adjustments = earlier + leveled.adjustments
        }
        // 정보 파일 상자를 USDZ와 같게 맞추고, USDZ 메시 이름 → UUID 표를 넣는다(장마다 UUID가 USDZ에 없음)
        try sidecar?.syncBoxes(roomJSON: json)
        sidecar?.usdzNames = try HouseTwinSidecar.usdzNames(roomJSON: json)
        let room = try JSONDecoder().decode(CapturedRoom.self, from: json)
        let dir = FileManager.default.temporaryDirectory.appending(path: "HouseTwin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: fileName)
        try room.export(to: url, exportOptions: .mesh)
        var sidecarURL: URL?
        if let sidecar {
            let s = dir.appending(path: HouseTwinSidecar.fileName)
            try HouseTwinSidecar.encoder.encode(sidecar).write(to: s, options: .atomic)
            sidecarURL = s
        }
        return Output(url: url, sidecarURL: sidecarURL, removed: filtered.removed, kept: filtered.kept,
                      keptAppliances: keptApplianceCount(objects))
    }
}

/// 벽마다 실제 벽면 위치·본 구간, 바닥·천장 높이 (모르는 값·하우스트윈 정보 파일에 쓴다)
nonisolated struct ScanEvidence: Sendable {
    var walls: [WallEvidence]
    var levels: StructureAnalysis.Levels?
    var hasPoints: Bool

    static let empty = ScanEvidence(walls: [], levels: nil, hasPoints: false)

    static func measure(points: [ScanPoint], structure: [StructurePrimitive]) -> ScanEvidence {
        let walls = structure.filter { $0.kind == .wall }
        return ScanEvidence(walls: points.isEmpty ? [] : WallEvidenceAnalysis.analyze(points: points, structure: structure),
                            levels: walls.isEmpty ? nil : StructureAnalysis.estimatedLevels(points: points, walls: walls),
                            hasPoints: !points.isEmpty)
    }
}
