import Foundation
import Testing
@testable import RoomScanCore

/// 메모리 파일 시스템 (테스트 전용). 실패 주입 가능.
final class InMemoryFileSystem: ScanFileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var directories: Set<String> = []
    var failWritesContaining: String?

    private func key(_ url: URL) -> String { url.standardizedFileURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }

    func createDirectory(at url: URL) throws {
        lock.withLock { _ = directories.insert(key(url)) }
    }

    func write(_ data: Data, to url: URL) throws {
        try lock.withLock {
            if let f = failWritesContaining, url.lastPathComponent.contains(f) {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            files[key(url)] = data
        }
    }

    func read(from url: URL) throws -> Data {
        try lock.withLock {
            guard let d = files[key(url)] else { throw CocoaError(.fileReadNoSuchFile) }
            return d
        }
    }

    func contentsOfDirectory(at url: URL) throws -> [URL] {
        lock.withLock {
            let base = key(url) + "/"
            let names = (Array(files.keys) + Array(directories))
                .filter { $0.hasPrefix(base) }
                .compactMap { $0.dropFirst(base.count).split(separator: "/").first.map(String.init) }
            return Set(names).sorted().map { url.appending(path: $0) }
        }
    }

    func moveItem(at source: URL, to destination: URL) throws {
        lock.withLock {
            let s = key(source), d = key(destination)
            for (k, v) in files where k == s || k.hasPrefix(s + "/") {
                files[d + k.dropFirst(s.count)] = v
                files[k] = nil
            }
            for k in directories where k == s || k.hasPrefix(s + "/") {
                directories.remove(k)
                directories.insert(d + k.dropFirst(s.count))
            }
        }
    }

    func removeItem(at url: URL) throws {
        lock.withLock {
            let s = key(url)
            files = files.filter { $0.key != s && !$0.key.hasPrefix(s + "/") }
            directories = directories.filter { $0 != s && !$0.hasPrefix(s + "/") }
        }
    }

    func fileExists(at url: URL) -> Bool {
        lock.withLock { files[key(url)] != nil || directories.contains(key(url)) }
    }

    var allPaths: [String] { lock.withLock { Array(files.keys).sorted() } }
}

@Suite("PLY")
struct PLYTests {
    @Test("인코딩 → 디코딩 왕복")
    func roundTrip() throws {
        let pts = [
            ScanPoint(position: SIMD3(1.25, -2.5, 3.125), color: SIMD3(1, 2, 3), label: .structure),
            ScanPoint(position: SIMD3(-0.001, 0, 1e6), color: SIMD3(255, 0, 128), label: .unclassified),
        ]
        let data = PointCloudPLY.encode(pts)
        #expect(String(data: data.prefix(3), encoding: .utf8) == "ply")
        #expect(try PointCloudPLY.decode(data) == pts)
    }

    @Test("빈 포인트")
    func empty() throws {
        #expect(try PointCloudPLY.decode(PointCloudPLY.encode([])).isEmpty)
    }

    @Test("잘린 파일은 오류")
    func truncated() {
        let data = PointCloudPLY.encode(SyntheticRoom.points(spacing: 0.5)).dropLast(3)
        #expect(throws: PointCloudPLY.Error.self) { try PointCloudPLY.decode(Data(data)) }
    }

    @Test("헤더 없는 데이터는 오류")
    func noHeader() {
        #expect(throws: PointCloudPLY.Error.missingHeader) { try PointCloudPLY.decode(Data("hello".utf8)) }
    }
}

@Suite("스캔 패키지 저장소")
struct StoreTests {
    let root = URL(filePath: "/scans", directoryHint: .isDirectory)

    func sample(outcome: ScanOutcome = .complete, date: Date = Date(timeIntervalSince1970: 1000)) -> ScanPackageContents {
        let points = Array(SyntheticRoom.points(spacing: 0.25).prefix(500))
        var diag = CaptureDiagnostics()
        diag.framesObserved = 120
        diag.framesWithDepth = 118
        diag.reject(.tracking)
        let meta = ScanMetadata(name: "테스트", createdAt: date, outcome: outcome, pointCount: 0, voxelSize: 0.02,
                                structure: StructureSummary(), diagnostics: diag)
        return ScanPackageContents(metadata: meta,
                                   points: outcome == .structureOnly ? [] : points,
                                   structure: outcome == .pointsOnly ? [] : SyntheticRoom.structure(),
                                   capturedRoomJSON: outcome == .pointsOnly ? nil : Data("{}".utf8),
                                   extraFiles: ["room.usdz": Data([1, 2, 3])])
    }

    @Test("저장 후 다시 열면 같은 내용 (한 스캔 ID 패키지)")
    func saveLoad() throws {
        let fs = InMemoryFileSystem()
        let store = ScanStore(root: root, fileSystem: fs)
        let contents = sample()
        let saved = try store.save(contents)
        #expect(saved.pointCount == 500)
        #expect(saved.structure.walls == 4)
        #expect(saved.files == ["metadata.json", "points.ply", "structure.json", "room.json", "room.usdz"])
        #expect(fs.allPaths.allSatisfy { $0.hasPrefix("scans/\(saved.id.uuidString)/") })

        // '재실행' = 새 저장소 인스턴스
        let reopened = ScanStore(root: root, fileSystem: fs)
        let loaded = try reopened.load(id: saved.id)
        #expect(loaded.metadata == saved)
        #expect(loaded.points == contents.points)
        #expect(loaded.structure == contents.structure)
        #expect(loaded.metadata.diagnostics.rejections(.tracking) == 1)
    }

    @Test("구조만 / 포인트만 패키지")
    func partialOutcomes() throws {
        let store = ScanStore(root: root, fileSystem: InMemoryFileSystem())
        let s = try store.save(sample(outcome: .structureOnly))
        let p = try store.save(sample(outcome: .pointsOnly))
        #expect(!s.files.contains("points.ply"))
        #expect(!p.files.contains("structure.json"))
        #expect(try store.load(id: s.id).points.isEmpty)
        #expect(try store.load(id: p.id).structure.isEmpty)
    }

    @Test("목록은 최신순이고 중간에 실패한 패키지는 보이지 않는다")
    func listSkipsPartial() throws {
        let fs = InMemoryFileSystem()
        let store = ScanStore(root: root, fileSystem: fs)
        let older = try store.save(sample(date: Date(timeIntervalSince1970: 10)))
        let newer = try store.save(sample(date: Date(timeIntervalSince1970: 20)))

        fs.failWritesContaining = "metadata"
        #expect(throws: CocoaError.self) { try store.save(sample(date: Date(timeIntervalSince1970: 30))) }
        fs.failWritesContaining = nil

        #expect(store.list().map(\.id) == [newer.id, older.id])
    }

    @Test("없는 스캔과 삭제")
    func missingAndDelete() throws {
        let store = ScanStore(root: root, fileSystem: InMemoryFileSystem())
        let saved = try store.save(sample())
        try store.delete(id: saved.id)
        #expect(store.list().isEmpty)
        #expect(throws: ScanStore.StoreError.notFound(saved.id)) { try store.load(id: saved.id) }
    }

    @Test("실제 파일 시스템에서도 왕복 (임시 폴더)")
    func realFileSystem() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "roomscan-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = ScanStore(root: tmp)
        let saved = try store.save(sample())
        let loaded = try ScanStore(root: tmp).load(id: saved.id)
        #expect(loaded.points.count == 500)
        #expect(FileManager.default.fileExists(atPath: tmp.appending(path: saved.id.uuidString).appending(path: "points.ply").path))
    }
}

@Suite("지연 시간 기록")
struct LatencyTests {
    @Test("백분위와 링 버퍼")
    func percentiles() {
        var r = LatencyRecorder(capacity: 100)
        for i in 1...100 { r.record(Double(i)) }
        let s = r.summary()!
        #expect(s.p50 == 51 || s.p50 == 50)
        #expect(s.p95 >= 95)
        #expect(s.max == 100)
        for _ in 0..<100 { r.record(1) }
        #expect(r.summary()!.p95 == 1)
        #expect(r.count == 200)
        #expect(r.summary()!.max == 100)
    }
}
