import Foundation

public struct RoomDoorway: Codable, Equatable {
    public let roomID: UUID
    public let position: RoomPosition
    /// Direction into the room, measured from +Z around the vertical axis.
    public let inwardYaw: Float

    public init(roomID: UUID, position: RoomPosition, inside: RoomPosition) throws {
        let dx = inside.x - position.x
        let dz = inside.z - position.z
        guard [position.x, position.y, position.z, dx, dz].allSatisfy(\.isFinite),
              hypot(dx, dz) >= 0.15 else { throw HomeError.invalidDoorway }
        self.roomID = roomID
        self.position = position
        inwardYaw = atan2(dx, dz)
    }

    public func pointInside(distance: Float) -> RoomPosition {
        RoomPosition(x: position.x + sin(inwardYaw) * distance, y: position.y, z: position.z + cos(inwardYaw) * distance)
    }
}

public struct RoomConnection: Codable, Equatable, Identifiable {
    public let id: UUID
    public let first: RoomDoorway
    public let second: RoomDoorway

    init(first: RoomDoorway, second: RoomDoorway) {
        id = UUID()
        self.first = first
        self.second = second
    }

    public func endpoints(from roomID: UUID) -> (exit: RoomDoorway, entry: RoomDoorway)? {
        if first.roomID == roomID { return (first, second) }
        if second.roomID == roomID { return (second, first) }
        return nil
    }
}

public struct RoomPlacement: Equatable {
    public let position: RoomPosition
    public let yaw: Float

    public static let identity = RoomPlacement(position: .init(x: 0, y: 0, z: 0), yaw: 0)

    public func transform(_ point: RoomPosition) -> RoomPosition {
        let c = cos(yaw), s = sin(yaw)
        return RoomPosition(x: position.x + c * point.x + s * point.z,
                            y: position.y + point.y,
                            z: position.z - s * point.x + c * point.z)
    }

    /// Starting with one room's coordinates, align each doorway to its partner.
    public static func layout(from root: UUID, connections: [RoomConnection]) -> [UUID: RoomPlacement] {
        var placements = [root: RoomPlacement.identity]
        var pending = [root]
        while let room = pending.popLast(), let placement = placements[room] {
            for link in connections {
                guard let (exit, entry) = link.endpoints(from: room), placements[entry.roomID] == nil else { continue }
                let worldDoor = placement.transform(exit.position)
                let angle = placement.yaw + exit.inwardYaw + .pi - entry.inwardYaw
                let yaw = atan2(sin(angle), cos(angle))
                let rotatedDoor = RoomPlacement(position: identity.position, yaw: yaw).transform(entry.position)
                let offset = RoomPosition(x: worldDoor.x - rotatedDoor.x, y: worldDoor.y - rotatedDoor.y, z: worldDoor.z - rotatedDoor.z)
                placements[entry.roomID] = RoomPlacement(position: offset, yaw: yaw)
                pending.append(entry.roomID)
            }
        }
        return placements
    }
}
