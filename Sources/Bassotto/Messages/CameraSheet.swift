import AppKit
import AVFoundation
import Observation
import SwiftUI

// MARK: - Own camera use

/// Lets the call detector tell our own camera sheet apart from a real call.
///
/// `Companion` polls CoreMediaIO's "camera running somewhere" flag every 15 s and treats a live
/// camera as "she's on a call" (quiet, hidden from screen capture). While the camera sheet is
/// open, and for a few seconds after it closes (the hardware flag lags `stopRunning()`), that
/// reading is ours, so the detector keeps its previous state instead of flipping to "in a call".
@MainActor
enum OwnCamera {
    private static var holders = 0
    private static var releasedAt = Date.distantPast
    private static let grace: TimeInterval = 6

    static func begin() { holders += 1 }

    static func end() {
        holders = max(0, holders - 1)
        releasedAt = .now
    }

    /// `true` while our sheet holds the camera, or just let go of it.
    static var isActive: Bool { holders > 0 || Date.now.timeIntervalSince(releasedAt) < grace }
}

// MARK: - Capture session

/// Owns the `AVCaptureSession`. `AVCaptureSession` isn't `Sendable`, so every call that
/// configures, starts, stops or captures runs on one private serial queue; that queue is what
/// makes the `@unchecked Sendable` sound. The main thread only hands `session` to a preview layer.
final class CameraSession: NSObject, @unchecked Sendable, AVCapturePhotoCaptureDelegate {
    enum Failure: LocalizedError {
        case noCamera, cannotConfigure, captureFailed

        var errorDescription: String? {
            switch self {
            case .noCamera: "No camera found."
            case .cannotConfigure: "The camera couldn’t be set up."
            case .captureFailed: "The photo couldn’t be taken."
            }
        }
    }

    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "dev.bassotto.camera", qos: .userInitiated)
    // Only touched on `queue`.
    private var configured = false
    private var pending: CheckedContinuation<Data, Error>?

    /// The built-in (front) camera, else the system's default video device.
    static func defaultDevice() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
    }

    /// Configures the session the first time, then starts it, off the main thread.
    func start() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.configureIfNeeded()
                    if !self.session.isRunning { self.session.startRunning() }
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Stops the session (the camera light goes off). Queued after any pending start.
    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.pending?.resume(throwing: Failure.captureFailed)
            self.pending = nil
        }
    }

    /// Takes one photo and returns its encoded data (JPEG, not mirrored).
    func capture() async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                guard self.session.isRunning, self.pending == nil else {
                    cont.resume(throwing: Failure.captureFailed)
                    return
                }
                self.pending = cont
                let settings: AVCapturePhotoSettings
                if self.output.availablePhotoCodecTypes.contains(.jpeg) {
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                } else {
                    settings = AVCapturePhotoSettings()
                }
                self.output.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        queue.async {
            guard let cont = self.pending else { return }
            self.pending = nil
            if let data { cont.resume(returning: data) } else { cont.resume(throwing: error ?? Failure.captureFailed) }
        }
    }

    private func configureIfNeeded() throws {
        guard !configured else { return }
        guard let device = Self.defaultDevice() else { throw Failure.noCamera }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else { throw Failure.cannotConfigure }
        session.addInput(input)
        session.addOutput(output)
        // The saved photo is the real view (like Photo Booth's saved pictures with Auto Flip):
        // only the live preview is mirrored.
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        configured = true
    }
}

// MARK: - Model

@MainActor
@Observable
final class CameraModel {
    enum Phase: Equatable {
        case starting, live, countdown(Int), review, denied, noCamera, failed(String)
    }

    private(set) var phase: Phase
    private(set) var photo: NSImage?
    private(set) var flash = false
    var useTimer = false

    @ObservationIgnored private(set) var camera: CameraSession?
    @ObservationIgnored private var photoData: Data?
    @ObservationIgnored private var holding = false
    /// Set once the sheet is gone, so a late permission answer or countdown never turns the camera on.
    @ObservationIgnored private var closed = false
    @ObservationIgnored private let isPreview: Bool

    init() {
        phase = .starting
        isPreview = false
    }

    /// A model frozen in one state, for off-screen previews. It never touches the camera.
    init(previewPhase: Phase, photo: NSImage? = nil) {
        phase = previewPhase
        self.photo = photo
        isPreview = true
    }

    /// Asks for camera access the first time, then starts the live preview.
    func start() async {
        guard !isPreview else { return }
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
        default: allowed = false
        }
        guard allowed else { phase = .denied; return }
        guard CameraSession.defaultDevice() != nil else { phase = .noCamera; return }
        await startSession()
    }

    private func startSession() async {
        guard !closed else { return }
        phase = .starting
        let camera = camera ?? CameraSession()
        self.camera = camera
        if !holding { OwnCamera.begin(); holding = true }
        do {
            try await camera.start()
            if closed { camera.stop() } else if phase == .starting { phase = .live }
        } catch CameraSession.Failure.noCamera {
            phase = .noCamera
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Shutter: optional 3-2-1, a white flash, then the review state with the camera off.
    func shoot() async {
        guard phase == .live, let camera else { return }
        if useTimer {
            for n in [3, 2, 1] {
                phase = .countdown(n)
                try? await Task.sleep(for: .seconds(1))
                guard phase == .countdown(n), !closed else { return }
            }
        }
        flash = true
        do {
            let data = try await camera.capture()
            photoData = data
            photo = NSImage(data: data)
            phase = .review
            camera.stop() // light off while she decides
        } catch {
            phase = .failed(error.localizedDescription)
        }
        withAnimation(.easeOut(duration: 0.35)) { flash = false }
    }

    func retake() async {
        photo = nil
        photoData = nil
        await startSession()
    }

    /// Writes the photo to a temporary file for the normal photo-sending path.
    func exportPhoto() -> URL? {
        guard let photoData else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Camera photo \(UUID().uuidString.prefix(6)).jpg")
        return (try? photoData.write(to: url, options: .atomic)) != nil ? url : nil
    }

    /// Called when the sheet goes away: the camera stops right now.
    func close() {
        closed = true
        camera?.stop()
        if holding { OwnCamera.end(); holding = false }
    }
}

// MARK: - Sheet

/// Take a photo with the Mac's camera: a mirrored live preview and a round shutter,
/// then Retake or Send.
struct CameraSheet: View {
    @State var model: CameraModel
    /// Gets a temporary JPEG file; the receiver sends it and deletes it.
    let onSend: (URL) -> Void
    let onCancel: () -> Void

    init(model: CameraModel = CameraModel(), onSend: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
        _model = State(initialValue: model)
        self.onSend = onSend
        self.onCancel = onCancel
    }

    private static let stageSize = CGSize(width: 560, height: 315)

    var body: some View {
        VStack(spacing: 0) {
            stage
                .frame(width: Self.stageSize.width, height: Self.stageSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.quaternary))
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 14)
            controls
                .frame(height: 56)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
        }
        .task { await model.start() }
        .onDisappear { model.close() }
    }

    // MARK: Stage

    @ViewBuilder private var stage: some View {
        ZStack {
            Color.black
            switch model.phase {
            case .starting:
                ProgressView().controlSize(.large).tint(.white)
            case .live, .countdown:
                if let camera = model.camera {
                    CameraPreview(session: camera.session)
                }
                if case .countdown(let n) = model.phase {
                    Text("\(n)")
                        .font(.system(size: 120, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.4), radius: 12)
                        .contentTransition(.numericText(countsDown: true))
                        .transition(.opacity)
                }
            case .review:
                if let photo = model.photo {
                    Image(nsImage: photo).resizable().scaledToFill()
                        .frame(width: Self.stageSize.width, height: Self.stageSize.height)
                        .clipped()
                }
            case .denied:
                message(symbol: "video.slash", title: "Camera access is off",
                        detail: "To take a photo for your person, allow Bassotto in System Settings → Privacy & Security → Camera.") {
                    Button("Open System Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.large)
                }
            case .noCamera:
                message(symbol: "video.slash", title: "No camera found",
                        detail: "Connect a camera, or send a photo you already have with the paperclip.") { EmptyView() }
            case .failed(let error):
                message(symbol: "exclamationmark.triangle", title: "The camera couldn’t start", detail: error) {
                    Button("Try Again") { Task { await model.retake() } }.controlSize(.large)
                }
            }
            Color.white.opacity(model.flash ? 0.9 : 0).allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.2), value: model.phase)
    }

    private func message<Action: View>(symbol: String, title: String, detail: String,
                                       @ViewBuilder action: () -> Action) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            action().padding(.top, 6)
        }
        .padding(24)
    }

    // MARK: Controls

    private var controls: some View {
        ZStack {
            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                switch model.phase {
                case .review:
                    Button("Retake") { Task { await model.retake() } }
                    Button("Send") {
                        if let url = model.exportPhoto() { onSend(url) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                case .live, .countdown:
                    Toggle(isOn: $model.useTimer) {
                        Label("3-second timer", systemImage: "timer")
                    }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help("3-second timer")
                    .disabled(model.phase != .live)
                default:
                    EmptyView()
                }
            }
            .controlSize(.large)

            if model.phase == .live || isCountdown {
                Button { Task { await model.shoot() } } label: { EmptyView() }
                    .buttonStyle(ShutterButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.phase != .live)
                    .help("Take Photo")
                    .accessibilityLabel("Take Photo")
            }
        }
    }

    private var isCountdown: Bool {
        if case .countdown = model.phase { true } else { false }
    }
}

/// Photo Booth-style shutter: a red disc inside a ring.
private struct ShutterButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        ZStack {
            Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 3)
            Circle()
                .fill(Color.red.gradient)
                .padding(6)
                .scaleEffect(configuration.isPressed ? 0.88 : 1)
            Image(systemName: "camera.fill")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
        }
        .frame(width: 54, height: 54)
        .contentShape(Circle())
        .opacity(isEnabled ? 1 : 0.5)
        .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Preview layer

/// The live camera feed, mirrored like a mirror (and like Photo Booth).
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewView { PreviewView(session: session) }
    func updateNSView(_ view: PreviewView, context: Context) {}

    final class PreviewView: NSView {
        private let preview: AVCaptureVideoPreviewLayer

        init(session: AVCaptureSession) {
            preview = AVCaptureVideoPreviewLayer(session: session)
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            preview.videoGravity = .resizeAspectFill
            if let connection = preview.connection, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
            layer?.addSublayer(preview)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview.frame = bounds
            CATransaction.commit()
        }
    }
}
