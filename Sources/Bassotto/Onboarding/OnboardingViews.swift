import AppKit
import SwiftUI

// MARK: - Root

struct OnboardingRootView: View {
    @Bindable var model: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                page
                    .id(model.step)
                    .transition(pageTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            bottomBar
        }
        .frame(width: OnboardingWindow.size.width, height: OnboardingWindow.size.height)
        .background(OnboardingBackdrop())
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.86), value: model.step)
    }

    @ViewBuilder private var page: some View {
        switch model.step {
        case .reveal: OnboardingRevealPage(model: model)
        case .name: OnboardingNamePage(model: model)
        case .coat: OnboardingCoatPage(model: model)
        case .permissions: OnboardingPermissionsPage(model: model)
        case .finish: OnboardingFinishPage(model: model)
        }
    }

    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .move(edge: model.forward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: model.forward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            OnboardingPageDots(current: model.step.rawValue, count: OnboardingModel.Step.allCases.count)
            Spacer()
            if model.step != .reveal {
                Button("Back") { model.back() }
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
            }
            Button {
                if model.step == .reveal && !model.giftOpened {
                    model.giftOpened = true
                } else {
                    model.next()
                }
            } label: {
                Text(continueTitle).frame(minWidth: 84)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(model.step != .reveal && !model.canContinue)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 22)
        .padding(.top, 8)
    }

    private var continueTitle: String {
        switch model.step {
        case .reveal: model.giftOpened ? "Continue" : "Open It"
        case .finish: "Done"
        default: "Continue"
        }
    }
}

/// Plain window background with a faint warm glow where the dog sits.
private struct OnboardingBackdrop: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(
                colors: [OnboardingPalette.glow.opacity(0.55), .clear],
                center: UnitPoint(x: 0.5, y: 0.32), startRadius: 10, endRadius: 260
            )
        }
        .ignoresSafeArea()
    }
}

struct OnboardingPageDots: View {
    let current: Int
    let count: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { i in
                Circle()
                    .fill(i == current ? Color.primary.opacity(0.75) : Color.primary.opacity(0.18))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current + 1) of \(count)")
    }
}

/// Large rounded title + short secondary line, Setup Assistant style.
struct OnboardingHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)
        }
    }
}

enum OnboardingPalette {
    static let coats: [(name: String, color: Color)] = [
        ("Cream", Color(.sRGB, red: 0.953, green: 0.906, blue: 0.827)),
        ("Red", Color(.sRGB, red: 0.82, green: 0.52, blue: 0.30)),
        ("Chocolate", Color(.sRGB, red: 0.50, green: 0.34, blue: 0.25)),
        ("Black", Color(.sRGB, red: 0.36, green: 0.33, blue: 0.32)),
        ("Dapple", Color(.sRGB, red: 0.72, green: 0.64, blue: 0.58)),
    ]
    static let glow = Color(.sRGB, red: 0.98, green: 0.90, blue: 0.78)
    static let ink = Color(.sRGB, red: 0.20, green: 0.19, blue: 0.19)

    static func coat(_ index: Int) -> Color { coats[coats.indices.contains(index) ? index : 0].color }
}

// MARK: - a. Reveal

struct OnboardingRevealPage: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 34)
            OnboardingGiftReveal(opened: $model.giftOpened, coat: OnboardingPalette.coat(model.coatIndex))
                .frame(width: 320, height: 200)
            OnboardingHeader(
                title: "Surprise! 🐾",
                subtitle: model.giftOpened
                    ? "A tiny dachshund, all yours. He'll keep you company on your Dock."
                    : "Someone left a present on your Mac. Click it to open."
            )
            .animation(.easeInOut(duration: 0.25), value: model.giftOpened)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 40)
    }
}

// MARK: - b. Name

struct OnboardingNamePage: View {
    @Bindable var model: OnboardingModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 30)
            OnboardingDogPreview(coat: OnboardingPalette.coat(model.coatIndex), bubble: greeting, width: 250)
            OnboardingHeader(title: "Give him a name", subtitle: "He'll answer to it. Mostly.")
            VStack(spacing: 12) {
                TextField("Name", text: $model.name)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .multilineTextAlignment(.center)
                    .frame(width: 240)
                    .focused($focused)
                    .onSubmit { model.next() }
                    .onChange(of: model.name) { _, new in
                        if new.count > OnboardingModel.maxNameLength {
                            model.name = String(new.prefix(OnboardingModel.maxNameLength))
                        }
                    }
                HStack(spacing: 8) {
                    ForEach(OnboardingModel.nameSuggestions, id: \.self) { suggestion in
                        OnboardingCapsule(title: suggestion, selected: model.trimmedName == suggestion) {
                            model.name = suggestion
                        }
                    }
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 40)
        .onAppear { focused = true }
    }

    private var greeting: String {
        model.trimmedName.isEmpty ? "Hi! Who am I?" : "Hi, I'm \(model.trimmedName)!"
    }
}

struct OnboardingCapsule: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.07)))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

// MARK: - c. Coat

struct OnboardingCoatPage: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 30)
            OnboardingDogPreview(coat: OnboardingPalette.coat(model.coatIndex), bubble: bubble, width: 270)
                .animation(.easeInOut(duration: 0.3), value: model.coatIndex)
            OnboardingHeader(title: "Pick his coat", subtitle: "Every dachshund is a little different. You can change it later.")
            HStack(spacing: 18) {
                ForEach(OnboardingPalette.coats.indices, id: \.self) { i in
                    OnboardingSwatch(
                        name: OnboardingPalette.coats[i].name,
                        color: OnboardingPalette.coats[i].color,
                        dappled: i == 4,
                        selected: model.coatIndex == i
                    ) { model.coatIndex = i }
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 40)
    }

    private var bubble: String {
        let name = model.trimmedName.isEmpty ? "me" : model.trimmedName
        return "\(OnboardingPalette.coats[model.coatIndex].name) suits \(name)!"
    }
}

struct OnboardingSwatch: View {
    let name: String
    let color: Color
    let dappled: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(color)
                    if dappled {
                        // A few darker spots, like a dapple coat.
                        ForEach(0..<4, id: \.self) { i in
                            let spots: [(CGFloat, CGFloat, CGFloat)] = [(-8, -7, 9), (7, -3, 7), (-3, 8, 6), (9, 9, 5)]
                            Circle()
                                .fill(Color(.sRGB, red: 0.45, green: 0.36, blue: 0.31).opacity(0.7))
                                .frame(width: spots[i].2, height: spots[i].2)
                                .offset(x: spots[i].0, y: spots[i].1)
                        }
                    }
                    Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                }
                .frame(width: 40, height: 40)
                .padding(4)
                .overlay(Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                .scaleEffect(selected ? 1.06 : 1)
                Text(name)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: selected)
        .accessibilityLabel("\(name) coat")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - d. Permissions

struct OnboardingPermissionsPage: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 34)
            OnboardingHeader(
                title: "A few extras",
                subtitle: "All optional. \(displayName) works fine without them, and you can change them later in System Settings."
            )
            VStack(spacing: 0) {
                row(.notifications, symbol: "bell.badge.fill", tint: .red,
                    title: "Notifications", why: "So he can tell you when a focus session is over.")
                Divider().padding(.leading, 62)
                row(.calendar, symbol: "calendar", tint: .orange,
                    title: "Calendar", why: "A little heads-up before your next meeting.")
                Divider().padding(.leading, 62)
                row(.location, symbol: "location.fill", tint: .blue,
                    title: "Location", why: "Local weather, and how far you are from your person.")
            }
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 44)
    }

    private var displayName: String { model.trimmedName.isEmpty ? "He" : model.trimmedName }

    private func row(_ permission: OnboardingModel.Permission, symbol: String, tint: Color, title: String, why: String) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.gradient)
                .frame(width: 34, height: 34)
                .overlay(Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(why).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            OnboardingAccessButton(state: model.access[permission, default: .idle]) { model.request(permission) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct OnboardingAccessButton: View {
    let state: OnboardingModel.Access
    let action: () -> Void

    var body: some View {
        Group {
            switch state {
            case .idle:
                Button("Allow", action: action).controlSize(.regular)
            case .asking:
                ProgressView().controlSize(.small).frame(width: 60)
            case .granted:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.green)
                    .font(.system(size: 12, weight: .medium))
            case .denied:
                Button("Try Again", action: action)
                    .controlSize(.regular)
                    .help("Not allowed. If nothing pops up, turn it on in System Settings › Privacy & Security.")
            }
        }
        .frame(minWidth: 84, alignment: .trailing)
        .animation(.easeOut(duration: 0.2), value: state)
    }
}

// MARK: - e. Finish

struct OnboardingFinishPage: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 30)
            OnboardingDogPreview(
                coat: OnboardingPalette.coat(model.coatIndex),
                bubble: "See you on the Dock! ❤️", width: 250
            )
            OnboardingHeader(
                title: model.trimmedName.isEmpty ? "All set!" : "\(model.trimmedName) is home",
                subtitle: "He lives on your Dock, by the Trash. Double-click him for quick actions."
            )
            Toggle("Open at login", isOn: $model.openAtLogin)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 13))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 40)
    }
}
