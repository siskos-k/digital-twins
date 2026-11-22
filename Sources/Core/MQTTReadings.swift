import CryptoKit
import Foundation

public enum MQTTReadings {
    private struct Packet: Decodable {
        let timestamp: TimeInterval?
        let temperature: Double?
        let humidity: Double?
        let metric: String?
        let value: Double?
        let unit: String?
    }

    public static func decode(_ payload: Data, topic: String, deviceID: UUID, retained: Bool,
                              receivedAt: Date = Date()) throws -> [TelemetryReading] {
        let invalid = EquipmentError.invalid("Invalid MQTT reading. Check the payload and units.")
        guard payload.count <= 4096, let packet = try? JSONDecoder().decode(Packet.self, from: payload) else {
            throw invalid
        }
        // A retained message can predate the connection by hours or days.
        guard !retained || packet.timestamp != nil else {
            throw EquipmentError.invalid("A retained MQTT message needs a timestamp in Unix seconds.")
        }
        let receipt = receivedAt.timeIntervalSince1970
        let timestamp = packet.timestamp ?? receipt
        guard timestamp.isFinite, timestamp > 0, timestamp <= receipt + 5 else { throw invalid }

        var measurements: [(metric: String, value: Double, unit: String)] = []
        if let metric = packet.metric, let value = packet.value {
            let unit = packet.unit ?? (metric == "temperature" ? "°C" : "")
            guard !metric.isEmpty, metric.utf8.count <= 48, unit.utf8.count <= 16,
                  !metric.utf8.contains(0), !unit.utf8.contains(0),
                  metric != "temperature" || unit == "°C" else { throw invalid }
            measurements.append((metric, value, unit))
        } else if packet.metric != nil || packet.value != nil {
            throw invalid
        } else {
            if let temperature = packet.temperature { measurements.append(("temperature", temperature, "°C")) }
            if let humidity = packet.humidity { measurements.append(("humidity", humidity, "%")) }
        }
        guard !measurements.isEmpty, measurements.allSatisfy({ $0.value.isFinite }) else { throw invalid }

        return measurements.map { metric, value, unit in
            let id: String
            if packet.timestamp != nil {
                let key = [deviceID.uuidString, topic, metric, String(value), unit, String(timestamp)].joined(separator: "\u{0}")
                id = "mqtt:" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
            } else {
                id = UUID().uuidString
            }
            return TelemetryReading(id: id, deviceID: deviceID, metric: metric, value: value, unit: unit,
                                    timestamp: timestamp, source: "mqtt", topic: topic)
        }
    }
}
