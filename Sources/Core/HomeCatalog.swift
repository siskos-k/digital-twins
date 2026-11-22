import Foundation

public struct SavedHome: Codable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
}

public struct HomeCatalog: Codable, Equatable {
    public private(set) var homes: [SavedHome] = []
    private var assignments: [UUID: UUID] = [:]

    public init() {}

    public func homeID(for roomID: UUID) -> UUID? { assignments[roomID] }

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
        assignments[roomID] = homeID
    }

    public mutating func deleteHome(id: UUID) throws {
        guard !assignments.values.contains(id) else { throw HomeError.homeNotEmpty }
        homes.removeAll { $0.id == id }
    }
}

public enum HomeError: LocalizedError {
    case emptyName, unknownHome, homeNotEmpty

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "Give this home a name."
        case .unknownHome: return "This home no longer exists."
        case .homeNotEmpty: return "Move the rooms out of this home before deleting it."
        }
    }
}
