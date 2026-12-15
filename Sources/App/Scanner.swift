import SwiftUI
import RoomPlan
import AVFoundation

@MainActor
final class ScannerModel: NSObject, ObservableObject, RoomCaptureViewDelegate, RoomCaptureSessionDelegate {
    @Published var instruction = "Move slowly around the room. Capture each wall, doorway, and piece of furniture."
    @Published var processing = false
    @Published var result: CapturedRoom?
    @Published var error: String?
    private(set) var captureView: RoomCaptureView?
    private var ended = false
    override init() { super.init() }
    nonisolated required init?(coder: NSCoder) { super.init() }
    nonisolated func encode(with coder: NSCoder) {}
    func start(_ view: RoomCaptureView) {
        captureView = view
        view.delegate = self
        view.captureSession.delegate = self
        var configuration = RoomCaptureSession.Configuration()
        configuration.isCoachingEnabled = true
        view.captureSession.run(configuration: configuration)
    }
    func finish() {
        guard !ended, !processing else { return }
        processing = true
        instruction = "Preparing your 3D room…"
        captureView?.captureSession.stop()
    }
    func cancel() {
        ended = true
        captureView?.captureSession.stop()
    }
    func fail(_ message: String) {
        guard !ended, result == nil else { return }
        ended = true; processing = false; error = message
        captureView?.captureSession.stop()
    }
    nonisolated func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        if let error { Task { @MainActor in self.fail(error.localizedDescription) }; return false }
        return true
    }
    nonisolated func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        Task { @MainActor in
            guard !self.ended else { return }
            if let error { self.fail(error.localizedDescription); return }
            guard !processedResult.walls.isEmpty else { self.fail("No walls were captured. Try again and move slowly around the room."); return }
            self.result = processedResult; self.processing = false; self.ended = true
        }
    }
    nonisolated func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        if let error { Task { @MainActor in self.fail(error.localizedDescription) } }
    }
    nonisolated func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        let message: String
        switch instruction {
        case .moveCloseToWall: message = "Move closer to the wall."
        case .moveAwayFromWall: message = "Step back from the wall."
        case .slowDown: message = "Move more slowly to improve capture."
        case .turnOnLight: message = "Turn on more lights to improve capture."
        case .lowTexture: message = "Point at a corner or furniture to help tracking."
        case .normal: message = "Continue around the room, capturing all walls and furniture."
        @unknown default: message = "Move slowly around the room."
        }
        Task { @MainActor in if !self.processing && !self.ended { self.instruction = message } }
    }

}

struct CaptureSurface: UIViewRepresentable {
    let model: ScannerModel
    func makeUIView(context: Context) -> RoomCaptureView {
        let view = RoomCaptureView(frame: .zero)
        model.start(view)
        return view
    }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
    static func dismantleUIView(_ uiView: RoomCaptureView, coordinator: ()) { uiView.captureSession.stop() }
}

struct ScanFlow: View {
    @ObservedObject var library: LibraryModel
    let homeID: UUID?
    let sampleURL: URL?
    @StateObject private var scanner = ScannerModel()
    @State private var selectedSensors: Set<ScanThermometer> = []
    @State private var started = false
    @State private var requestingPermission = false
    @State private var cameraDenied = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL

    private var reviewing: Bool { scanner.result != nil || (started && sampleURL != nil) }

    var body: some View {
        NavigationStack {
            Group {
                if !started {
                    Form {
                        Section {
                            ForEach(ScanThermometer.allCases) { sensor in
                                Toggle(sensor.rawValue, isOn: selection(for: sensor))
                            }
                        } header: {
                            Text("Sensors in this room")
                        } footer: {
                            Text("Optional. Select the thermometers you want to place after scanning.")
                        }
                        Button("Start scan", action: startScan)
                    }
                    .disabled(requestingPermission)
                } else if let sampleURL {
                    ReviewView(sampleURL: sampleURL, library: library, selectedSensors: selectedSensors)
                } else if let result = scanner.result {
                    ReviewView(captured: result, library: library, homeID: homeID, selectedSensors: selectedSensors)
                } else if let error = scanner.error {
                    ContentUnavailableView {
                        Label("Scan stopped", systemImage: "exclamationmark.triangle")
                    } description: { Text(error) } actions: {
                        Button("Return to rooms") { dismiss() }.buttonStyle(.borderedProminent)
                    }
                } else {
                    CaptureSurface(model: scanner)
                        .safeAreaInset(edge: .bottom) {
                            VStack(spacing: 12) {
                                Text(scanner.instruction).font(.callout).multilineTextAlignment(.center)
                                if scanner.processing { ProgressView() }
                                Button("Finish scan") { scanner.finish() }
                                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(scanner.processing)
                            }.frame(maxWidth: .infinity).padding().background(.regularMaterial)
                        }
                }
            }
            .navigationTitle(!started ? "Scan setup" : reviewing ? "Review room" : "Scan one room")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(reviewing ? "Close" : "Cancel") { scanner.cancel(); dismiss() }.disabled(requestingPermission)
                }
            }
            .onChange(of: phase) { _, value in
                if started && sampleURL == nil && value != .active && scanner.result == nil {
                    scanner.fail("Scanning was interrupted. Start a new scan and keep the app open.")
                }
            }
            .alert("Camera access is required", isPresented: $cameraDenied) {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Button("OK", role: .cancel) {}
            } message: { Text("Allow camera access in Settings and try again.") }
        }.interactiveDismissDisabled()
    }

    private func selection(for sensor: ScanThermometer) -> Binding<Bool> {
        Binding(get: { selectedSensors.contains(sensor) }, set: { enabled in
            if enabled { selectedSensors.insert(sensor) }
            else { selectedSensors.remove(sensor) }
        })
    }

    private func startScan() {
        if sampleURL != nil {
            started = true
            return
        }
        requestingPermission = true
        Task { @MainActor in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            requestingPermission = false
            if allowed { started = true }
            else { cameraDenied = true }
        }
    }
}
