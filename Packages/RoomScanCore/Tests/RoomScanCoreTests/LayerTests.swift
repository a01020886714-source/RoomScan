import Foundation
import Testing
import simd
@testable import RoomScanCore

@Suite("물체 층 나누기")
struct ObjectLayeringTests {
    func object(_ category: String, size: SIMD3<Float>, at center: SIMD3<Float> = SIMD3(0, 0, 0),
                floor: Float = 0, confidence: String = "high") -> StructurePrimitive {
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(center.x, floor + size.y / 2, center.z, 1)
        return StructurePrimitive(kind: .object, category: category, confidence: confidence,
                                  transform: t, dimensions: size)
    }

    func cluster(id: Int = 1, min: SIMD3<Float>, max: SIMD3<Float>, points: Int = 500) -> GeometryCluster {
        GeometryCluster(id: id, bounds: AxisAlignedBox(min: min, max: max), pointCount: points)
    }

    @Test("보통 크기 RoomPlan 가구는 가구·가전 층")
    func regularFurniture() {
        for (category, size) in [("table", SIMD3<Float>(1.3, 0.75, 0.6)), ("chair", SIMD3(0.5, 0.82, 0.55)),
                                 ("storage", SIMD3(3.2, 1.9, 0.45)), ("refrigerator", SIMD3(0.9, 1.8, 0.7))] {
            let o = ObjectLayering.classify(object(category, size: size), floorHeight: 0)
            #expect(o.layer == .fixed, "\(category)")
            #expect(o.source == .roomPlan)
            #expect(o.decidedBy == .rule)
        }
    }

    @Test("실측 오인식: 높이 0.54m '의자'는 임시 물체 후보 (3시 49분 스캔)")
    func lowChair() {
        let o = ObjectLayering.classify(object("chair", size: SIMD3(0.45, 0.54, 0.43)), floorHeight: 0)
        #expect(o.layer == .temporary)
        #expect(o.reason.contains("의자"))
    }

    @Test("작은 '수납장'(상자 크기)과 작고 낮은 '테이블'은 임시 물체 후보")
    func smallStorageAndTable() {
        #expect(ObjectLayering.classify(object("storage", size: SIMD3(0.45, 0.4, 0.35)), floorHeight: 0).layer == .temporary)
        #expect(ObjectLayering.classify(object("table", size: SIMD3(0.5, 0.3, 0.4)), floorHeight: 0).layer == .temporary)
        // 낮지만 넓은 거실 테이블은 그대로 가구
        #expect(ObjectLayering.classify(object("table", size: SIMD3(1.1, 0.4, 0.6)), floorHeight: 0).layer == .fixed)
    }

    @Test("바닥에 놓인 작고 낮은 LiDAR 덩어리는 임시 물체")
    func smallFloorCluster() {
        let c = cluster(min: SIMD3(-1, 0.03, -1), max: SIMD3(-0.32, 0.55, -0.52))
        let o = ObjectLayering.classify(c, floorHeight: 0)
        #expect(o.layer == .temporary)
        #expect(o.source == .lidar)
        #expect(o.id == "lidar:1")
        #expect(abs(o.dimensions.x - 0.68) < 1e-4 && abs(o.dimensions.y - 0.52) < 1e-4)
        #expect(abs((o.topAboveFloor ?? 0) - 0.55) < 1e-4)
    }

    @Test("크거나 높거나 바닥에서 뜬 LiDAR 덩어리는 확인 필요")
    func reviewClusters() {
        let large = cluster(min: SIMD3(0, 0.05, 0), max: SIMD3(1.65, 1.0, 1.5))
        let tall = cluster(min: SIMD3(0, 0.05, 0), max: SIMD3(0.4, 1.6, 0.5))
        let hanging = cluster(min: SIMD3(0, 1.4, 0), max: SIMD3(0.4, 1.9, 0.3))
        for c in [large, tall, hanging] {
            #expect(ObjectLayering.classify(c, floorHeight: 0).layer == .review)
        }
        // 바닥 높이를 모르면 단정하지 않는다
        let small = cluster(min: SIMD3(0, 0.03, 0), max: SIMD3(0.5, 0.5, 0.5))
        #expect(ObjectLayering.classify(small, floorHeight: nil).layer == .review)
    }

    @Test("바닥 높이 기준으로 판단한다 (월드 y가 바닥이 아님)")
    func floorOffset() {
        let floor: Float = -1.3
        let c = cluster(min: SIMD3(0, floor + 0.02, 0), max: SIMD3(0.5, floor + 0.5, 0.4))
        #expect(ObjectLayering.classify(c, floorHeight: floor).layer == .temporary)
        #expect(ObjectLayering.classify(c, floorHeight: 0).layer == .review)
    }

    @Test("사용자가 바꾼 층은 다시 분류해도 유지한다")
    func mergeKeepsUserChoice() {
        let structure = [object("chair", size: SIMD3(0.5, 0.82, 0.55)), object("chair", size: SIMD3(0.45, 0.54, 0.43))]
        let clusters = [cluster(min: SIMD3(2, 0, 2), max: SIMD3(2.5, 0.5, 2.5))]
        let rules = ObjectLayering.classify(structure: structure, clusters: clusters, floorHeight: 0)
        #expect(rules.map(\.layer) == [.fixed, .temporary, .temporary])

        var saved = rules
        saved[1].layer = .fixed
        saved[1].decidedBy = .user
        saved[2].layer = .review          // 규칙 결과로 저장된 값은 새 규칙이 덮는다
        let merged = ObjectLayering.merge(rules: rules, saved: saved)
        #expect(merged.map(\.layer) == [.fixed, .fixed, .temporary])
        #expect(merged[1].decidedBy == .user)
    }

    @Test("물체 목록 파일: 임시 물체는 공간 판단 목록에서 빠지고 따로 남는다")
    func layerFile() throws {
        let structure = [object("table", size: SIMD3(1.3, 0.75, 0.6)), object("chair", size: SIMD3(0.45, 0.54, 0.43))]
        let clusters = [cluster(min: SIMD3(2, 0, 2), max: SIMD3(2.5, 0.5, 2.5)),
                        cluster(id: 2, min: SIMD3(0, 0, 3), max: SIMD3(2, 1.5, 4))]
        let file = ObjectLayerFile(floorHeight: 0,
                                   objects: ObjectLayering.classify(structure: structure, clusters: clusters, floorHeight: 0))
        #expect(file.objects.map(\.category) == ["table", "unclassified"])
        #expect(file.objects.map(\.layer) == [.fixed, .review])
        #expect(file.temporary.count == 2)
        #expect(file.all.count == 4)

        let data = try JSONEncoder().encode(file)
        let decoded = try JSONDecoder().decode(ObjectLayerFile.self, from: data)
        #expect(decoded == file)
    }
}

@Suite("미분류 덩어리 나누기 (실측 반영)")
struct ClusterSplitTests {
    /// 벽 앞 커튼(벽에서 5cm)과 바닥 상자 두 개가 커튼을 통해 이어진 장면.
    /// 예전 방식(10cm 칸, 벽 근처 포함)은 한 덩어리가 됐다.
    @Test("벽에 붙은 점을 빼고 5cm 칸으로 묶으면 바닥 물건이 따로 남는다")
    func wallBandSplits() {
        let structure = SyntheticRoom.structure()
        var points: [ScanPoint] = []
        func fill(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, step: Float = 0.02) {
            var x = lo.x
            while x <= hi.x {
                var y = lo.y
                while y <= hi.y {
                    var z = lo.z
                    while z <= hi.z {
                        points.append(ScanPoint(position: SIMD3(x, y, z), color: SIMD3(200, 200, 200)))
                        z += step
                    }
                    y += step
                }
                x += step
            }
        }
        let backWall = -SyntheticRoom.depth / 2
        fill(SIMD3(-1.5, 0.1, backWall + 0.04), SIMD3(1.5, 2.0, backWall + 0.06))      // 커튼
        fill(SIMD3(-1.2, 0.05, backWall + 0.07), SIMD3(-0.8, 0.45, backWall + 0.45))  // 상자 A (커튼에 닿음)
        fill(SIMD3(0.6, 0.05, backWall + 0.07), SIMD3(1.0, 0.45, backWall + 0.45))    // 상자 B (커튼에 닿음)
        let labeled = points.map { var p = $0; p.label = .unclassified; return p }

        var old = StructureAnalysis.Options()
        old.clusterVoxel = 0.10
        old.clusterWallBand = 0
        #expect(StructureAnalysis.clusters(of: labeled, walls: structure, options: old).count == 1)

        let split = StructureAnalysis.clusters(of: labeled, walls: structure)
        #expect(split.count == 2)
        for c in split {
            #expect(c.bounds.size.x < 0.5 && c.bounds.size.y < 0.5)
        }
    }
}

@Suite("물체 목록 저장")
struct ObjectStoreTests {
    let root = URL(filePath: "/scans", directoryHint: .isDirectory)

    func analyzedContents() -> ScanPackageContents {
        let structure = SyntheticRoom.structure()
        let points = VoxelGrid.downsample(SyntheticRoom.points(spacing: 0.02), voxelSize: 0.02)
        let analysis = StructureAnalysis.analyze(points: points, structure: structure)
        let objects = ObjectLayering.classify(structure: structure, clusters: analysis.clusters,
                                              floorHeight: analysis.floorHeight)
        let meta = ScanMetadata(name: "층", outcome: .complete, pointCount: 0, voxelSize: 0.02,
                                structure: StructureSummary(), clusters: analysis.clusters)
        return ScanPackageContents(metadata: meta, points: analysis.points, structure: structure,
                                   objects: ObjectLayerFile(floorHeight: analysis.floorHeight, objects: objects))
    }

    @Test("합성 방: 테이블은 가구, 바닥의 0.5m 상자는 임시 물체로 저장되고 다시 열린다")
    func saveAndLoad() throws {
        let store = ScanStore(root: root, fileSystem: InMemoryFileSystem())
        let saved = try store.save(analyzedContents())
        #expect(saved.files.contains("objects.json"))
        #expect(saved.analysisVersion == ScanMetadata.currentAnalysisVersion)
        let loaded = try store.load(id: saved.id)
        let file = try #require(loaded.objects)
        #expect(abs((file.floorHeight ?? 1) - 0) < 0.03)
        #expect(file.objects.map(\.category) == ["table"])
        #expect(file.temporary.count == 1)
        #expect(file.temporary[0].source == .lidar)
    }

    @Test("층을 바꾸면 objects.json만 다시 쓰고 나머지는 그대로")
    func saveObjectsOnly() throws {
        let fs = InMemoryFileSystem()
        let store = ScanStore(root: root, fileSystem: fs)
        let saved = try store.save(analyzedContents())
        let before = try store.load(id: saved.id)
        var all = try #require(before.objects).all
        let i = try #require(all.firstIndex { $0.layer == .temporary })
        all[i].layer = .fixed
        all[i].decidedBy = .user
        try store.saveObjects(ObjectLayerFile(floorHeight: before.objects?.floorHeight, objects: all), for: saved.id)

        let after = try ScanStore(root: root, fileSystem: fs).load(id: saved.id)
        #expect(after.objects?.temporary.isEmpty == true)
        #expect(after.objects?.objects.contains { $0.decidedBy == .user } == true)
        #expect(after.points == before.points)
        #expect(after.metadata == before.metadata)
    }

    @Test("읽지 못하는 objects.json은 지우지 않고 따로 보관한 뒤 없는 것으로 본다")
    func unreadableObjectsPreserved() throws {
        let fs = InMemoryFileSystem()
        let store = ScanStore(root: root, fileSystem: fs)
        let saved = try store.save(analyzedContents())
        let url = store.packageURL(for: saved.id).appending(path: "objects.json")
        try fs.write(Data("{\"formatVersion\": 99}".utf8), to: url)

        let loaded = try store.load(id: saved.id)
        #expect(loaded.objects == nil)
        #expect(loaded.objectsReadError != nil)
        let kept = try store.preserveUnreadableObjects(for: saved.id)
        #expect(kept.hasPrefix("objects-unreadable-"))
        #expect(!fs.fileExists(at: url))
        #expect(String(decoding: try fs.read(from: store.packageURL(for: saved.id).appending(path: kept)), as: UTF8.self)
                    .contains("99"))
        #expect(try store.load(id: saved.id).objectsReadError == nil)
    }

    @Test("예전 패키지: objects.json이 없고 분석 버전이 없으면 다시 분석 대상")
    func legacyPackage() throws {
        let fs = InMemoryFileSystem()
        let store = ScanStore(root: root, fileSystem: fs)
        var contents = analyzedContents()
        contents.objects = nil
        contents.metadata.analysisVersion = nil
        let saved = try store.save(contents)
        let loaded = try store.load(id: saved.id)
        #expect(loaded.objects == nil)
        #expect(loaded.metadata.needsReanalysis)

        var meta = loaded.metadata
        meta.analysisVersion = ScanMetadata.currentAnalysisVersion
        let updated = try store.updateAnalysis(id: saved.id, points: loaded.points, metadata: meta,
                                               objects: ObjectLayerFile(floorHeight: 0, objects: []))
        #expect(!updated.needsReanalysis)
        #expect(updated.files.contains("objects.json"))
        #expect(try store.load(id: saved.id).objects != nil)
        #expect(throws: ScanStore.StoreError.self) {
            try store.saveObjects(ObjectLayerFile(floorHeight: 0, objects: []), for: UUID())
        }
    }
}

@Suite("가구 위에 얹힌 물건 (실측: 사물함 위 스티로폼)")
struct OnFurnitureTests {
    let floor: Float = -1.5

    /// 바닥 기준 높이로 RoomPlan 물체를 만든다. `yaw`로 돌릴 수 있다.
    func furniture(_ category: String, size: SIMD3<Float>, at c: SIMD2<Float>, yaw: Float = 0) -> StructurePrimitive {
        var t = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        t.columns.3 = SIMD4(c.x, floor + size.y / 2, c.y, 1)
        return StructurePrimitive(kind: .object, category: category, transform: t, dimensions: size)
    }

    func cluster(id: Int = 1, center c: SIMD2<Float>, bottom: Float, size: SIMD3<Float>) -> GeometryCluster {
        let lo = SIMD3(c.x - size.x / 2, floor + bottom, c.y - size.z / 2)
        return GeometryCluster(id: id, bounds: AxisAlignedBox(min: lo, max: lo + size), pointCount: 400)
    }

    func layer(_ c: GeometryCluster, on structure: [StructurePrimitive]) -> LayeredObject {
        ObjectLayering.classify(structure: structure, clusters: [c], floorHeight: floor).last!
    }

    @Test("실측 재현: 높이 1.88m 사물함 위 0.44×0.25×0.40m 덩어리는 임시 물체")
    func onTallStorage() {
        let locker = furniture("storage", size: SIMD3(3.47, 1.88, 0.57), at: SIMD2(0.8, -0.4), yaw: 0.98)
        let foam = cluster(center: SIMD2(0.8 + 1.2 * cos(0.98), -0.4 - 1.2 * sin(0.98)), bottom: 1.93,
                           size: SIMD3(0.44, 0.25, 0.40))
        let o = layer(foam, on: [locker])
        #expect(o.layer == .temporary)
        #expect(o.reason.contains("수납장") && o.reason.contains("위"))
    }

    @Test("테이블 위 물건(모니터·밥솥일 수 있음)은 그대로 확인 필요")
    func onTableStaysReview() {
        let table = furniture("table", size: SIMD3(1.3, 0.73, 0.6), at: SIMD2(0, 0))
        #expect(layer(cluster(center: SIMD2(0.2, 0), bottom: 0.76, size: SIMD3(0.38, 0.37, 0.36)), on: [table]).layer == .review)
    }

    @Test("낮은 수납장(조리대 높이) 위 물건은 가전일 수 있어 확인 필요")
    func onLowStorageStaysReview() {
        let counter = furniture("storage", size: SIMD3(2.0, 0.9, 0.6), at: SIMD2(0, 0))
        #expect(layer(cluster(center: SIMD2(0, 0), bottom: 0.92, size: SIMD3(0.5, 0.3, 0.4)), on: [counter]).layer == .review)
    }

    @Test("냉장고 위 물건(전자레인지일 수 있음)은 확인 필요")
    func onRefrigeratorStaysReview() {
        let fridge = furniture("refrigerator", size: SIMD3(0.9, 1.8, 0.7), at: SIMD2(0, 0))
        #expect(layer(cluster(center: SIMD2(0, 0), bottom: 1.82, size: SIMD3(0.5, 0.3, 0.4)), on: [fridge]).layer == .review)
    }

    @Test("받침 판단은 상자 높이가 아니라 바닥 기준 윗면 높이 (벽에 단 장 위 물건)")
    func wallCabinetTop() {
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(0, floor + 2.2 - 0.35, 0, 1)   // 높이 0.7m, 윗면 2.2m
        let upper = StructurePrimitive(kind: .object, category: "storage", transform: t, dimensions: SIMD3(1.2, 0.7, 0.35))
        #expect(layer(cluster(center: SIMD2(0, 0), bottom: 2.22, size: SIMD3(0.4, 0.3, 0.3)), on: [upper]).layer == .temporary)
    }

    @Test("크거나, 장 윗면과 떨어져 있거나, 장 밖에 있으면 확인 필요")
    func notResting() {
        let locker = furniture("storage", size: SIMD3(2.0, 1.9, 0.5), at: SIMD2(0, 0))
        let big = cluster(center: SIMD2(0, 0), bottom: 1.92, size: SIMD3(1.0, 0.3, 0.5))
        let tall = cluster(center: SIMD2(0, 0), bottom: 1.92, size: SIMD3(0.4, 0.7, 0.4))
        let gap = cluster(center: SIMD2(0, 0), bottom: 2.15, size: SIMD3(0.4, 0.3, 0.4))     // 25cm 위(벽걸이 등)
        let below = cluster(center: SIMD2(0, 0), bottom: 1.45, size: SIMD3(0.3, 0.4, 0.3))   // 장 앞면 위쪽
        let outside = cluster(center: SIMD2(0, 0.6), bottom: 1.92, size: SIMD3(0.4, 0.3, 0.3)) // 장 앞 허공
        for c in [big, tall, gap, below, outside] {
            #expect(layer(c, on: [locker]).layer == .review)
        }
    }
}
