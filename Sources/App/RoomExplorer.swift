import SwiftUI
import SceneKit
import RoomPlan
import simd
import RoomTwinCore
import UIKit

enum ExploreMode: String, CaseIterable { case orbit = "Overview", walk = "Walk inside" }

struct RoomExplorer: View {
    let room: SavedRoom
    let url: URL
    let entry: RoomDoorway?
    let portals: [RoomPortal]
    let onEnter: (RoomPortal) -> Void
    @StateObject private var inventory: EquipmentRoomModel
    @AppStorage("roomAppearance") private var appearance = RoomAppearance.furnished
    @State private var furnishedURL: URL?
    @State private var furnishing = false
    @State private var furnishingError: String?
    @State private var placementFloor: EquipmentPlacementFloor?
    @State private var mode: ExploreMode
    @State private var placing = false
    @State private var moving: Equipment?
    @State private var editor: Equipment?
    @State private var selected: Equipment?
    @State private var reset = UUID()
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var mqtt: MQTTSession
    init(room: SavedRoom, url: URL, entry: RoomDoorway?, portals: [RoomPortal], onEnter: @escaping (RoomPortal) -> Void) {
        self.room = room
        self.url = url
        self.entry = entry
        self.portals = portals
        self.onEnter = onEnter
        _mode = State(initialValue: entry == nil ? .orbit : .walk)
        _inventory = StateObject(wrappedValue: EquipmentRoomModel(roomID: room.id))
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("View", selection: $mode) { ForEach(ExploreMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).padding()
                Picker("Appearance", selection: $appearance) {
                    ForEach(RoomAppearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("explorerAppearance").padding(.horizontal).padding(.bottom, 8)
                if appearance == .furnished {
                    if furnishing { ProgressView("Preparing furniture…").font(.caption).padding(.bottom, 8) }
                    else { Text(furnishingError ?? "Representative furniture · equipment sizes are illustrative").font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 8) }
                }
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    ExplorerSurface(url: appearance == .furnished ? furnishedURL ?? url : url, mode: mode, appearance: appearance,
                        placementFloor: placementFloor,
                        placing: placing, devices: inventory.devices, latestReadings: inventory.latestReadings, now: context.date, reset: reset,
                        entry: entry, portals: portals, onEnter: onEnter,
                        onPlace: { position, normal in
                            if var device = moving {
                                device.position = position; device.surfaceNormal = normal
                                Task { if await inventory.save(device) { placing = false; moving = nil } }
                            } else {
                                var device = Equipment(roomID: room.id, position: position)
                                device.surfaceNormal = normal; editor = device
                                placing = false
                            }
                        }, onSelect: { selected = $0 }, onError: { error = $0 })
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("Interactive 3D room").accessibilityIdentifier("roomScene")
                VStack(spacing: 10) {
                    Text(placing ? "Tap a surface to \(moving == nil ? "place equipment" : "move the marker")." : mode == .walk ? "Drag to look around. Tap the floor to move. Tap a card for details." : "Drag to rotate. Pinch to zoom. Tap a card for details.")
                        .font(.footnote).multilineTextAlignment(.center)
                    HStack {
                        Button(placing ? "Cancel placement" : "Add equipment", systemImage: placing ? "xmark" : "plus.circle") {
                            placing.toggle(); moving = nil
                        }.buttonStyle(.borderedProminent)
                        Button("Reset view", systemImage: "arrow.counterclockwise") { reset = UUID() }.buttonStyle(.bordered)
                    }
                }.padding().background(.bar)
                if !inventory.devices.isEmpty || !portals.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(portals) { portal in
                                Button("Enter \(portal.destination.name)", systemImage: "door.left.hand.open") {
                                    onEnter(portal)
                                }.buttonStyle(.bordered).disabled(placing)
                            }
                            ForEach(inventory.devices) { device in
                                Button { selected = device } label: { Label(device.name, systemImage: device.kind.symbol) }.buttonStyle(.bordered)
                            }
                        }.padding(.horizontal)
                    }.frame(height: 52)
                }
                if let error = inventory.error { Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal) }
            }
            .navigationTitle(room.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .task {
                await inventory.load()
                furnishing = true
                defer { furnishing = false }
                do {
                    let json = try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent("room.json"))
                    placementFloor = EquipmentPlacementFloor(roomJSON: json)
                    furnishedURL = try await FurnishedRoomRenderer.shared.model(json: json)
                } catch { furnishingError = "Showing scan geometry. Furniture unavailable: \(error.localizedDescription)" }
            }
            .task(id: inventory.demoDeviceID) {
                if scenePhase == .active { await inventory.runDemo(id: inventory.demoDeviceID) }
            }
            .task(id: inventory.devices) { await mqtt.refreshTopics() }
            .onReceive(mqtt.readingsUpdated) { id in
                Task { await inventory.receiveUpdate(id: id) }
            }
            .onChange(of: scenePhase) { _, phase in if phase != .active { inventory.stopDemo() } }
            .sheet(item: $editor) { EquipmentEditor(inventory: inventory, device: $0) }
            .sheet(item: $selected) { device in
                EquipmentDetail(id: device.id, inventory: inventory, move: { moving = $0; placing = true })
            }
            .alert("Room navigation", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }
}

struct ExplorerSurface: UIViewRepresentable {
    let url: URL
    let mode: ExploreMode
    let appearance: RoomAppearance
    let placementFloor: EquipmentPlacementFloor?
    let placing: Bool
    let devices: [Equipment]
    let latestReadings: [UUID: [TelemetryReading]]
    let now: Date
    let reset: UUID
    let entry: RoomDoorway?
    let portals: [RoomPortal]
    let onEnter: (RoomPortal) -> Void
    let onPlace: (RoomPosition, RoomPosition) -> Void
    let onSelect: (Equipment) -> Void
    let onError: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .secondarySystemBackground
        view.autoenablesDefaultLighting = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        context.coordinator.view = view
        do { try context.coordinator.load() }
        catch { DispatchQueue.main.async { onError("Could not open this room: \(error.localizedDescription)") } }
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        view.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        return view
    }
    func updateUIView(_ uiView: SCNView, context: Context) {
        let coordinator = context.coordinator
        let changed = coordinator.parent.mode != mode || coordinator.parent.reset != reset
        let changedModel = coordinator.parent.url != url
        coordinator.parent = self
        if changedModel {
            do { try coordinator.load(preservingCamera: true) }
            catch { DispatchQueue.main.async { onError(error.localizedDescription) } }
        }
        uiView.allowsCameraControl = mode == .orbit && !placing
        if changed { coordinator.resetCamera() }
        coordinator.updateMarkers()
        coordinator.updateCards()
        coordinator.updatePortals()
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ExplorerSurface
        weak var view: SCNView?
        let camera = SCNNode()
        let markers = SCNNode()
        let portalNodes = SCNNode()
        var minimum = SCNVector3Zero, maximum = SCNVector3Zero
        var yaw: Float = 0, pitch: Float = 0
        var shownDevices: [Equipment] = []
        var shownAppearance: RoomAppearance?
        var shownPortals: [RoomPortal] = []
        var cards: [UUID: (node: SCNNode, content: EquipmentCard?)] = [:]
        init(_ parent: ExplorerSurface) { self.parent = parent }
        func load(preservingCamera: Bool = false) throws {
            guard let view else { return }
            let previousCamera = preservingCamera ? view.pointOfView?.simdWorldTransform : nil
            let scene = try SCNScene(url: parent.url)
            view.scene = scene
            let bounds = scene.rootNode.boundingBox
            minimum = bounds.min; maximum = bounds.max
            scene.rootNode.enumerateChildNodes { node, _ in
                node.categoryBitMask = 1
                node.geometry?.materials.forEach { $0.isDoubleSided = true }
            }
            camera.camera = SCNCamera(); camera.camera?.zNear = 0.05; camera.camera?.zFar = 1000; camera.camera?.fieldOfView = 75; camera.camera?.projectionDirection = .vertical
            scene.rootNode.addChildNode(camera)
            scene.rootNode.addChildNode(markers)
            scene.rootNode.addChildNode(portalNodes)
            let floor = SCNNode(geometry: SCNPlane(width: CGFloat(max(maximum.x - minimum.x, 1)), height: CGFloat(max(maximum.z - minimum.z, 1))))
            floor.name = "navigation-floor"; floor.categoryBitMask = 2
            floor.eulerAngles.x = -.pi / 2
            floor.position = SCNVector3((minimum.x + maximum.x) / 2, minimum.y + 0.005, (minimum.z + maximum.z) / 2)
            floor.geometry?.firstMaterial?.diffuse.contents = UIColor.systemTeal.withAlphaComponent(0.12)
            floor.geometry?.firstMaterial?.isDoubleSided = true
            scene.rootNode.addChildNode(floor)
            if let previousCamera { camera.simdTransform = previousCamera; view.pointOfView = camera }
            else { resetCamera() }
            shownAppearance = nil; updateMarkers()
            updateCards()
            updatePortals()
        }
        func resetCamera() {
            guard let view else { return }
            let centre = SCNVector3((minimum.x + maximum.x) / 2, (minimum.y + maximum.y) / 2, (minimum.z + maximum.z) / 2)
            let extent = max(maximum.x - minimum.x, maximum.y - minimum.y, maximum.z - minimum.z, 1)
            view.pointOfView = camera
            if parent.mode == .orbit {
                camera.position = SCNVector3(centre.x + extent, centre.y + extent, centre.z + extent * 1.5)
                camera.look(at: centre)
                view.defaultCameraController.target = centre
            } else {
                let floorCentre = SCNVector3(centre.x, minimum.y + min(1.6, max((maximum.y - minimum.y) * 0.6, 0.5)), centre.z)
                if let entry = parent.entry, let position = entryPosition(entry, eyeHeight: floorCentre.y) {
                    camera.position = position
                    yaw = entry.inwardYaw + .pi
                    pitch = -0.20
                } else {
                    camera.position = nearestFreePosition(to: floorCentre) ?? floorCentre
                    yaw = -0.25
                    pitch = -0.45
                }
                camera.eulerAngles = SCNVector3(pitch, yaw, 0)
            }
        }
        private func entryPosition(_ door: RoomDoorway, eyeHeight: Float) -> SCNVector3? {
            let inside = door.pointInside(distance: 0.65)
            return nearestFreePosition(to: SCNVector3(inside.x, eyeHeight, inside.z))
        }
        func updateMarkers() {
            guard shownDevices != parent.devices || shownAppearance != parent.appearance else { return }
            shownDevices = parent.devices; shownAppearance = parent.appearance
            markers.childNodes.forEach { $0.removeFromParentNode() }
            cards.removeAll()
            for device in parent.devices {
                let marker = SCNNode()
                marker.name = device.id.uuidString
                marker.position = SCNVector3(device.position.x, device.position.y, device.position.z)
                if parent.appearance == .furnished {
                    let category = device.kind == .airConditioner ? "ac" : device.kind == .light ? "light" : "sensor"
                    let model = FurnitureGeometry.make(category)
                    if device.kind == .airConditioner { model.scale = SCNVector3(0.9, 0.9, 0.9) }
                    model.position.z = max(0.08, -model.boundingBox.min.z * model.scale.z)
                    marker.addChildNode(model)
                    if let normal = device.surfaceNormal {
                        let vector = SIMD3<Float>(normal.x, normal.y, normal.z)
                        if abs(normal.y) < 0.7 && simd_length(vector) > 0.1 {
                            marker.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 0, 1), to: simd_normalize(vector))
                        }
                    }
                }
                let beacon = SCNNode(geometry: SCNSphere(radius: parent.appearance == .furnished ? 0.035 : CGFloat(EquipmentSurfacePlacement.markerRadius)))
                beacon.position = parent.appearance == .furnished ? SCNVector3(0, 0.2, 0.18) : SCNVector3Zero
                beacon.geometry?.firstMaterial?.diffuse.contents = UIColor.systemOrange
                beacon.geometry?.firstMaterial?.emission.contents = UIColor.systemOrange.withAlphaComponent(0.4)
                marker.addChildNode(beacon)
                let anchor = SCNNode()
                anchor.position = SCNVector3(0, 0.30, 0.12)
                anchor.constraints = [SCNBillboardConstraint(), Self.cardScale(toward: camera)]
                let card = SCNNode()
                card.position.y = 0.20
                anchor.addChildNode(card)
                marker.addChildNode(anchor)
                cards[device.id] = (card, nil)
                marker.enumerateChildNodes { node, _ in node.categoryBitMask = 4 }
                marker.categoryBitMask = 4
                markers.addChildNode(marker)
            }
        }
        private static func cardScale(toward camera: SCNNode) -> SCNTransformConstraint {
            SCNTransformConstraint(inWorldSpace: true) { [weak camera] _, transform in
                guard let camera else { return transform }
                let position = SIMD3(transform.m41, transform.m42, transform.m43)
                let distance = simd_distance(camera.presentation.simdWorldPosition, position)
                let existingScale = simd_length(SIMD3(transform.m11, transform.m12, transform.m13))
                guard existingScale > 0 else { return transform }
                // Keep the text readable at both orbit and walking distances.
                let scale = min(6, max(0.25, distance * 0.43)) / existingScale
                return SCNMatrix4Scale(transform, scale, scale, scale)
            }
        }
        func updateCards() {
            for device in parent.devices {
                guard let card = cards[device.id] else { continue }
                let content = EquipmentCard(device: device, readings: parent.latestReadings[device.id] ?? [], now: parent.now)
                guard card.content != content else { continue }
                card.node.geometry = content.geometry()
                cards[device.id] = (card.node, content)
            }
        }
        func updatePortals() {
            guard shownPortals != parent.portals else { return }
            shownPortals = parent.portals
            portalNodes.childNodes.forEach { $0.removeFromParentNode() }
            for portal in parent.portals {
                let position = portal.exit.pointInside(distance: 0.20)
                let marker = SCNNode(geometry: SCNSphere(radius: 0.13))
                marker.name = portal.id.uuidString
                marker.position = SCNVector3(position.x, position.y + 0.95, position.z)
                marker.categoryBitMask = 8
                marker.geometry?.firstMaterial?.diffuse.contents = UIColor.systemCyan
                marker.geometry?.firstMaterial?.lightingModel = .constant
                let caption = SCNText(string: "Enter \(portal.destination.name)", extrusionDepth: 0)
                caption.font = .systemFont(ofSize: 0.16, weight: .semibold)
                caption.firstMaterial?.diffuse.contents = UIColor.systemCyan
                caption.firstMaterial?.lightingModel = .constant
                let text = SCNNode(geometry: caption)
                text.position.y = 0.20
                text.categoryBitMask = 8
                text.constraints = [SCNBillboardConstraint()]
                marker.addChildNode(text)
                portalNodes.addChildNode(marker)
            }
        }
        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let view else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [.categoryBitMask: parent.placing ? 3 : 15, .backFaceCulling: false, .searchMode: SCNHitTestSearchMode.all.rawValue])

            if !parent.placing {
                for hit in hits where hit.node.categoryBitMask == 4 || hit.node.categoryBitMask == 8 {
                    var node: SCNNode? = hit.node
                    while let candidate = node {
                        if hit.node.categoryBitMask == 4,
                           let device = parent.devices.first(where: { $0.id.uuidString == candidate.name }) {
                            parent.onSelect(device)
                            return
                        }
                        if hit.node.categoryBitMask == 8,
                           let portal = parent.portals.first(where: { $0.id.uuidString == candidate.name }) {
                            parent.onEnter(portal)
                            return
                        }
                        node = candidate.parent
                    }
                }
            }
            guard let hit = hits.first(where: { $0.node.categoryBitMask == 1 || $0.node.categoryBitMask == 2 }) else { return }
            if parent.placing {
                guard let placementFloor = parent.placementFloor else {
                    parent.onError("This scan has no usable floor outline. Scan the room again to place equipment.")
                    return
                }
                let eye = view.pointOfView?.presentation.simdWorldPosition ?? camera.simdWorldPosition
                guard let placement = EquipmentSurfacePlacement.make(from: hit, hits: hits, cameraPosition: eye, contains: { point in
                    point.y >= self.minimum.y + EquipmentSurfacePlacement.markerRadius &&
                    point.y <= self.maximum.y - EquipmentSurfacePlacement.markerRadius &&
                    placementFloor.contains(SIMD2(point.x, point.z), minimum: self.minimum, maximum: self.maximum)
                }) else {
                    parent.onError("Choose a surface farther inside the room.")
                    return
                }
                parent.onPlace(placement.position, placement.normal)
            } else if parent.mode == .walk {
                guard hit.node.name == "navigation-floor" || (hit.worldNormal.y > 0.7 && abs(hit.worldCoordinates.y - minimum.y) < 0.15) else { return }
                let target = SCNVector3(hit.worldCoordinates.x, camera.position.y, hit.worldCoordinates.z)
                // Conservative room-scale movement; no teleporting through walls or captured furniture.
                guard clearPath(from: camera.position, to: target) else { parent.onError("That path crosses a wall or object. Choose a closer floor position."); return }
                SCNTransaction.begin(); SCNTransaction.animationDuration = 0.35; camera.position = target; SCNTransaction.commit()
            }
        }
        private func clearPath(from start: SCNVector3, to end: SCNVector3) -> Bool {
            guard let root = view?.scene?.rootNode else { return false }
            // Check at camera and waist height to include low furniture.
            for offset: Float in [0, -0.8] {
                let a = SCNVector3(start.x, start.y + offset, start.z)
                let b = SCNVector3(end.x, end.y + offset, end.z)
                if !root.hitTestWithSegment(from: a, to: b, options: [SCNHitTestOption.categoryBitMask.rawValue: 1, SCNHitTestOption.backFaceCulling.rawValue: false]).isEmpty { return false }
            }
            return true
        }
        private func nearestFreePosition(to centre: SCNVector3) -> SCNVector3? {
            // Prefer a floor point whose vertical clearance is free of captured furniture.
            for dx: Float in [0, -0.5, 0.5, -1, 1] {
                for dz: Float in [0, -0.5, 0.5, -1, 1] {
                    let x = centre.x + dx, z = centre.z + dz
                    guard x > minimum.x + 0.15, x < maximum.x - 0.15, z > minimum.z + 0.15, z < maximum.z - 0.15 else { continue }
                    let floor = SCNVector3(x, minimum.y + 0.1, z)
                    let eye = SCNVector3(x, centre.y, z)
                    if view?.scene?.rootNode.hitTestWithSegment(from: floor, to: eye, options: [SCNHitTestOption.categoryBitMask.rawValue: 1, SCNHitTestOption.backFaceCulling.rawValue: false]).isEmpty == true { return eye }
                }
            }
            return nil
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { parent.mode == .walk && !parent.placing }
        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard parent.mode == .walk, !parent.placing else { return }
            let translation = gesture.translation(in: view)
            yaw -= Float(translation.x) * 0.005
            pitch = max(-1.1, min(1.1, pitch - Float(translation.y) * 0.005))
            camera.eulerAngles = SCNVector3(pitch, yaw, 0)
            gesture.setTranslation(.zero, in: view)
        }
    }
}

enum EquipmentPlacementFloor {
    case footprint([[SIMD2<Float>]])
    case sample

    init?(captured: CapturedRoom) {
        let polygons = captured.floors.compactMap { floor -> [SIMD2<Float>]? in
            let corners = floor.polygonCorners.map { corner in
                let point = floor.transform * SIMD4(corner, 1)
                return SIMD2(point.x, point.z)
            }
            guard corners.count >= 3, corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
            let doubledArea = corners.indices.reduce(Float.zero) { sum, index in
                let a = corners[index], b = corners[(index + 1) % corners.count]
                return sum + a.x * b.y - a.y * b.x
            }
            return abs(doubledArea) > 0.01 ? corners : nil
        }
        guard !polygons.isEmpty else { return nil }
        self = .footprint(polygons)
    }

    init?(roomJSON: Data) {
        if let room = try? JSONDecoder().decode(CapturedRoom.self, from: roomJSON) {
            self.init(captured: room)
        } else if let metadata = try? JSONSerialization.jsonObject(with: roomJSON) as? [String: Any],
                  metadata["source"] as? String == "simulated" {
            self = .sample
        } else {
            return nil
        }
    }

    func contains(_ point: SIMD2<Float>, minimum: SCNVector3 = SCNVector3Zero, maximum: SCNVector3 = SCNVector3Zero) -> Bool {
        let clearance = EquipmentSurfacePlacement.markerRadius
        switch self {
        case .sample:
            return point.x >= minimum.x + clearance && point.x <= maximum.x - clearance &&
                   point.y >= minimum.z + clearance && point.y <= maximum.z - clearance
        case .footprint(let polygons):
            return polygons.contains { polygon in
                var inside = false
                for index in polygon.indices {
                    let start = polygon[index], end = polygon[(index + 1) % polygon.count]
                    let edge = end - start
                    let lengthSquared = simd_length_squared(edge)
                    if lengthSquared > 0 {
                        let along = min(1, max(0, simd_dot(point - start, edge) / lengthSquared))
                        if simd_distance_squared(point, start + along * edge) < clearance * clearance { return false }
                    }
                    if (start.y > point.y) != (end.y > point.y),
                       point.x < start.x + (point.y - start.y) * edge.x / edge.y {
                        inside.toggle()
                    }
                }
                return inside
            }
        }
    }
}

enum EquipmentSurfacePlacement {
    static let markerRadius: Float = 0.13

    static func make(from hit: SCNHitTestResult, hits: [SCNHitTestResult], cameraPosition: SIMD3<Float>,
                     contains: (SIMD3<Float>) -> Bool)
        -> (position: RoomPosition, normal: RoomPosition)? {
        let surfaces = hits.lazy.filter { $0.node === hit.node }.map {
            SIMD3($0.worldCoordinates.x, $0.worldCoordinates.y, $0.worldCoordinates.z)
        }
        return make(point: SIMD3(hit.worldCoordinates.x, hit.worldCoordinates.y, hit.worldCoordinates.z),
                    surfaceNormal: SIMD3(hit.worldNormal.x, hit.worldNormal.y, hit.worldNormal.z),
                    otherFaces: Array(surfaces), cameraPosition: cameraPosition, contains: contains,
                    estimatedDepth: { normal in
                        let local = hit.node.convertVector(SCNVector3(normal.x, normal.y, normal.z), from: nil)
                        return depthThroughBounds(from: hit.localCoordinates, along: local, bounds: hit.node.boundingBox)
                    })
    }

    static func make(point: SIMD3<Float>, surfaceNormal: SIMD3<Float>, otherFaces: [SIMD3<Float>],
                     cameraPosition: SIMD3<Float>, contains: (SIMD3<Float>) -> Bool,
                     estimatedDepth: (SIMD3<Float>) -> Float = { _ in 0 })
        -> (position: RoomPosition, normal: RoomPosition)? {
        let length = simd_length(surfaceNormal)
        guard length.isFinite, length > 0 else { return nil }
        var facing = surfaceNormal / length
        if simd_dot(cameraPosition - point, facing) < 0 { facing = -facing }

        for normal in [facing, -facing] {
            let depth: Float
            if abs(normal.y) < 0.35 {
                let backFace = otherFaces.lazy.map { simd_dot($0 - point, normal) }
                    .filter { $0 > 0.005 && $0 <= 0.75 }.min() ?? 0
                depth = max(backFace, estimatedDepth(normal))
            } else {
                depth = 0
            }
            let position = point + normal * (depth + markerRadius + 0.02)
            guard contains(position) else { continue }
            return (RoomPosition(x: position.x, y: position.y, z: position.z),
                    RoomPosition(x: normal.x, y: normal.y, z: normal.z))
        }
        return nil
    }

    private static func depthThroughBounds(from point: SCNVector3, along direction: SCNVector3,
                                           bounds: (min: SCNVector3, max: SCNVector3)) -> Float {
        // A shallow-angle tap may miss the opposite face. Use the mesh bounds for typical wall depths.
        let axes = [(point.x, direction.x, bounds.min.x, bounds.max.x),
                    (point.y, direction.y, bounds.min.y, bounds.max.y),
                    (point.z, direction.z, bounds.min.z, bounds.max.z)]
        let depth = axes.compactMap { coordinate, component, minimum, maximum -> Float? in
            guard abs(component) > 0.001 else { return nil }
            return (component > 0 ? maximum - coordinate : minimum - coordinate) / component
        }.min() ?? 0
        return (0...0.75).contains(depth) ? depth : 0
    }
}

struct EquipmentCard: Equatable {
    let name: String
    let value: String
    let status: String
    let alarm: Bool

    init(device: Equipment, readings: [TelemetryReading], now: Date) {
        name = device.name
        alarm = device.temperatureAlarm(readings: readings, at: now) == .aboveLimit
        let primaryMetric: String
        switch device.kind {
        case .power: primaryMetric = "power"
        case .light: primaryMetric = "brightness"
        case .occupancy: primaryMetric = "occupied"
        case .airQuality: primaryMetric = "co2"
        case .contact: primaryMetric = "open"
        default: primaryMetric = "temperature"
        }
        let reading = (alarm ? device.latestTemperature(in: readings) : nil)
            ?? readings.first { $0.metric == primaryMetric }
            ?? readings.max { $0.timestamp < $1.timestamp }
        if let reading {
            let formattedValue = reading.value.formatted(.number.precision(.fractionLength(0...1)))
            value = reading.unit.isEmpty ? formattedValue : "\(formattedValue) \(reading.unit)"
            let time = reading.date.formatted(date: .omitted, time: .standard)
            let provenance = reading.source.uppercased()
            let condition = alarm ? "ALARM" : reading.isFresh(at: now) ? nil : "STALE"
            status = [condition, provenance, time].compactMap { $0 }.joined(separator: " · ")
        } else {
            value = device.mqttTopic == nil ? "No readings" : "Waiting for MQTT"
            status = device.kind.rawValue
        }
    }

    func geometry() -> SCNPlane {
        let size = CGSize(width: 384, height: 176)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let background = alarm ? UIColor(red: 0.46, green: 0.04, blue: 0.10, alpha: 0.97)
                : UIColor(red: 0.07, green: 0.11, blue: 0.17, alpha: 0.97)
            background.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 20).fill()
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            func draw(_ text: String, y: CGFloat, font: UIFont, color: UIColor) {
                (text as NSString).draw(in: CGRect(x: 20, y: y, width: 344, height: font.lineHeight + 2), withAttributes: [
                    .font: font, .foregroundColor: color, .paragraphStyle: paragraph
                ])
            }
            draw(name, y: 16, font: .systemFont(ofSize: 24, weight: .semibold), color: .white)
            draw(value, y: 52, font: .monospacedDigitSystemFont(ofSize: 46, weight: .bold), color: .white)
            draw(status, y: 123, font: .systemFont(ofSize: 22, weight: .medium), color: alarm ? .white : .systemTeal)
        }
        let plane = SCNPlane(width: 0.88, height: 0.40)
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.lightingModel = .constant
        material.writesToDepthBuffer = false
        plane.materials = [material]
        return plane
    }
}
