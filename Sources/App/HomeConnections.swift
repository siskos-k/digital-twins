import SceneKit
import SwiftUI
import RoomTwinCore
import RoomPlan

struct RoomLinkEditor: View {
    @ObservedObject var library: LibraryModel
    let homeID: UUID
    let connection: RoomConnection?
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

    init(library: LibraryModel, homeID: UUID, connection: RoomConnection? = nil) {
        self.library = library
        self.homeID = homeID
        self.connection = connection
        if let connection {
            _firstID = State(initialValue: connection.first.roomID)
            _secondID = State(initialValue: connection.second.roomID)
            _first = State(initialValue: connection.first)
            _second = State(initialValue: connection.second)
            return
        }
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
                Text(connection == nil ? "Choose adjacent rooms and mark the same doorway in both scans."
                     : "Change either side of the doorway to update the layout.")
                Section("First room") {
                    if let connection {
                        Text(roomName(connection.first.roomID))
                    } else {
                        Picker("Room", selection: $firstID) {
                            ForEach(rooms) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }
                    Button(first == nil ? "Mark first doorway" : "Change first doorway") {
                        pick(firstID, isFirst: true)
                    }.disabled(firstID == nil)
                }
                Section("Adjacent room") {
                    if connection == nil && destinations.isEmpty {
                        Text("All rooms already share this layout.").foregroundStyle(.secondary)
                    } else {
                        if let connection {
                            Text(roomName(connection.second.roomID))
                        } else {
                            Picker("Room", selection: $secondID) {
                                ForEach(destinations) { Text($0.name).tag(Optional($0.id)) }
                            }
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
            .navigationTitle(connection == nil ? "Link rooms" : "Edit doorways")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(connection == nil ? "Save link" : "Save changes", action: save)
                        .disabled(first == nil || second == nil)
                }
            }
            .sheet(item: $picking) { request in
                DoorwayEditor(room: request.room, url: library.store.modelURL(for: request.room),
                              existing: request.isFirst ? first : second) { doorway in
                    if request.isFirst { first = doorway } else { second = doorway }
                }
            }
        }
    }

    private func roomName(_ id: UUID) -> String { rooms.first { $0.id == id }?.name ?? "Room" }

    private func pick(_ id: UUID?, isFirst: Bool) {
        guard let room = rooms.first(where: { $0.id == id }) else { return }
        picking = DoorwayRequest(room: room, isFirst: isFirst)
    }

    private func save() {
        guard let first, let second else { return }
        do {
            try library.changeCatalog {
                if let connection { try $0.updateDoorways(id: connection.id, first: first, second: second, in: homeID) }
                else { try $0.link(first, to: second, in: homeID) }
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct DoorwayEditor: View {
    let room: SavedRoom
    let url: URL
    let existing: RoomDoorway?
    let onSave: (RoomDoorway) -> Void
    @State private var doorwayTap: RoomPosition?
    @State private var inside: RoomPosition?
    @State private var modelError: String?
    @State private var walls: [RoomWall] = []
    @State private var snapToWall = true
    @Environment(\.dismiss) private var dismiss

    private var snap: (wall: RoomWall, position: RoomPosition)? {
        guard snapToWall, let doorwayTap else { return nil }
        return RoomWall.nearest(to: doorwayTap, in: walls)
    }
    private var position: RoomPosition? { snap?.position ?? doorwayTap }
    private var facingPoint: RoomPosition? {
        guard let inside else { return nil }
        if let snap { return snap.wall.inwardPoint(from: snap.position, toward: inside) }
        return inside
    }
    private var doorway: RoomDoorway? {
        guard let position, let facingPoint else { return nil }
        return try? RoomDoorway(roomID: room.id, position: position, inside: facingPoint)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text(position == nil ? "Tap the middle of the doorway."
                     : doorway == nil ? "Tap inside the room, away from the doorway."
                     : "Blue marks the doorway. Green points into the room.")
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                if !walls.isEmpty {
                    Toggle("Snap to nearest wall", isOn: $snapToWall).padding(.horizontal)
                }
                DoorwayPlan(url: url, position: position ?? existing?.position,
                            inside: position == nil ? existing?.pointInside(distance: 0.6) : doorway?.pointInside(distance: 0.6),
                            onTap: mark, onLoadWalls: { walls = $0 }, onError: { modelError = $0 })
                    .aspectRatio(1, contentMode: .fit)
                    .accessibilityLabel("Doorway floor plan")
                    .accessibilityIdentifier("doorwayPlan")
                if let modelError { Text(modelError).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
                if inside != nil && doorway == nil {
                    Text("Tap farther inside the room.").font(.footnote).foregroundStyle(.red)
                }
                Button("Reset points") { doorwayTap = nil; inside = nil }
                    .disabled(doorwayTap == nil)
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
        if doorwayTap == nil { doorwayTap = point }
        else { inside = point }
    }
}

private struct DoorwayPlan: UIViewRepresentable {
    let url: URL
    let position: RoomPosition?
    let inside: RoomPosition?
    let onTap: (RoomPosition) -> Void
    let onLoadWalls: ([RoomWall]) -> Void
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
            let walls = walls(in: bounds)
            DispatchQueue.main.async { onLoadWalls(walls) }
            view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        } catch {
            DispatchQueue.main.async { onError("Could not open the room model: \(error.localizedDescription)") }
        }
        return view
    }

    private func walls(in bounds: (min: SCNVector3, max: SCNVector3)) -> [RoomWall] {
        let json = url.deletingLastPathComponent().appendingPathComponent("room.json")
        guard let data = try? Data(contentsOf: json) else { return [] }
        if let room = try? JSONDecoder().decode(CapturedRoom.self, from: data) {
            return room.walls.filter { $0.curve == nil }.map { wall in
                let halfWidth = wall.dimensions.x / 2
                let a = wall.transform * SIMD4<Float>(-halfWidth, 0, 0, 1)
                let b = wall.transform * SIMD4<Float>(halfWidth, 0, 0, 1)
                return RoomWall(start: RoomPosition(x: a.x, y: a.y, z: a.z),
                                end: RoomPosition(x: b.x, y: b.y, z: b.z))
            }
        }
        // The synthetic model has an open front, which acts as its doorway boundary.
        guard let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              metadata["source"] as? String == "simulated" else { return [] }
        let corners = [
            RoomPosition(x: bounds.min.x, y: bounds.min.y, z: bounds.min.z),
            RoomPosition(x: bounds.max.x, y: bounds.min.y, z: bounds.min.z),
            RoomPosition(x: bounds.max.x, y: bounds.min.y, z: bounds.max.z),
            RoomPosition(x: bounds.min.x, y: bounds.min.y, z: bounds.max.z)
        ]
        return corners.indices.map { RoomWall(start: corners[$0], end: corners[($0 + 1) % corners.count]) }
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
