import Foundation
import XCTest
@testable import RoomTwinCore

final class MQTTReadingsTests: XCTestCase {
    func testTimestampedReplayIsDeduplicatedAndLateReadingDoesNotReplaceNewest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try EquipmentStore(url: directory.appendingPathComponent("equipment.sqlite"))
        let now = Date(timeIntervalSince1970: 1000)
        var device = Equipment(roomID: UUID(), name: "Room sensor", position: .init(x: 0, y: 1, z: 0))
        let topic = "home/room/sensor"
        device.mqttTopic = topic
        try await store.save(device)
        let bindings = try await store.mqttDevices()
        XCTAssertEqual(bindings, [device])
        let fresh = Data(#"{"temperature":24.5,"humidity":47,"timestamp":990}"#.utf8)
        let old = Data(#"{"metric":"temperature","value":29,"unit":"°C","timestamp":880}"#.utf8)
        for (data, retained) in [(fresh, false), (old, true), (fresh, true)] {
            let readings = try MQTTReadings.decode(data, topic: topic, deviceID: device.id, retained: retained, receivedAt: now)
            try await store.cache(readings, for: device.id)
        }
        let history = try await store.readings(deviceID: device.id)
        XCTAssertEqual(history.count, 3)
        XCTAssertEqual(device.latestTemperature(in: history)?.value, 24.5)
        XCTAssertTrue(history.allSatisfy { $0.source == "mqtt" && $0.topic == topic })
        XCTAssertFalse(try XCTUnwrap(history.last).isFresh(at: now))
    }

    func testUndatedLiveReadingUsesReceiptTimeAndUndatedRetainedReadingIsRejected() throws {
        let device = UUID()
        let now = Date(timeIntervalSince1970: 1000)
        let data = Data(#"{"temperature":24.5}"#.utf8)
        let reading = try XCTUnwrap(MQTTReadings.decode(data, topic: "sensor", deviceID: device, retained: false, receivedAt: now).first)
        XCTAssertEqual(reading.date, now)
        XCTAssertThrowsError(try MQTTReadings.decode(data, topic: "sensor", deviceID: device, retained: true, receivedAt: now))
        let future = Data(#"{"temperature":24.5,"timestamp":1200}"#.utf8)
        XCTAssertThrowsError(try MQTTReadings.decode(future, topic: "sensor", deviceID: device, retained: false, receivedAt: now))
    }
}
