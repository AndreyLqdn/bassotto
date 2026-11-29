import AVFoundation
import Observation
import SwiftUI

/// Records a voice message: AAC, mono, 22 kHz, ~32 kbit/s (about 240 KB a minute), up to 2 minutes.
@MainActor
@Observable
final class VoiceRecorder: NSObject {
    static let maxDuration: TimeInterval = 120

    private(set) var isRecording = false
    private(set) var elapsed: TimeInterval = 0
    /// 0…1, for a live level meter.
    private(set) var level: Double = 0
    private(set) var denied = false

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var url: URL?

    /// Asks for the microphone the first time, then starts recording.
    func start() async -> Bool {
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .audio)
        default: allowed = false
        }
        denied = !allowed
        guard allowed else { return false }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bassotto-voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 22_050,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        guard let r = try? AVAudioRecorder(url: file, settings: settings) else { return false }
        r.isMeteringEnabled = true
        guard r.record(forDuration: Self.maxDuration) else { return false }
        recorder = r
        url = file
        elapsed = 0
        isRecording = true
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        return true
    }

    private func tick() {
        guard let recorder else { return }
        if !recorder.isRecording { isRecording = false; ticker?.invalidate(); return }
        recorder.updateMeters()
        elapsed = recorder.currentTime
        level = Double(max(0, min(1, (recorder.averagePower(forChannel: 0) + 50) / 50)))
    }

    /// Stops and returns the file and its length (nil if it was too short to keep).
    func finish() -> (url: URL, duration: TimeInterval)? {
        let duration = recorder?.currentTime ?? elapsed
        recorder?.stop()
        ticker?.invalidate()
        isRecording = false
        defer { recorder = nil }
        guard let url, duration >= 0.6 || elapsed >= 0.6 else { cancel(); return nil }
        return (url, max(duration, elapsed))
    }

    func cancel() {
        recorder?.stop()
        recorder?.deleteRecording()
        recorder = nil
        ticker?.invalidate()
        isRecording = false
        elapsed = 0
    }
}

/// Plays one voice message at a time.
@MainActor
@Observable
final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = VoicePlayer()

    private(set) var playingPath: String?
    private(set) var progress: Double = 0

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Timer?

    func toggle(_ path: String) {
        if playingPath == path { stop(); return }
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else { return }
        p.delegate = self
        p.play()
        player = p
        playingPath = path
        ticker = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player, player.duration > 0 else { return }
                self.progress = player.currentTime / player.duration
            }
        }
    }

    func stop() {
        player?.stop()
        player = nil
        ticker?.invalidate()
        playingPath = nil
        progress = 0
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

/// Peaks of a voice message for drawing its waveform (computed once per file).
enum Waveform {
    @MainActor private static var cache: [String: [Float]] = [:]

    @MainActor static func bars(for path: String, count: Int = 32) -> [Float] {
        if let cached = cache[path] { return cached }
        var bars = [Float](repeating: 0.15, count: count)
        if let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
           let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
           (try? file.read(into: buffer)) != nil, let ch = buffer.floatChannelData?[0] {
            let n = Int(buffer.frameLength), step = max(1, n / count)
            for i in 0..<count {
                var sum: Float = 0
                let start = i * step, end = min(n, start + step)
                if start < end { for j in start..<end { sum += ch[j] * ch[j] } }
                bars[i] = start < end ? (sum / Float(end - start)).squareRoot() : 0
            }
            let peak = bars.max() ?? 1
            if peak > 0 { bars = bars.map { max(0.12, $0 / peak) } }
        }
        cache[path] = bars
        return bars
    }
}

/// A voice message in the chat: play/pause, waveform, length.
struct VoiceBubble: View {
    let message: Message
    private let player = VoicePlayer.shared

    var body: some View {
        let path = message.filePath
        let playing = path != nil && player.playingPath == path
        HStack(spacing: 10) {
            Button { if let path { player.toggle(path) } } label: {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 28))
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.borderless)
            .disabled(path == nil)
            .foregroundStyle(message.fromMe ? Color.white : Color.accentColor)

            let bars = path.map { Waveform.bars(for: $0) } ?? Array(repeating: 0.2, count: 32)
            HStack(alignment: .center, spacing: 2) {
                ForEach(bars.indices, id: \.self) { i in
                    let played = playing && Double(i) / Double(bars.count) <= player.progress
                    Capsule()
                        .fill(message.fromMe ? Color.white.opacity(played ? 1 : 0.55) : (played ? Color.accentColor : Color.secondary.opacity(0.5)))
                        .frame(width: 2.5, height: max(4, CGFloat(bars[i]) * 24))
                }
            }
            .frame(height: 26)

            Text(Self.length(message.duration ?? 0))
                .font(.caption.monospacedDigit())
                .foregroundStyle(message.fromMe ? Color.white.opacity(0.85) : Color.secondary)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(message.fromMe ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.gray.opacity(0.2)))
        )
    }

    static func length(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// A file in the chat: icon, name, size. Click opens it.
struct FileBubble: View {
    let message: Message

    var body: some View {
        Button {
            if let url = message.fileURL { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: message.fileURL.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(named: NSImage.multipleDocumentsName)!)
                    .resizable()
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(message.fileName ?? "File").font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(sizeText).font(.caption).foregroundStyle(message.fromMe ? Color.white.opacity(0.8) : Color.secondary)
                }
            }
            .foregroundStyle(message.fromMe ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: 260, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(message.fromMe ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.gray.opacity(0.2)))
            )
        }
        .buttonStyle(.plain)
        .disabled(message.fileURL == nil)
    }

    private var sizeText: String {
        guard let path = message.filePath,
              let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int else { return "On its way…" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}
