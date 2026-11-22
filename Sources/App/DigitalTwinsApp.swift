import SwiftUI
import RoomPlan
import RoomTwinCore
import AVFoundation
import Security

@main
struct DigitalTwinsApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var mqtt = MQTTSession(store: try? LocalEquipmentDatabase.result.get())
    init() {
        // Retire this app's old Mac collector settings and token.
        UserDefaults.standard.removeObject(forKey: "collectorURL")
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: "personal.ntua.DigitalTwins.collector",
                       kSecAttrAccount as String: "api-token"] as CFDictionary)
    }
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(mqtt)
                .onChange(of: scenePhase, initial: true) { _, phase in mqtt.setForeground(phase != .background) }
        }
    }
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published var rooms: [SavedRoom] = []
    @Published private(set) var catalog = HomeCatalog()
    @Published var error: String?
    let store: RoomStore
    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        store = RoomStore(root: base.appendingPathComponent("Rooms", isDirectory: true))
        reload()
    }
    func reload() {
        do { rooms = try store.list() }
        catch { self.error = "Could not load saved rooms: \(error.localizedDescription)" }
        do { catalog = try store.loadHomeCatalog() }
        catch { self.error = "Could not load homes: \(error.localizedDescription)" }
    }

    func rooms(in homeID: UUID?) -> [SavedRoom] {
        rooms.filter { catalog.homeID(for: $0.id) == homeID }
    }

    func assign(_ room: SavedRoom, to homeID: UUID?) throws {
        try changeCatalog { try $0.assign(roomID: room.id, to: homeID) }
    }

    func changeCatalog(_ edit: (inout HomeCatalog) throws -> Void) throws {
        var updated = try store.loadHomeCatalog()
        try edit(&updated)
        try store.saveHomeCatalog(updated)
        catalog = updated
    }
}

private struct ScanDestination: Identifiable {
    let id = UUID()
    let homeID: UUID?
}

struct LibraryView: View {
    @StateObject private var library = LibraryModel()
    @EnvironmentObject private var mqtt: MQTTSession
    @State private var mqttSettings = false
    @State private var creatingSample = false
    @State private var scanning: ScanDestination?
    @State private var creatingHome = false
    @State private var requestingPermission = false
    private let supported = RoomCaptureSession.isSupported
    var body: some View {
        NavigationStack {
            List {
                Section("Homes") {
                    ForEach(library.catalog.homes) { home in
                        NavigationLink {
                            HomeRoomsView(homeID: home.id, library: library, supported: supported,
                                          requestingPermission: requestingPermission, creatingSample: creatingSample,
                                          scan: { requestScan(in: home.id) }, addSample: { createSample(in: home.id) })
                        } label: {
                            Label(home.name, systemImage: "house")
                        }
                    }
                    Button("Add home", systemImage: "plus") { creatingHome = true }
                }
                Section("Unassigned rooms") {
                    let rooms = library.rooms(in: nil)
                    if rooms.isEmpty {
                        Text("New scans appear here unless you start them from a home.").foregroundStyle(.secondary)
                    }
                    ForEach(rooms) { room in RoomRow(room: room, library: library) }
                }
            }
            .navigationTitle("Digital Twins")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(creatingSample ? "Creating sample…" : "Add sample room", systemImage: "cube") {
                            createSample(in: nil)
                        }.disabled(creatingSample)
                        Button("MQTT Settings", systemImage: "sensor") { mqttSettings = true }
                    } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Room options").accessibilityIdentifier("roomOptions")
                }
            }
            .safeAreaInset(edge: .bottom) {
                ScanRoomButton(supported: supported, requestingPermission: requestingPermission) { requestScan(in: nil) }
            }
        }
        .fullScreenCover(item: $scanning, onDismiss: library.reload) {
            ScanFlow(library: library, homeID: $0.homeID)
        }
        .sheet(isPresented: $mqttSettings) { MQTTSettingsView(session: mqtt) }
        .sheet(isPresented: $creatingHome) { HomeEditor(library: library) }
        .alert("Unable to continue", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            if AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            }
            Button("OK", role: .cancel) { library.error = nil }
        } message: { Text(library.error ?? "") }
    }
    private func createSample(in homeID: UUID?) {
        guard !creatingSample else { return }
        creatingSample = true
        Task { @MainActor in
            defer { creatingSample = false }
            do {
                var name = SampleRoom.defaultName
                if let homeID {
                    let usedNames = Set(library.rooms(in: homeID).map(\.name))
                    var number = 2
                    while usedNames.contains(name) {
                        name = "Sample room \(number) · simulated"
                        number += 1
                    }
                }
                let room = try await SampleRoom.create(in: library.store, name: name)
                if let homeID { try library.assign(room, to: homeID) }
            } catch { library.error = error.localizedDescription }
            library.reload()
        }
    }
    private func requestScan(in homeID: UUID?) {
        guard supported, !requestingPermission else { return }
        requestingPermission = true
        Task { @MainActor in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            requestingPermission = false
            if allowed { scanning = ScanDestination(homeID: homeID) }
            else { library.error = "Camera access is required to scan a room. Enable it in Settings, then try again." }
        }
    }
}

private struct RoomRow: View {
    let room: SavedRoom
    @ObservedObject var library: LibraryModel

    var body: some View {
        NavigationLink {
            ReviewView(saved: room, library: library)
        } label: {
            Label {
                VStack(alignment: .leading) {
                    Text(room.name).font(.headline)
                    Text(room.createdAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    Text("\(room.elements.count) captured elements").font(.caption).foregroundStyle(.secondary)
                }
            } icon: { Image(systemName: "cube") }
        }
    }
}

private struct ScanRoomButton: View {
    let supported: Bool
    let requestingPermission: Bool
    let scan: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            if !supported { Text("Scanning requires a LiDAR-equipped iPhone.").font(.footnote).foregroundStyle(.secondary) }
            Button(action: scan) {
                Label(requestingPermission ? "Requesting camera access…" : "Scan a room", systemImage: "viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!supported || requestingPermission)
        }
        .padding().background(.bar)
    }
}

private struct HomeRoomsView: View {
    let homeID: UUID
    @ObservedObject var library: LibraryModel
    let supported: Bool
    let requestingPermission: Bool
    let creatingSample: Bool
    let scan: () -> Void
    let addSample: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var confirmingDeletion = false
    @State private var linking = false
    @State private var editingConnection: RoomConnection?
    @State private var showingLayout = false
    @State private var linkToRemove: UUID?

    private var home: SavedHome? { library.catalog.homes.first { $0.id == homeID } }
    private var rooms: [SavedRoom] { library.rooms(in: homeID) }
    private var links: [RoomConnection] { library.catalog.connections(in: homeID) }

    var body: some View {
        List {
            Section("Rooms") {
                if rooms.isEmpty { Text("Scan a room or add a sample to get started.").foregroundStyle(.secondary) }
                ForEach(rooms) { room in RoomRow(room: room, library: library) }
            }
            if rooms.count >= 2 {
                Section("Connections") {
                    Button("Link rooms", systemImage: "link") { linking = true }
                    if !links.isEmpty {
                        Button("View 3D layout", systemImage: "cube.transparent") { showingLayout = true }
                    }
                    ForEach(links) { link in
                        Button { editingConnection = link } label: {
                            Label("\(roomName(link.first.roomID)) ↔ \(roomName(link.second.roomID))", systemImage: "door.left.hand.open")
                        }
                            .accessibilityHint("Edit doorways")
                            .accessibilityIdentifier("editDoorways")
                            .swipeActions {
                                Button("Unlink", role: .destructive) { linkToRemove = link.id }
                            }
                    }
                }
            }
        }
        .navigationTitle(home?.name ?? "Home")
        .toolbar {
            Menu {
                Button("Add sample room", systemImage: "cube", action: addSample).disabled(creatingSample)
                Button("Rename home", systemImage: "pencil") { renaming = true }
                if rooms.isEmpty {
                    Button("Delete empty home", systemImage: "trash", role: .destructive) { confirmingDeletion = true }
                }
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Home options").accessibilityIdentifier("homeOptions")
        }
        .safeAreaInset(edge: .bottom) {
            ScanRoomButton(supported: supported, requestingPermission: requestingPermission, scan: scan)
        }
        .sheet(isPresented: $renaming) {
            if let home { HomeEditor(library: library, home: home) }
        }
        .sheet(isPresented: $linking) { RoomLinkEditor(library: library, homeID: homeID) }
        .sheet(item: $editingConnection) { connection in
            RoomLinkEditor(library: library, homeID: homeID, connection: connection)
        }
        .fullScreenCover(isPresented: $showingLayout) {
            if let first = links.first {
                HomeLayoutView(rooms: rooms, links: links, store: library.store, rootID: first.first.roomID)
            }
        }
        .confirmationDialog("Remove this doorway link?", isPresented: Binding(
            get: { linkToRemove != nil }, set: { if !$0 { linkToRemove = nil } }
        ), titleVisibility: .visible, presenting: linkToRemove) { id in
            Button("Remove link", role: .destructive) {
                do { try library.changeCatalog { $0.unlink(id: id) } }
                catch { library.error = error.localizedDescription }
            }
        }
        .confirmationDialog("Delete this empty home?", isPresented: $confirmingDeletion, titleVisibility: .visible) {
            Button("Delete home", role: .destructive) {
                do {
                    try library.changeCatalog { try $0.deleteHome(id: homeID) }
                    dismiss()
                } catch { library.error = error.localizedDescription }
            }
        }
    }

    private func roomName(_ id: UUID) -> String { rooms.first { $0.id == id }?.name ?? "Room" }
}

private struct HomeEditor: View {
    let library: LibraryModel
    let home: SavedHome?
    @State private var name: String
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(library: LibraryModel, home: SavedHome? = nil) {
        self.library = library
        self.home = home
        _name = State(initialValue: home?.name ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Home name", text: $name)
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(home == nil ? "Add home" : "Rename home")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try library.changeCatalog { try $0.saveHome(name: name, id: home?.id) }
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
