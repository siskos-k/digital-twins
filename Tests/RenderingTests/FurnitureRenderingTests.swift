import XCTest
import RoomPlan
import SceneKit
import simd
@testable import DigitalTwins

final class FurnitureRenderingTests: XCTestCase {
    func testWallPlacementClearsInnerFaceFromEitherSide() throws {
        let outward = simd_normalize(SIMD3<Float>(1, 0, 1))
        let tangent = simd_normalize(SIMD3<Float>(1, 0, -1))
        let wallCenter = SIMD3<Float>(1, 1.5, 2)
        for side: Float in [1, -1] {
            let mount = try XCTUnwrap(EquipmentSurfacePlacement.make(
                point: wallCenter + outward * side * 0.20, surfaceNormal: outward * side,
                otherFaces: [wallCenter - outward * side * 0.20 + tangent * 0.15],
                cameraPosition: wallCenter + outward * side * 2,
                contains: { simd_dot($0 - wallCenter, outward) <= -0.33 }
            ))
            let position = SIMD3(mount.position.x, mount.position.y, mount.position.z) - wallCenter
            let normal = SIMD3(mount.normal.x, mount.normal.y, mount.normal.z)
            XCTAssertEqual(simd_dot(position, outward), -0.35, accuracy: 0.001)
            XCTAssertEqual(simd_dot(position, tangent), 0, accuracy: 0.001)
            XCTAssertEqual(simd_dot(normal, outward), -1, accuracy: 0.001)
        }
    }

    func testWallPlacementUsesConcaveFloorAndRejectsAnExteriorTap() throws {
        let floor = EquipmentPlacementFloor.footprint([[
            SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 1),
            SIMD2(1, 1), SIMD2(1, 4), SIMD2(0, 4)
        ]])
        let point = SIMD3<Float>(1, 1, 2)
        let outsideCamera = SIMD3<Float>(3, 1, 2)
        let wallNormal = SIMD3<Float>(1, 0, 0)
        func contains(_ point: SIMD3<Float>) -> Bool { floor.contains(SIMD2(point.x, point.z)) }
        let mount = try XCTUnwrap(EquipmentSurfacePlacement.make(
            point: point, surfaceNormal: wallNormal, otherFaces: [], cameraPosition: outsideCamera, contains: contains
        ))
        XCTAssertEqual(mount.position.x, 0.85, accuracy: 0.001)
        XCTAssertEqual(mount.normal.x, -1, accuracy: 0.001)
        XCTAssertNil(EquipmentSurfacePlacement.make(point: SIMD3(3, 1, 3), surfaceNormal: wallNormal, otherFaces: [],
                                                    cameraPosition: outsideCamera, contains: contains))
        XCTAssertFalse(floor.contains(SIMD2(0.06, 3)))
    }

    func testEveryDetectedCategoryHasReadableFurniture() throws {
        let provider = try FurnitureCatalog.provider()
        for category in CapturedRoom.Object.Category.allCases {
            let url = try XCTUnwrap(provider.modelFileURL(for: category))
            let scene = try SCNScene(url: url)
            let bounds = scene.rootNode.boundingBox
            XCTAssertGreaterThan(bounds.max.x - bounds.min.x, 0, "\(category)")
            XCTAssertGreaterThan(bounds.max.y - bounds.min.y, 0, "\(category)")
            XCTAssertGreaterThan(bounds.max.z - bounds.min.z, 0, "\(category)")
        }
    }
    func testFurnishedSampleHasDetailedMeshesAndKeepsOriginal() async throws {
        let source = try XCTUnwrap(Bundle.main.url(forResource: "SampleRoom", withExtension: "usdz"))
        let original = try Data(contentsOf: source)
        let json = Data("{\"source\":\"simulated\",\"sampleVersion\":2}".utf8)
        let furnished = try await FurnishedRoomRenderer.shared.model(json: json)
        func vertexCount(_ url: URL) throws -> Int {
            let scene = try SCNScene(url: url)
            var count = 0
            scene.rootNode.enumerateChildNodes { node, _ in count += node.geometry?.sources(for: .vertex).reduce(0) { $0 + $1.vectorCount } ?? 0 }
            return count
        }
        XCTAssertGreaterThan(try vertexCount(furnished), try vertexCount(source))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
    func testLegacySampleExplainsHowToGetFurniture() async {
        do {
            _ = try await FurnishedRoomRenderer.shared.model(json: Data("{\"source\":\"simulated\"}".utf8))
            XCTFail("Legacy samples lack matching furniture metadata")
        } catch { XCTAssertTrue(error.localizedDescription.contains("new sample room")) }
    }
    func testInvalidScanDataDoesNotProduceAReplacement() async {
        do {
            _ = try await FurnishedRoomRenderer.shared.model(json: Data("{}".utf8))
            XCTFail("An invalid room must not be furnished")
        } catch {}
    }
}
