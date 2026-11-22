import CocoaMQTT
import Combine
import RoomTwinCore
import Security
import SwiftUI

struct MQTTBroker: Codable, Equatable {
    var host = ""
    var port: UInt16 = 8883
    var tls = true
    var username = ""
    var storesPassword: Bool?
}

@MainActor
final class MQTTSession: ObservableObject {
    @Published private(set) var broker: MQTTBroker
    @Published private(set) var enabled: Bool
    @Published private(set) var status = "Disconnected"
    @Published private(set) var issue: String?
    let readingsUpdated = PassthroughSubject<UUID, Never>()

    private let store: EquipmentStore?
    private let defaults: UserDefaults
    private var foreground = false
    private var client: CocoaMQTT?
    private var devicesByTopic: [String: [UUID]] = [:]
    private var requestedTopics: Set<String> = []

    init(store: EquipmentStore?, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        let savedBroker = defaults.data(forKey: "mqtt.broker")
            .flatMap { try? JSONDecoder().decode(MQTTBroker.self, from: $0) } ?? MQTTBroker()
        broker = savedBroker
        enabled = defaults.bool(forKey: "mqtt.enabled") && !savedBroker.host.isEmpty
    }

    func setForeground(_ foreground: Bool) {
        guard self.foreground != foreground else { return }
        self.foreground = foreground
        if foreground && enabled {
            start()
        } else if !foreground {
            stop(status: enabled ? "Paused in background" : "Disconnected")
        }
    }

    func connect(to broker: MQTTBroker, password: String) throws {
        var broker = broker
        broker.host = broker.host.trimmingCharacters(in: .whitespacesAndNewlines)
        broker.username = broker.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !broker.host.isEmpty, !broker.host.contains("/"), !broker.host.contains(where: \.isWhitespace),
              !broker.host.utf8.contains(0), broker.port > 0 else {
            throw EquipmentError.invalid("Enter a broker hostname or IP address and a valid port.")
        }
        guard password.isEmpty || !broker.username.isEmpty else {
            throw EquipmentError.invalid("Enter the broker username for this password.")
        }
        guard store != nil else { throw EquipmentError.database("Equipment database is unavailable.") }
        broker.storesPassword = !password.isEmpty
        let encoded = try JSONEncoder().encode(broker)
        if !password.isEmpty || self.broker.storesPassword == true { try MQTTPassword.save(password) }
        defaults.set(encoded, forKey: "mqtt.broker")
        defaults.set(true, forKey: "mqtt.enabled")
        self.broker = broker
        enabled = true
        if foreground { start() }
    }

    func disconnect() {
        enabled = false
        defaults.set(false, forKey: "mqtt.enabled")
        issue = nil
        stop(status: "Disconnected")
    }

    func refreshTopics() async {
        guard let store else { return }
        do {
            let devices = try await store.mqttDevices()
            guard !Task.isCancelled else { return }
            var mapping: [String: [UUID]] = [:]
            for device in devices {
                if let topic = device.mqttTopic { mapping[topic, default: []].append(device.id) }
            }
            devicesByTopic = mapping
            syncSubscriptions()
        } catch {
            issue = error.localizedDescription
        }
    }

    private func start() {
        stop(status: "Connecting…")
        issue = nil
        let password: String
        do { password = try broker.storesPassword == true ? MQTTPassword.load() : "" }
        catch { stop(status: "Disconnected"); issue = error.localizedDescription; return }

        let id = "dt-" + UUID().uuidString.prefix(18)
        let mqtt = CocoaMQTT(clientID: String(id), host: broker.host, port: broker.port)
        mqtt.delegateQueue = .main
        mqtt.enableSSL = broker.tls
        mqtt.username = broker.username.isEmpty ? nil : broker.username
        mqtt.password = password.isEmpty ? nil : password
        mqtt.cleanSession = true
        mqtt.keepAlive = 20
        mqtt.autoReconnect = true
        mqtt.autoReconnectTimeInterval = 2
        mqtt.maxAutoReconnectTimeInterval = 30
        mqtt.logLevel = .error
        mqtt.didConnectAck = { [weak self] mqtt, ack in
            MainActor.assumeIsolated {
                guard let self, self.client === mqtt else { return }
                if ack == .accept {
                    self.requestedTopics.removeAll()
                    self.status = "Connected"
                    self.issue = nil
                    Task { await self.refreshTopics() }
                } else {
                    self.stop(status: "Connection rejected")
                    self.issue = "Broker refused the connection (\(ack.description))."
                }
            }
        }
        mqtt.didDisconnect = { [weak self] mqtt, error in
            MainActor.assumeIsolated {
                guard let self, self.client === mqtt else { return }
                self.requestedTopics.removeAll()
                self.status = "Reconnecting…"
                self.issue = error?.localizedDescription
            }
        }
        mqtt.didSubscribeTopics = { [weak self] mqtt, _, failed in
            MainActor.assumeIsolated {
                guard let self, self.client === mqtt, !failed.isEmpty else { return }
                self.issue = "Subscription refused for \(failed.joined(separator: ", "))."
            }
        }
        mqtt.didReceiveMessage = { [weak self] mqtt, message, _ in
            Task { @MainActor in
                await self?.receive(message, from: mqtt)
            }
        }
        client = mqtt
        if !mqtt.connect(timeout: 10) {
            stop(status: "Disconnected")
            issue = "Could not start the MQTT connection."
        }
    }

    private func stop(status: String) {
        let oldClient = client
        client = nil
        oldClient?.autoReconnect = false
        oldClient?.disconnect()
        requestedTopics.removeAll()
        self.status = status
    }

    private func syncSubscriptions() {
        guard let client, client.connState == .connected else { return }
        let wanted = Set(devicesByTopic.keys)
        let removed = requestedTopics.subtracting(wanted)
        let added = wanted.subtracting(requestedTopics)
        if !removed.isEmpty { client.unsubscribe(removed.sorted()) }
        if !added.isEmpty { client.subscribe(added.sorted().map { ($0, .qos1) }) }
        requestedTopics = wanted
    }

    private func receive(_ message: CocoaMQTTMessage, from mqtt: CocoaMQTT) async {
        guard client === mqtt, let store, let ids = devicesByTopic[message.topic] else { return }
        let receivedAt = Date()
        do {
            for id in ids {
                let readings = try MQTTReadings.decode(Data(message.payload), topic: message.topic, deviceID: id,
                                                       retained: message.retained, receivedAt: receivedAt)
                try await store.cache(readings, for: id)
                readingsUpdated.send(id)
            }
        } catch {
            if client === mqtt { issue = error.localizedDescription }
        }
    }
}

enum MQTTPassword {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "personal.ntua.DigitalTwins.mqtt",
        kSecAttrAccount as String: "broker"
    ]

    static func load() throws -> String {
        var match = query
        match[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data,
              let password = String(data: data, encoding: .utf8) else {
            throw EquipmentError.invalid("Could not read the MQTT password from Keychain.")
        }
        return password
    }

    static func save(_ password: String) throws {
        let status: OSStatus
        if password.isEmpty {
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        } else {
            let data = Data(password.utf8)
            let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if update == errSecItemNotFound {
                var item = query
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                status = SecItemAdd(item as CFDictionary, nil)
            } else {
                status = update
            }
        }
        guard status == errSecSuccess else {
            throw EquipmentError.invalid("Could not save the MQTT password in Keychain.")
        }
    }
}

struct MQTTSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var session: MQTTSession
    @State private var draft: MQTTBroker
    @State private var port: String
    @State private var password = ""
    @State private var error: String?

    init(session: MQTTSession) {
        self.session = session
        _draft = State(initialValue: session.broker)
        _port = State(initialValue: String(session.broker.port))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Broker") {
                    TextField("Hostname or IP address", text: $draft.host)
                        .textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Port", text: $port).keyboardType(.numberPad)
                    Toggle("Use TLS", isOn: $draft.tls)
                        .onChange(of: draft.tls) { _, enabled in
                            if port == "8883" || port == "1883" { port = enabled ? "8883" : "1883" }
                        }
                    TextField("Username (optional)", text: $draft.username)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password (optional)", text: $password)
                    if !draft.tls { Text("Plain TCP sends readings and credentials unencrypted. Use a trusted test network.").font(.footnote) }
                }
                .onChange(of: draft.host) { _, _ in password = "" }
                .onChange(of: draft.username) { _, _ in password = "" }
                Section("Connection") {
                    Text(session.status).accessibilityIdentifier("mqttStatus")
                    if let message = error ?? session.issue { Text(message).foregroundStyle(.red) }
                    Button("Save & Connect", action: connect).disabled(draft.host.isEmpty || UInt16(port) == nil)
                    if session.enabled { Button("Disconnect", role: .destructive) { session.disconnect() } }
                }
            }
            .navigationTitle("MQTT Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                guard session.broker.storesPassword == true else { return }
                do { password = try MQTTPassword.load() }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    private func connect() {
        guard let number = UInt16(port) else { return }
        draft.port = number
        do {
            try session.connect(to: draft, password: password)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
