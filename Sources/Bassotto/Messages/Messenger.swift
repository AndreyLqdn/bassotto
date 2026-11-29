import CoreLocation
import CryptoKit
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// One line in the chat history, stored locally only.
struct Message: Codable, Identifiable, Sendable, Equatable {
    /// What a message (or an envelope on the wire) carries.
    enum Kind: String, Codable, Sendable {
        case text, photo, location, ping, reaction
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

    /// ``photoPath`` as a file URL.
    var photoURL: URL? { photoPath.map { URL(fileURLWithPath: $0) } }
}

/// Talks to the other Mac through the public ntfy.sh server, used as a dumb relay.
///
/// Every message is a small JSON envelope encrypted with ChaChaPoly under the shared
/// pairing key and published as base64 text on the pair's secret topic. Photos are
/// encrypted blobs uploaded as ntfy attachments, with their envelope in the `X-Message`
/// header; the receiver downloads and decrypts them right away because ntfy deletes
/// attachments after 3 hours. ntfy only ever sees ciphertext and the topic name.
/// The history (last 200 messages) is kept on this Mac only.
@MainActor @Observable
final class Messenger {
    /// Why sending failed.
    enum SendError: LocalizedError {
        case notPaired
        case empty
        case tooLong
        case unreadableImage
        case photoTooLarge
        case rateLimited
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .notPaired: "Pair with your person first."
            case .empty: "There’s nothing to send."
            case .tooLong: "That message is too long. Try splitting it in two."
            case .unreadableImage: "That file doesn’t look like a photo."
            case .photoTooLarge: "That photo is too big to send, even after shrinking it."
            case .rateLimited: "Too many messages today. The relay will let you send again soon."
            case .server(let code): "The relay answered with error \(code). Try again in a moment."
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
        /// For reactions: the id of the message being reacted to.
        var target: String?
    }

    /// The partner's last shared approximate location.
    struct SharedLocation: Codable, Sendable, Equatable {
        var lat: Double
        var lon: Double
        var date: Date
    }

    // MARK: Public state

    /// Chat history, oldest first, at most ``historyLimit`` entries.
    private(set) var messages: [Message] = []
    /// The other person's display name, learned from their last envelope.
    private(set) var partnerName: String?
    /// When the other Mac last sent anything (including a location update).
    private(set) var partnerLastSeen: Date?
    /// True while the live stream from ntfy is open.
    private(set) var isConnected = false
    /// The most recent error from a background send or receive, for display.
    private(set) var lastError: String?
    /// The active pairing, or nil when unpaired.
    private(set) var pairing: Pairing?

    /// Called on the main actor for every new incoming text, photo or ping.
    @ObservationIgnored var onReceive: (Message) -> Void = { _ in }

    /// Whether a pairing exists.
    var isPaired: Bool { pairing != nil }

    /// Incoming messages not yet seen.
    var unreadCount: Int { messages.reduce(0) { $0 + (!$1.fromMe && $1.readAt == nil ? 1 : 0) } }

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

    private let server = URL(string: "https://ntfy.sh")!
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let storeURL: URL
    @ObservationIgnored private let picturesURL: URL
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var lastEventID: String?
    @ObservationIgnored private var lastLocationSentAt: Date?
    @ObservationIgnored private var locationSendInFlight = false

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
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": "Bassotto"]
        session = URLSession(configuration: config)
        self.pairing = pairing
        load()
    }

    // MARK: Lifecycle

    /// Opens the live stream (and keeps reconnecting) if paired. Safe to call twice.
    func start() {
        guard pairing != nil, streamTask == nil else { return }
        streamTask = Task { [weak self] in await self?.streamLoop() }
    }

    /// Closes the live stream.
    func stop() {
        streamTask?.cancel()
        streamTask = nil
        isConnected = false
    }

    /// Re-reads the Keychain after pairing on this Mac, and starts listening.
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
            save()
        }
        start()
    }

    /// Forgets the pairing key. The local history stays.
    func unpair() {
        Pairing.unpair()
        pairingChanged()
    }

    /// Marks every incoming message as read.
    func markAllRead() {
        let now = Date()
        var changed = false
        for i in messages.indices where !messages[i].fromMe && messages[i].readAt == nil {
            messages[i].readAt = now
            changed = true
        }
        if changed { save() }
    }

    // MARK: Sending

    /// Sends a text message.
    func send(text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SendError.empty }
        let envelope = try makeEnvelope(kind: .text, text: trimmed)
        try await publish(envelope)
        append(Message(id: envelope.id, fromMe: true, kind: .text, text: trimmed, date: Date(timeIntervalSince1970: envelope.ts), readAt: Date()))
    }

    /// Shrinks a photo to at most 1600 px (JPEG, quality 0.8, metadata and GPS stripped),
    /// encrypts it and sends it as an ntfy attachment.
    func send(photo url: URL) async throws {
        guard let pairing else { throw SendError.notPaired }
        let jpeg = try await Task.detached(priority: .userInitiated) { try Messenger.preparedJPEG(from: url) }.value
        let blob = try pairing.seal(jpeg)
        guard blob.count <= Self.maxPhotoBytes + 64 else { throw SendError.photoTooLarge }
        let envelope = try makeEnvelope(kind: .photo)
        let header = try pairing.seal(JSONEncoder().encode(envelope)).base64EncodedString()

        var request = URLRequest(url: server.appendingPathComponent(pairing.topic))
        request.httpMethod = "PUT"
        request.setValue("\(UUID().uuidString.lowercased()).bin", forHTTPHeaderField: "Filename")
        request.setValue(header, forHTTPHeaderField: "X-Message")
        request.setValue("no", forHTTPHeaderField: "X-Firebase")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.upload(for: request, from: blob)
        try Self.check(response)

        let path = try savePhoto(jpeg, id: envelope.id, date: Date(timeIntervalSince1970: envelope.ts))
        append(Message(id: envelope.id, fromMe: true, kind: .photo, photoPath: path, date: Date(timeIntervalSince1970: envelope.ts), readAt: Date()))
    }

    /// Sends a "thinking of you" heart. Errors land in ``lastError``.
    func sendPing() {
        guard let envelope = try? makeEnvelope(kind: .ping) else { lastError = SendError.notPaired.errorDescription; return }
        append(Message(id: envelope.id, fromMe: true, kind: .ping, date: Date(timeIntervalSince1970: envelope.ts), readAt: Date()))
        Task {
            do { try await publish(envelope) } catch { lastError = error.localizedDescription }
        }
    }

    /// Reacts to one of the partner's messages with an emoji. Errors land in ``lastError``.
    func react(_ emoji: String, to message: Message) {
        guard let envelope = try? makeEnvelope(kind: .reaction, text: emoji, target: message.id) else { return }
        Task {
            do { try await publish(envelope) } catch { lastError = error.localizedDescription }
        }
    }

    /// Shares this Mac's location rounded to 2 decimals (about 1 km), at most every 30 minutes.
    func shareLocation(_ coordinate: CLLocationCoordinate2D) {
        guard pairing != nil, !locationSendInFlight, CLLocationCoordinate2DIsValid(coordinate) else { return }
        if let last = lastLocationSentAt, Date().timeIntervalSince(last) < Self.locationInterval { return }
        let lat = (coordinate.latitude * 100).rounded() / 100
        let lon = (coordinate.longitude * 100).rounded() / 100
        guard var envelope = try? makeEnvelope(kind: .location) else { return }
        envelope.lat = lat
        envelope.lon = lon
        locationSendInFlight = true
        Task {
            defer { locationSendInFlight = false }
            do {
                try await publish(envelope)
                lastLocationSentAt = Date()
                save()
            } catch {
                lastError = error.localizedDescription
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

    private func publish(_ envelope: Envelope) async throws {
        guard let pairing else { throw SendError.notPaired }
        let body = try pairing.seal(JSONEncoder().encode(envelope)).base64EncodedString()
        guard body.utf8.count <= Self.maxBodyBytes else { throw SendError.tooLong }
        var request = URLRequest(url: server.appendingPathComponent(pairing.topic))
        request.httpMethod = "POST"
        request.setValue("no", forHTTPHeaderField: "X-Firebase")
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.upload(for: request, from: Data(body.utf8))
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
                let (bytes, response) = try await session.bytes(from: components.url!)
                try Self.check(response)
                isConnected = true
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    await handle(line: line, pairing: pairing)
                }
            } catch {
                if Task.isCancelled { break }
            }
            isConnected = false
            if Date().timeIntervalSince(opened) > 30 { backoff = 1 }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(backoff * 2, 60)
        }
        isConnected = false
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
            if let target = envelope.target, let i = messages.firstIndex(where: { $0.id == target }) {
                messages[i].reaction = envelope.text
            }
        case .text, .ping:
            guard !messages.contains(where: { $0.id == envelope.id }) else { return }
            let message = Message(id: envelope.id, fromMe: false, kind: envelope.kind, text: envelope.text, date: sent)
            append(message)
            onReceive(message)
        case .photo:
            guard !messages.contains(where: { $0.id == envelope.id }) else { return }
            var message = Message(id: envelope.id, fromMe: false, kind: .photo, date: sent)
            if let link = event.attachment.flatMap({ URL(string: $0.url) }) {
                do {
                    let (data, response) = try await session.data(from: link)
                    try Self.check(response)
                    message.photoPath = try savePhoto(try pairing.open(data), id: envelope.id, date: sent)
                } catch {
                    message.text = "This photo expired before it arrived."
                }
            } else {
                message.text = "This photo expired before it arrived."
            }
            guard !messages.contains(where: { $0.id == envelope.id }) else { return }
            append(message)
            onReceive(message)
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

    // MARK: Persistence

    private struct Stored: Codable {
        var messages: [Message]
        var lastEventID: String?
        var partnerName: String?
        var partnerLastSeen: Date?
        var partnerLocation: SharedLocation?
        var lastLocationSentAt: Date?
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
    }

    private func save() {
        let stored = Stored(messages: messages, lastEventID: lastEventID, partnerName: partnerName,
                            partnerLastSeen: partnerLastSeen, partnerLocation: partnerSharedLocation,
                            lastLocationSentAt: lastLocationSentAt)
        do {
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stored).write(to: storeURL, options: .atomic)
        } catch {
            lastError = error.localizedDescription
        }
    }
}
