import SwiftUI
import SceneKit
import RoomPlan
import RoomTwinCore

struct ReviewView: View {
    private let captured: CapturedRoom?
    private let isSample: Bool
    private let scanHomeID: UUID?
    private let selectedSensors: Set<ScanThermometer>
    @ObservedObject var library: LibraryModel
    @State private var saved: SavedRoom?
    @AppStorage("roomAppearance") private var appearance = RoomAppearance.furnished
    @State private var furnishedURL: URL?
    @State private var furnishing = false
    @State private var furnishingError: String?
    @State private var name = ""
    @State private var modelURL: URL?
    @State private var previewDirectory: URL?
    @State private var error: String?
    @State private var busy = false
    @State private var exploring = false
    @State private var sharing: ShareItems?
    @State private var pendingMove: RoomHomeMove?
    @State private var sensorToPlace: ScanThermometer?
    @State private var sensorPlacements: [ScanThermometer: SensorPlacement] = [:]
    @State private var roomAwaitingSensors: SavedRoom?

    private struct RoomHomeMove { let homeID: UUID? }
    init(captured: CapturedRoom, library: LibraryModel, homeID: UUID? = nil, selectedSensors: Set<ScanThermometer> = []) {
        self.captured = captured; self.library = library; scanHomeID = homeID; isSample = false
        self.selectedSensors = selectedSensors
        _name = State(initialValue: "Room \(Date().formatted(date: .abbreviated, time: .omitted))")
    }
    init(saved: SavedRoom, library: LibraryModel) {
        captured = nil; scanHomeID = nil; self.library = library; isSample = false
        selectedSensors = []
        _saved = State(initialValue: saved); _name = State(initialValue: saved.name)
        _modelURL = State(initialValue: library.store.modelURL(for: saved))
    }
    init(sampleURL: URL, library: LibraryModel, selectedSensors: Set<ScanThermometer>) {
        captured = nil; scanHomeID = nil; self.library = library; isSample = true
        self.selectedSensors = selectedSensors
        _name = State(initialValue: SampleRoom.defaultName)
        _modelURL = State(initialValue: sampleURL)
    }
    private var elements: [RoomElement] {
        if let saved { return saved.elements }
        guard let captured else { return [] }
        let surfaces = captured.walls + captured.doors + captured.windows + captured.openings
        return surfaces.map { RoomElement(id: $0.identifier, kind: String(describing: $0.category).capitalized, width: $0.dimensions.x, height: $0.dimensions.y, depth: $0.dimensions.z) }
            + captured.objects.map { RoomElement(id: $0.identifier, kind: String(describing: $0.category).capitalized, width: $0.dimensions.x, height: $0.dimensions.y, depth: $0.dimensions.z) }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Group {
                    if let modelURL {
                        ModelViewer(url: appearance == .furnished ? furnishedURL ?? modelURL : modelURL, onError: { error = $0 })
                            .id(appearance == .furnished ? furnishedURL ?? modelURL : modelURL)
                    } else { ProgressView("Preparing model…").frame(maxWidth: .infinity) }
                }.frame(height: 300).background(Color(.secondarySystemBackground)).clipShape(RoundedRectangle(cornerRadius: 16))
                Picker("Appearance", selection: $appearance) {
                    ForEach(RoomAppearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("reviewAppearance")
                if appearance == .furnished {
                    if furnishing { ProgressView("Preparing furniture…") }
                    else { Text(furnishingError ?? "Representative furniture fitted to the scan; original dimensions are unchanged.").font(.caption).foregroundStyle(.secondary) }
                }
                Text("Drag to rotate · Pinch to zoom").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                if saved == nil {
                    TextField("Room name", text: $name).textFieldStyle(.roundedBorder).disabled(busy || roomAwaitingSensors != nil)
                    scanSensors
                    Button {
                        save()
                    } label: {
                        Label(busy ? "Saving…" : roomAwaitingSensors == nil ? "Save room" : "Retry saving sensors",
                              systemImage: "tray.and.arrow.down").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(busy || modelURL == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else if let saved {
                    Button { exploring = true } label: {
                        Label("Explore room & equipment", systemImage: "figure.walk").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                    Label("Saved on this iPhone", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    HStack {
                        Label("Home", systemImage: "house")
                        Spacer()
                        Picker("Home", selection: homeSelection(for: saved)) {
                            Text("Unassigned").tag(nil as UUID?)
                            ForEach(library.catalog.homes) { home in Text(home.name).tag(Optional(home.id)) }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("roomHome")
                    }
                    Button {
                        do { sharing = ShareItems(urls: try library.store.exportURLs(for: saved)) }
                        catch { self.error = error.localizedDescription }
                    } label: { Label("Export model and room data", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                }
                Text("Captured dimensions").font(.headline)
                Text("Estimated dimensions in metres. Verify measurements before using them for planning.").font(.footnote).foregroundStyle(.secondary)
                ForEach(elements) { element in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(element.kind).font(.subheadline.bold())
                        Text(String(format: "Width %.2f m · Height %.2f m · Depth %.2f m", element.width, element.height, element.depth))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                }
            }.padding()
        }
        .navigationTitle(saved?.name ?? "Review room")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await preparePreview()
            furnishing = true
            defer { furnishing = false }
            do {
                let json: Data
                if let captured { json = try JSONEncoder().encode(captured) }
                else if let saved { json = try Data(contentsOf: library.store.directory(for: saved).appendingPathComponent("room.json")) }
                else if isSample { json = SampleRoom.metadata }
                else { return }
                furnishedURL = try await FurnishedRoomRenderer.shared.model(json: json)
            } catch { furnishingError = "Showing scan geometry. Furniture unavailable: \(error.localizedDescription)" }
        }
        .onDisappear { cleanupPreview() }
        .fullScreenCover(isPresented: $exploring) {
            if let saved { RoomTour(room: saved, library: library) }
        }
        .sheet(item: $sharing) { ShareSheet(urls: $0.urls, onError: { error = $0 }) }
        .sheet(item: $sensorToPlace) { sensor in
            if let modelURL {
                PlaceScanSensor(sensor: sensor, url: modelURL,
                                placementFloor: isSample ? .sample : captured.flatMap(EquipmentPlacementFloor.init(captured:))) { position, normal in
                    sensorPlacements[sensor] = SensorPlacement(position: position, normal: normal)
                    sensorToPlace = nil
                }
            }
        }
        .confirmationDialog("Move room and remove its doorway links?", isPresented: Binding(
            get: { pendingMove != nil }, set: { if !$0 { pendingMove = nil } }
        ), titleVisibility: .visible, presenting: pendingMove) { move in
            if let saved {
                Button("Move room", role: .destructive) { assign(saved, to: move.homeID) }
            }
        }
        .alert("Unable to complete action", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
            if modelURL == nil { Button("Retry preview") { Task { await preparePreview() } } }
        } message: { Text(error ?? "") }
    }
    private var scanSensors: some View {
        VStack(alignment: .leading, spacing: 10) {
            let unplaced = ScanThermometer.allCases.filter { selectedSensors.contains($0) && sensorPlacements[$0] == nil }
            if !unplaced.isEmpty {
                Text("Selected sensors").font(.headline)
                ForEach(unplaced) { sensor in
                    Button("Place \(sensor.rawValue)", systemImage: "thermometer.medium") { sensorToPlace = sensor }
                        .buttonStyle(.bordered)
                        .disabled(busy || modelURL == nil)
                }
                Text("Only sensors you place in the model are saved.").font(.footnote).foregroundStyle(.secondary)
            }
            Menu {
                ForEach(ScanThermometer.allCases) { sensor in
                    Button(sensor.rawValue) { sensorToPlace = sensor }
                }
            } label: {
                Label("Add sensor", systemImage: "plus.circle").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(busy || modelURL == nil)
            ForEach(ScanThermometer.allCases) { sensor in
                if sensorPlacements[sensor] != nil {
                    HStack {
                        Label(sensor.rawValue, systemImage: "thermometer.medium")
                        Spacer()
                        Button(role: .destructive) { sensorPlacements.removeValue(forKey: sensor) } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .accessibilityLabel("Remove \(sensor.rawValue)")
                        .disabled(busy)
                    }
                }
            }
        }
    }
    private func homeSelection(for room: SavedRoom) -> Binding<UUID?> {
        Binding(get: { library.catalog.homeID(for: room.id) }, set: { homeID in
            guard homeID != library.catalog.homeID(for: room.id) else { return }
            if library.catalog.connections(for: room.id).isEmpty {
                assign(room, to: homeID)
            } else {
                pendingMove = RoomHomeMove(homeID: homeID)
            }
        })
    }

    private func assign(_ room: SavedRoom, to homeID: UUID?) {
        do { try library.assign(room, to: homeID) }
        catch { self.error = error.localizedDescription }
    }

    @MainActor private func preparePreview() async {
        guard modelURL == nil, let captured else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DigitalTwins-\(UUID())", isDirectory: true)
        do {
            let url = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent("model.usdz")
                try captured.export(to: url, exportOptions: .parametric)
                return url
            }.value
            if Task.isCancelled { try? FileManager.default.removeItem(at: folder); return }
            previewDirectory = folder; modelURL = url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            self.error = "Could not generate the preview: \(error.localizedDescription)"
        }
    }
    private func cleanupPreview() {
        if let previewDirectory { try? FileManager.default.removeItem(at: previewDirectory) }
        previewDirectory = nil
        if saved == nil && !isSample { modelURL = nil }
    }
    private func save() {
        guard let modelURL, !busy else { return }
        busy = true
        let store = library.store, roomName = name, roomElements = elements, sample = isSample
        let captured = self.captured
        Task { @MainActor in
            defer { busy = false }
            do {
                let equipmentStore = sensorPlacements.isEmpty ? nil : try LocalEquipmentDatabase.result.get()
                let room: SavedRoom
                if let roomAwaitingSensors {
                    room = roomAwaitingSensors
                } else {
                    room = try await Task.detached(priority: .userInitiated) {
                        let json: Data
                        if let captured {
                            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                            json = try encoder.encode(captured)
                        } else if sample {
                            json = SampleRoom.metadata
                        } else {
                            throw StorageError.missingFile("room.json")
                        }
                        return try store.save(name: roomName, elements: roomElements, capturedJSON: json) { destination in
                            try FileManager.default.copyItem(at: modelURL, to: destination)
                        }
                    }.value
                    roomAwaitingSensors = room
                }

                if let equipmentStore {
                    let devices = sensorPlacements.map { sensor, placement in
                        var device = Equipment(id: placement.id, roomID: room.id, name: sensor.rawValue,
                                               kind: .environment, position: placement.position)
                        device.surfaceNormal = placement.normal
                        return device
                    }
                    try await equipmentStore.save(devices)
                }
                saved = room
                roomAwaitingSensors = nil
                sensorPlacements.removeAll()
                self.modelURL = store.modelURL(for: room)
                cleanupPreview()
                if let scanHomeID {
                    do { try library.assign(room, to: scanHomeID) }
                    catch { self.error = "Room saved in Unassigned rooms. \(error.localizedDescription)" }
                }
                library.reload()
            } catch {
                if roomAwaitingSensors != nil {
                    library.reload()
                    self.error = "The room was saved, but its sensors could not be saved: \(error.localizedDescription). You can retry without duplicating the room."
                } else {
                    self.error = "Could not save this room: \(error.localizedDescription). You can try again."
                }
            }
        }
    }
}

enum ScanThermometer: String, CaseIterable, Identifiable {
    case a = "Thermometer A"
    case b = "Thermometer B"
    var id: Self { self }
}

private struct SensorPlacement {
    let id = UUID()
    let position: RoomPosition
    let normal: RoomPosition
}

private struct PlaceScanSensor: View {
    let sensor: ScanThermometer
    let url: URL
    let placementFloor: EquipmentPlacementFloor?
    let onPlace: (RoomPosition, RoomPosition) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var placing = true
    @State private var sceneError: String?
    @State private var cameraReset = UUID()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ExplorerSurface(url: url, mode: .orbit, appearance: .scan, placementFloor: placementFloor,
                                placing: placing, devices: [], latestReadings: [:],
                                now: .now, reset: cameraReset, entry: nil, portals: [], onEnter: { _ in },
                                onPlace: onPlace, onSelect: { _ in }, onError: { sceneError = $0 })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Sensor placement in 3D")
                    .accessibilityIdentifier("sensorPlacementScene")
                VStack(spacing: 8) {
                    Text(sceneError ?? (placing ? "Tap a surface where the sensor is located." : "Drag to rotate. Pinch to zoom."))
                        .font(.footnote).multilineTextAlignment(.center)
                    Button(placing ? "Rotate model" : "Place sensor") {
                        sceneError = nil
                        placing.toggle()
                    }
                        .buttonStyle(.bordered)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
            .navigationTitle("Place \(sensor.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

struct ModelViewer: UIViewRepresentable {
    let loadScene: () throws -> SCNScene
    let onError: (String) -> Void
    init(url: URL, onError: @escaping (String) -> Void) {
        self.init(loadScene: { try SCNScene(url: url) }, onError: onError)
    }
    init(loadScene: @escaping () throws -> SCNScene, onError: @escaping (String) -> Void) {
        self.loadScene = loadScene
        self.onError = onError
    }
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .secondarySystemBackground
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        do {
            let scene = try loadScene()
            view.scene = scene
            let bounds = scene.rootNode.boundingBox
            let centre = SCNVector3((bounds.min.x + bounds.max.x) / 2, (bounds.min.y + bounds.max.y) / 2, (bounds.min.z + bounds.max.z) / 2)
            let extent = max(bounds.max.x - bounds.min.x, bounds.max.y - bounds.min.y, bounds.max.z - bounds.min.z, 1)
            let camera = SCNNode(); camera.camera = SCNCamera(); camera.camera?.zFar = 1000
            camera.position = SCNVector3(centre.x + extent, centre.y + extent, centre.z + extent * 1.5)
            camera.look(at: centre)
            scene.rootNode.addChildNode(camera); view.pointOfView = camera
            view.defaultCameraController.target = centre
        } catch {
            DispatchQueue.main.async { onError("Could not open the 3D model: \(error.localizedDescription)") }
        }
        return view
    }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

struct ShareItems: Identifiable { let id = UUID(); let urls: [URL] }
struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    let onError: (String) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, error in
            if let error { DispatchQueue.main.async { onError("Export failed: \(error.localizedDescription)") } }
        }
        return controller
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
