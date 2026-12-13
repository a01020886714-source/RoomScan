import Foundation

nonisolated public enum ScanOutcome: String, Codable, Sendable {
    /// 구조와 포인트 모두 확보
    case complete
    /// RoomPlan 구조만 확보 (깊이 포인트 없음)
    case structureOnly
    /// 포인트만 확보 (RoomPlan 구조 없음)
    case pointsOnly

    public var title: String {
        switch self {
        case .complete: "구조 + 포인트"
        case .structureOnly: "구조만"
        case .pointsOnly: "포인트만"
        }
    }
}

nonisolated public struct ScanMetadata: Codable, Sendable, Equatable, Identifiable {
    public static let currentFormatVersion = 1
    /// 2: 5cm 칸 + 벽 근처 제외 덩어리 나누기, 물체 층(objects.json)
    public static let currentAnalysisVersion = 2

    public var id: UUID
    public var formatVersion: Int
    /// 저장된 분석 방식. 예전 패키지에는 없다(= 1).
    public var analysisVersion: Int?
    public var name: String
    public var createdAt: Date
    public var appVersion: String
    /// 가전 둘레를 더 촘촘하게 남긴 복셀 크기(m). 예전 스캔은 nil(모두 `voxelSize`)
    public var detailVoxelSize: Float?
    public var deviceModel: String
    public var outcome: ScanOutcome
    /// 합성 테스트 데이터 여부(실제 스캔이 아님)
    public var isSynthetic: Bool
    public var pointCount: Int
    public var voxelSize: Float
    public var structure: StructureSummary
    public var clusters: [GeometryCluster]
    public var alignment: AlignmentReport?
    public var diagnostics: CaptureDiagnostics
    public var notes: [String]
    public var files: [String]

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), appVersion: String = "",
                deviceModel: String = "", outcome: ScanOutcome, isSynthetic: Bool = false,
                pointCount: Int, voxelSize: Float, structure: StructureSummary,
                clusters: [GeometryCluster] = [], alignment: AlignmentReport? = nil,
                diagnostics: CaptureDiagnostics = CaptureDiagnostics(), notes: [String] = [],
                files: [String] = []) {
        self.id = id
        self.formatVersion = Self.currentFormatVersion
        self.analysisVersion = Self.currentAnalysisVersion
        self.name = name
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.deviceModel = deviceModel
        self.outcome = outcome
        self.isSynthetic = isSynthetic
        self.pointCount = pointCount
        self.voxelSize = voxelSize
        self.structure = structure
        self.clusters = clusters
        self.alignment = alignment
        self.diagnostics = diagnostics
        self.notes = notes
        self.files = files
    }

    /// 구조와 포인트가 모두 있는데 예전 방식으로 분석된 패키지
    public var needsReanalysis: Bool {
        outcome == .complete && (analysisVersion ?? 1) < Self.currentAnalysisVersion
    }
}

/// 저장할 스캔 한 건의 내용.
nonisolated public struct ScanPackageContents: Sendable {
    public var metadata: ScanMetadata
    public var points: [ScanPoint]
    public var structure: [StructurePrimitive]
    /// RoomPlan `CapturedRoom` JSON (원본 보존, 앱 레이어에서 인코딩)
    public var capturedRoomJSON: Data?
    /// 추가 파일 (예: room.usdz)
    public var extraFiles: [String: Data]
    /// 층이 붙은 물체 목록 (objects.json)
    public var objects: ObjectLayerFile?
    /// 가전 위에서 읽은 제품 글자 (text.json). 비어 있으면 파일을 만들지 않는다
    public var textSightings: [TextSighting]
    /// 기기 안 물체 탐지 결과 (detections.json). 비어 있으면 파일을 만들지 않는다
    public var detections: [ObjectSighting]

    public init(metadata: ScanMetadata, points: [ScanPoint], structure: [StructurePrimitive],
                capturedRoomJSON: Data? = nil, extraFiles: [String: Data] = [:], objects: ObjectLayerFile? = nil,
                textSightings: [TextSighting] = [], detections: [ObjectSighting] = []) {
        self.textSightings = textSightings
        self.detections = detections
        self.metadata = metadata
        self.points = points
        self.structure = structure
        self.capturedRoomJSON = capturedRoomJSON
        self.extraFiles = extraFiles
        self.objects = objects
    }
}

nonisolated public struct LoadedScan: Sendable {
    public var metadata: ScanMetadata
    public var points: [ScanPoint]
    public var structure: [StructurePrimitive]
    public var packageURL: URL
    /// objects.json. 없거나 읽지 못하면 nil
    public var objects: ObjectLayerFile?
    /// objects.json이 있는데 읽지 못했을 때의 이유. 이때 파일을 덮어쓰면 사용자가 고른 층을 잃으므로
    /// 먼저 `preserveUnreadableObjects`로 보관해야 한다.
    public var objectsReadError: String?
    /// text.json. 없거나 읽지 못하면 비어 있다(물체에 붙일 글자가 없을 뿐 스캔은 연다)
    public var textSightings: [TextSighting] = []
    /// detections.json. 없거나 읽지 못하면 비어 있다
    public var detections: [ObjectSighting] = []
}

// MARK: - 파일 시스템 경계

nonisolated public protocol ScanFileSystem: Sendable {
    func createDirectory(at url: URL) throws
    func write(_ data: Data, to url: URL) throws
    func read(from url: URL) throws -> Data
    func contentsOfDirectory(at url: URL) throws -> [URL]
    func moveItem(at source: URL, to destination: URL) throws
    func removeItem(at url: URL) throws
    func fileExists(at url: URL) -> Bool
}

nonisolated public struct LocalScanFileSystem: ScanFileSystem {
    public init() {}

    public func createDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public func read(from url: URL) throws -> Data {
        try Data(contentsOf: url, options: .mappedIfSafe)
    }

    public func contentsOfDirectory(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    }

    public func moveItem(at source: URL, to destination: URL) throws {
        try FileManager.default.moveItem(at: source, to: destination)
    }

    public func removeItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    public func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}

// MARK: - 스캔 패키지 저장소

/// 한 스캔 ID = 한 폴더 `<root>/<UUID>/`
/// - metadata.json  : ScanMetadata
/// - structure.json : [StructurePrimitive] (구조가 있을 때)
/// - room.json      : RoomPlan CapturedRoom 원본 (있을 때)
/// - points.ply     : 컬러 포인트 (있을 때)
/// - objects.json   : 층이 붙은 물체 목록 (있을 때)
/// - text.json      : 가전 위에서 읽은 제품 글자 [TextSighting] (있을 때)
/// - detections.json: 기기 안 물체 탐지 이름·위치 [ObjectSighting] (있을 때, 영상 없음)
/// - 추가 파일 (room.usdz 등)
///
/// `<UUID>.partial`에 모두 쓴 뒤 이름을 바꿔, 중간에 끊긴 패키지는 목록에 나타나지 않는다.
nonisolated public struct ScanStore: Sendable {
    public enum StoreError: Error, Equatable {
        case notFound(UUID)
        case corrupt(String)
    }

    public static let metadataFile = "metadata.json"
    public static let structureFile = "structure.json"
    public static let roomFile = "room.json"
    public static let pointsFile = "points.ply"
    public static let objectsFile = "objects.json"
    public static let textFile = "text.json"
    public static let detectionsFile = "detections.json"

    public let root: URL
    private let fs: any ScanFileSystem

    public init(root: URL, fileSystem: any ScanFileSystem = LocalScanFileSystem()) {
        self.root = root
        self.fs = fileSystem
    }

    public static func defaultRoot() -> URL {
        URL.documentsDirectory.appending(path: "Scans", directoryHint: .isDirectory)
    }

    public func packageURL(for id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    @discardableResult
    public func save(_ contents: ScanPackageContents) throws -> ScanMetadata {
        var metadata = contents.metadata
        let id = metadata.id
        let final = packageURL(for: id)
        let partial = root.appending(path: id.uuidString + ".partial", directoryHint: .isDirectory)

        if fs.fileExists(at: partial) { try fs.removeItem(at: partial) }
        try fs.createDirectory(at: partial)

        var files: [String] = []
        if !contents.points.isEmpty {
            try fs.write(PointCloudPLY.encode(contents.points), to: partial.appending(path: Self.pointsFile))
            files.append(Self.pointsFile)
        }
        if !contents.structure.isEmpty {
            try fs.write(Self.encoder.encode(contents.structure), to: partial.appending(path: Self.structureFile))
            files.append(Self.structureFile)
        }
        if let room = contents.capturedRoomJSON {
            try fs.write(room, to: partial.appending(path: Self.roomFile))
            files.append(Self.roomFile)
        }
        if let objects = contents.objects {
            try fs.write(Self.encoder.encode(objects), to: partial.appending(path: Self.objectsFile))
            files.append(Self.objectsFile)
        }
        if !contents.textSightings.isEmpty {
            try fs.write(Self.encoder.encode(contents.textSightings), to: partial.appending(path: Self.textFile))
            files.append(Self.textFile)
        }
        if !contents.detections.isEmpty {
            try fs.write(Self.encoder.encode(contents.detections), to: partial.appending(path: Self.detectionsFile))
            files.append(Self.detectionsFile)
        }
        for (name, data) in contents.extraFiles.sorted(by: { $0.key < $1.key }) {
            try fs.write(data, to: partial.appending(path: name))
            files.append(name)
        }
        metadata.pointCount = contents.points.count
        metadata.structure = StructureSummary(contents.structure)
        metadata.files = [Self.metadataFile] + files
        try fs.write(Self.encoder.encode(metadata), to: partial.appending(path: Self.metadataFile))

        if fs.fileExists(at: final) { try fs.removeItem(at: final) }
        try fs.moveItem(at: partial, to: final)
        return metadata
    }

    /// 완성된 패키지의 메타데이터 목록(최신순). 깨진 패키지는 건너뛴다.
    public func list() -> [ScanMetadata] {
        guard let entries = try? fs.contentsOfDirectory(at: root) else { return [] }
        return entries
            .filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .compactMap { url in
                guard let data = try? fs.read(from: url.appending(path: Self.metadataFile)) else { return nil }
                return try? Self.decoder.decode(ScanMetadata.self, from: data)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func load(id: UUID) throws -> LoadedScan {
        let dir = packageURL(for: id)
        let metaURL = dir.appending(path: Self.metadataFile)
        guard fs.fileExists(at: metaURL) else { throw StoreError.notFound(id) }
        let metadata: ScanMetadata
        do {
            metadata = try Self.decoder.decode(ScanMetadata.self, from: fs.read(from: metaURL))
        } catch {
            throw StoreError.corrupt("metadata.json: \(error)")
        }
        var points: [ScanPoint] = []
        if metadata.files.contains(Self.pointsFile) {
            points = try PointCloudPLY.decode(fs.read(from: dir.appending(path: Self.pointsFile)))
        }
        var structure: [StructurePrimitive] = []
        if metadata.files.contains(Self.structureFile) {
            structure = try Self.decoder.decode([StructurePrimitive].self,
                                                from: fs.read(from: dir.appending(path: Self.structureFile)))
        }
        let objectsURL = dir.appending(path: Self.objectsFile)
        var objects: ObjectLayerFile?
        var objectsReadError: String?
        if fs.fileExists(at: objectsURL) {
            do {
                objects = try Self.decoder.decode(ObjectLayerFile.self, from: fs.read(from: objectsURL))
            } catch {
                objectsReadError = "\(error)"
            }
        }
        var text: [TextSighting] = []
        if metadata.files.contains(Self.textFile),
           let data = try? fs.read(from: dir.appending(path: Self.textFile)) {
            text = (try? Self.decoder.decode([TextSighting].self, from: data)) ?? []
        }
        var detections: [ObjectSighting] = []
        if metadata.files.contains(Self.detectionsFile),
           let data = try? fs.read(from: dir.appending(path: Self.detectionsFile)) {
            detections = (try? Self.decoder.decode([ObjectSighting].self, from: data)) ?? []
        }
        return LoadedScan(metadata: metadata, points: points, structure: structure, packageURL: dir,
                          objects: objects, objectsReadError: objectsReadError, textSightings: text,
                          detections: detections)
    }

    /// 읽지 못하는 objects.json을 지우지 않고 `objects-unreadable-<시각>.json`으로 옮긴다. 옮긴 파일 이름을 돌려준다.
    @discardableResult
    public func preserveUnreadableObjects(for id: UUID, now: Date = Date()) throws -> String {
        let dir = packageURL(for: id)
        let stamp = Int(now.timeIntervalSince1970 * 1000)
        let name = "objects-unreadable-\(stamp).json"
        try fs.moveItem(at: dir.appending(path: Self.objectsFile), to: dir.appending(path: name))
        return name
    }

    /// 물체 층만 바꿔 저장한다(사용자가 층을 바꿨을 때). 다른 파일은 그대로 둔다.
    @discardableResult
    public func saveObjects(_ objects: ObjectLayerFile, for id: UUID) throws -> ScanMetadata {
        try update(id: id, points: nil, metadata: nil, objects: objects)
    }

    /// 예전 방식으로 분석된 패키지를 새 분석 결과로 바꾼다. room.json·room.usdz·structure.json은 그대로 둔다.
    /// 파일마다 원자적으로 쓰고 metadata.json을 마지막에 써서, 중간에 끊기면 다음에 다시 분석한다.
    @discardableResult
    public func updateAnalysis(id: UUID, points: [ScanPoint], metadata: ScanMetadata,
                               objects: ObjectLayerFile) throws -> ScanMetadata {
        try update(id: id, points: points, metadata: metadata, objects: objects)
    }

    private func update(id: UUID, points: [ScanPoint]?, metadata new: ScanMetadata?,
                        objects: ObjectLayerFile) throws -> ScanMetadata {
        let dir = packageURL(for: id)
        let metaURL = dir.appending(path: Self.metadataFile)
        guard fs.fileExists(at: metaURL) else { throw StoreError.notFound(id) }
        var metadata: ScanMetadata
        if let new {
            metadata = new
        } else {
            do {
                metadata = try Self.decoder.decode(ScanMetadata.self, from: fs.read(from: metaURL))
            } catch {
                throw StoreError.corrupt("metadata.json: \(error)")
            }
        }
        if let points, !points.isEmpty {
            try fs.write(PointCloudPLY.encode(points), to: dir.appending(path: Self.pointsFile))
            metadata.pointCount = points.count
        }
        try fs.write(Self.encoder.encode(objects), to: dir.appending(path: Self.objectsFile))
        if !metadata.files.contains(Self.objectsFile) { metadata.files.append(Self.objectsFile) }
        try fs.write(Self.encoder.encode(metadata), to: metaURL)
        return metadata
    }

    public func delete(id: UUID) throws {
        let dir = packageURL(for: id)
        guard fs.fileExists(at: dir) else { throw StoreError.notFound(id) }
        try fs.removeItem(at: dir)
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }

    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        d.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return d
    }
}
