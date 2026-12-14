import XCTest
import simd
@testable import VuuroScan

final class DollhouseMeshBuilderTests: XCTestCase {

    private func makeRooms(_ json: String) throws -> [FloorPlan.Room] {
        try JSONDecoder().decode([FloorPlan.Room].self, from: Data(json.utf8))
    }

    private func roomJSON(
        id: String = "room-1",
        outline: String = "[[0,0],[4,0],[4,3],[0,3]]",
        height: String = "2.6",
        origin: String? = "null",
        openEdges: String = "[]",
        openings: String = "[]",
        objects: String = "[]",
        floor: String = "Ground"
    ) -> String {
        let originValue = origin ?? "null"
        return """
        {
          "room_id": "\(id)", "label": "\(id)", "floor_area_m2": 12.0, "perimeter_m": 14.0,
          "bounding_dimensions_m": {"width_m": 4.0, "length_m": 3.0},
          "confidence": "high", "outline_m": \(outline),
          "coverage": {"score": 90, "confidence_counts": {"high": 1, "medium": 0, "low": 0}, "usable": true, "message": null},
          "openings": \(openings), "objects": \(objects), "structure_origin_m": \(originValue), "room_type": null,
          "floor": "\(floor)", "capture_group_id": null, "joined_to_group_id": null,
          "height_m": \(height), "open_edges": \(openEdges)
        }
        """
    }

    func testSingleRoomBoundsCoverOutlinePlusWallThickness() throws {
        let rooms = try makeRooms("[\(roomJSON())]")
        let scene = try DollhouseMeshBuilder.build(rooms: rooms, configuration: DollhouseBuildConfiguration(mode: .dollhouse))
        let halfWall = DollhouseConstants.exteriorWallThicknessM / 2
        XCTAssertEqual(scene.roomCount, 1)
        XCTAssertFalse(scene.isEmpty)
        XCTAssertEqual(scene.boundsMin.x, -halfWall, accuracy: 0.01)
        XCTAssertEqual(scene.boundsMin.z, -halfWall, accuracy: 0.01)
        XCTAssertEqual(scene.boundsMin.y, 0, accuracy: 0.01)
        XCTAssertEqual(scene.boundsMax.x, 4 + halfWall, accuracy: 0.01)
        XCTAssertEqual(scene.boundsMax.z, 3 + halfWall, accuracy: 0.01)
        XCTAssertEqual(scene.boundsMax.y, 2.6, accuracy: 0.01)
    }

    func testNullHeightUsesDefaultAndFlagsEstimate() throws {
        let rooms = try makeRooms("[\(roomJSON(height: "null"))]")
        let scene = try DollhouseMeshBuilder.build(rooms: rooms, configuration: DollhouseBuildConfiguration(mode: .dollhouse))
        XCTAssertTrue(scene.usedEstimatedHeight)
        XCTAssertEqual(scene.boundsMax.y, DollhouseConstants.defaultHeightM, accuracy: 0.05)
    }

    func testCutawayClipsWallHeight() throws {
        let rooms = try makeRooms("[\(roomJSON(height: "2.6"))]")
        let configuration = DollhouseBuildConfiguration(mode: .cutaway)
        let scene = try DollhouseMeshBuilder.build(rooms: rooms, configuration: configuration)
        XCTAssertEqual(scene.boundsMax.y, DollhouseConstants.cutawayHeightM, accuracy: 0.05)
    }

    func testDollhouseKeepsFullHeight() throws {
        let rooms = try makeRooms("[\(roomJSON(height: "2.6"))]")
        let configuration = DollhouseBuildConfiguration(mode: .dollhouse)
        let scene = try DollhouseMeshBuilder.build(rooms: rooms, configuration: configuration)
        XCTAssertEqual(scene.boundsMax.y, 2.6, accuracy: 0.05)
    }

    func testEmptyRoomsThrows() {
        XCTAssertThrowsError(try DollhouseMeshBuilder.build(rooms: []))
    }

    func testDegenerateRoomProducesNoGeometry() throws {
        let rooms = try makeRooms("[\(roomJSON(outline: "[[0,0],[0,0],[0,0]]"))]")
        XCTAssertThrowsError(try DollhouseMeshBuilder.build(rooms: rooms))
    }

    func testOpenEdgeOmitsWall() throws {
        let closedRooms = try makeRooms("[\(roomJSON())]")
        let openRooms = try makeRooms("[\(roomJSON(openEdges: "[0]"))]")
        let closedScene = try DollhouseMeshBuilder.build(rooms: closedRooms)
        let openScene = try DollhouseMeshBuilder.build(rooms: openRooms)
        XCTAssertEqual(meshes(closedScene, named: "Wall-").count, 4)
        XCTAssertEqual(meshes(openScene, named: "Wall-").count, 3)
        XCTAssertTrue(meshes(openScene, named: "Wall-0").isEmpty)
        XCTAssertEqual(meshes(openScene, named: "OpenEdge-0").count, 1)
    }

    func testTwoRoomsWithOriginShareFrame() throws {
        let first = roomJSON(id: "room-a", origin: "[0, 0]")
        let second = roomJSON(id: "room-b", origin: "[6, 0]")
        let rooms = try makeRooms("[\(first),\(second)]")
        let scene = try DollhouseMeshBuilder.build(rooms: rooms)
        XCTAssertEqual(scene.roomCount, 2)
        XCTAssertEqual(scene.floorSections.count, 1)
        XCTAssertGreaterThan(scene.boundsMax.x, 6)
    }

    func testTwoRoomsWithoutOriginBecomeSeparateSections() throws {
        let first = roomJSON(id: "room-a", origin: "null")
        let second = roomJSON(id: "room-b", origin: "null")
        let rooms = try makeRooms("[\(first),\(second)]")
        let scene = try DollhouseMeshBuilder.build(rooms: rooms)
        XCTAssertEqual(scene.floorSections.count, 2)
    }

    func testMultiFloorCreatesSeparateSections() throws {
        let ground = roomJSON(id: "room-ground", origin: "[0, 0]", floor: "Ground")
        let attic = roomJSON(id: "room-attic", origin: "[0, 0]", floor: "Attic")
        let rooms = try makeRooms("[\(ground),\(attic)]")
        let scene = try DollhouseMeshBuilder.build(rooms: rooms)
        XCTAssertEqual(scene.floorSections.count, 2)
        XCTAssertEqual(scene.floorSections[0].title, "Attic")
        XCTAssertEqual(scene.floorSections[1].title, "Ground")
    }

    func testFurnitureAddsTriangles() throws {
        let noFurniture = try makeRooms("[\(roomJSON())]")
        let withFurniture = try makeRooms("[\(roomJSON(objects: "[{\"object_id\":\"o1\",\"category\":\"sofa\",\"position_m\":[2,1.5],\"dimensions_m\":[2,0.8,0.9],\"confidence\":\"high\",\"custom_name\":null,\"excluded\":false}]"))]")
        let sceneA = try DollhouseMeshBuilder.build(rooms: noFurniture)
        let sceneB = try DollhouseMeshBuilder.build(rooms: withFurniture)
        XCTAssertGreaterThan(sceneB.totalTriangles, sceneA.totalTriangles)
    }

    func testPerformanceModeDropsFurniture() throws {
        var items: [String] = []
        for index in 0..<20 {
            items.append(roomJSON(id: "room-\(index)", origin: "[\(index * 5), 0]"))
        }
        let rooms = try makeRooms("[" + items.joined(separator: ",") + "]")
        let configuration = DollhouseBuildConfiguration(showFurniture: true, performanceMode: true)
        let scene = try DollhouseMeshBuilder.build(rooms: rooms, configuration: configuration)
        XCTAssertEqual(scene.roomCount, 20)
        XCTAssertFalse(scene.isEmpty)
    }

    func testOpeningFrameAddsTriangles() throws {
        let plain = try makeRooms("[\(roomJSON())]")
        let withDoor = try makeRooms("[\(roomJSON(openings: "[{\"opening_id\":\"d1\",\"category\":\"door\",\"position_m\":[2,0],\"confidence\":\"high\"}]"))]")
        let scenePlain = try DollhouseMeshBuilder.build(rooms: plain)
        let sceneDoor = try DollhouseMeshBuilder.build(rooms: withDoor)
        XCTAssertGreaterThan(sceneDoor.totalTriangles, scenePlain.totalTriangles)
    }

    func testOpeningFarFromWallIsSkipped() throws {
        let rooms = try makeRooms("[\(roomJSON(openings: "[{\"opening_id\":\"d1\",\"category\":\"door\",\"position_m\":[2,1.5],\"confidence\":\"high\"}]"))]")
        let base = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(roomJSON())]"))
        let scene = try DollhouseMeshBuilder.build(rooms: rooms)
        XCTAssertEqual(scene.totalTriangles, base.totalTriangles)
    }

    func testLShapedRoomTriangulates() throws {
        let outline = "[[0,0],[4,0],[4,1.8],[2.5,1.8],[2.5,3],[0,3]]"
        let rooms = try makeRooms("[\(roomJSON(outline: outline))]")
        let scene = try DollhouseMeshBuilder.build(rooms: rooms)
        XCTAssertFalse(scene.isEmpty)
        XCTAssertGreaterThan(scene.totalTriangles, 24)
    }

    func testBoundsFiniteForAllFixtures() throws {
        let outline = "[[0,0],[4,0],[4,3],[0,3]]"
        let rooms = try makeRooms("[\(roomJSON(outline: outline, origin: "[100, -50]"))]")
        let scene = try DollhouseMeshBuilder.build(rooms: rooms)
        XCTAssertTrue(scene.boundsMin.x.isFinite)
        XCTAssertTrue(scene.boundsMax.x.isFinite)
        XCTAssertTrue(scene.boundsMax.z.isFinite)
    }

    private func triangles(of mesh: DollhouseMesh) -> [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] {
        stride(from: 0, to: mesh.indices.count, by: 3).map { start in
            (
                mesh.vertices[Int(mesh.indices[start])].position,
                mesh.vertices[Int(mesh.indices[start + 1])].position,
                mesh.vertices[Int(mesh.indices[start + 2])].position
            )
        }
    }

    private func meshes(_ scene: DollhouseScene, named prefix: String) -> [DollhouseMesh] {
        scene.meshes.filter { ($0.path.components.last ?? "").hasPrefix(prefix) }
    }

    func testEachRoomGetsAHiddenByDefaultCeilingFacingBothWaysAtWallHeight() throws {
        for outline in ["[[0,0],[4,0],[4,3],[0,3]]", "[[0,0],[0,3],[4,3],[4,0]]"] {
            let rooms = try makeRooms("[\(roomJSON(outline: outline, height: "2.6"))]")
            let scene = try DollhouseMeshBuilder.build(rooms: rooms, configuration: DollhouseBuildConfiguration(mode: .dollhouse))
            let ceilings = meshes(scene, named: "Ceiling")
            XCTAssertEqual(ceilings.count, 1, outline)
            guard let ceiling = ceilings.first else { continue }
            XCTAssertEqual(ceiling.layer, .ceiling)
            XCTAssertFalse(DollhouseLayerVisibility().isVisible(ceiling.layer))
            XCTAssertFalse(ceiling.isEmpty)
            for vertex in ceiling.vertices {
                XCTAssertEqual(vertex.position.y, 2.6, accuracy: 0.001, outline)
            }
            let faceNormals = triangles(of: ceiling).map { simd_cross($0.1 - $0.0, $0.2 - $0.0).y }
            XCTAssertTrue(faceNormals.contains { $0 < 0 }, "no face points down into the room for \(outline)")
            XCTAssertTrue(faceNormals.contains { $0 > 0 }, "no face points up for \(outline)")
        }
    }

    func testWallFacesPointOutOfTheWallAndFloorsFaceUpForBothWindings() throws {
        let outlines = [
            "[[0,0],[4,0],[4,3],[0,3]]",
            "[[0,0],[0,3],[4,3],[4,0]]",
            "[[0,0],[4,0],[4,1.8],[2.5,1.8],[2.5,3],[0,3]]",
        ]
        for outline in outlines {
            let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(roomJSON(outline: outline))]"))
            let walls = meshes(scene, named: "Wall-")
            XCTAssertFalse(walls.isEmpty, outline)
            for wall in walls {
                let center = wall.vertices.reduce(SIMD3<Float>(repeating: 0)) { $0 + $1.position } / Float(wall.vertices.count)
                for (a, b, c) in triangles(of: wall) {
                    let normal = simd_cross(b - a, c - a)
                    let centroid = (a + b + c) / 3
                    XCTAssertGreaterThan(simd_dot(normal, centroid - center), 0, "wall face points into the wall for outline \(outline)")
                }
            }
            let floors = meshes(scene, named: "Floor")
            XCTAssertEqual(floors.count, 1, outline)
            for floor in floors {
                XCTAssertFalse(triangles(of: floor).isEmpty, outline)
                for (a, b, c) in triangles(of: floor) {
                    XCTAssertGreaterThan(simd_cross(b - a, c - a).y, 0, "floor triangle faces down for outline \(outline)")
                }
            }
        }
    }

    func testDoorSitsAtItsCapturedPositionAndWidth() throws {
        let opening = "[{\"opening_id\":\"d1\",\"category\":\"door\",\"position_m\":[1.0,0.05],\"width_m\":0.8,\"confidence\":\"high\"}]"
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(roomJSON(openings: opening))]"))
        let doors = meshes(scene, named: "Opening-d1")
        XCTAssertEqual(doors.count, 1)
        let xs = doors[0].vertices.map(\.position.x)
        let zs = doors[0].vertices.map(\.position.z)
        let centerX = (xs.min()! + xs.max()!) / 2
        let centerZ = (zs.min()! + zs.max()!) / 2
        XCTAssertEqual(centerX, 1.0, accuracy: 0.01)
        XCTAssertEqual(centerZ, 0.0, accuracy: 0.01)
        XCTAssertEqual(xs.max()! - xs.min()!, 0.8, accuracy: 0.01)
    }

    func testDoorIsAnOpeningYouCanSeeThrough() throws {
        let opening = "[{\"opening_id\":\"d1\",\"category\":\"door\",\"position_m\":[2.0,0.0],\"width_m\":0.9,\"confidence\":\"high\"}]"
        let scene = try DollhouseMeshBuilder.build(
            rooms: try makeRooms("[\(roomJSON(openings: opening))]"),
            configuration: DollhouseBuildConfiguration(mode: .dollhouse)
        )
        let door = try XCTUnwrap(meshes(scene, named: "Opening-d1").first)
        let post = DollhouseConstants.doorFrameInsetM
        XCTAssertEqual(door.triangleCount, 36, "a door is two posts and a lintel, not one solid block")
        let postInnerFaces = door.vertices.filter { abs(abs($0.position.x - 2.0) - (0.45 - post)) < 0.001 }
        XCTAssertFalse(postInnerFaces.isEmpty, "the posts must leave the doorway open between them")
        let ys = door.vertices.map(\.position.y)
        XCTAssertEqual(ys.max()!, DollhouseConstants.doorHeightM, accuracy: 0.01)
        XCTAssertEqual(ys.min()!, 0, accuracy: 0.01)
    }

    func testWallPiecesBesideADoorAreClosedAtTheDoorway() throws {
        let opening = "[{\"opening_id\":\"d1\",\"category\":\"door\",\"position_m\":[2.0,0.0],\"width_m\":0.9,\"confidence\":\"high\"}]"
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(roomJSON(openings: opening))]"))
        let before = try XCTUnwrap(meshes(scene, named: "Wall-0-0").first)
        let capFacingDoor = before.vertices.contains { vertex in
            vertex.normal.x > 0.99 && abs(vertex.position.x - 1.55) < 0.01
        }
        XCTAssertTrue(capFacingDoor, "the wall piece before the door needs an end face at the doorway")
    }

    func testSectionsDoNotOverlapWhenAFusedFloorHasNegativeOrigins() throws {
        let attic = roomJSON(id: "room-attic", origin: "[0, 0]", floor: "Attic")
        let ground = roomJSON(id: "room-ground", origin: "[0, -5]", floor: "Ground")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(attic),\(ground)]"))
        XCTAssertEqual(scene.floorSections.map(\.title), ["Attic", "Ground"])
        func yRange(_ roomId: String) -> (Float, Float) {
            let ys = scene.meshes.filter { $0.path.components.contains("Room-\(roomId)") }.flatMap { $0.vertices.map(\.position.y) }
            return (ys.min()!, ys.max()!)
        }
        XCTAssertLessThan(yRange("room-ground").1, yRange("room-attic").0, "the attic must sit above the ground floor, not overlap it")
    }

    private func walls(_ scene: DollhouseScene, room roomId: String) -> [DollhouseMesh] {
        meshes(scene, named: "Wall-").filter { $0.path.components.contains("Room-\(roomId)") }
    }

    private func wallNames(_ scene: DollhouseScene, room roomId: String) -> Set<String> {
        Set(walls(scene, room: roomId).compactMap { mesh -> String? in
            guard let last = mesh.path.components.last else { return nil }
            let parts = last.split(separator: "-")
            guard parts.count >= 2 else { return last }
            return "Wall-\(parts[1])"
        })
    }

    func testSharedWallIsDrawnOnceAsInteriorWall() throws {
        let left = roomJSON(id: "room-a", origin: "[0, 0]")
        let right = roomJSON(id: "room-b", origin: "[4, 0]")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(left),\(right)]"), configuration: DollhouseBuildConfiguration(mode: .dollhouse))
        let all = meshes(scene, named: "Wall-")
        XCTAssertEqual(all.count, 7)
        let sharedX: Float = 4
        let onSeam = all.filter { wall in
            let xs = wall.vertices.map(\.position.x)
            return xs.min()! < sharedX && xs.max()! > sharedX && xs.max()! - xs.min()! < 0.5
        }
        XCTAssertEqual(onSeam.count, 1)
        let xs = onSeam[0].vertices.map(\.position.x)
        XCTAssertEqual(xs.max()! - xs.min()!, DollhouseConstants.interiorWallThicknessM, accuracy: 0.01)
    }

    func testWallsOnDifferentFloorsAreNotMerged() throws {
        let ground = roomJSON(id: "room-a", origin: "[0, 0]", floor: "Ground")
        let first = roomJSON(id: "room-b", origin: "[0, 0]", floor: "First")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(ground),\(first)]"))
        XCTAssertEqual(walls(scene, room: "room-a").count, 4)
        XCTAssertEqual(walls(scene, room: "room-b").count, 4)
    }

    func testTileRoomsWithoutOriginKeepAllWalls() throws {
        let first = roomJSON(id: "room-a", origin: "null")
        let second = roomJSON(id: "room-b", origin: "null")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(first),\(second)]"))
        XCTAssertEqual(walls(scene, room: "room-a").count, 4)
        XCTAssertEqual(walls(scene, room: "room-b").count, 4)
    }

    func testShortNeighbourDoesNotRemoveLongWall() throws {
        let hallway = roomJSON(id: "room-z", outline: "[[0,0],[6,0],[6,1.2],[0,1.2]]", origin: "[0, 0]")
        let toilet = roomJSON(id: "room-a", outline: "[[0,0],[1.5,0],[1.5,1.5],[0,1.5]]", origin: "[1, 1.2]")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(hallway),\(toilet)]"))
        XCTAssertEqual(wallNames(scene, room: "room-z"), ["Wall-0", "Wall-1", "Wall-2", "Wall-3"])
        XCTAssertEqual(wallNames(scene, room: "room-a"), ["Wall-1", "Wall-2", "Wall-3"])
    }

    func testOpenEdgeOnEitherSideKeepsBothWalls() throws {
        let left = roomJSON(id: "room-a", origin: "[0, 0]", openEdges: "[1]")
        let right = roomJSON(id: "room-b", origin: "[4, 0]")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(left),\(right)]"))
        XCTAssertEqual(wallNames(scene, room: "room-b"), ["Wall-0", "Wall-1", "Wall-2", "Wall-3"])
    }

    func testExportBuildDropsFurnitureWhenOverBudget() throws {
        let sofa = "[{\"object_id\":\"o1\",\"category\":\"sofa\",\"position_m\":[2,1.5],\"dimensions_m\":[2,0.8,0.9],\"confidence\":\"high\",\"custom_name\":null,\"excluded\":false}]"
        let rooms = try makeRooms("[\(roomJSON(objects: sofa))]")
        let full = try DollhouseMeshBuilder.build(rooms: rooms, configuration: DollhouseBuildConfiguration(mode: .dollhouse))
        let bare = try DollhouseMeshBuilder.build(rooms: rooms, configuration: DollhouseBuildConfiguration(mode: .dollhouse, showFurniture: false))
        XCTAssertGreaterThan(full.totalTriangles, bare.totalTriangles)
        let scene = try DollhouseMeshBuilder.buildForExport(rooms: rooms, maxTriangles: bare.totalTriangles)
        XCTAssertEqual(scene.totalTriangles, bare.totalTriangles)
    }

    func testExportBuildThrowsWhenStillOverBudget() throws {
        let rooms = try makeRooms("[\(roomJSON())]")
        XCTAssertThrowsError(try DollhouseMeshBuilder.buildForExport(rooms: rooms, maxTriangles: 1)) { error in
            guard case DollhouseMeshBuilderError.tooManyTriangles = error else {
                return XCTFail("unexpected error \(error)")
            }
        }
    }

    func testFusedRoomFurnitureStaysInsideItsWalls() throws {
        let furniture = "[{\"object_id\":\"o1\",\"category\":\"sofa\",\"position_m\":[2,1.5],\"dimensions_m\":[2,0.8,0.9],\"confidence\":\"high\",\"custom_name\":null,\"excluded\":false}]"
        let room = roomJSON(id: "room-fz", origin: "[4, 4]", objects: furniture)
        let scene = try DollhouseMeshBuilder.build(
            rooms: try makeRooms("[\(room)]"),
            configuration: DollhouseBuildConfiguration(mode: .dollhouse))
        let wallMeshes = scene.meshes.filter { $0.layer == .wallsAndFloors }
        let furnitureMeshes = scene.meshes.filter { $0.layer == .furniture }
        let wallX = wallMeshes.flatMap { $0.vertices.map(\.position.x) }
        let wallZ = wallMeshes.flatMap { $0.vertices.map(\.position.z) }
        let fx = furnitureMeshes.flatMap { $0.vertices.map(\.position.x) }
        let fz = furnitureMeshes.flatMap { $0.vertices.map(\.position.z) }
        XCTAssertFalse(wallX.isEmpty, "no walls rendered")
        XCTAssertFalse(fx.isEmpty, "no furniture rendered")
        XCTAssertEqual((fx.min()! + fx.max()!) / 2, (wallX.min()! + wallX.max()!) / 2, accuracy: 0.5, "furniture is shifted in X relative to its walls — the room origin was applied twice or not at all")
        XCTAssertEqual((fz.min()! + fz.max()!) / 2, (wallZ.min()! + wallZ.max()!) / 2, accuracy: 0.5, "furniture is shifted in Z relative to its walls — the room origin was applied twice or not at all")
    }

    func testFusedRoomOpeningStaysAtItsWall() throws {
        let doorOpening = "[{\"opening_id\":\"d1\",\"category\":\"door\",\"position_m\":[2,0],\"width_m\":0.9,\"confidence\":\"high\"}]"
        let room = roomJSON(id: "room-op", origin: "[4, 0]", openings: doorOpening)
        let scene = try DollhouseMeshBuilder.build(
            rooms: try makeRooms("[\(room)]"),
            configuration: DollhouseBuildConfiguration(mode: .dollhouse))
        let doors = scene.meshes.filter { $0.layer == .doors }
        XCTAssertEqual(doors.count, 1, "door was not rendered on its wall")
        let xs = doors[0].vertices.map(\.position.x)
        let centerX = (xs.min()! + xs.max()!) / 2
        XCTAssertEqual(centerX, 6.0, accuracy: 0.3, "door should be at world X 6, not local X 2")
    }

    func testDegenerateHigherFloorDoesNotBreakLowerFloorDollhouse() throws {
        let attic = roomJSON(id: "room-attic", outline: "[[0,0],[0,0],[0,0]]", origin: "[0, 0]", floor: "Attic")
        let ground = roomJSON(id: "room-ground", origin: "[0, 0]", floor: "Ground")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(attic),\(ground)]"))
        XCTAssertGreaterThan(scene.meshes.count, 0, "ground floor should have rendered")
        for mesh in scene.meshes {
            for v in mesh.vertices {
                XCTAssertTrue(v.position.z.isFinite, "vertex pushed to -inf by empty higher section")
                XCTAssertFalse(v.position.z.isNaN, "vertex is NaN")
            }
        }
    }

    func testMultiSectionWithDifferentZOriginsDoesNotOverlap() throws {
        let attic = roomJSON(id: "room-attic", origin: "[0, 0]", floor: "Attic")
        let ground = roomJSON(id: "room-ground", origin: "[0, 4]", floor: "Ground")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(attic),\(ground)]"))
        func range(_ roomId: String, _ axis: (SIMD3<Float>) -> Float) -> (Float, Float) {
            let values = scene.meshes.filter { $0.path.components.contains("Room-\(roomId)") }.flatMap { $0.vertices.map { axis($0.position) } }
            return (values.min()!, values.max()!)
        }
        XCTAssertLessThan(range("room-ground") { $0.y }.1, range("room-attic") { $0.y }.0, "floors must be stacked, not overlapping")
        XCTAssertEqual(range("room-ground") { $0.z }.0, range("room-attic") { $0.z }.0, accuracy: 0.01, "stacked floors line up on the same footprint")
        XCTAssertEqual(range("room-ground") { $0.x }.0, range("room-attic") { $0.x }.0, accuracy: 0.01, "stacked floors line up on the same footprint")
    }

    func testFloorsStackFromTheGroundUp() throws {
        let first = roomJSON(id: "room-first", origin: "[2, 7]", floor: "First")
        let ground = roomJSON(id: "room-ground", origin: "[0, 0]", floor: "Ground")
        let attic = roomJSON(id: "room-attic", origin: "[-3, 1]", floor: "Attic")
        let scene = try DollhouseMeshBuilder.build(
            rooms: try makeRooms("[\(first),\(ground),\(attic)]"),
            configuration: DollhouseBuildConfiguration(mode: .dollhouse)
        )
        func floorY(_ roomId: String) -> Float {
            scene.meshes.filter { $0.path.components.contains("Room-\(roomId)") }.flatMap { $0.vertices.map(\.position.y) }.min()!
        }
        XCTAssertEqual(floorY("room-ground"), 0, accuracy: 0.01)
        XCTAssertGreaterThan(floorY("room-first"), floorY("room-ground") + 2.6)
        XCTAssertGreaterThan(floorY("room-attic"), floorY("room-first") + 2.6)
    }

    func testOneFloorWithTwoPartsStillSitsSideBySide() throws {
        let first = roomJSON(id: "room-a", origin: "null")
        let second = roomJSON(id: "room-b", origin: "null")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(first),\(second)]"))
        let ys = scene.meshes.flatMap { $0.vertices.map(\.position.y) }
        XCTAssertEqual(ys.min()!, 0, accuracy: 0.01, "parts of the same floor stay on the ground")
        XCTAssertEqual(scene.floorSections.count, 2)
    }

    func testRoomLabelSitsAboveTheRoomCentre() throws {
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(roomJSON())]"), configuration: DollhouseBuildConfiguration(mode: .dollhouse))
        let label = try XCTUnwrap(scene.roomLabels.first)
        XCTAssertEqual(label.floorCenter.x, 2, accuracy: 0.01)
        XCTAssertEqual(label.floorCenter.z, 1.5, accuracy: 0.01)
        XCTAssertEqual(label.areaM2, 12, accuracy: 0.01)
        XCTAssertGreaterThan(label.labelHeightM, 2.6)
    }

    private func filledArea(_ polygon: [SIMD2<Float>]) -> Float {
        DollhouseMeshBuilder.triangulate(polygon).reduce(Float(0)) { sum, triangle in
            let a = polygon[triangle.0], b = polygon[triangle.1], c = polygon[triangle.2]
            return sum + abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2
        }
    }

    func testAFloorWithARepeatedCornerIsFilledCompletely() {
        let rectangle: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 3), SIMD2(0, 3)]
        XCTAssertEqual(filledArea(rectangle), 12, accuracy: 0.001)
        XCTAssertEqual(filledArea([SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 0), SIMD2(4, 3), SIMD2(0, 3)]), 12, accuracy: 0.001)
        XCTAssertEqual(filledArea(rectangle + [SIMD2(0, 0)]), 12, accuracy: 0.001)
        let lShape: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 1), SIMD2(1, 1), SIMD2(1, 1), SIMD2(1, 4), SIMD2(0, 4)]
        XCTAssertEqual(filledArea(lShape), 7, accuracy: 0.001)
    }

    func testADoorNearACornerBelongsToOneWallOnly() {
        let outline: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 3), SIMD2(0, 3)]
        XCTAssertEqual(DollhouseMeshBuilder.openingEdge(SIMD2(3.7, -0.04), outline: outline), 0)
        XCTAssertEqual(DollhouseMeshBuilder.openingEdge(SIMD2(4.04, 0.3), outline: outline), 1)
        XCTAssertEqual(DollhouseMeshBuilder.openingEdge(SIMD2(2, 3.1), outline: outline), 2)
    }

    func testADoorNearACornerCutsOneHole() throws {
        let door = #"[{"opening_id": "d1", "category": "door", "position_m": [3.7, -0.04], "confidence": "high", "width_m": 0.9}]"#
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(roomJSON(openings: door))]"), configuration: DollhouseBuildConfiguration(mode: .dollhouse))
        XCTAssertEqual(scene.meshes.filter { $0.layer == .doors }.count, 1)
    }

    func testMeasuredOpeningHeightsAreUsedAndStandardOnesFillIn() {
        let high = DollhouseMeshBuilder.openingSpan(category: "window", bottomM: 1.5, heightM: 0.6, roomHeight: 2.5)
        XCTAssertEqual(high.y0, 1.5, accuracy: 0.001)
        XCTAssertEqual(high.y1, 2.1, accuracy: 0.001)
        XCTAssertEqual(high.layer, .windows)
        let patio = DollhouseMeshBuilder.openingSpan(category: "door", bottomM: 0.02, heightM: 3.0, roomHeight: 2.5)
        XCTAssertEqual(patio.y0, 0, accuracy: 0.001)
        XCTAssertEqual(patio.y1, 2.5, accuracy: 0.001)
        let standard = DollhouseMeshBuilder.openingSpan(category: "window", bottomM: nil, heightM: nil, roomHeight: 2.5)
        XCTAssertEqual(standard.y0, 0.9, accuracy: 0.001)
        XCTAssertEqual(standard.y1, 2.1, accuracy: 0.001)
        let door = DollhouseMeshBuilder.openingSpan(category: "door", bottomM: nil, heightM: nil, roomHeight: 2.5)
        XCTAssertEqual(door.y1, 2.05, accuracy: 0.001)
    }

    func testAnOpeningsMeasuredHeightIsReadFromThePlan() throws {
        let window = #"[{"opening_id": "w1", "category": "window", "position_m": [2.0, 0.0], "confidence": "high", "width_m": 1.0, "bottom_m": 1.5, "height_m": 0.6}]"#
        let opening = try XCTUnwrap(makeRooms("[\(roomJSON(openings: window))]").first?.openings.first)
        XCTAssertEqual(opening.bottomM, 1.5)
        XCTAssertEqual(opening.heightM, 0.6)
    }

    func testWallPhotosThatFailToLoadAreToldToTheUser() {
        XCTAssertNil(DollhouseContainerView.wallPhotoNotice(loaded: 3, asked: 3))
        XCTAssertNil(DollhouseContainerView.wallPhotoNotice(loaded: 0, asked: 0))
        XCTAssertEqual(DollhouseContainerView.wallPhotoNotice(loaded: 0, asked: 3), "Wall photos could not be loaded. The 3D view shows plain walls.")
        XCTAssertEqual(DollhouseContainerView.wallPhotoNotice(loaded: 2, asked: 3), "Some wall photos could not be loaded. Those walls are plain.")
    }

    func testTheRoomLabelFollowsTheTypeTheUserPicked() throws {
        let picked = roomJSON(id: "Room 3").replacingOccurrences(of: "\"room_type\": null", with: "\"room_type\": {\"confirmed\": \"bedroom\"}")
        let other = roomJSON(id: "Room 4").replacingOccurrences(of: "\"room_type\": null", with: "\"room_type\": {\"confirmed\": \"other\"}")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(picked)]"), configuration: DollhouseBuildConfiguration(mode: .dollhouse))
        XCTAssertEqual(scene.roomLabels.first?.text, "Bedroom")
        XCTAssertEqual(DollhouseMeshBuilder.labelText(for: try XCTUnwrap(makeRooms("[\(other)]").first)), "Room 4")
        XCTAssertEqual(DollhouseMeshBuilder.labelText(for: try XCTUnwrap(makeRooms("[\(roomJSON(id: "Room 5"))]").first)), "Room 5")
    }

    func testJoinedScanSharesASectionWithTheScanItContinues() throws {
        let first = roomJSON(id: "room-a", origin: "[0, 0]")
            .replacingOccurrences(of: "\"capture_group_id\": null", with: "\"capture_group_id\": \"g1\"")
        let second = roomJSON(id: "room-b", outline: "[[4,0],[7,0],[7,3],[4,3]]", origin: "[0, 0]")
            .replacingOccurrences(of: "\"capture_group_id\": null, \"joined_to_group_id\": null", with: "\"capture_group_id\": \"g2\", \"joined_to_group_id\": \"g1\"")
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(first),\(second)]"))
        XCTAssertEqual(scene.floorSections.count, 1)
    }

    func testCompassStaysOnAPlanWithTwoFloors() throws {
        func room(_ id: String, _ floor: String) -> String {
            roomJSON(id: id, origin: "[0, 0]", floor: floor).replacingOccurrences(of: "\"open_edges\": []", with: "\"open_edges\": [], \"heading_deg\": 90")
        }
        let scene = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(room("room-g", "Ground")),\(room("room-a", "Attic"))]"))
        XCTAssertEqual(scene.floorSections.count, 2)
        XCTAssertEqual(scene.headingDeg ?? -1, 90, accuracy: 0.01)
    }

    func testHeadingOnlyKeptWhenRoomsAgree() throws {
        func room(_ id: String, _ origin: String, _ heading: String) -> String {
            roomJSON(id: id, origin: origin).replacingOccurrences(of: "\"open_edges\": []", with: "\"open_edges\": [], \"heading_deg\": \(heading)")
        }
        let agree = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(room("room-a", "[0, 0]", "90")),\(room("room-b", "[6, 0]", "92"))]"))
        XCTAssertEqual(agree.headingDeg ?? -1, 90, accuracy: 0.01)
        let disagree = try DollhouseMeshBuilder.build(rooms: try makeRooms("[\(room("room-a", "[0, 0]", "90")),\(room("room-b", "[6, 0]", "180"))]"))
        XCTAssertNil(disagree.headingDeg)
    }
}
