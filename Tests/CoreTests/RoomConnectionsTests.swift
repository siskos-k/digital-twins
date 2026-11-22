import Foundation
import XCTest
@testable import RoomTwinCore

final class RoomConnectionsTests: XCTestCase {
    func testSnapUsesTheNearestFiniteWallAndFacesIntoTheRoom() throws {
        let short = RoomWall(start: .init(x: 0, y: 0, z: 0), end: .init(x: 1, y: 0, z: 0))
        let diagonal = RoomWall(start: .init(x: 3, y: 0, z: 1), end: .init(x: 5, y: 0, z: 3))
        let tap = RoomPosition(x: 4.5, y: 0.2, z: 1.5)
        let hit = try XCTUnwrap(RoomWall.nearest(to: tap, in: [short, diagonal]))
        assertPosition(hit.position, matches: .init(x: 4, y: 0.2, z: 2))
        let facing = hit.wall.inwardPoint(from: hit.position, toward: .init(x: 5, y: 0.2, z: 2))
        assertPosition(facing, matches: .init(x: 4.5, y: 0.2, z: 1.5))
        let overEnd = try XCTUnwrap(RoomWall.nearest(to: .init(x: 2, y: 0, z: 0.2), in: [short]))
        assertPosition(overEnd.position, matches: short.end)
    }

    func testDoorwaysAlignAcrossThreeRoomsAndLinksPersist() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RoomStore(root: directory)
        var catalog = try store.loadHomeCatalog()
        let home = try catalog.saveHome(name: "Flat")
        let rooms = (0..<3).map { _ in UUID() }
        for room in rooms { try catalog.assign(roomID: room, to: home.id) }

        let livingDoor = try RoomDoorway(roomID: rooms[0], position: .init(x: 2, y: 0, z: 1),
                                        inside: .init(x: 1, y: 0, z: 1))
        let hallStart = try RoomDoorway(roomID: rooms[1], position: .init(x: 0, y: 1, z: -3),
                                        inside: .init(x: 0, y: 1, z: -2))
        let hallEnd = try RoomDoorway(roomID: rooms[1], position: .init(x: 0, y: 1, z: 3),
                                      inside: .init(x: 0, y: 1, z: 2))
        let kitchenDoor = try RoomDoorway(roomID: rooms[2], position: .init(x: -2, y: 2, z: 0),
                                          inside: .init(x: -1, y: 2, z: 0))
        try catalog.link(livingDoor, to: hallStart, in: home.id)
        try catalog.link(hallEnd, to: kitchenDoor, in: home.id)
        XCTAssertThrowsError(try catalog.link(livingDoor, to: kitchenDoor, in: home.id))
        try store.saveHomeCatalog(catalog)

        var reopened = try store.loadHomeCatalog()
        let original = try XCTUnwrap(reopened.connections(in: home.id).first)
        let movedDoor = try RoomDoorway(roomID: rooms[0], position: .init(x: 2, y: 0, z: 1.5),
                                       inside: .init(x: 1, y: 0, z: 1.5))
        try reopened.updateDoorways(id: original.id, first: movedDoor, second: original.second, in: home.id)
        try store.saveHomeCatalog(reopened)
        let links = try store.loadHomeCatalog().connections(in: home.id)
        XCTAssertEqual(links.first?.id, original.id)
        XCTAssertEqual(links.first?.first, movedDoor)
        XCTAssertEqual(links.count, 2)
        for root in rooms {
            let layout = RoomPlacement.layout(from: root, connections: links)
            XCTAssertEqual(layout.count, 3)
            for link in links {
                let a = try XCTUnwrap(layout[link.first.roomID])
                let b = try XCTUnwrap(layout[link.second.roomID])
                let door = a.transform(link.first.position)
                assertPosition(b.transform(link.second.position), matches: door)
                let insideA = a.transform(link.first.pointInside(distance: 1))
                let insideB = b.transform(link.second.pointInside(distance: 1))
                let midpoint = RoomPosition(x: (insideA.x + insideB.x) / 2, y: (insideA.y + insideB.y) / 2, z: (insideA.z + insideB.z) / 2)
                assertPosition(midpoint, matches: door)
            }
        }
        try reopened.assign(roomID: rooms[1], to: nil)
        XCTAssertTrue(reopened.connections(in: home.id).isEmpty)
    }

    private func assertPosition(_ a: RoomPosition, matches b: RoomPosition, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: 0.0001, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: 0.0001, file: file, line: line)
        XCTAssertEqual(a.z, b.z, accuracy: 0.0001, file: file, line: line)
    }
}
