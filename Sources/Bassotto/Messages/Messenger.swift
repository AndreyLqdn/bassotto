import AppKit
import CoreLocation
import CryptoKit
import Foundation
import ImageIO
import Network
import Observation
import UniformTypeIdentifiers

/// One line in the chat history, stored locally only.
struct Message: Codable, Identifiable, Sendable, Equatable {
    /// What a message (or an envelope on the wire) carries.
    enum Kind: String, Codable, Sendable {
        case text, photo, location, ping, reaction
        /// Any file (≤ 2 MB), saved in ~/Downloads/Bassotto.
        case file
        /// A voice message (AAC, up to 2 minutes).
        case voice
        /// What you wrote for your person (their name, dates, notes), as encrypted JSON.
        /// Applied on their Mac, never shown in the chat.
        case personal
        /// "I'm here": online / away / offline, plus today's keys and focus time.
        case presence
        /// Your profile photo (small JPEG).
        case avatar
        /// "Got it": the other Mac received a message (by id).
        case ack
        /// "Please send that photo again": it expired on the relay before this Mac could fetch it.
        case resend
        /// Sent right after pairing (and answered once), so both Macs learn each other's name.
        case hello
    }

    /// Random id chosen by the sender; the same on both Macs.
    let id: String
    let fromMe: Bool
    let kind: Kind
    var text: String?
    /// Absolute path of the decrypted JPEG in ~/Pictures/Bassotto.
    var photoPath: String?
    /// When the sender sent it (sender's clock).
    let date: Date
    var readAt: Date?
    /// An emoji the other person reacted with.
    var reaction: String?
    /// Mine, not on the relay yet (no connection): it goes out by itself when it can.
    var pending: Bool?
    /// Mine, and the other Mac confirmed it arrived.
    var deliveredAt: Date?
    /// Files and voice messages: where they're kept on this Mac, and the original file name.
    var filePath: String?
    var fileName: String?
    /// Voice messages: length in seconds.
    var duration: Double?

    /// ``photoPath`` as a file URL.
    var photoURL: URL? { photoPath.map { URL(fileURLWithPath: $0) } }
    /// ``filePath`` as a file URL.
    var fileURL: URL? { filePath.map { URL(fileURLWithPath: $0) } }
    /// Photos, files and voice messages travel as encrypted attachments.
    var isAttachment: Bool { [.photo, .file, .voice].contains(kind) }
    /// The attachment is here (not still on its way).
    var hasContent: Bool { photoPath != nil || filePath != nil }
}

/// Talks to the other Mac through the public ntfy.sh server, used as a dumb relay.
///
/// Every message is a small JSON envelope encrypted with ChaChaPoly under the shared
/// pairing key and published as base64 text on the pair's secret topic. Photos are
/// encrypted blobs uploaded as ntfy attachments, with their envelope in the `X-Message`
/// header. ntfy only ever sees ciphertext and the topic name.
///
/// Reliability, because the relay forgets (messages after 12 hours, photos after 3):
/// - every text, heart and photo goes through an **outbox**: it's kept until the other Mac
///   sends back an **ack**, published again while unconfirmed (photos every 2.5 h, the rest
///   every 6 h) for up to 3 days, and sent as soon as the network is back if it was offline;
/// - a photo that expired before it could be fetched is **asked for again**;
/// - duplicates are ignored by id, and acked again so the sender stops;
/// - the live stream reconnects after sleep, after a network change, and when it goes silent.
@MainActor @Observable
final class Messenger {
    /// Why sending failed.
    enum SendError: LocalizedError {
        case notPaired
        case empty
        case tooLong
        case unreadableImage
        case photoTooLarge
        case fileTooLarge
        case rateLimited
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .notPaired: "Pair with your person first."
            case .empty: "There’s nothing to send."
            case .tooLong: "That message is too long. Try splitting it in two."
            case .unreadableImage: "That file doesn’t look like a photo."
            case .photoTooLarge: "That photo is too big to send, even after shrinking it."
            case .fileTooLarge: "Files can be up to 2 MB. Try a smaller one, or zip it."
            case .rateLimited: "Too many messages today. The relay will let you send again soon."
            case .server(let code): "The relay answered with error \(code). Trying again soon."
            }
        }
    }

    /// What travels inside the ciphertext.
    struct Envelope: Codable, Sendable {
        var v = 1
        var id: String
        var from: String
        var name: String?
        var kind: Message.Kind
        var ts: Double
        var text: String?
        var lat: Double?
        var lon: Double?
        /// For reactions, acks and resend requests: the id of the message concerned.
        var target: String?
        /// Voice messages: length in seconds.
        var dur: Double?
        /// Presence: "online", "away" or "offline", and today's totals ("YYYY-MM-DD").
        var state: String?
        var keys: Int?
        var focus: Int?
        var day: String?
    }

    /// The other Mac's last "I'm here".
    struct Presence: Codable, Sendable, Equatable {
        var state: String
        var at: Date
        var keys: Int?
        var focusSeconds: Int?
        var day: String?
    }

    /// The partner's last shared approximate location.
    struct SharedLocation: Codable, Sendable, Equatable {
        var lat: Double
        var lon: Double
        var date: Date
    }

    /// Something of mine waiting for the other Mac to confirm it.
    struct Outgoing: Codable, Sendable {
        var envelope: Envelope
        /// For attachments that aren't chat messages (personal content): where the data is kept.
        var path: String?
        /// Last time it reached the relay (nil = never, e.g. offline).
        var publishedAt: Date?
        var attempts = 0
    }

    // MARK: Public state

    /// Chat history, oldest first, at most ``historyLimit`` entries.
    private(set) var messages: [Message] = []
    /// The other person's display name, learned from their envelopes.
    private(set) var partnerName: String?
    /// When the other Mac last sent anything (including acks and location updates).
    private(set) var partnerLastSeen: Date?
    /// True while the live stream from ntfy is open.
    private(set) var isConnected = false
    /// The most recent error from a background send or receive, for display.
    private(set) var lastError: String?
    /// The active pairing, or nil when unpaired.
    private(set) var pairing: Pairing?
    /// How many of my messages are still waiting to be confirmed.
    var waitingCount: Int { outbox.count }

    /// Called on the main actor for every new incoming text, photo or ping
    /// (and again when a photo that had expired finally arrives).
    @ObservationIgnored var onReceive: (Message) -> Void = { _ in }
    /// Called when the other Mac says hello after pairing (with their name, if known).
    @ObservationIgnored var onHello: (String?) -> Void = { _ in }
    /// Called with the decrypted JSON your person wrote for you.
    @ObservationIgnored var onPersonal: (Data) -> Void = { _ in }
    /// When your personal content was last confirmed by the other Mac.
    private(set) var personalDeliveredAt: Date?
    /// Their last presence signal.
    private(set) var partnerPresence: Presence?
    /// Their profile photo, if they set one (a JPEG kept in Application Support).
    private(set) var partnerAvatarPath: String?
    /// Your own profile photo.
    private(set) var myAvatarPath: String?

    /// Online = their Mac said so in the last 12 minutes (it says it every 10 while in use).
    var partnerOnline: Bool {
        guard let p = partnerPresence else { return false }
        return p.state == "online" && Date().timeIntervalSince(p.at) < 12 * 60
    }

    /// Their keys today, if their last signal is from today.
    var partnerKeysToday: Int? {
        guard let p = partnerPresence, p.day == PersonalContent.key(.now) else { return nil }
        return p.keys
    }

    /// Their focus time today (seconds), if their last signal is from today.
    var partnerFocusToday: Int? {
        guard let p = partnerPresence, p.day == PersonalContent.key(.now) else { return nil }
        return p.focusSeconds
    }

    /// Personal content is waiting to be delivered.
    var personalPending: Bool { outbox.contains { $0.envelope.kind == .personal } }

    /// Whether a pairing exists.
    var isPaired: Bool { pairing != nil }

    /// Incoming messages not yet seen.
    var unreadCount: Int { messages.reduce(0) { $0 + (!$1.fromMe && $1.readAt == nil && $1.kind != .hello ? 1 : 0) } }

    /// The partner's last shared location, rounded to about 1 km.
    var partnerLocation: (lat: Double, lon: Double, date: Date)? {
        partnerSharedLocation.map { ($0.lat, $0.lon, $0.date) }
    }

    private(set) var partnerSharedLocation: SharedLocation?

    // MARK: Configuration

    nonisolated static let historyLimit = 200
    nonisolated static let locationInterval: TimeInterval = 30 * 60
    /// ntfy.sh turns message bodies over 4096 bytes into attachments, so stay under it.
    nonisolated static let maxBodyBytes = 4000
    /// ntfy.sh's anonymous per-attachment limit is 2 MiB; leave room for the cipher overhead.
    nonisolated static let maxPhotoBytes = 2_000_000
    /// Unconfirmed photos are uploaded again before the relay's 3-hour attachment expiry.
    nonisolated static let photoRetry: TimeInterval = 2.5 * 3600
    /// Unconfirmed texts and hearts are published again well within the relay's 12-hour memory.
    nonisolated static let messageRetry: TimeInterval = 6 * 3600
    /// After this, an unconfirmed message stops being retried.
    nonisolated static let giveUpAfter: TimeInterval = 3 * 24 * 3600
    /// The relay sends a keepalive every ~45 s; silence longer than this means a dead stream.
    nonisolated static let silenceLimit: TimeInterval = 110

    /// The relay. Overridable for tests.
    @ObservationIgnored var server = URL(string: "https://ntfy.sh")!
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let storeURL: URL
    @ObservationIgnored private let picturesURL: URL
    @ObservationIgnored private let downloadsURL: URL
    @ObservationIgnored private let keptURL: URL       // my sent files and both sides' voice messages
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var housekeeping: Task<Void, Never>?
    @ObservationIgnored private var lastEventID: String?
    @ObservationIgnored private var lastLocationSentAt: Date?
    @ObservationIgnored private var locationSendInFlight = false
    @ObservationIgnored private var outbox: [Outgoing] = []
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var saidHelloTo: String?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var wasOnline: Bool?

    /// - Parameters:
    ///   - pairing: Defaults to the pairing in the Keychain.
    ///   - storeDirectory: Where `messages.json` lives. Defaults to ~/Library/Application Support/Bassotto.
    ///   - picturesDirectory: Where received photos are saved. Defaults to ~/Pictures/Bassotto.
    init(pairing: Pairing? = Pairing.current, storeDirectory: URL? = nil, picturesDirectory: URL? = nil) {
        let fm = FileManager.default
        let support = storeDirectory ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bassotto", isDirectory: true)
        storeURL = support.appendingPathComponent("messages.json")
        picturesURL = picturesDirectory ?? fm.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bassotto", isDirectory: true)
        downloadsURL = picturesDirectory.map { $0.deletingLastPathComponent().appendingPathComponent("Downloads") }
            ?? fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("Bassotto", isDirectory: true)
        keptURL = support.appendingPathComponent("Attachments", isDirectory: true)
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 7 * 24 * 3600     // the live stream stays open for days
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = ["User-Agent": "Bassotto"]
        session = URLSession(configuration: config)
        self.pairing = pairing
        load()
    }

    // MARK: Lifecycle

    /// Opens the live stream, starts the outbox and the watchdogs, if paired. Safe to call twice.
    func start() {
        guard pairing != nil else { return }
        if streamTask == nil {
            lastActivity = Date()
            streamTask = Task { [weak self] in await self?.streamLoop() }
        }
        if housekeeping == nil {
            housekeeping = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    await self?.tick()
                }
            }
        }
        watchSystem()
        Task { await flushOutbox() }
    }

    /// Closes the live stream and stops retrying.
    func stop() {
        streamTask?.cancel()
        streamTask = nil
        housekeeping?.cancel()
        housekeeping = nil
        isConnected = false
    }

    /// Drops the current stream and opens a fresh one (after sleep, a network change, silence).
    func reconnect() {
        guard pairing != nil else { return }
        streamTask?.cancel()
        streamTask = nil
        isConnected = false
        lastActivity = Date()
        streamTask = Task { [weak self] in await self?.streamLoop() }
        Task { await flushOutbox() }
    }

    /// Re-reads the Keychain after pairing on this Mac, says hello, and starts listening.
    func pairingChanged() {
        stop()
        let previousTopic = pairing?.topic
        pairing = Pairing.current
        if pairing?.topic != previousTopic {
            lastEventID = nil
            partnerName = nil
            partnerLastSeen = nil
            partnerSharedLocation = nil
            lastLocationSentAt = nil
            outbox = []
            saidHelloTo = nil
            save()
        }
        start()
        if pairing != nil { sayHello(reply: false) }
    }

    /// Forgets the pairing key. The local history stays.
    func unpair() {
        Pairing.unpair()
        pairingChanged()
    }

    /// Called whenever everything has been read (the dog drops the heart and the polaroid).
    @ObservationIgnored var onAllRead: () -> Void = {}

    /// Marks every incoming message as read.
    func markAllRead() {
        defer { onAllRead() }
        let now = Date()
        var changed = false
        for i in messages.indices where !messages[i].fromMe && messages[i].readAt == nil {
            messages[i].readAt = now
            changed = true
        }
        if changed { save() }
    }

    // MARK: Sending

    /// Sends a text message. It shows up right away; if the Mac is offline it goes out later by itself.
    func send(text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SendError.empty }
        let envelope = try makeEnvelope(kind: .text, text: trimmed)
        guard try sealedBody(envelope).utf8.count <= Self.maxBodyBytes else { throw SendError.tooLong }
        append(Message(id: envelope.id, fromMe: true, kind: .text, text: trimmed,
                       date: Date(timeIntervalSince1970: envelope.ts), readAt: Date(), pending: true))
        enqueue(envelope)
    }

    /// Shrinks a photo to at most 1600 px (JPEG, metadata and GPS stripped), keeps a copy here,
    /// and sends it encrypted as an ntfy attachment (later, if offline).
    func send(photo url: URL) async throws {
        guard pairing != nil else { throw SendError.notPaired }
        let jpeg = try await Task.detached(priority: .userInitiated) { try Messenger.preparedJPEG(from: url) }.value
        let envelope = try makeEnvelope(kind: .photo)
        let path = try savePhoto(jpeg, id: envelope.id, date: Date(timeIntervalSince1970: envelope.ts))
        append(Message(id: envelope.id, fromMe: true, kind: .photo, photoPath: path,
                       date: Date(timeIntervalSince1970: envelope.ts), readAt: Date(), pending: true))
        enqueue(envelope)
    }

    /// Sends any file: images go as photos, anything else as a file (up to 2 MB).
    func send(file url: URL) async throws {
        guard pairing != nil else { throw SendError.notPaired }
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
           (try? await send(photo: url)) != nil { return }
        let data = try Data(contentsOf: url)
        guard data.count <= Self.maxPhotoBytes else { throw SendError.fileTooLarge }
        let envelope = try makeEnvelope(kind: .file, text: url.lastPathComponent)
        let kept = try keep(data, id: envelope.id, name: url.lastPathComponent)
        append(Message(id: envelope.id, fromMe: true, kind: .file, date: Date(timeIntervalSince1970: envelope.ts),
                       readAt: Date(), pending: true, filePath: kept, fileName: url.lastPathComponent))
        enqueue(envelope)
    }

    /// Sends a recorded voice message (an .m4a file).
    func send(voice url: URL, duration: Double) async throws {
        guard pairing != nil else { throw SendError.notPaired }
        let data = try Data(contentsOf: url)
        guard data.count <= Self.maxPhotoBytes else { throw SendError.fileTooLarge }
        var envelope = try makeEnvelope(kind: .voice)
        envelope.dur = duration
        let kept = try keep(data, id: envelope.id, name: "voice.m4a")
        append(Message(id: envelope.id, fromMe: true, kind: .voice, date: Date(timeIntervalSince1970: envelope.ts),
                       readAt: Date(), pending: true, filePath: kept, fileName: "Voice message", duration: duration))
        enqueue(envelope)
    }

    /// Sends what you wrote for your person (encrypted JSON). Replaces any earlier unsent version.
    func sendPersonal(_ json: Data) throws {
        guard pairing != nil else { throw SendError.notPaired }
        guard json.count <= Self.maxPhotoBytes else { throw SendError.fileTooLarge }
        let envelope = try makeEnvelope(kind: .personal)
        let kept = try keep(json, id: envelope.id, name: "personal.json")
        outbox.removeAll { $0.envelope.kind == .personal }
        outbox.append(Outgoing(envelope: envelope, path: kept))
        save()
        Task { await flushOutbox() }
    }

    @ObservationIgnored private var lastPresence: (state: String, at: Date, keys: Int)?

    /// Tells the other Mac you're here (best effort, not stored, never shown in the chat).
    /// Sent when the state changes, and every 10 minutes while online.
    func sendPresence(state: String, keys: Int, focusSeconds: Int, force: Bool = false) {
        guard pairing != nil else { return }
        if !force, let last = lastPresence, last.state == state,
           state != "online" || Date().timeIntervalSince(last.at) < 10 * 60 { return }
        guard var envelope = try? makeEnvelope(kind: .presence) else { return }
        envelope.state = state
        envelope.keys = keys
        envelope.focus = focusSeconds
        envelope.day = PersonalContent.key(.now)
        lastPresence = (state, .now, keys)
        Task { try? await publish(envelope) }
    }

    /// Sets your profile photo (resized to 256 px) and sends it to your person.
    /// Sets your profile photo from a ready JPEG (already cropped) and sends it.
    func setAvatar(jpeg: Data) throws {
        let path = keptURL.appendingPathComponent("avatar-me.jpg")
        try FileManager.default.createDirectory(at: keptURL, withIntermediateDirectories: true)
        try jpeg.write(to: path, options: .atomic)
        myAvatarPath = nil            // nudge views to reload the image
        myAvatarPath = path.path
        save()
        sendAvatar()
    }

    func setAvatar(from url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 256,
              ] as CFDictionary) else { throw SendError.unreadableImage }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw SendError.unreadableImage }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw SendError.unreadableImage }
        let path = keptURL.appendingPathComponent("avatar-me.jpg")
        try FileManager.default.createDirectory(at: keptURL, withIntermediateDirectories: true)
        try (out as Data).write(to: path, options: .atomic)
        myAvatarPath = path.path
        save()
        sendAvatar()
    }

    func removeAvatar() {
        if let myAvatarPath { try? FileManager.default.removeItem(atPath: myAvatarPath) }
        myAvatarPath = nil
        save()
    }

    /// Sends your photo (again), e.g. after pairing.
    func sendAvatar() {
        guard pairing != nil, let path = myAvatarPath, FileManager.default.fileExists(atPath: path),
              let envelope = try? makeEnvelope(kind: .avatar) else { return }
        outbox.removeAll { $0.envelope.kind == .avatar }
        outbox.append(Outgoing(envelope: envelope, path: path))
        save()
        Task { await flushOutbox() }
    }

    /// Sends a "thinking of you" heart.
    func sendPing() {
        guard let envelope = try? makeEnvelope(kind: .ping) else { lastError = SendError.notPaired.errorDescription; return }
        append(Message(id: envelope.id, fromMe: true, kind: .ping, date: Date(timeIntervalSince1970: envelope.ts),
                       readAt: Date(), pending: true))
        enqueue(envelope)
    }

    /// Reacts to one of the partner's messages with an emoji (best effort).
    func react(_ emoji: String, to message: Message) {
        if let i = messages.firstIndex(where: { $0.id == message.id }) { messages[i].reaction = emoji; save() }
        control(.reaction, text: emoji, target: message.id)
    }

    /// Shares this Mac's location rounded to 2 decimals (about 1 km), at most every 30 minutes.
    func shareLocation(_ coordinate: CLLocationCoordinate2D) {
        guard pairing != nil, !locationSendInFlight, CLLocationCoordinate2DIsValid(coordinate) else { return }
        if let last = lastLocationSentAt, Date().timeIntervalSince(last) < Self.locationInterval { return }
        guard var envelope = try? makeEnvelope(kind: .location) else { return }
        envelope.lat = (coordinate.latitude * 100).rounded() / 100
        envelope.lon = (coordinate.longitude * 100).rounded() / 100
        locationSendInFlight = true
        Task {
            defer { locationSendInFlight = false }
            do {
                try await publish(envelope)
                lastLocationSentAt = Date()
                save()
            } catch {
                // Not worth a warning: the next update will try again.
            }
        }
    }

    /// Great-circle distance in kilometres between `mine` and the partner's last shared location.
    func distanceKm(from mine: CLLocationCoordinate2D) -> Double? {
        guard let other = partnerSharedLocation else { return nil }
        let a = CLLocation(latitude: mine.latitude, longitude: mine.longitude)
        let b = CLLocation(latitude: other.lat, longitude: other.lon)
        return a.distance(from: b) / 1000
    }

    private func makeEnvelope(kind: Message.Kind, text: String? = nil, target: String? = nil) throws -> Envelope {
        guard let pairing else { throw SendError.notPaired }
        return Envelope(id: UUID().uuidString.lowercased(), from: pairing.deviceID, name: Pairing.displayName,
                        kind: kind, ts: Date().timeIntervalSince1970, text: text, target: target)
    }

    /// Fire-and-forget control envelopes (acks, resend requests, hello, reactions).
    private func control(_ kind: Message.Kind, text: String? = nil, target: String? = nil) {
        guard let envelope = try? makeEnvelope(kind: kind, text: text, target: target) else { return }
        Task { try? await publish(envelope) }
    }

    func sayHello(reply: Bool) {
        saidHelloTo = pairing?.topic
        save()
        control(.hello, text: reply ? "back" : "hi")
    }

    // MARK: Outbox

    private func enqueue(_ envelope: Envelope) {
        outbox.append(Outgoing(envelope: envelope))
        save()
        Task { await flushOutbox() }
    }

    /// Publishes whatever is due: never published, or unconfirmed for too long.
    /// Stops at the first network failure (it'll try again on the next tick or reconnect).
    func flushOutbox() async {
        guard !flushing, pairing != nil else { return }
        flushing = true
        defer { flushing = false }
        let now = Date()
        // Give up on very old ones.
        let expired = outbox.filter { now.timeIntervalSince1970 - $0.envelope.ts > Self.giveUpAfter }
        if !expired.isEmpty {
            outbox.removeAll { now.timeIntervalSince1970 - $0.envelope.ts > Self.giveUpAfter }
            for out in expired { updateMessage(out.envelope.id) { $0.pending = false } }
            save()
        }
        for out in outbox {
            let retry = [.photo, .file, .voice, .personal, .avatar].contains(out.envelope.kind) ? Self.photoRetry : Self.messageRetry
            guard out.publishedAt.map({ now.timeIntervalSince($0) >= retry }) ?? true else { continue }
            do {
                if [.photo, .file, .voice, .personal, .avatar].contains(out.envelope.kind) {
                    let mine = messages.first(where: { $0.id == out.envelope.id })
                    guard let path = out.path ?? mine?.photoPath ?? mine?.filePath,
                          let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                        outbox.removeAll { $0.envelope.id == out.envelope.id }
                        continue
                    }
                    try await uploadPhoto(data, envelope: out.envelope)
                } else {
                    try await publish(out.envelope)
                }
                if let i = outbox.firstIndex(where: { $0.envelope.id == out.envelope.id }) {
                    outbox[i].publishedAt = Date()
                    outbox[i].attempts += 1
                }
                updateMessage(out.envelope.id) { $0.pending = false }
                if lastError != nil { lastError = nil }
                save()
            } catch SendError.rateLimited {
                lastError = SendError.rateLimited.errorDescription
                return
            } catch SendError.server(let code) where (400..<500).contains(code) && code != 408 {
                // The relay refuses this one for good (e.g. too large): stop retrying it.
                outbox.removeAll { $0.envelope.id == out.envelope.id }
                updateMessage(out.envelope.id) { $0.pending = false }
                lastError = SendError.server(code).errorDescription
                save()
            } catch {
                return      // offline or the relay is down: try again later
            }
        }
    }

    private func tick() async {
        // A stream that has said nothing (not even a keepalive) for too long is dead.
        if streamTask != nil, Date().timeIntervalSince(lastActivity) > Self.silenceLimit { reconnect() }
        await flushOutbox()
    }

    /// Reconnects right after the Mac wakes up or the network comes back.
    private func watchSystem() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.reconnect() }
            }
        }
        if pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let online = path.status == .satisfied
                Task { @MainActor in self?.networkChanged(online: online) }
            }
            monitor.start(queue: DispatchQueue(label: "bassotto.network"))
            pathMonitor = monitor
        }
    }

    private func networkChanged(online: Bool) {
        defer { wasOnline = online }
        if online, wasOnline == false { reconnect() }
    }

    // MARK: Relay

    private func sealedBody(_ envelope: Envelope) throws -> String {
        guard let pairing else { throw SendError.notPaired }
        return try pairing.seal(JSONEncoder().encode(envelope)).base64EncodedString()
    }

    private func publish(_ envelope: Envelope) async throws {
        guard let pairing else { throw SendError.notPaired }
        let body = try sealedBody(envelope)
        guard body.utf8.count <= Self.maxBodyBytes else { throw SendError.tooLong }
        var request = URLRequest(url: server.appendingPathComponent(pairing.topic))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("no", forHTTPHeaderField: "X-Firebase")
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.upload(for: request, from: Data(body.utf8))
        try Self.check(response)
    }

    private func uploadPhoto(_ jpeg: Data, envelope: Envelope) async throws {
        guard let pairing else { throw SendError.notPaired }
        let blob = try pairing.seal(jpeg)
        guard blob.count <= Self.maxPhotoBytes + 64 else { throw SendError.photoTooLarge }
        var request = URLRequest(url: server.appendingPathComponent(pairing.topic))
        request.httpMethod = "PUT"
        request.timeoutInterval = 90
        request.setValue("\(UUID().uuidString.lowercased()).bin", forHTTPHeaderField: "Filename")
        request.setValue(try sealedBody(envelope), forHTTPHeaderField: "X-Message")
        request.setValue("no", forHTTPHeaderField: "X-Firebase")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.upload(for: request, from: blob)
        try Self.check(response)
    }

    private static func check(_ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 429 { throw SendError.rateLimited }
        guard (200..<300).contains(code) else { throw SendError.server(code) }
    }

    // MARK: Receiving

    private struct NtfyEvent: Decodable {
        struct Attachment: Decodable {
            var url: String
            var size: Int?
        }

        var id: String
        var event: String
        var message: String?
        var attachment: Attachment?
    }

    private func streamLoop() async {
        var backoff: Double = 1
        while !Task.isCancelled, let pairing {
            let opened = Date()
            do {
                var components = URLComponents(url: server.appendingPathComponent("\(pairing.topic)/json"), resolvingAgainstBaseURL: false)!
                components.queryItems = [URLQueryItem(name: "since", value: lastEventID ?? "12h")]
                var request = URLRequest(url: components.url!)
                request.timeoutInterval = Self.silenceLimit
                let (bytes, response) = try await session.bytes(for: request)
                try Self.check(response)
                isConnected = true
                lastActivity = Date()
                Task { await flushOutbox() }
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    lastActivity = Date()
                    await handle(line: line, pairing: pairing)
                }
            } catch {
                if Task.isCancelled { break }
            }
            if Task.isCancelled { break }
            isConnected = false
            if Date().timeIntervalSince(opened) > 30 { backoff = 1 }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(backoff * 2, 60)
        }
    }

    private func handle(line: String, pairing: Pairing) async {
        guard let event = try? JSONDecoder().decode(NtfyEvent.self, from: Data(line.utf8)),
              event.event == "message" else { return }
        defer {
            lastEventID = event.id
            save()
        }
        guard let body = event.message, let sealed = Data(base64Encoded: body),
              let plain = try? pairing.open(sealed),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: plain),
              envelope.from != pairing.deviceID else { return }

        let sent = Date(timeIntervalSince1970: envelope.ts)
        if let name = envelope.name, !name.isEmpty { partnerName = name }
        if partnerLastSeen.map({ sent > $0 }) ?? true { partnerLastSeen = sent }

        switch envelope.kind {
        case .location:
            guard let lat = envelope.lat, let lon = envelope.lon else { return }
            if partnerSharedLocation.map({ sent >= $0.date }) ?? true {
                partnerSharedLocation = SharedLocation(lat: lat, lon: lon, date: sent)
            }
        case .reaction:
            if let target = envelope.target { updateMessage(target) { $0.reaction = envelope.text } }
        case .ack:
            guard let target = envelope.target else { return }
            if outbox.contains(where: { $0.envelope.id == target && $0.envelope.kind == .personal }) { personalDeliveredAt = sent }
            outbox.removeAll { $0.envelope.id == target }
            updateMessage(target) { $0.pending = false; if $0.deliveredAt == nil { $0.deliveredAt = sent } }
        case .resend:
            guard let target = envelope.target else { return }
            if let i = outbox.firstIndex(where: { $0.envelope.id == target }) {
                outbox[i].publishedAt = nil
            } else if let mine = messages.first(where: { $0.id == target && $0.fromMe && $0.isAttachment }) {
                outbox.append(Outgoing(envelope: Envelope(id: mine.id, from: pairing.deviceID, name: Pairing.displayName,
                                                          kind: mine.kind, ts: mine.date.timeIntervalSince1970,
                                                          text: mine.kind == .file ? mine.fileName : nil, dur: mine.duration)))
            }
            Task { await flushOutbox() }
        case .hello:
            onHello(envelope.name)
            if envelope.text == "hi" || saidHelloTo != pairing.topic { sayHello(reply: true) }
        case .text, .ping:
            if !messages.contains(where: { $0.id == envelope.id }) {
                let message = Message(id: envelope.id, fromMe: false, kind: envelope.kind, text: envelope.text, date: sent)
                append(message)
                onReceive(message)
            }
            control(.ack, target: envelope.id)        // also for duplicates, so the sender stops
        case .presence:
            if let state = envelope.state {
                partnerPresence = Presence(state: state, at: sent, keys: envelope.keys,
                                           focusSeconds: envelope.focus, day: envelope.day)
                save()
            }
        case .avatar:
            if let link = event.attachment.flatMap({ URL(string: $0.url) }),
               let (data, response) = try? await session.data(from: link),
               (try? Self.check(response)) != nil,
               let jpeg = try? pairing.open(data) {
                let path = keptURL.appendingPathComponent("avatar-partner.jpg")
                try? FileManager.default.createDirectory(at: keptURL, withIntermediateDirectories: true)
                if (try? jpeg.write(to: path, options: .atomic)) != nil {
                    partnerAvatarPath = nil          // nudge views to reload the image
                    partnerAvatarPath = path.path
                    save()
                }
                control(.ack, target: envelope.id)
            } else {
                control(.resend, target: envelope.id)
            }
        case .personal:
            if let link = event.attachment.flatMap({ URL(string: $0.url) }),
               let (data, response) = try? await session.data(from: link),
               (try? Self.check(response)) != nil,
               let json = try? pairing.open(data) {
                onPersonal(json)
                control(.ack, target: envelope.id)
            } else {
                control(.resend, target: envelope.id)
            }
        case .photo, .file, .voice:
            if let existing = messages.first(where: { $0.id == envelope.id }), existing.hasContent {
                control(.ack, target: envelope.id)
                return
            }
            var savedPath: String?
            if let link = event.attachment.flatMap({ URL(string: $0.url) }) {
                if let (data, response) = try? await session.data(from: link),
                   (try? Self.check(response)) != nil,
                   let plain = try? pairing.open(data) {
                    switch envelope.kind {
                    case .photo: savedPath = try? savePhoto(plain, id: envelope.id, date: sent)
                    case .file: savedPath = try? saveDownload(plain, name: envelope.text ?? "File")
                    default: savedPath = try? keep(plain, id: envelope.id, name: "voice.m4a")
                    }
                }
            }
            if let savedPath {
                let isPhoto = envelope.kind == .photo
                let name = envelope.kind == .file ? (envelope.text ?? "File") : envelope.kind == .voice ? "Voice message" : nil
                if messages.contains(where: { $0.id == envelope.id }) {
                    updateMessage(envelope.id) {
                        if isPhoto { $0.photoPath = savedPath } else { $0.filePath = savedPath }
                        $0.text = nil; $0.readAt = nil
                    }
                } else {
                    append(Message(id: envelope.id, fromMe: false, kind: envelope.kind,
                                   photoPath: isPhoto ? savedPath : nil, date: sent,
                                   filePath: isPhoto ? nil : savedPath, fileName: name, duration: envelope.dur))
                }
                if let message = messages.first(where: { $0.id == envelope.id }) { onReceive(message) }
                control(.ack, target: envelope.id)
            } else {
                // Expired on the relay (her Mac was asleep too long): ask for it again.
                if !messages.contains(where: { $0.id == envelope.id }) {
                    let what = envelope.kind == .photo ? "A photo" : envelope.kind == .voice ? "A voice message" : "A file"
                    append(Message(id: envelope.id, fromMe: false, kind: envelope.kind,
                                   text: "\(what) is on its way…", date: sent, duration: envelope.dur))
                }
                control(.resend, target: envelope.id)
            }
        }
    }

    // MARK: Photos

    /// Downscales and re-encodes an image file as JPEG, shrinking further until it fits the relay.
    nonisolated static func preparedJPEG(from url: URL) throws -> Data {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw SendError.unreadableImage
        }
        let width = (props[kCGImagePropertyPixelWidth] as? Int) ?? 1600
        let height = (props[kCGImagePropertyPixelHeight] as? Int) ?? 1600
        let longest = max(width, height)
        for (maxPixels, quality) in [(1600, 0.8), (1600, 0.6), (1200, 0.6), (1000, 0.5)] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maxPixels, longest),
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw SendError.unreadableImage
            }
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw SendError.unreadableImage
            }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw SendError.unreadableImage }
            if out.length <= maxPhotoBytes { return out as Data }
        }
        throw SendError.photoTooLarge
    }

    private func savePhoto(_ jpeg: Data, id: String, date: Date) throws -> String {
        try FileManager.default.createDirectory(at: picturesURL, withIntermediateDirectories: true)
        let stamp = date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
            .dateSeparator(.dash).timeSeparator(.omitted).dateTimeSeparator(.space))
        let file = picturesURL.appendingPathComponent("\(stamp) \(id.prefix(6)).jpg")
        try jpeg.write(to: file, options: .atomic)
        return file.path
    }

    /// Keeps a copy of an attachment in Application Support (to resend it, or to play it).
    private func keep(_ data: Data, id: String, name: String) throws -> String {
        try FileManager.default.createDirectory(at: keptURL, withIntermediateDirectories: true)
        let file = keptURL.appendingPathComponent("\(id.prefix(8))-\(Self.safeName(name))")
        try data.write(to: file, options: .atomic)
        return file.path
    }

    /// Saves a received file in ~/Downloads/Bassotto, without overwriting anything.
    private func saveDownload(_ data: Data, name: String) throws -> String {
        try FileManager.default.createDirectory(at: downloadsURL, withIntermediateDirectories: true)
        let clean = Self.safeName(name)
        let base = (clean as NSString).deletingPathExtension, ext = (clean as NSString).pathExtension
        var file = downloadsURL.appendingPathComponent(clean)
        var n = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = downloadsURL.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        try data.write(to: file, options: .atomic)
        return file.path
    }

    nonisolated static func safeName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned.hasPrefix(".") ? "File" + cleaned : String(cleaned.prefix(120))
    }

    // MARK: Persistence

    private struct Stored: Codable {
        var messages: [Message]
        var lastEventID: String?
        var partnerName: String?
        var partnerLastSeen: Date?
        var partnerLocation: SharedLocation?
        var lastLocationSentAt: Date?
        var outbox: [Outgoing]?
        var saidHelloTo: String?
        var personalDeliveredAt: Date?
        var partnerPresence: Presence?
        var partnerAvatarPath: String?
        var myAvatarPath: String?
    }

    private func updateMessage(_ id: String, _ change: (inout Message) -> Void) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[i])
        save()
    }

    private func append(_ message: Message) {
        messages.append(message)
        messages.sort { $0.date < $1.date }
        if messages.count > Self.historyLimit { messages.removeFirst(messages.count - Self.historyLimit) }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        messages = stored.messages
        lastEventID = stored.lastEventID
        partnerName = stored.partnerName
        partnerLastSeen = stored.partnerLastSeen
        partnerSharedLocation = stored.partnerLocation
        lastLocationSentAt = stored.lastLocationSentAt
        outbox = stored.outbox ?? []
        saidHelloTo = stored.saidHelloTo
        personalDeliveredAt = stored.personalDeliveredAt
        partnerPresence = stored.partnerPresence
        partnerAvatarPath = stored.partnerAvatarPath
        myAvatarPath = stored.myAvatarPath
    }

    private func save() {
        let stored = Stored(messages: messages, lastEventID: lastEventID, partnerName: partnerName,
                            partnerLastSeen: partnerLastSeen, partnerLocation: partnerSharedLocation,
                            lastLocationSentAt: lastLocationSentAt, outbox: outbox, saidHelloTo: saidHelloTo,
                            personalDeliveredAt: personalDeliveredAt, partnerPresence: partnerPresence,
                            partnerAvatarPath: partnerAvatarPath, myAvatarPath: myAvatarPath)
        do {
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stored).write(to: storeURL, options: .atomic)
        } catch {
            lastError = error.localizedDescription
        }
    }
}
