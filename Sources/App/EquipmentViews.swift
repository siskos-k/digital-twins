import SwiftUI
import Charts
import RoomTwinCore

enum LocalEquipmentDatabase {
    static let result = Result {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return try EquipmentStore(url: root.appendingPathComponent("equipment.sqlite"))
    }
}

@MainActor
final class EquipmentRoomModel: ObservableObject {
    @Published private(set) var devices: [Equipment] = []
    @Published private(set) var latestReadings: [UUID: [TelemetryReading]] = [:]
    @Published private(set) var historyRevisions: [UUID: Int] = [:]
    @Published private(set) var demoDeviceID: UUID?
    @Published var error: String?
    private var store: EquipmentStore?
    let roomID: UUID
    init(roomID: UUID) {
        self.roomID = roomID
        do { store = try LocalEquipmentDatabase.result.get() }
        catch { self.error = error.localizedDescription }
    }
    func load() async {
        guard let store else { return }
        do {
            let previous = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
            devices = try await store.devices(roomID: roomID)
            let ids = Set(devices.map(\.id))
            latestReadings = latestReadings.filter { ids.contains($0.key) }
            historyRevisions = historyRevisions.filter { ids.contains($0.key) }
            for device in devices where latestReadings[device.id] == nil || previous[device.id]?.mqttTopic != device.mqttTopic {
                if demoDeviceID == device.id && device.mqttTopic != nil { stopDemo() }
                try await refreshLatest(id: device.id)
            }
        } catch { self.error = error.localizedDescription }
    }
    func save(_ device: Equipment) async -> Bool {
        guard let store else { error = "Equipment database is unavailable."; return false }
        do { try await store.save(device); await load(); return true }
        catch { self.error = error.localizedDescription; return false }
    }
    func delete(_ device: Equipment) async -> Bool {
        guard let store else { return false }
        if demoDeviceID == device.id { stopDemo() }
        do { try await store.delete(id: device.id); await load(); return true }
        catch { self.error = error.localizedDescription; return false }
    }
    func toggleDemo(id: UUID) {
        error = nil
        demoDeviceID = demoDeviceID == id ? nil : id
    }
    func stopDemo() { demoDeviceID = nil }
    func runDemo(id: UUID?) async {
        guard let id, let store else { return }
        while !Task.isCancelled, demoDeviceID == id,
              let device = devices.first(where: { $0.id == id }), device.mqttTopic == nil {
            do {
                try await store.cache(DemoTelemetry.readings(for: device), for: id)
                try await refreshLatest(id: id)
                try await Task.sleep(for: .seconds(2))
            } catch is CancellationError {
                return
            } catch {
                if demoDeviceID == id { stopDemo() }
                self.error = error.localizedDescription
                return
            }
        }
    }
    func receiveUpdate(id: UUID) async {
        guard devices.contains(where: { $0.id == id }) else { return }
        do { try await refreshLatest(id: id) }
        catch { self.error = error.localizedDescription }
    }
    private func refreshLatest(id: UUID) async throws {
        let history = try await readings(id: id)
        guard let device = devices.first(where: { $0.id == id }) else { return }
        var latest: [String: TelemetryReading] = [:]
        for reading in history where latest[reading.metric] == nil {
            let activeSource = device.mqttTopic == nil ? reading.source == "simulated"
                : reading.source == "mqtt" && reading.topic == device.mqttTopic
            if activeSource { latest[reading.metric] = reading }
        }
        let current = latest.values.sorted { $0.metric < $1.metric }
        if latestReadings[id] != current { latestReadings[id] = current }
        historyRevisions[id, default: 0] += 1
    }
    func readings(id: UUID) async throws -> [TelemetryReading] {
        guard let store else { throw EquipmentError.invalid("Equipment database is unavailable.") }
        return try await store.readings(deviceID: id)
    }
}

struct EquipmentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var inventory: EquipmentRoomModel
    @State private var device: Equipment
    @State private var saving = false
    @State private var alarmEnabled: Bool
    @State private var alarmLimitText: String
    @State private var topic: String

    init(inventory: EquipmentRoomModel, device: Equipment) {
        self.inventory = inventory
        _device = State(initialValue: device)
        _alarmEnabled = State(initialValue: device.temperatureAlarmCelsius != nil)
        _alarmLimitText = State(initialValue: (device.temperatureAlarmCelsius ?? 28).formatted(.number.grouping(.never)))
        _topic = State(initialValue: device.mqttTopic ?? "")
    }

    private var alarmLimit: Double? {
        guard let value = try? FloatingPointFormatStyle<Double>.number.parseStrategy.parse(alarmLimitText),
              value.isFinite else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Equipment") {
                    TextField("Name", text: $device.name)
                    Picker("Category", selection: $device.kind) { ForEach(EquipmentKind.allCases) { Text($0.rawValue).tag($0) } }
                    TextField("Manufacturer", text: $device.manufacturer)
                    TextField("Model", text: $device.model)
                    TextField("Notes", text: $device.notes, axis: .vertical)
                }
                Section("Position in room · metres") {
                    Text(String(format: "x %.2f · y %.2f · z %.2f", device.position.x, device.position.y, device.position.z))
                    Text("Use Move marker on the equipment details screen to change its position.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Temperature alarm") {
                    Toggle("Enable temperature alarm", isOn: $alarmEnabled)
                    if alarmEnabled {
                        TextField("Limit in °C", text: $alarmLimitText)
                            .keyboardType(.numbersAndPunctuation)
                        if alarmLimit == nil { Text("Enter a temperature in °C.").foregroundStyle(.red) }
                    }
                }
                Section {
                    TextField("MQTT topic", text: $topic)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    Text("Use the sensor’s exact topic, or leave it blank for demo readings.")
                }
                if let error = inventory.error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Equipment").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        device.temperatureAlarmCelsius = alarmEnabled ? alarmLimit : nil
                        device.mqttTopic = topic
                        saving = true
                        Task { @MainActor in if await inventory.save(device) { dismiss() }; saving = false }
                    }.disabled(saving || (alarmEnabled && alarmLimit == nil) || device.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }.interactiveDismissDisabled(saving)
    }
}

struct EquipmentDetail: View {
    let id: UUID
    @ObservedObject var inventory: EquipmentRoomModel
    let move: (Equipment) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var readings: [TelemetryReading] = []
    @State private var historyError: String?
    @State private var editing: Equipment?
    @State private var confirmDelete = false
    @State private var selectedMetric = ""
    private var device: Equipment? { inventory.devices.first { $0.id == id } }
    private var latest: [TelemetryReading] { inventory.latestReadings[id] ?? [] }
    private var simulating: Bool { inventory.demoDeviceID == id }
    var body: some View {
        NavigationStack {
            List {
                if let device {
                    Section {
                        Label(device.kind.rawValue, systemImage: device.kind.symbol)
                        if !device.manufacturer.isEmpty || !device.model.isEmpty { Text("\(device.manufacturer) \(device.model)") }
                        if !device.notes.isEmpty { Text(device.notes) }
                        Button("Edit equipment") { editing = device }
                        Button("Move marker") { move(device); dismiss() }
                    }
                    if let limit = device.temperatureAlarmCelsius {
                        Section("Temperature alarm") {
                            Text("Limit \(limit.formatted()) °C")
                            TimelineView(.periodic(from: .now, by: 5)) { context in
                                switch device.temperatureAlarm(readings: latest, at: context.date) {
                                case .aboveLimit:
                                    Label("Temperature alarm active", systemImage: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.red)
                                case .withinLimit:
                                    Label("Temperature within limit", systemImage: "checkmark.circle")
                                case .waiting:
                                    Text("Waiting for a recent temperature reading").foregroundStyle(.secondary)
                                case .disabled:
                                    EmptyView()
                                }
                            }
                        }
                    }
                    Section(device.mqttTopic == nil ? "Local demo readings" : "MQTT readings") {
                        if let topic = device.mqttTopic {
                            Text(topic).font(.footnote.monospaced()).foregroundStyle(.secondary)
                        } else {
                            Button(simulating ? "Stop demo readings" : "Start demo readings") { inventory.toggleDemo(id: id) }
                            Text("Simulated readings update the 3D card while you explore this room.").font(.footnote).foregroundStyle(.secondary)
                            if !latest.isEmpty {
                                Text("SIMULATED · saved on this iPhone").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if latest.isEmpty { Text("No readings yet").foregroundStyle(.secondary) }
                        ForEach(latest) { reading in
                            VStack(alignment: .leading) {
                                HStack {
                                    Text(reading.metric)
                                    Spacer()
                                    Text("\(reading.value, specifier: "%.2f") \(reading.unit)").monospacedDigit()
                                }
                                TimelineView(.periodic(from: .now, by: 5)) { context in
                                    Text("\(reading.source.uppercased()) · \(reading.date.formatted())\(reading.isFresh(at: context.date) ? "" : " · Stale")")
                                        .font(.caption).foregroundStyle(reading.source == "simulated" ? .orange : .secondary)
                                }
                            }
                        }
                    }
                    if !readings.isEmpty {
                        Section("History · latest 500 readings") {
                            let metrics = Array(Set(readings.map(\.metric))).sorted()
                            Picker("Measurement", selection: $selectedMetric) { ForEach(metrics, id: \.self) { Text($0).tag($0) } }
                            Chart(readings.filter { $0.metric == selectedMetric }.sorted { $0.timestamp < $1.timestamp }) {
                                LineMark(x: .value("Time", $0.date), y: .value($0.unit, $0.value), series: .value("Source", $0.source))
                            }.frame(height: 180)
                            if device.mqttTopic == nil {
                                Text("Demo generation stops when you leave the room or the app goes into the background.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section { Button("Delete equipment", role: .destructive) { confirmDelete = true } }
                    if let historyError { Text(historyError).foregroundStyle(.red) }
                    if let error = inventory.error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle(device?.name ?? "Equipment").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { EquipmentEditor(inventory: inventory, device: $0) }
            .confirmationDialog("Delete this equipment and its cached readings?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { if let device { Task { if await inventory.delete(device) { dismiss() } } } }
            }
            .task(id: inventory.historyRevisions[id]) {
                do {
                    let history = try await inventory.readings(id: id)
                    guard !Task.isCancelled else { return }
                    readings = history
                    historyError = nil
                    chooseMetric()
                } catch {
                    if !Task.isCancelled { historyError = error.localizedDescription }
                }
            }
        }
    }
    private func chooseMetric() { if !readings.contains(where: { $0.metric == selectedMetric }) { selectedMetric = latest.first?.metric ?? "" } }
}
