import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Messages page of the dashboard: a pairing screen until the two Macs are linked,
/// then a small iMessage-style chat with photos, hearts and the distance between you.
struct MessagesPane: View {
    let messenger: Messenger
    /// Kilometres between the two Macs, when both locations are known.
    let distanceKm: Double?
    /// Whether this Mac shares its approximate location.
    @Binding var shareLocation: Bool

    var body: some View {
        Group {
            if messenger.isPaired {
                ChatView(messenger: messenger, distanceKm: distanceKm, shareLocation: $shareLocation)
            } else {
                PairingView { messenger.pairingChanged() }
            }
        }
        .navigationTitle("Messages")
    }
}

// MARK: - Pairing

private struct PairingView: View {
    let onPaired: () -> Void

    private enum Step { case choose, showCode(String), enter }

    @State private var step: Step = .choose
    @State private var name = Pairing.displayName
    @State private var typed = ""
    @State private var error: String?
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: "heart.text.square.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(.pink.gradient)
                VStack(spacing: 6) {
                    Text("Pair with your person").font(.largeTitle.bold())
                    Text("Messages and photos go straight between your two Macs, end-to-end encrypted. No account, nothing stored online.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 420)
                }

                LabeledContent("Your name") {
                    TextField("Your name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                        .onChange(of: name) { _, new in Pairing.displayName = new.trimmingCharacters(in: .whitespaces) }
                }
                .frame(maxWidth: 320)

                switch step {
                case .choose: chooser
                case .showCode(let code): codeView(code)
                case .enter: enterView
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity)
        }
    }

    private var chooser: some View {
        HStack(spacing: 14) {
            Button {
                step = .showCode(Pairing.create().code)
            } label: {
                Label("Create a code", systemImage: "key.fill").frame(minWidth: 150)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Button {
                step = .enter
            } label: {
                Label("Enter a code", systemImage: "keyboard").frame(minWidth: 150)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    private func codeView(_ code: String) -> some View {
        VStack(spacing: 14) {
            Text("On the other Mac, choose “Enter a code” and type or paste this:")
                .foregroundStyle(.secondary)
            Text(Self.lines(of: code))
                .font(.system(size: 26, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .lineSpacing(6)
                .textSelection(.enabled)
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 14).fill(.quaternary))
            HStack {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                Button("Done") { onPaired() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            Text("Keep it between the two of you: anyone with this code can read your messages.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var enterView: some View {
        VStack(spacing: 12) {
            Text("Type or paste the code shown on the other Mac. Dashes and spaces don’t matter.")
                .foregroundStyle(.secondary)
            TextField("XXXXX-XXXXX-…", text: $typed, axis: .vertical)
                .font(.system(size: 18, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
                .frame(maxWidth: 460)
                .onSubmit(join)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            HStack {
                Button("Back") { step = .choose; error = nil }
                Button("Pair", action: join)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func join() {
        do {
            _ = try Pairing.join(code: typed)
            error = nil
            onPaired()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Splits "AAAAA-BBBBB-…" into lines of four groups, for reading aloud.
    static func lines(of code: String) -> String {
        let groups = code.split(separator: "-").map(String.init)
        return stride(from: 0, to: groups.count, by: 4)
            .map { groups[$0..<min($0 + 4, groups.count)].joined(separator: " ") }
            .joined(separator: "\n")
    }
}

// MARK: - Chat

private struct ChatView: View {
    let messenger: Messenger
    let distanceKm: Double?
    @Binding var shareLocation: Bool

    @State private var draft = ""
    @State private var sending = false
    @State private var sendError: String?
    @State private var dropTargeted = false
    @State private var confirmUnpair = false
    @State private var showCode = false
    @State private var showSettings = false
    @State private var cropImage: NSImage?
    @State private var recorder = VoiceRecorder()
    @State private var pasteMonitor: Any?
    @State private var showCamera = false

    private static let reactions = ["❤️", "😂", "😮", "😢", "👍"]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcript
            Divider()
            composer
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.06))
                    .overlay(Label("Drop to send", systemImage: "paperplane").font(.title2.bold()))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            for url in files { sendFile(url) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .onAppear {
            messenger.markAllRead()
            installPasteHandler()
        }
        .onDisappear {
            if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
            pasteMonitor = nil
            if recorder.isRecording { recorder.cancel() }
        }
        .onChange(of: messenger.messages.count) { messenger.markAllRead() }
        .sheet(isPresented: Binding(get: { cropImage != nil }, set: { if !$0 { cropImage = nil } })) {
            if let cropImage {
                AvatarCropper(image: cropImage, onSave: { jpeg in
                    do { try messenger.setAvatar(jpeg: jpeg) } catch { sendError = error.localizedDescription }
                    self.cropImage = nil
                }, onCancel: { self.cropImage = nil })
            }
        }
        .confirmationDialog("Unpair this Mac?", isPresented: $confirmUnpair) {
            Button("Unpair", role: .destructive) { messenger.unpair() }
        } message: {
            Text("You’ll stop getting messages until you pair again. Your history stays on this Mac.")
        }
        .alert("Pairing code", isPresented: $showCode) {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(messenger.pairing?.code ?? "", forType: .string)
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(PairingView.lines(of: messenger.pairing?.code ?? ""))
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                AvatarView(path: messenger.partnerAvatarPath, initial: initial, size: 40)
                Circle()
                    .fill(messenger.partnerOnline ? Color.green : Color.gray.opacity(0.6))
                    .frame(width: 11, height: 11)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                    .help(messenger.partnerOnline ? "Online" : "Not online right now")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(messenger.partnerName ?? "Your person").font(.headline)
                Group {
                    if messenger.partnerOnline {
                        Text("Online").foregroundStyle(.green)
                    } else if let seen = [messenger.partnerPresence?.at, messenger.partnerLastSeen].compactMap({ $0 }).max() {
                        Text(messenger.partnerPresence?.state == "away" && Date().timeIntervalSince(seen) < 12 * 60
                             ? "Away" : "Last seen \(seen.formatted(.relative(presentation: .named)))")
                    } else {
                        Text("Hasn’t said hello yet")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if let distanceKm {
                Text("📍 \(Self.distanceText(distanceKm))")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.quaternary))
            }
            Button { showSettings.toggle() } label: {
                Image(systemName: "info.circle").font(.title3)
            }
            .buttonStyle(.borderless)
            .help("Chat settings")
            .popover(isPresented: $showSettings, arrowEdge: .bottom) { chatSettings }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// The ⓘ popover: a few chat settings, Apple style.
    private var chatSettings: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    AvatarView(path: messenger.myAvatarPath, initial: String(Pairing.displayName.prefix(1)).uppercased(), size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your photo").font(.callout.weight(.medium))
                        HStack {
                            Button("Choose…") { chooseAvatar() }
                            if messenger.myAvatarPath != nil {
                                Button("Remove", role: .destructive) { messenger.removeAvatar() }
                            }
                        }
                        .controlSize(.small)
                    }
                }
                TextField("Your name", text: Binding(get: { Pairing.displayName }, set: { Pairing.displayName = $0 }))
                Toggle("Share my approximate location", isOn: $shareLocation)
            } footer: {
                Text("Your name is what they see. The location is rounded to about 1 km: only the distance between you is shown.")
            }
            Section {
                LabeledContent("Connection") {
                    Label(messenger.isConnected ? "Connected" : "Reconnecting…", systemImage: messenger.isConnected ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                        .foregroundStyle(messenger.isConnected ? .green : .secondary)
                }
                if messenger.waitingCount > 0 {
                    LabeledContent("Waiting to send", value: "\(messenger.waitingCount)")
                }
                LabeledContent("Privacy", value: "End-to-end encrypted")
            }
            Section {
                Button("Show pairing code") { showSettings = false; showCode = true }
                Button("Unpair this Mac…", role: .destructive) { showSettings = false; confirmUnpair = true }
            }
        }
        .formStyle(.grouped)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var initial: String {
        (messenger.partnerName?.first).map { String($0).uppercased() } ?? "♥"
    }

    static func distanceText(_ km: Double) -> String {
        if km < 1 { return "Less than 1 km apart" }
        return "\(km.formatted(.number.precision(.fractionLength(0)))) km apart"
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    if messenger.messages.isEmpty {
                        VStack(spacing: 8) {
                            Text("🐾").font(.system(size: 40))
                            Text("No messages yet. Say hi, or send a heart.").foregroundStyle(.secondary)
                        }
                        .padding(.top, 60)
                    }
                    ForEach(Array(messenger.messages.enumerated()), id: \.element.id) { index, message in
                        if showsTimestamp(at: index) {
                            Text(Self.timestamp(message.date))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.top, 12)
                                .padding(.bottom, 2)
                        }
                        row(message)
                            .id(message.id)
                        if message.fromMe, message.id == lastMineID {
                            status(message)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .onAppear { scrollToEnd(proxy, animated: false) }
            .onChange(of: messenger.messages.last?.id) { scrollToEnd(proxy, animated: true) }
        }
    }

    private var lastMineID: String? { messenger.messages.last(where: { $0.fromMe })?.id }

    /// Under my latest message: waiting (offline), sent, or delivered.
    private func status(_ message: Message) -> some View {
        Group {
            if message.pending == true {
                Label("Waiting for a connection… it'll go by itself", systemImage: "clock")
            } else if let delivered = message.deliveredAt {
                Text("Delivered \(delivered.formatted(date: .omitted, time: .shortened))")
            } else {
                Text("Sent")
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, 4)
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let last = messenger.messages.last?.id else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
        } else {
            proxy.scrollTo(last, anchor: .bottom)
        }
    }

    private func showsTimestamp(at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = messenger.messages[index - 1].date
        let current = messenger.messages[index].date
        return current.timeIntervalSince(previous) > 3600 || !Calendar.current.isDate(previous, inSameDayAs: current)
    }

    static func timestamp(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "Today \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
        if let days = calendar.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return "\(date.formatted(.dateTime.weekday(.wide))) \(time)"
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private func row(_ message: Message) -> some View {
        HStack {
            if message.fromMe { Spacer(minLength: 60) }
            bubble(message)
                .overlay(alignment: message.fromMe ? .bottomLeading : .bottomTrailing) {
                    if let reaction = message.reaction {
                        Text(reaction)
                            .font(.callout)
                            .padding(3)
                            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                            .offset(x: message.fromMe ? -10 : 10, y: 10)
                    }
                }
                .padding(.bottom, message.reaction == nil ? 0 : 10)
                .contextMenu {
                    if !message.fromMe {
                        ForEach(Self.reactions, id: \.self) { emoji in
                            Button(emoji) { messenger.react(emoji, to: message) }
                        }
                    }
                    if let text = message.text {
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }
                    }
                    if let url = message.photoURL ?? message.fileURL {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
                .help(message.date.formatted(date: .abbreviated, time: .shortened))
            if !message.fromMe { Spacer(minLength: 60) }
        }
    }

    @ViewBuilder
    private func bubble(_ message: Message) -> some View {
        switch message.kind {
        case .ping:
            VStack(spacing: 2) {
                Text("🤍").font(.system(size: 40))
                Text(message.fromMe ? "You sent a heart" : "Thinking of you")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        case .photo where message.photoURL != nil:
            PhotoThumbnail(url: message.photoURL!)
        case .voice where message.filePath != nil:
            VoiceBubble(message: message)
        case .file where message.filePath != nil:
            FileBubble(message: message)
        default:
            Text(message.text ?? "")
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .foregroundStyle(message.fromMe ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .fill(message.fromMe ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.gray.opacity(0.2)))
                )
                .italic(message.kind == .photo)
        }
    }

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 6) {
            if let error = sendError ?? messenger.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Messages-style bar: every control is 30 pt tall and centred on the field's first line.
            if recorder.isRecording {
                recordingBar
            } else {
            HStack(alignment: .center, spacing: 10) {
                composerButton("paperclip", help: "Send a photo or a file (or paste one with ⌘V)", action: pickPhoto)
                composerButton("camera", help: "Take a photo") { showCamera = true }

                HStack(spacing: 6) {
                    TextField("Message", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                        .onSubmit(sendDraft)
                    if sending { ProgressView().controlSize(.small) }
                    Button { messenger.sendPing() } label: {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.pink)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .help("Send a heart")
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .padding(.vertical, 5)
                .frame(minHeight: 30)
                .background(Capsule().fill(Color(nsColor: .textBackgroundColor)))
                .overlay(Capsule().strokeBorder(.quaternary))

                if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button { Task { _ = await recorder.start() } } label: {
                        Image(systemName: "mic.circle.fill")
                            .font(.system(size: 24))
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.borderless)
                    .help("Record a voice message")
                } else {
                    Button(action: sendDraft) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 24))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.borderless)
                    .help("Send")
                }
            }
            }
            if recorder.denied {
                Label("Microphone access is off: System Settings → Privacy & Security → Microphone.", systemImage: "mic.slash")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .sheet(isPresented: $showCamera) {
            CameraSheet(onSend: { url in
                showCamera = false
                sendPhoto(url, removeAfter: true)
            }, onCancel: { showCamera = false })
        }
    }

    /// While recording: cancel, a red dot, the time and a level meter, send.
    private var recordingBar: some View {
        HStack(spacing: 10) {
            Button { recorder.cancel() } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 22)).symbolRenderingMode(.hierarchical)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Cancel")

            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 9, height: 9)
                    .opacity(Int(recorder.elapsed * 2) % 2 == 0 ? 1 : 0.35)
                Text(VoiceBubble.length(recorder.elapsed)).font(.callout.monospacedDigit())
                GeometryReader { geo in
                    Capsule().fill(.quaternary)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.red.opacity(0.6)).frame(width: geo.size.width * recorder.level)
                        }
                }
                .frame(height: 5)
                Text("max 2:00").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(Capsule().fill(Color(nsColor: .textBackgroundColor)))
            .overlay(Capsule().strokeBorder(.quaternary))

            Button {
                if let take = recorder.finish() { sendVoice(take.url, duration: take.duration) }
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 24)).frame(width: 30, height: 30)
            }
            .buttonStyle(.borderless)
            .help("Send voice message")
        }
    }

    /// Pick a photo, then move and zoom it in the circle before saving.
    private func chooseAvatar() {
        showSettings = false
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose your photo"
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
        cropImage = image
    }

    private func composerButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        sendError = nil
        Task {
            do {
                try await messenger.send(text: text)
            } catch {
                sendError = error.localizedDescription
                if draft.isEmpty { draft = text }
            }
        }
    }

    private func pickPhoto() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose photos or files to send (up to 2 MB each)"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { sendFile(url) }
    }

    /// ⌘V in the chat: files from Finder and images (screenshots, copied pictures) are sent;
    /// plain text still pastes into the message field as usual.
    private func installPasteHandler() {
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "v",
                  event.window?.isKeyWindow == true else { return event }
            return MainActor.assumeIsolated { pasteAttachments() } ? nil : event
        }
    }

    private func pasteAttachments() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            for url in urls { sendFile(url) }
            return true
        }
        guard pb.availableType(from: [.png, .tiff]) != nil, pb.string(forType: .string) == nil,
              let image = NSImage(pasteboard: pb), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pasted image \(UUID().uuidString.prefix(4)).png")
        guard (try? png.write(to: url)) != nil else { return false }
        sendPhoto(url)
        return true
    }

    private func sendFile(_ url: URL) {
        sendError = nil
        Task {
            do { try await messenger.send(file: url) } catch { sendError = error.localizedDescription }
        }
    }

    private func sendVoice(_ url: URL, duration: TimeInterval) {
        sendError = nil
        Task {
            do { try await messenger.send(voice: url, duration: duration) } catch { sendError = error.localizedDescription }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func sendPhoto(_ url: URL, removeAfter: Bool = false) {
        sending = true
        sendError = nil
        Task {
            defer {
                sending = false
                if removeAfter { try? FileManager.default.removeItem(at: url) }
            }
            do {
                try await messenger.send(photo: url)
            } catch {
                sendError = error.localizedDescription
            }
        }
    }
}

/// A rounded photo thumbnail that opens the full image in Preview when clicked.
private struct PhotoThumbnail: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 14)
                    .fill(.quaternary)
                    .frame(width: 200, height: 150)
                    .overlay(ProgressView().controlSize(.small))
            }
        }
        .frame(maxWidth: 240, maxHeight: 240)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { NSWorkspace.shared.open(url) }
        .task(id: url) {
            let path = url.path
            image = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceThumbnailMaxPixelSize: 480,
                      ] as CFDictionary) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
            }.value
        }
    }
}

/// A round profile photo, or an initial on pink when there's none.
struct AvatarView: View {
    let path: String?
    let initial: String
    let size: CGFloat

    var body: some View {
        Group {
            if let path, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Circle().fill(Color.pink.gradient)
                    .overlay(Text(initial).font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .id(path)
    }
}
