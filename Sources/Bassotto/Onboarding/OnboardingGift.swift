import AppKit
import SwiftUI

// MARK: - Dog

/// The awake dog, composed like SpriteDog: the FILL mask painted with the coat colour, then the
/// LINE layer on top. Images come from the app bundle's "Sprites" folder.
@MainActor
enum OnboardingSprites {
    static let line = load("awake-line")
    static let fill = load("awake-fill")
    /// Sprite aspect ratio (720×288 px).
    static let aspect: CGFloat = 720.0 / 288.0

    private static func load(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Sprites") else { return nil }
        return NSImage(contentsOf: url)
    }
}

struct OnboardingDog: View {
    let coat: Color

    var body: some View {
        ZStack {
            if let line = OnboardingSprites.line, let fill = OnboardingSprites.fill {
                Rectangle()
                    .fill(coat)
                    .overlay {
                        // The dapple coat is spotted, not a flat colour.
                        if coat == OnboardingPalette.coat(4), let image = Coat.dappleImage {
                            Image(nsImage: image).resizable().scaledToFill()
                        }
                    }
                    .mask(Image(nsImage: fill).resizable().interpolation(.high).scaledToFit())
                Image(nsImage: line).resizable().interpolation(.high).scaledToFit()
            } else {
                // Running outside the app bundle: still show *a* dog.
                Text("🐶").font(.system(size: 64))
            }
        }
        .aspectRatio(OnboardingSprites.aspect, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The dog with a speech bubble over his head (the head is on the left of the sprite).
struct OnboardingDogPreview: View {
    let coat: Color
    let bubble: String
    let width: CGFloat

    var body: some View {
        let height = width / OnboardingSprites.aspect
        VStack(spacing: 2) {
            OnboardingBubble(text: bubble)
                .frame(width: width, alignment: .leading)
                .padding(.leading, width * 0.05)
            OnboardingDog(coat: coat)
                .frame(width: width, height: height)
        }
        .frame(height: height + 44, alignment: .bottom)
    }
}

struct OnboardingBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(OnboardingPalette.ink)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(alignment: .bottomLeading) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white)
                    OnboardingBubbleTail()
                        .fill(.white)
                        .frame(width: 14, height: 9)
                        .offset(x: 26, y: 8)
                }
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
            }
            .contentTransition(.interpolate)
            .animation(.easeOut(duration: 0.15), value: text)
            .accessibilityLabel(text)
    }
}

private struct OnboardingBubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Gift

/// Closed gift box that wiggles until clicked; then the lid pops, hearts and paws burst out
/// and the dog rises from the box as it sinks away.
struct OnboardingGiftReveal: View {
    @Binding var opened: Bool
    let coat: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lidOff = false
    @State private var dogUp = false
    @State private var boxGone = false
    @State private var burst = false
    @State private var hovering = false

    var body: some View {
        ZStack {
            if !reduceMotion { OnboardingBurst(fired: burst).offset(y: -30) }

            OnboardingDogPreview(coat: coat, bubble: "Ciao! 🐾", width: 270)
                .opacity(dogUp ? 1 : 0)
                .scaleEffect(dogUp ? 1 : 0.55, anchor: .bottom)
                .offset(y: dogUp ? 22 : (reduceMotion ? 22 : 80))

            box
                .scaleEffect(hovering && !opened ? 1.04 : 1, anchor: .bottom)
                .opacity(boxGone ? 0 : 1)
                .offset(y: boxGone ? (reduceMotion ? 0 : 70) : 18)
                .allowsHitTesting(!opened)
        }
        .contentShape(Rectangle())
        .onTapGesture { if !opened { opened = true } }
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: hovering)
        .onAppear { if opened { settle() } }
        .onChange(of: opened) { _, isOpen in if isOpen { reveal() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(opened ? "Your new dog" : "Gift box")
        .accessibilityAddTraits(opened ? [] : .isButton)
        .accessibilityAction { if !opened { opened = true } }
    }

    private var box: some View {
        OnboardingGiftBox(lidOff: lidOff, reduceMotion: reduceMotion)
            // One short shake per trigger (every 3 s), not a never-ending animation:
            // a continuous one kept the CPU busy for as long as the welcome was open.
            .phaseAnimator(wigglePhases, trigger: wiggles) { content, angle in
                content.rotationEffect(.degrees(angle), anchor: .bottom)
            } animation: { _ in
                .easeInOut(duration: 0.09)
            }
            .task {
                while !opened && !reduceMotion {
                    try? await Task.sleep(for: .seconds(3))
                    if !opened { wiggles += 1 }
                }
            }
    }

    @State private var wiggles = 0

    /// A little shake, until it's opened (and never with Reduce Motion).
    private var wigglePhases: [Double] {
        opened || reduceMotion ? [0] : [0, -4, 4, -3, 3, -1.5, 0]
    }

    private func reveal() {
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.35)) { lidOff = true; boxGone = true }
            withAnimation(.easeInOut(duration: 0.45).delay(0.2)) { dogUp = true }
            return
        }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.5)) { lidOff = true }
        withAnimation(.easeOut(duration: 1.2)) { burst = true }
        withAnimation(.spring(response: 0.6, dampingFraction: 0.62).delay(0.18)) { dogUp = true }
        withAnimation(.easeIn(duration: 0.45).delay(0.35)) { boxGone = true }
    }

    private func settle() {
        lidOff = true; boxGone = true; dogUp = true; burst = true
    }
}

struct OnboardingGiftBox: View {
    let lidOff: Bool
    let reduceMotion: Bool

    private static let paper = Color(.sRGB, red: 0.90, green: 0.49, blue: 0.47)
    private static let paperDark = Color(.sRGB, red: 0.80, green: 0.38, blue: 0.38)
    private static let ribbon = Color(.sRGB, red: 0.99, green: 0.85, blue: 0.52)
    private static let ribbonDark = Color(.sRGB, red: 0.93, green: 0.73, blue: 0.36)

    var body: some View {
        VStack(spacing: -2) {
            lid
                .rotationEffect(.degrees(lidOff && !reduceMotion ? -28 : 0), anchor: .bottomLeading)
                .offset(x: lidOff && !reduceMotion ? -40 : 0, y: lidOff && !reduceMotion ? -90 : 0)
                .opacity(lidOff ? 0 : 1)
                .zIndex(1)
            base(width: 168, height: 104)
        }
        .frame(width: 220, height: 190, alignment: .bottom)
    }

    private var lid: some View {
        VStack(spacing: -6) {
            bow
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(colors: [Self.paper, Self.paperDark], startPoint: .top, endPoint: .bottom))
                Rectangle().fill(Self.ribbon).frame(width: 24)
            }
            .frame(width: 186, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 2, y: 2)
        }
    }

    private var bow: some View {
        ZStack {
            Ellipse().fill(Self.ribbon)
                .overlay(Ellipse().strokeBorder(Self.ribbonDark, lineWidth: 2))
                .frame(width: 48, height: 28)
                .rotationEffect(.degrees(-24))
                .offset(x: -22)
            Ellipse().fill(Self.ribbon)
                .overlay(Ellipse().strokeBorder(Self.ribbonDark, lineWidth: 2))
                .frame(width: 48, height: 28)
                .rotationEffect(.degrees(24))
                .offset(x: 22)
            Circle().fill(Self.ribbonDark).frame(width: 16, height: 16)
        }
        .frame(height: 30)
    }

    private func base(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(colors: [Self.paperDark, Self.paper], startPoint: .top, endPoint: .bottom))
            Rectangle().fill(Self.ribbon).frame(width: 24)
            // Little polka dots on the paper.
            ForEach(0..<6, id: \.self) { i in
                Circle()
                    .fill(.white.opacity(0.35))
                    .frame(width: 7, height: 7)
                    .offset(x: [-56, -34, -60, 40, 62, 36][i], y: [-26, 8, 32, -20, 12, 34][i])
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Burst

/// Small hearts and paws flying out of the box. Deterministic, no timers: one animated value.
struct OnboardingBurst: View {
    let fired: Bool
    private static let count = 16

    var body: some View {
        ZStack {
            ForEach(0..<Self.count, id: \.self) { i in
                let paw = i % 3 == 0
                Image(systemName: paw ? "pawprint.fill" : "heart.fill")
                    .font(.system(size: paw ? 13 : 11 + CGFloat(i % 4) * 2))
                    .foregroundStyle(Self.colors[i % Self.colors.count])
                    .modifier(OnboardingBurstMotion(
                        progress: fired ? 1 : 0,
                        angle: -Double.pi / 2 + (Double(i) / Double(Self.count) - 0.5) * 2.6,
                        distance: 110 + Double((i * 37) % 60),
                        spin: Double((i % 5) - 2) * 40
                    ))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static let colors: [Color] = [
        Color(.sRGB, red: 0.93, green: 0.42, blue: 0.48),
        Color(.sRGB, red: 0.98, green: 0.70, blue: 0.40),
        Color(.sRGB, red: 0.62, green: 0.44, blue: 0.34),
        Color(.sRGB, red: 0.96, green: 0.56, blue: 0.62),
    ]
}

private struct OnboardingBurstMotion: ViewModifier, Animatable {
    var progress: Double
    let angle: Double
    let distance: Double
    let spin: Double

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let t = progress
        // Fly out on an arc, with a little gravity pulling back down at the end.
        let dx = cos(angle) * distance * t
        let dy = sin(angle) * distance * t + 60 * t * t
        let opacity = t <= 0 ? 0 : (t < 0.65 ? 1 : max(0, (1 - t) / 0.35))
        return content
            .scaleEffect(0.3 + 0.9 * min(1, t * 4))
            .rotationEffect(.degrees(spin * t))
            .offset(x: dx, y: dy)
            .opacity(opacity)
    }
}
