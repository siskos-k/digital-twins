import Foundation

public struct RoomPosition: Codable, Equatable {
    public var x: Float
    public var y: Float
    public var z: Float
    public init(x: Float, y: Float, z: Float) { self.x = x; self.y = y; self.z = z }
}

public enum EquipmentKind: String, CaseIterable, Codable, Identifiable {
    case airConditioner = "AC / heat pump"
    case environment = "Temperature / humidity sensor"
    case power = "Energy meter"
    case light = "Light"
    case occupancy = "Occupancy sensor"
    case airQuality = "Air quality sensor"
    case contact = "Door / window sensor"
    case thermostat = "Thermostat / radiator"
    case other = "Other"
    public var id: String { rawValue }
    public var symbol: String {
        switch self {
        case .airConditioner: return "air.conditioner.horizontal"
        case .environment: return "thermometer.medium"
        case .power: return "bolt.fill"
        case .light: return "lightbulb"
        case .occupancy: return "person.fill"
        case .airQuality: return "aqi.medium"
        case .contact: return "door.left.hand.open"
        case .thermostat: return "thermostat"
        case .other: return "sensor"
        }
    }
}

public struct Equipment: Codable, Identifiable, Equatable {
    public let id: UUID
    public let roomID: UUID
    public var name: String
    public var kind: EquipmentKind
    public var position: RoomPosition
    public var surfaceNormal: RoomPosition?
    public var manufacturer: String
    public var model: String
    public var notes: String
    public var temperatureAlarmCelsius: Double?
    public var mqttTopic: String?
    public init(id: UUID = UUID(), roomID: UUID, name: String = "", kind: EquipmentKind = .environment,
                position: RoomPosition, manufacturer: String = "", model: String = "", notes: String = "") {
        self.id = id; self.roomID = roomID; self.name = name; self.kind = kind; self.position = position
        self.manufacturer = manufacturer; self.model = model; self.notes = notes
    }
    public func validated() throws -> Equipment {
        var result = self
        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.name.isEmpty else { throw EquipmentError.invalid("Enter an equipment name.") }
        guard [position.x, position.y, position.z].allSatisfy({ $0.isFinite }) else { throw EquipmentError.invalid("Equipment position is invalid.") }
        if let temperatureAlarmCelsius, !temperatureAlarmCelsius.isFinite {
            throw EquipmentError.invalid("Enter a valid temperature limit.")
        }
        if let topic = mqttTopic?.trimmingCharacters(in: .whitespacesAndNewlines), !topic.isEmpty {
            guard topic.utf8.count <= 512, !topic.contains("#"), !topic.contains("+"), !topic.utf8.contains(0) else {
                throw EquipmentError.invalid("Enter an exact MQTT topic without wildcards (up to 512 bytes).")
            }
            result.mqttTopic = topic
        } else {
            result.mqttTopic = nil
        }
        return result
    }

    public func latestTemperature(in readings: [TelemetryReading]) -> TelemetryReading? {
        readings.filter { $0.deviceID == id && $0.metric == "temperature" && $0.unit == "°C" }
            .max { $0.timestamp < $1.timestamp }
    }

    public func temperatureAlarm(readings: [TelemetryReading], at date: Date) -> TemperatureAlarmState {
        guard let limit = temperatureAlarmCelsius else { return .disabled }
        guard let reading = latestTemperature(in: readings), reading.isFresh(at: date) else { return .waiting }
        return reading.value > limit ? .aboveLimit : .withinLimit
    }
}

public enum TemperatureAlarmState: Equatable {
    case disabled, waiting, withinLimit, aboveLimit
}

public enum EquipmentError: LocalizedError {
    case invalid(String), database(String)
    public var errorDescription: String? {
        switch self { case .invalid(let message), .database(let message): return message }
    }
}

public struct TelemetryReading: Codable, Identifiable, Equatable {
    public let id: String
    public let deviceID: UUID
    public let metric: String
    public let value: Double
    public let unit: String
    public let timestamp: Double
    public let source: String
    public let topic: String?
    public var date: Date { Date(timeIntervalSince1970: timestamp) }
    public func isFresh(at now: Date) -> Bool {
        (-5...60).contains(now.timeIntervalSince(date))
    }
    public init(id: String, deviceID: UUID, metric: String, value: Double, unit: String, timestamp: Double, source: String, topic: String? = nil) {
        self.id = id; self.deviceID = deviceID; self.metric = metric; self.value = value; self.unit = unit
        self.timestamp = timestamp; self.source = source; self.topic = topic
    }
}
