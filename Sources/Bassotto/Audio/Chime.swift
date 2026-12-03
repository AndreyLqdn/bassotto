import AVFoundation

/// Gentle, synthesized sounds for the focus timer. No audio files: every sound is
/// rendered once (lazily) into a mono Float32 buffer with simple additive synthesis
/// and replayed through a single AVAudioPlayerNode.
@MainActor
final class Chime {
    /// Output level, 0...1.
    var volume: Float = 0.6 {
        didSet {
            volume = min(max(volume, 0), 1)
            if !isFading { player.volume = volume }
        }
    }

    private static let sampleRate = 44_100.0
    private static let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var isConfigured = false
    private var isFading = false
    /// Bumped on every play/stop so stale completions and fades are ignored.
    private var generation = 0

    // Cached, rendered on first use.
    private lazy var startBuffer = Chime.renderStart()
    private lazy var alarmBuffer = Chime.renderAlarm()
    private lazy var popBuffer = Chime.renderPop()
    private lazy var woofBuffer = Chime.renderWoof()
    private lazy var poofBuffer = Chime.renderPoof()
    private lazy var happyBarksBuffer = Chime.renderBarks(pitch: 1.0, count: 2, loudness: 1.0)
    private lazy var sleepyBarkBuffer = Chime.renderBarks(pitch: 0.82, count: 1, loudness: 0.7)

    init() {}

    // MARK: - Public API

    /// Short rising "let's go" chime (~0.65 s).
    func start() { play(startBuffer) }

    /// Gentle ~8 s kalimba arpeggio for the end of a focus session. Stop early with `stop()`.
    func alarm() { play(alarmBuffer) }

    /// Tiny "boop" (~0.12 s) for saying hi to the dog.
    func softPop() { play(popBuffer) }

    /// A small, soft "wuf": something arrived from your person.
    func woof() { if !playRecording("puppy-woof") { play(woofBuffer) } }

    /// A real puppy's bark (waking up). Falls back to the synthesized one.
    func happyBarks() { if !playRecording("puppy-bark") { play(happyBarksBuffer) } }

    /// A real puppy's little whine (off to bed, a bit sad). Falls back to a soft bark.
    func sleepyBark() { if !playRecording("puppy-whine") { play(sleepyBarkBuffer) } }

    /// Real recordings (CC0, see Support/Sounds/CREDITS.md), kept alive while they play.
    private var playing: [String: AVAudioPlayer] = [:]
    private var lastPlayed: [String: Date] = [:]

    /// Plays a bundled recording with a fresh player every time. One cached player used to be
    /// reused forever: after the Mac slept or the output changed (AirPods, a display's speakers,
    /// headphones) it could report success and play nothing, so a message sometimes arrived
    /// without its woof. A burst (messages caught up after a reconnect) gets one sound.
    private func playRecording(_ name: String) -> Bool {
        guard let url = Bundle.main.url(forResource: name, withExtension: "m4a", subdirectory: "Sounds") else { return false }
        if let last = lastPlayed[name], Date().timeIntervalSince(last) < 1.2 { return true }
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return false }
        player.volume = volume
        player.prepareToPlay()
        guard player.play() else { return false }
        lastPlayed[name] = Date()
        playing[name] = player
        // Kept until it has played (an AVAudioPlayer that's released stops mid-sound).
        DispatchQueue.main.asyncAfter(deadline: .now() + player.duration + 0.5) { [weak self, weak player] in
            guard let self, let player, self.playing[name] === player else { return }
            self.playing[name] = nil
        }
        return true
    }

    /// "Poof!": a soft burst of air with a little low thump (cartoon smoke cloud).
    func poof() { play(poofBuffer) }

    /// Stops whatever is playing with a 50 ms fade to avoid clicks.
    func stop() {
        generation += 1
        let token = generation
        guard isConfigured, player.isPlaying else { return }
        isFading = true
        Task { @MainActor [weak self] in
            let steps = 10
            for i in 1...steps {
                guard let self, self.generation == token else { return }
                self.player.volume = self.volume * Float(steps - i) / Float(steps)
                try? await Task.sleep(for: .milliseconds(5))
            }
            guard let self, self.generation == token else { return }
            self.player.stop()
            self.isFading = false
            self.player.volume = self.volume
            self.engine.pause()
        }
    }

    // MARK: - Playback

    private func play(_ buffer: AVAudioPCMBuffer?) {
        guard let buffer, prepareEngine() else { return }
        generation += 1
        let token = generation
        isFading = false
        player.volume = volume
        player.scheduleBuffer(buffer, at: nil, options: .interrupts,
                              completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor in self?.finished(token) }
        }
        if !player.isPlaying { player.play() }
    }

    /// Pauses the engine once a sound has fully played, so it doesn't idle the audio device.
    private func finished(_ token: Int) {
        guard token == generation, !isFading else { return }
        engine.pause()
    }

    /// Wires the graph once and (re)starts the engine. Errors are swallowed: no sound is fine.
    private func prepareEngine() -> Bool {
        if !isConfigured {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: Chime.format)
            isConfigured = true
        }
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch { return false }
        }
        return true
    }

    // MARK: - Synthesis

    /// One plucked note in a score: frequency (Hz), onset (s), relative gain.
    private struct Note { let freq: Double; let at: Double; let gain: Double }

    // Pitches (equal temperament, A4 = 440).
    private static let C5 = 523.25, D5 = 587.33, E5 = 659.26, G5 = 783.99
    private static let A5 = 880.00, C6 = 1046.50, D6 = 1174.66

    /// Rising C-E-G: a friendly "let's go".
    private static func renderStart() -> AVAudioPCMBuffer? {
        let notes = [Note(freq: C5, at: 0.00, gain: 0.8),
                     Note(freq: E5, at: 0.11, gain: 0.9),
                     Note(freq: G5, at: 0.22, gain: 1.0)]
        return render(notes, duration: 0.65, decay: 0.30) { _ in 1 }
    }

    /// Eight 1-second bars of a C major pentatonic motif. Swells from quiet to full
    /// over ~3 s, holds, then fades out over the last 2 s.
    private static func renderAlarm() -> AVAudioPCMBuffer? {
        let barA = [C5, E5, G5, E5], barB = [D5, G5, A5, G5], last = [C5, E5, G5, C6]
        let bars = [barA, barB, barA, barB, barA, barB, [E5, G5, A5, D6], last]
        let offsets = [0.0, 0.18, 0.36, 0.54]
        var notes: [Note] = []
        for (b, bar) in bars.enumerated() {
            for (i, f) in bar.enumerated() {
                // Accent the downbeat a touch, like a hand playing it.
                notes.append(Note(freq: f, at: Double(b) + offsets[i], gain: i == 0 ? 1.0 : 0.8))
            }
        }
        let total = 8.0
        return render(notes, duration: total, decay: 0.5) { t in
            let swell = 0.4 + 0.6 * min(t / 3.0, 1)          // quiet -> full
            let fade = min(max((total - t) / 2.0, 0), 1)      // full -> silent
            return swell * fade * fade
        }
    }

    /// Single sine "boop" with a quick downward pitch glide.
    private static func renderPop() -> AVAudioPCMBuffer? {
        let count = Int(0.12 * sampleRate)
        var samples = [Float](repeating: 0, count: count)
        var phase = 0.0
        for n in 0..<count {
            let t = Double(n) / sampleRate
            let freq = 600 + 340 * exp(-t / 0.03)             // 940 Hz -> ~600 Hz
            phase += 2 * .pi * freq / sampleRate
            let env = min(t / 0.004, 1) * exp(-t / 0.035)
            samples[n] = Float(sin(phase) * env)
        }
        return makeBuffer(samples)
    }

    /// A small dog's bark, "bau": a buzzy voiced source (pitch jumps up, then falls, with a
    /// little jitter) shaped by an open "a" vowel (formants ~ 900 Hz and ~ 2 kHz), a hard
    /// attack and a quick decay, plus a breath of noise at the start. `count` barks in a row.
    private static func renderBarks(pitch: Double, count: Int, loudness: Double) -> AVAudioPCMBuffer? {
        let barkLength = 0.17, gap = 0.12
        let duration = Double(count) * barkLength + Double(count - 1) * gap + 0.06
        var samples = [Float](repeating: 0, count: Int(duration * sampleRate))
        var seed: UInt32 = 0xB0A0_BA00
        func noise() -> Double {
            seed = seed &* 1664525 &+ 1013904223
            return Double(Int32(bitPattern: seed)) / Double(Int32.max)
        }
        for b in 0..<count {
            let start = Int(Double(b) * (barkLength + gap) * sampleRate)
            let up = b == count - 1 ? 1.0 : 1.06          // the first "bau" a touch higher
            var phase = 0.0, lp = 0.0
            for n in 0..<Int(barkLength * sampleRate) where start + n < samples.count {
                let t = Double(n) / sampleRate
                // Pitch: 520 Hz → ~700 Hz in 25 ms, then down to ~420 Hz.
                var f = t < 0.025 ? 520 + 180 * (t / 0.025) : 420 + 280 * exp(-(t - 0.025) / 0.06)
                f *= pitch * up * (1 + 0.015 * sin(t * 2 * .pi * 33))   // a bit of growl
                phase += 2 * .pi * f / sampleRate
                var voiced = 0.0
                for k in 1...12 {
                    let fk = f * Double(k)
                    let formants = exp(-pow((fk - 900) / 380, 2)) + 0.6 * exp(-pow((fk - 2000) / 500, 2))
                        + 0.25 * exp(-pow((fk - 3200) / 700, 2))
                    voiced += sin(phase * Double(k)) * formants / Double(k).squareRoot()
                }
                lp += 0.3 * (noise() - lp)
                let env = min(t / 0.006, 1) * exp(-max(t - 0.05, 0) / 0.045)
                let breath = min(t / 0.003, 1) * exp(-t / 0.018)
                samples[start + n] += Float(loudness * (0.6 * voiced * env + 0.5 * lp * breath + 0.12 * lp * env))
            }
        }
        return makeBuffer(samples)
    }

    /// Noise through a low-pass filter that opens and closes fast ("pfff"), over a short
    /// falling sine thump.
    private static func renderPoof() -> AVAudioPCMBuffer? {
        let duration = 0.42
        let count = Int(duration * sampleRate)
        var samples = [Float](repeating: 0, count: count)
        var seed: UInt32 = 0x9001_0F0F
        var lp = 0.0, lp2 = 0.0, phase = 0.0
        for n in 0..<count {
            let t = Double(n) / sampleRate
            seed = seed &* 1664525 &+ 1013904223
            let white = Double(Int32(bitPattern: seed)) / Double(Int32.max)
            let cutoff = 0.04 + 0.22 * exp(-t / 0.06)          // bright puff that darkens
            lp += cutoff * (white - lp)
            lp2 += cutoff * (lp - lp2)
            let air = lp2 * min(t / 0.01, 1) * exp(-t / 0.11)
            phase += 2 * .pi * (70 + 90 * exp(-t / 0.04)) / sampleRate
            let thump = sin(phase) * min(t / 0.004, 1) * exp(-t / 0.07)
            samples[n] = Float(2.2 * air + 0.35 * thump)
        }
        return makeBuffer(samples)
    }

    /// A little dog's soft "wuf" (~0.24 s): a breathy puff, then a voiced bark whose pitch
    /// jumps up and falls away, with harmonics shaped like an "oo" vowel.
    private static func renderWoof() -> AVAudioPCMBuffer? {
        let duration = 0.24
        let count = Int(duration * sampleRate)
        var samples = [Float](repeating: 0, count: count)
        var phase = 0.0
        var noiseLP = 0.0
        var seed: UInt32 = 0x9E3779B9
        for n in 0..<count {
            let t = Double(n) / sampleRate
            // Pitch: 470 Hz up to ~620 Hz in 35 ms, then down to ~360 Hz.
            let freq = t < 0.035 ? 470 + 150 * (t / 0.035) : 360 + 260 * exp(-(t - 0.035) / 0.07)
            phase += 2 * .pi * freq / sampleRate
            // Harmonics weighted by a soft formant around 850 Hz (an "oo"/"uf" vowel).
            var voiced = 0.0
            for k in 1...9 {
                let fk = freq * Double(k)
                let formant = exp(-pow((fk - 850) / 520, 2)) + 0.35 * exp(-pow((fk - 2300) / 600, 2))
                voiced += sin(phase * Double(k)) * formant / Double(k).squareRoot()
            }
            let voicedEnv = min(max(t - 0.012, 0) / 0.012, 1) * exp(-max(t - 0.06, 0) / 0.055)
            // Breathy "w" at the start: low-passed noise for the first ~30 ms.
            seed = seed &* 1664525 &+ 1013904223
            let white = Double(Int32(bitPattern: seed)) / Double(Int32.max)
            noiseLP += 0.18 * (white - noiseLP)
            let breathEnv = min(t / 0.004, 1) * exp(-t / 0.022)
            samples[n] = Float(0.55 * voiced * voicedEnv + 0.9 * noiseLP * breathEnv)
        }
        return makeBuffer(samples)
    }

    /// Additive "kalimba / marimba" voice: inharmonic partials with fast attack and
    /// exponential decay (higher partials die faster), plus a slightly detuned copy of
    /// the fundamental for warmth. `shape` is an overall gain envelope over time.
    private static func render(_ notes: [Note], duration: Double, decay: Double,
                               shape: (Double) -> Double) -> AVAudioPCMBuffer? {
        let count = Int(duration * sampleRate)
        var samples = [Float](repeating: 0, count: count)
        // (frequency ratio, amplitude, decay scale)
        let partials: [(Double, Double, Double)] = [
            (1.0, 1.00, 1.0), (1.004, 0.35, 1.0), (3.9, 0.22, 0.45), (9.2, 0.06, 0.2),
        ]
        let attack = 0.003
        for note in notes {
            let start = Int(note.at * sampleRate)
            let length = min(Int(decay * 6 * sampleRate), count - start)
            guard length > 0 else { continue }
            for (ratio, amp, decayScale) in partials {
                let f = note.freq * ratio
                guard f < sampleRate / 2 else { continue }
                let w = 2 * .pi * f / sampleRate
                let tau = decay * decayScale
                for n in 0..<length {
                    let t = Double(n) / sampleRate
                    let env = min(t / attack, 1) * exp(-t / tau)
                    samples[start + n] += Float(note.gain * amp * env * sin(w * Double(n)))
                }
            }
        }
        for n in 0..<count { samples[n] *= Float(shape(Double(n) / sampleRate)) }
        return makeBuffer(samples)
    }

    /// Normalizes to a 0.8 peak, applies a 20 ms end fade, and wraps in a PCM buffer.
    private static func makeBuffer(_ input: [Float]) -> AVAudioPCMBuffer? {
        var samples = input
        let peak = samples.reduce(0) { max($0, abs($1)) }
        if peak > 0 { let k = 0.8 / peak; for i in samples.indices { samples[i] *= k } }
        let fade = min(Int(0.02 * sampleRate), samples.count)
        for i in 0..<fade { samples[samples.count - 1 - i] *= Float(i) / Float(fade) }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        return buffer
    }

    // MARK: - Test hook

    /// Rendered buffers by name, for offline checks (no engine involved).
    static func renderAllForTesting() -> [(String, AVAudioPCMBuffer)] {
        [("start", renderStart()), ("alarm", renderAlarm()), ("softPop", renderPop()), ("woof", renderWoof()),
         ("bau-bau", renderBarks(pitch: 1.0, count: 2, loudness: 1.0)), ("bau-sleepy", renderBarks(pitch: 0.82, count: 1, loudness: 0.7)),
         ("poof", renderPoof())]
            .compactMap { name, buf in buf.map { (name, $0) } }
    }
}
