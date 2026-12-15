import XCTest
@testable import RoomTwinCore

final class EquipmentTests: XCTestCase {
    func testEquipmentPersistsAcrossReopenAndIsScopedToRoom() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("equipment.sqlite")
        let store = try EquipmentStore(url: url)
        let room = UUID()
        var device = Equipment(roomID: room, name: "AC", kind: .airConditioner, position: .init(x: 1, y: 2, z: -1))
        try await store.save(device)
        device.name = "AC updated"; device.position.x = 2
        try await store.save(device)
        let reopened = try EquipmentStore(url: url)
        let devices = try await reopened.devices(roomID: room)
        XCTAssertEqual(devices, [device])
        let other = try await reopened.devices(roomID: UUID())
        XCTAssertTrue(other.isEmpty)
    }
    func testScanSensorsSaveTogetherAndCanBeRetried() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("equipment.sqlite")
        let store = try EquipmentStore(url: url)
        let roomID = UUID()
        var a = Equipment(roomID: roomID, name: "Thermometer A", position: .init(x: 1, y: 1, z: 0))
        a.surfaceNormal = .init(x: 0, y: 0, z: 1)
        let b = Equipment(roomID: roomID, name: "Thermometer B", position: .init(x: 2, y: 1, z: 0))
        var invalidB = b
        invalidB.name = ""

        do {
            try await store.save([a, invalidB])
            XCTFail("An invalid sensor must fail the entire save.")
        } catch let error as EquipmentError {
            XCTAssertEqual(error.localizedDescription, "Enter an equipment name.")
        }
        let afterFailure = try await store.devices(roomID: roomID)
        XCTAssertTrue(afterFailure.isEmpty)

        try await store.save([a, b])
        try await store.save([a, b])
        let reopened = try EquipmentStore(url: url)
        let devices = try await reopened.devices(roomID: roomID)
        XCTAssertEqual(devices.sorted { $0.name < $1.name }, [a, b])
    }
    func testReadingCacheDeduplicatesAndDeleteCascades() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try EquipmentStore(url: root.appendingPathComponent("equipment.sqlite"))
        let device = Equipment(roomID: UUID(), name: "Sensor", position: .init(x: 0, y: 1, z: 0))
        try await store.save(device)
        let reading = TelemetryReading(id: "event-1", deviceID: device.id, metric: "temperature", value: 23, unit: "°C", timestamp: 12345, source: "simulated")
        try await store.cache([reading, reading], for: device.id)
        let cached = try await store.readings(deviceID: device.id)
        XCTAssertEqual(cached, [reading])
        try await store.delete(id: device.id)
        let after = try await store.readings(deviceID: device.id)
        XCTAssertTrue(after.isEmpty)
    }
    func testReadingsCannotCrossDevices() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try EquipmentStore(url: root.appendingPathComponent("equipment.sqlite"))
        let a = Equipment(roomID: UUID(), name: "Sensor", position: .init(x: 0, y: 0, z: 0))
        try await store.save(a)
        let reading = TelemetryReading(id: "wrong-device", deviceID: UUID(), metric: "power", value: 1, unit: "W", timestamp: 1, source: "mqtt")
        do { try await store.cache([reading], for: a.id); XCTFail("Must reject another device's readings") } catch {}
        let values = try await store.readings(deviceID: a.id)
        XCTAssertTrue(values.isEmpty)
    }
    func testEquipmentValidation() throws {
        var device = Equipment(roomID: UUID(), name: "Sensor", position: .init(x: 0, y: 0, z: 0))
        XCTAssertNoThrow(try device.validated())
        device.position.y = .nan
        XCTAssertThrowsError(try device.validated())
        device.position.y = 1; device.name = "  "
        XCTAssertThrowsError(try device.validated())
    }
    func testLegacyEquipmentAndSurfaceNormalRoundTrip() throws {
        var device = Equipment(roomID: UUID(), name: "AC", kind: .airConditioner, position: .init(x: 1, y: 2, z: 0))
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(device)) as! [String: Any]
        json.removeValue(forKey: "surfaceNormal")
        json["topic"] = "legacy/sensor"
        json["collectorEndpoint"] = "http://old-mac.local:8080"
        let old = try JSONDecoder().decode(Equipment.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.surfaceNormal)
        XCTAssertNil(old.temperatureAlarmCelsius)
        device.surfaceNormal = .init(x: 0, y: 0, z: 1)
        device.temperatureAlarmCelsius = 25.5
        XCTAssertEqual(try JSONDecoder().decode(Equipment.self, from: JSONEncoder().encode(device)), device)
    }

    func testAlarmUsesNewestFreshTemperatureAndClearsAtLimit() {
        let now = Date(timeIntervalSince1970: 1000)
        var device = Equipment(roomID: UUID(), name: "AC", kind: .airConditioner, position: .init(x: 0, y: 1, z: 0))
        func reading(_ value: Double, secondsAgo: Double, metric: String = "temperature") -> TelemetryReading {
            .init(id: UUID().uuidString, deviceID: device.id, metric: metric, value: value, unit: "°C",
                  timestamp: now.timeIntervalSince1970 - secondsAgo, source: "simulated")
        }
        let warm = reading(27, secondsAgo: 10)
        XCTAssertEqual(device.temperatureAlarm(readings: [warm], at: now), .disabled)
        device.temperatureAlarmCelsius = 26
        XCTAssertEqual(device.temperatureAlarm(readings: [warm], at: now), .aboveLimit)
        XCTAssertEqual(device.temperatureAlarm(readings: [warm, reading(26, secondsAgo: 2)], at: now), .withinLimit)
        XCTAssertEqual(device.temperatureAlarm(readings: [warm, reading(18, secondsAgo: 1, metric: "targetTemperature")], at: now), .aboveLimit)
        XCTAssertEqual(device.temperatureAlarm(readings: [warm], at: now.addingTimeInterval(51)), .waiting)
    }
}
