import Foundation
import RoomTwinCore

/// Explicitly synthetic geometry for exploring the UI without LiDAR hardware.
enum SampleRoom {
    static let defaultName = "Sample room · simulated"
    static let modelURL = Bundle.main.url(forResource: "SampleRoom", withExtension: "usdz")
    static let metadata = Data("{\"source\":\"simulated\",\"sampleVersion\":2,\"description\":\"Synthetic room; not a RoomPlan scan\"}".utf8)

    static func create(in store: RoomStore, name: String = defaultName) async throws -> SavedRoom {
        guard let source = modelURL else {
            throw EquipmentError.invalid("The sample model is missing from the app bundle.")
        }
        return try await Task.detached(priority: .userInitiated) {
            try store.save(name: name, elements: [], capturedJSON: metadata) { destination in
                try FileManager.default.copyItem(at: source, to: destination)
            }
        }.value
    }
}
