import SceneKit
import SwiftUI
import RoomTwinCore

struct RoomLinkEditor: View {
    @ObservedObject var library: LibraryModel
    let homeID: UUID
    @State private var firstID: UUID?
    @State private var secondID: UUID?
    @State private var first: RoomDoorway?
    @State private var second: RoomDoorway?
    @State private var picking: DoorwayRequest?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private struct DoorwayRequest: Identifiable {
        let room: SavedRoom
        let isFirst: Bool
        var id: UUID { room.id }
    }

    init(library: LibraryModel, homeID: UUID) {
        self.library = library
        self.homeID = homeID
        let rooms = library.rooms(in: homeID)
        let first = rooms.first?.id
        let links = library.catalog.connections(in: homeID)
        _firstID = State(initialValue: first)
        _secondID = State(initialValue: first.flatMap { root in
            let connected = RoomPlacement.layout(from: root, connections: links)
            return rooms.first { connected[$0.id] == nil }?.id
        })
    }

    private var rooms: [SavedRoom] { library.rooms(in: homeID) }
    private var destinations: [SavedRoom] {
        guard let firstID else { return [] }
        let connected = RoomPlacement.layout(from: firstID, connections: library.catalog.connections(in: homeID))
        return rooms.filter { connected[$0.id] == nil }
    }

    var body: some View {
        NavigationStack {
            Form {
                Text("Choose adjacent rooms and mark the same doorway in both scans.")
                Section("First room") {
                    Picker("Room", selection: $firstID) {
                        ForEach(rooms) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button(first == nil ? "Mark first doorway" : "Change first doorway") {
                        pick(firstID, isFirst: true)
                    }.disabled(firstID == nil)
                }
                Section("Adjacent room") {
                    if destinations.isEmpty {
                        Text("All rooms already share this layout.").foregroundStyle(.secondary)
                    } else {
                        Picker("Room", selection: $secondID) {
                            ForEach(destinations) { Text($0.name).tag(Optional($0.id)) }
                        }
                        Button(second == nil ? "Mark second doorway" : "Change second doorway") {
                            pick(secondID, isFirst: false)
                        }.disabled(secondID == nil)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .onChange(of: firstID) { _, _ in
                first = nil
                if !destinations.contains(where: { $0.id == secondID }) { secondID = destinations.first?.id }
            }
            .onChange(of: secondID) { _, _ in second = nil }
            .navigationTitle("Link rooms")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save link", action: save).disabled(first == nil || second == nil)
                }
            }
            .sheet(item: $picking) { request in
                DoorwayEditor(room: request.room, url: library.store.modelURL(for: request.room)) { doorway in
                    if request.isFirst { first = doorway } else { second = doorway }
                }
            }
        }
    }

    private func pick(_ id: UUID?, isFirst: Bool) {
        guard let room = rooms.first(where: { $0.id == id }) else { return }
        picking = DoorwayRequest(room: room, isFirst: isFirst)
    }

    private func save() {
        guard let first, let second else { return }
        do {
            try library.changeCatalog { try $0.link(first, to: second, in: homeID) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct DoorwayEditor: View {
    let room: SavedRoom
    let url: URL
    let onSave: (RoomDoorway) -> Void
    @State private var position: RoomPosition?
    @State private var inside: RoomPosition?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private var doorway: RoomDoorway? {
        guard let position, let inside else { return nil }
        return try? RoomDoorway(roomID: room.id, position: position, inside: inside)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text(position == nil ? "Tap the middle of the doorway."
                     : inside == nil ? "Tap straight inside the room, perpendicular to the doorway."
                     : "Blue marks the doorway. Green points into the room.")
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                DoorwayPlan(url: url, position: position, inside: inside, onTap: mark, onError: { error = $0 })
                    .aspectRatio(1, contentMode: .fit)
                    .accessibilityLabel("Doorway floor plan")
                    .accessibilityIdentifier("doorwayPlan")
                if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
                Button("Reset points") { position = nil; inside = nil; error = nil }
                    .disabled(position == nil)
                    .padding(.bottom)
            }
            .navigationTitle(room.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use doorway") {
                        if let doorway { onSave(doorway); dismiss() }
                    }.disabled(doorway == nil)
                }
            }
        }
    }

    private func mark(_ point: RoomPosition) {
        if let position {
            do {
                _ = try RoomDoorway(roomID: room.id, position: position, inside: point)
                inside = point
                error = nil
            } catch { self.error = error.localizedDescription }
        } else {
            position = point
        }
    }
}

private struct DoorwayPlan: UIViewRepresentable {
    let url: URL
    let position: RoomPosition?
    let inside: RoomPosition?
    let onTap: (RoomPosition) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .secondarySystemBackground
        view.autoenablesDefaultLighting = true
        do {
            let scene = try SCNScene(url: url)
            let bounds = scene.rootNode.boundingBox
            let extent = max(bounds.max.x - bounds.min.x, bounds.max.z - bounds.min.z, 1)
            let camera = SCNNode()
            camera.camera = SCNCamera()
            camera.camera?.usesOrthographicProjection = true
            camera.camera?.projectionDirection = .vertical
            camera.camera?.orthographicScale = Double(extent) * 1.3
            camera.camera?.zFar = 1000
            camera.position = SCNVector3((bounds.min.x + bounds.max.x) / 2, bounds.max.y + extent, (bounds.min.z + bounds.max.z) / 2)
            camera.eulerAngles.x = -.pi / 2
            scene.rootNode.addChildNode(camera)
            scene.rootNode.addChildNode(context.coordinator.points)
            view.scene = scene
            view.pointOfView = camera
            context.coordinator.bounds = bounds
            view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        } catch {
            DispatchQueue.main.async { onError("Could not open the room model: \(error.localizedDescription)") }
        }
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.drawPoints()
    }

    final class Coordinator: NSObject {
        var parent: DoorwayPlan
        var bounds: (min: SCNVector3, max: SCNVector3)?
        let points = SCNNode()

        init(_ parent: DoorwayPlan) { self.parent = parent }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView, let bounds else { return }
            let location = gesture.location(in: view)
            let near = view.unprojectPoint(SCNVector3(Float(location.x), Float(location.y), 0))
            let far = view.unprojectPoint(SCNVector3(Float(location.x), Float(location.y), 1))
            guard abs(far.y - near.y) > 0.001 else { return }
            let t = (bounds.min.y - near.y) / (far.y - near.y)
            let x = near.x + t * (far.x - near.x), z = near.z + t * (far.z - near.z)
            guard (bounds.min.x - 0.3...bounds.max.x + 0.3).contains(x),
                  (bounds.min.z - 0.3...bounds.max.z + 0.3).contains(z) else { return }
            parent.onTap(RoomPosition(x: x, y: bounds.min.y, z: z))
        }

        func drawPoints() {
            guard let bounds else { return }
            points.childNodes.forEach { $0.removeFromParentNode() }
            let radius = max(bounds.max.x - bounds.min.x, bounds.max.z - bounds.min.z, 1) * 0.027
            for (point, color) in [(parent.position, UIColor.systemBlue), (parent.inside, UIColor.systemGreen)] {
                guard let point else { continue }
                let dot = SCNNode(geometry: SCNSphere(radius: CGFloat(radius)))
                dot.position = SCNVector3(point.x, bounds.max.y + radius, point.z)
                dot.geometry?.firstMaterial?.diffuse.contents = color
                dot.geometry?.firstMaterial?.lightingModel = .constant
                points.addChildNode(dot)
            }
        }
    }
}

struct HomeLayoutView: View {
    let rooms: [SavedRoom]
    let links: [RoomConnection]
    let store: RoomStore
    @State private var rootID: UUID
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(rooms: [SavedRoom], links: [RoomConnection], store: RoomStore, rootID: UUID) {
        self.rooms = rooms
        self.links = links
        self.store = store
        _rootID = State(initialValue: rootID)
    }

    var body: some View {
        let placements = RoomPlacement.layout(from: rootID, connections: links)
        let members = rooms.filter { placements[$0.id] != nil }
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Starting room", selection: $rootID) {
                    ForEach(rooms.filter { room in links.contains { $0.endpoints(from: room.id) != nil } }) {
                        Text($0.name).tag($0.id)
                    }
                }
                Text("\(members.count) aligned rooms").font(.footnote).foregroundStyle(.secondary)
                ModelViewer(loadScene: {
                    let layout = SCNScene()
                    for room in members {
                        guard let placement = placements[room.id] else { continue }
                        let source = try SCNScene(url: store.modelURL(for: room))
                        let node = SCNNode()
                        node.position = SCNVector3(placement.position.x, placement.position.y, placement.position.z)
                        node.eulerAngles.y = placement.yaw
                        node.addChildNode(source.rootNode.clone())
                        layout.rootNode.addChildNode(node)
                    }
                    return layout
                }, onError: { error = $0 })
                    .id(rootID)
                    .accessibilityLabel("Aligned 3D rooms")
                    .accessibilityIdentifier("homeLayoutScene")
                Text("Drag to rotate · Pinch to zoom").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical)
            .navigationTitle("3D home layout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Unable to open layout", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }
}

struct RoomPortal: Identifiable, Equatable {
    let id: UUID
    let destination: SavedRoom
    let exit: RoomDoorway
    let entry: RoomDoorway
}

struct RoomTour: View {
    @ObservedObject var library: LibraryModel
    @State private var room: SavedRoom
    @State private var entry: RoomDoorway?

    init(room: SavedRoom, library: LibraryModel) {
        self.library = library
        _room = State(initialValue: room)
    }

    private var portals: [RoomPortal] {
        library.catalog.connections(for: room.id).compactMap { link in
            guard let (exit, entry) = link.endpoints(from: room.id),
                  let destination = library.rooms.first(where: { $0.id == entry.roomID }) else { return nil }
            return RoomPortal(id: link.id, destination: destination, exit: exit, entry: entry)
        }
    }

    var body: some View {
        RoomExplorer(room: room, url: library.store.modelURL(for: room), entry: entry, portals: portals) { portal in
            entry = portal.entry
            room = portal.destination
        }
        .id(room.id)
    }
}
