import AppKit
import SwiftUI

/// What the buttons on a focus screen do. Only what FocusTimer already supports.
struct FocusScreenActions {
    var extend: () -> Void = {}
    /// nil when there's no break to skip (single rounds).
    var skipBreak: (() -> Void)?
    var stop: () -> Void = {}
    var minimize: () -> Void = {}
}

/// One focus screen, drawn for any size (designed at 1440×900, scaled to the screen).
/// Plain values in, so the live window, the Settings thumbnails and the previews share it.
struct FocusScreenTemplateView: View {
    let style: FocusScreenStyle
    let face: FocusFace
    /// Her real dog (live window only); previews and thumbnails draw the plain art.
    var liveDog: SpriteDog? = nil
    /// The Minimal screen's colour.
    var tint: MinimalTint = .sage
    var arcTint: ScreenTint = .rose
    var bassottoTint: ScreenTint = .terracotta
    var controlsVisible = false
    var reduceMotion = false
    var actions = FocusScreenActions()
    /// Thumbnails: no buttons at all.
    var interactive = true

    var body: some View {
        GeometryReader { geo in
            let u = min(geo.size.width / 1440, geo.size.height / 900)
            ZStack {
                switch style {
                case .arc, .off: ArcScreen(face: face, u: u, tint: arcTint, controls: AnyView(EmptyView()))
                case .bassotto: BassottoScreen(face: face, u: u, liveDog: liveDog, tint: bassottoTint, controls: AnyView(EmptyView()))
                case .flip: FlipScreen(face: face, u: u, reduceMotion: reduceMotion, controls: AnyView(EmptyView()))
                case .minimal: MinimalScreen(face: face, u: u, tint: tint, controls: AnyView(EmptyView()))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            // The buttons: same place on every template, bottom centre of the screen.
            .overlay(alignment: .bottom) {
                controls(u, light: style != .minimal, dim: style == .flip, ink: style == .minimal ? Color(hex: tint.ink) : nil)
                    .frame(width: geo.size.width)
                    .padding(.bottom, 56 * u)
            }
            .overlay(alignment: .topLeading) {
                if interactive {
                    MinimizeButton(light: style != .minimal, onDark: style == .flip, ink: style == .minimal ? Color(hex: tint.ink) : nil,
                                   action: actions.minimize)
                        .opacity(controlsVisible ? 1 : 0.32)
                        .padding(28 * max(u, 0.8))
                }
            }
        }
        .ignoresSafeArea()
    }

    private func controls(_ u: CGFloat, light: Bool, dim: Bool = false, ink: Color? = nil) -> AnyView {
        guard interactive else { return AnyView(EmptyView()) }
        return AnyView(
            FocusControlsRow(face: face, actions: actions, light: light, dim: dim, inkOverride: ink, u: u)
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
        )
    }
}

// MARK: - Shared pieces

/// +5 min · Skip break · Stop, as soft glass capsules of equal width, centred under the timer.
struct FocusControlsRow: View {
    let face: FocusFace
    let actions: FocusScreenActions
    let light: Bool
    var dim = false
    var inkOverride: Color? = nil
    let u: CGFloat

    var body: some View {
        HStack(spacing: 12 * u) {
            pill("+5 min", actions.extend)
            if face.isBreak, let skip = actions.skipBreak {
                pill("Skip break", skip)
            }
            pill(actions.skipBreak != nil ? "End session" : "Stop", actions.stop)
        }
        .frame(maxWidth: .infinity)
    }

    private func pill(_ title: String, _ action: @escaping () -> Void) -> some View {
        let ink = inkOverride ?? (light ? Color.white : Color(red: 0.16, green: 0.27, blue: 0.21))
        return Button(action: action) {
            // Every button the same size, the outline drawn inside the shape: a perfectly even row.
            ZStack {
                Capsule().fill(ink.opacity(light ? (dim ? 0.08 : 0.16) : 0.08))
                Capsule().strokeBorder(ink.opacity(light ? (dim ? 0.12 : 0.28) : 0.16), lineWidth: 1)
                Text(title)
                    .font(.system(size: 15 * u, weight: .medium, design: .rounded))
                    .foregroundStyle(ink.opacity(dim ? 0.7 : 0.95))
                    .lineLimit(1)
            }
            .frame(width: 150 * u, height: 42 * u)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Today's one thing, as a quiet line under the timer: "★ Finish the moodboard".
struct OneThingLine: View {
    let text: String?
    let ink: Color
    let u: CGFloat
    var design: Font.Design = .rounded

    var body: some View {
        if let text, !text.isEmpty {
            HStack(spacing: 8 * u) {
                Image(systemName: "star.fill").font(.system(size: 12 * u, weight: .semibold))
                Text(text).font(.system(size: 17 * u, weight: .medium, design: design)).lineLimit(1)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 16 * u)
            .padding(.vertical, 8 * u)
            .background(ink.opacity(0.1), in: Capsule())
            .frame(maxWidth: 760 * u)
        }
    }
}

/// Fine film grain, made once and tiled: gives the gradients a soft printed look.
enum Grain {
    @MainActor static let tile: NSImage = {
        let side = 192
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for i in 0..<(side * side) {
            let v = UInt8.random(in: 0...255, using: &rng)
            bytes[i * 4] = v; bytes[i * 4 + 1] = v; bytes[i * 4 + 2] = v; bytes[i * 4 + 3] = 255
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cg = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return NSImage(cgImage: cg, size: NSSize(width: side / 2, height: side / 2))
    }()
}

struct GrainOverlay: View {
    var opacity: Double = 0.16
    var body: some View {
        Image(nsImage: Grain.tile)
            .resizable(resizingMode: .tile)
            .blendMode(.overlay)
            .opacity(opacity)
            .allowsHitTesting(false)
    }
}

/// The small "minimize" button in the top corner (Esc does the same).
struct MinimizeButton: View {
    let light: Bool
    var onDark = false
    var ink: Color? = nil
    let action: () -> Void

    var body: some View {
        let ink = ink ?? (light ? Color.white : Color(red: 0.16, green: 0.27, blue: 0.21))
        Button(action: action) {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(ink.opacity(0.9))
                .frame(width: 32, height: 32)
                .background(light && !onDark ? Color.black.opacity(0.1) : ink.opacity(0.12), in: Circle())
                .overlay(Circle().strokeBorder(ink.opacity(0.22), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Minimize (Esc). The timer keeps running.")
    }
}

/// A label like "FOCUS" in small spaced capitals.
private struct Eyebrow: View {
    let text: String
    let size: CGFloat
    var color: Color = .white.opacity(0.78)
    var design: Font.Design = .default

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: size, weight: .semibold, design: design))
            .tracking(size * 0.28)
            .foregroundStyle(color)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - 1. Arc

/// Dusty pink, large light numerals, a thin ring of time left with a dot at its end.
private struct ArcScreen: View {
    let face: FocusFace
    let u: CGFloat
    var tint: ScreenTint = .rose
    let controls: AnyView

    var body: some View {
        let ring = 600 * u
        ZStack {
            background
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: 2 * u)
                Circle()
                    .trim(from: 0, to: face.fractionLeft)
                    .stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 3 * u, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                // The dot at the arc's end.
                let angle = Angle.degrees(-90 + 360 * face.fractionLeft).radians
                Circle()
                    .fill(.white)
                    .frame(width: 14 * u, height: 14 * u)
                    .shadow(color: .white.opacity(0.6), radius: 8 * u)
                    .offset(x: cos(angle) * ring / 2, y: sin(angle) * ring / 2)
                VStack(spacing: 10 * u) {
                    Eyebrow(text: face.isBreak ? "Break" : "Focus", size: 14 * u)
                    Text(face.clock)
                        .font(.system(size: 168 * u, weight: .thin))
                        .monospacedDigit()
                        .tracking(-2 * u)
                        .foregroundStyle(.white)
                    Text(face.round ?? " ")
                        .font(.system(size: 16 * u, weight: .regular))
                        .foregroundStyle(.white.opacity(0.72))
                    OneThingLine(text: face.oneThing, ink: .white.opacity(0.92), u: u, design: .default)
                        .frame(maxWidth: ring * 0.78)
                        .padding(.top, 14 * u)
                }
                .offset(y: face.oneThing == nil ? 6 * u : 28 * u)
            }
            .frame(width: ring, height: ring)
            VStack {
                Spacer()
                controls.padding(.bottom, 56 * u)
            }
        }
    }

    /// Her colour as a diagonal gradient; on a break it's softened with a veil of white.
    private var background: some View {
        let colors = tint.gradient.map { Color(hex: $0) }
        return ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [.white.opacity(0.2), .clear], center: UnitPoint(x: 0.22, y: 0.12),
                           startRadius: 0, endRadius: 900 * u)
            RadialGradient(colors: [Color(hex: tint.glow).opacity(0.35), .clear],
                           center: UnitPoint(x: 0.9, y: 1), startRadius: 0, endRadius: 800 * u)
            if face.isBreak { Color.white.opacity(0.12) }
        }
    }
}

// MARK: - 2. Bassotto

/// Warm rose to terracotta, our cream line-art bassotto, a big bold rounded timer.
enum BassottoScreenMetrics {
    /// The dog's drawing width on the 1440×900 design.
    static let dogWidth: CGFloat = 380
}

private struct BassottoScreen: View {
    let face: FocusFace
    let u: CGFloat
    var liveDog: SpriteDog? = nil
    var tint: ScreenTint = .terracotta
    let controls: AnyView

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    if let liveDog {
                        // Her own dog, live: same coat and outfit; hearts and photos show up on him.
                        Color.clear
                            .frame(width: BassottoScreenMetrics.dogWidth * u, height: BassottoScreenMetrics.dogWidth * u * 376 / 720)
                            .overlay { LiveDogView(dog: liveDog, asleep: face.isBreak) }
                    } else {
                        BassottoArt(asleep: face.isBreak)
                            .frame(width: BassottoScreenMetrics.dogWidth * u, height: BassottoScreenMetrics.dogWidth * u * 376 / 720)
                        accent
                    }
                }
                .padding(.bottom, 18 * u)
                Eyebrow(text: face.isBreak ? "Break" : "Focus", size: 15 * u, color: .white.opacity(0.8), design: .rounded)
                Text(face.clock)
                    .font(.system(size: 156 * u, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .shadow(color: Color(hex: 0x7A2E22).opacity(0.18), radius: 18 * u, y: 6 * u)
                    .padding(.top, -4 * u)
                Text(face.round ?? " ")
                    .font(.system(size: 16 * u, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.bottom, face.oneThing == nil ? 30 * u : 18 * u)
                if face.oneThing != nil {
                    OneThingLine(text: face.oneThing, ink: .white.opacity(0.95), u: u).padding(.bottom, 26 * u)
                }
                controls
            }
            .offset(y: 10 * u)
        }
    }

    /// A little heart above his head while he keeps watch; sleepy z's on a break.
    @ViewBuilder private var accent: some View {
        let cream = Color(red: 0.99, green: 0.95, blue: 0.88)
        if face.isBreak {
            HStack(alignment: .bottom, spacing: 4 * u) {
                Text("z").font(.system(size: 20 * u, weight: .heavy, design: .rounded))
                Text("z").font(.system(size: 28 * u, weight: .heavy, design: .rounded)).offset(y: -10 * u)
            }
            .foregroundStyle(cream.opacity(0.9))
            .offset(x: 150 * u, y: 8 * u)
        } else {
            Image(systemName: "heart.fill")
                .font(.system(size: 26 * u))
                .foregroundStyle(cream)
                .rotationEffect(.degrees(-12))
                .shadow(color: Color(hex: 0x7A2E22).opacity(0.2), radius: 6 * u, y: 2 * u)
                .offset(x: 140 * u, y: -6 * u)
        }
    }

    /// Her colour top to bottom, with a warm light behind him; softer on a break.
    private var background: some View {
        let colors = tint.gradient.map { Color(hex: $0) }
        return ZStack {
            LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color.white.opacity(0.32), .clear], center: UnitPoint(x: 0.5, y: 0.22),
                           startRadius: 0, endRadius: 700 * u)
            if face.isBreak { Color.white.opacity(0.12) }
        }
    }
}

/// The app's own drawing of him: the line art over a cream coat (fill mask).
struct BassottoArt: View {
    var asleep = false

    var body: some View {
        let pose = asleep ? "asleep" : "awake"
        ZStack {
            if let fill = FocusScreenArt.image("\(pose)-fill") {
                Color(red: 0.953, green: 0.906, blue: 0.827)
                    .mask(Image(nsImage: fill).resizable().interpolation(.high).aspectRatio(contentMode: .fit))
            }
            if let line = FocusScreenArt.image("\(pose)-line") {
                Color(red: 0.33, green: 0.19, blue: 0.16)
                    .mask(Image(nsImage: line).resizable().interpolation(.high).aspectRatio(contentMode: .fit))
            }
        }
        .aspectRatio(720.0 / 376.0, contentMode: .fit)
    }
}

/// Hosts the real SpriteDog, centred on his drawing (his view has room around him for
/// hearts and speech bubbles, which may spill outside this frame).
struct LiveDogView: NSViewRepresentable {
    let dog: SpriteDog
    let asleep: Bool

    func makeNSView(context: Context) -> DogHost { DogHost(dog: dog) }

    func updateNSView(_ host: DogHost, context: Context) {
        if asleep != (dog.pose == .asleep) {
            dog.show(asleep ? .asleep : .awake)
            dog.showZzz(asleep)
        }
        host.needsLayout = true
    }

    final class DogHost: NSView {
        let dog: SpriteDog
        init(dog: SpriteDog) {
            self.dog = dog
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = false
            addSubview(dog)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            let body = dog.bodyFrame
            dog.setFrameOrigin(CGPoint(x: bounds.midX - body.midX, y: bounds.midY - body.midY))
        }
    }
}

/// The sprites, loaded once (the same PNGs the dog uses).
@MainActor
enum FocusScreenArt {
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Sprites"),
              let image = NSImage(contentsOf: url) else { return nil }
        cache[name] = image
        return image
    }
}

// MARK: - 3. Flip

/// A black night-stand flip clock: minutes | seconds on two dark cards.
private struct FlipScreen: View {
    let face: FocusFace
    let u: CGFloat
    let reduceMotion: Bool
    let controls: AnyView

    var body: some View {
        let accent = face.isBreak ? Color(hex: 0x86D4C4) : Color.white.opacity(0.42)
        ZStack {
            Color.black
            RadialGradient(colors: [Color(hex: face.isBreak ? 0x0E1A1A : 0x161616), .black], center: .center,
                           startRadius: 0, endRadius: 760 * u)
            VStack(spacing: 34 * u) {
                Eyebrow(text: face.isBreak ? "Break" : "Focus", size: 14 * u, color: accent)
                HStack(spacing: 44 * u) {
                    FlipCard(text: String(format: "%02d", face.minutes), u: u, cool: face.isBreak, reduceMotion: reduceMotion)
                    FlipCard(text: String(format: "%02d", face.secs), u: u, cool: face.isBreak, reduceMotion: reduceMotion)
                }
                Text(face.round ?? " ")
                    .font(.system(size: 15 * u, weight: .medium))
                    .foregroundStyle(.white.opacity(0.32))
                OneThingLine(text: face.oneThing, ink: .white.opacity(0.6), u: u, design: .default)
                    .padding(.top, -14 * u)
            }
            .offset(y: -8 * u)
            VStack {
                Spacer()
                controls.padding(.bottom, 56 * u)
            }
        }
    }
}

/// One flip card. When the number changes the top half folds down over the new one
/// (a quarter second); with Reduce Motion it just changes.
private struct FlipCard: View {
    let text: String
    let u: CGFloat
    let cool: Bool
    let reduceMotion: Bool

    @State private var previous: String?
    @State private var topAngle: Double = 0
    @State private var bottomAngle: Double = 90

    private var size: CGSize { CGSize(width: 380 * u, height: 420 * u) }

    var body: some View {
        let old = previous ?? text
        VStack(spacing: 0) {
            ZStack {
                half(text, top: true)
                if previous != nil {
                    half(old, top: true)
                        .rotation3DEffect(.degrees(topAngle), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.35)
                }
            }
            .zIndex(1)
            ZStack {
                half(old, top: false)
                if previous != nil {
                    half(text, top: false)
                        .rotation3DEffect(.degrees(bottomAngle), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.35)
                }
            }
        }
        .overlay {
            // The split.
            Rectangle().fill(.black).frame(height: 4 * u)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.6), radius: 24 * u, y: 14 * u)
        .onChange(of: text) { oldValue, _ in flip(from: oldValue) }
    }

    private func flip(from oldValue: String) {
        guard !reduceMotion else { previous = nil; return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            previous = oldValue
            topAngle = 0
            bottomAngle = 90
        }
        withAnimation(.easeIn(duration: 0.14)) { topAngle = -90 } completion: {
            withAnimation(.easeOut(duration: 0.16)) { bottomAngle = 0 } completion: {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { previous = nil }
            }
        }
    }

    /// The top or bottom half of a card showing `value`.
    private func half(_ value: String, top: Bool) -> some View {
        card(value, top: top)
            .frame(height: size.height / 2, alignment: top ? .top : .bottom)
            .clipped()
    }

    private func card(_ value: String, top: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 30 * u, style: .continuous)
        return ZStack {
            // The top flap a touch lighter than the bottom one, like a real flip clock.
            shape.fill(LinearGradient(colors: cool ? (top ? [Color(hex: 0x222A2B), Color(hex: 0x1C2223)] : [Color(hex: 0x191E1F), Color(hex: 0x131718)])
                                                   : (top ? [Color(hex: 0x262628), Color(hex: 0x1F1F21)] : [Color(hex: 0x1C1C1E), Color(hex: 0x151517)]),
                                      startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(.white.opacity(0.06), lineWidth: 1)
            Text(value)
                .font(.system(size: 250 * u, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color(hex: 0xD9D9D6))
                .offset(y: -4 * u)
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - 4. Minimal

/// Sage to mint, the time in SF Mono, very little else.
private struct MinimalScreen: View {
    let face: FocusFace
    let u: CGFloat
    var tint: MinimalTint = .sage
    let controls: AnyView

    var body: some View {
        let ink = Color(hex: tint.ink)
        ZStack {
            background
            VStack(spacing: 18 * u) {
                Text(face.isBreak ? "break" : "focus")
                    .font(.system(size: 16 * u, weight: .medium, design: .monospaced))
                    .tracking(6 * u)
                    .foregroundStyle(ink.opacity(0.5))
                Text(face.clock)
                    .font(.system(size: 150 * u, weight: .light, design: .monospaced))
                    .tracking(-4 * u)
                    .foregroundStyle(ink.opacity(0.88))
                OneThingLine(text: face.oneThing, ink: ink.opacity(0.7), u: u, design: .monospaced)
                    .padding(.top, 6 * u)
            }
            .offset(y: -12 * u)
            VStack {
                Spacer()
                controls.padding(.bottom, 56 * u)
            }
        }
    }

    /// A soft radial glow in her colour in the middle, melting into white at the edges, with film grain.
    /// On a break the glow is fainter.
    private var background: some View {
        let core = Color(hex: tint.core)
        let strength = face.isBreak ? 0.7 : 1.0
        return ZStack {
            Color(hex: 0xFBFCFA)
            RadialGradient(stops: [
                .init(color: core.opacity(strength), location: 0),
                .init(color: core.opacity(strength * 0.5), location: 0.5),
                .init(color: core.opacity(0), location: 1),
            ], center: UnitPoint(x: 0.5, y: 0.46), startRadius: 0, endRadius: 900 * u)
            GrainOverlay(opacity: 0.22)
        }
    }
}

// MARK: - Thumbnails (Settings)

/// A small, static picture of a template for the Settings picker.
struct FocusScreenThumbnail: View {
    let style: FocusScreenStyle
    var width: CGFloat = 144
    var tint: MinimalTint = .sage
    var arcTint: ScreenTint = .rose
    var bassottoTint: ScreenTint = .terracotta

    var body: some View {
        let height = width * 900 / 1440
        Group {
            if style == .off {
                ZStack {
                    Color.primary.opacity(0.06)
                    Image(systemName: "rectangle.slash").font(.system(size: width * 0.16)).foregroundStyle(.secondary)
                }
            } else {
                FocusScreenTemplateView(style: style, face: .sample, tint: tint, arcTint: arcTint, bassottoTint: bassottoTint,
                                        interactive: false)
                    .frame(width: 1440, height: 900)
                    .scaleEffect(width / 1440, anchor: .topLeading)
                    .frame(width: width, height: height, alignment: .topLeading)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
