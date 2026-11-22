import Foundation

public struct SavedHome: Codable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
}

public struct HomeCatalog: Codable, Equatable {
    public private(set) var homes: [SavedHome] = []
    private var assignments: [UUID: UUID] = [:]
    private var savedConnections: [RoomConnection]?

    public init() {}

    public func homeID(for roomID: UUID) -> UUID? { assignments[roomID] }

    public func connections(in homeID: UUID) -> [RoomConnection] {
        (savedConnections ?? []).filter { assignments[$0.first.roomID] == homeID && assignments[$0.second.roomID] == homeID }
    }

    public func connections(for roomID: UUID) -> [RoomConnection] {
        guard let homeID = assignments[roomID] else { return [] }
        return connections(in: homeID).filter { $0.endpoints(from: roomID) != nil }
    }

    @discardableResult
    public mutating func saveHome(name: String, id: UUID? = nil) throws -> SavedHome {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw HomeError.emptyName }
        let home = SavedHome(id: id ?? UUID(), name: name)
        if let id {
            guard let index = homes.firstIndex(where: { $0.id == id }) else { throw HomeError.unknownHome }
            homes[index] = home
        } else {
            homes.append(home)
        }
        homes.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return home
    }

    public mutating func assign(roomID: UUID, to homeID: UUID?) throws {
        if let homeID, !homes.contains(where: { $0.id == homeID }) { throw HomeError.unknownHome }
        guard assignments[roomID] != homeID else { return }
        savedConnections?.removeAll { $0.endpoints(from: roomID) != nil }
        assignments[roomID] = homeID
    }

    public mutating func link(_ first: RoomDoorway, to second: RoomDoorway, in homeID: UUID) throws {
        guard first.roomID != second.roomID, assignments[first.roomID] == homeID, assignments[second.roomID] == homeID else {
            throw HomeError.invalidConnection
        }
        let placements = RoomPlacement.layout(from: first.roomID, connections: connections(in: homeID))
        guard placements[second.roomID] == nil else { throw HomeError.alreadyConnected }
        savedConnections = (savedConnections ?? []) + [RoomConnection(first: first, second: second)]
    }

    public mutating func unlink(id: UUID) {
        savedConnections?.removeAll { $0.id == id }
    }

    public mutating func updateDoorways(id: UUID, first: RoomDoorway, second: RoomDoorway, in homeID: UUID) throws {
        guard assignments[first.roomID] == homeID, assignments[second.roomID] == homeID,
              let index = savedConnections?.firstIndex(where: {
                  $0.id == id && $0.first.roomID == first.roomID && $0.second.roomID == second.roomID
              }) else { throw HomeError.unknownConnection }
        savedConnections?[index] = RoomConnection(id: id, first: first, second: second)
    }

    public mutating func deleteHome(id: UUID) throws {
        guard !assignments.values.contains(id) else { throw HomeError.homeNotEmpty }
        homes.removeAll { $0.id == id }
    }
}

public enum HomeError: LocalizedError {
    case emptyName, unknownHome, homeNotEmpty, invalidDoorway, invalidConnection, alreadyConnected, unknownConnection

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "Give this home a name."
        case .unknownHome: return "This home no longer exists."
        case .homeNotEmpty: return "Move the rooms out of this home before deleting it."
        case .invalidDoorway: return "Tap inside the room, at least 15 cm from the doorway point."
        case .invalidConnection: return "Choose two different rooms in the same home."
        case .alreadyConnected: return "These rooms already share a layout. Remove a link first to realign them."
        case .unknownConnection: return "This room connection no longer exists."
        }
    }
}
