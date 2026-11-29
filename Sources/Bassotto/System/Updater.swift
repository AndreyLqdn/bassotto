import AppKit
import Foundation
import Observation
import Security

/// Keeps Bassotto up to date from the GitHub releases of ``Updater/repo``.
///
/// Flow: ``start()`` schedules ``check()`` shortly after launch and every 6 hours.
/// When a newer release is found, ``available`` is set and ``onAvailable`` fires
/// once for that version. ``install()`` downloads `Bassotto.zip`, unpacks it,
/// verifies the code signature (same Apple team as the running app, same bundle
/// identifier, expected version), swaps the bundle in place and relaunches.
///
/// Nothing is replaced unless every check passes. Development builds signed
/// ad-hoc (no Team ID) never install updates.
@MainActor @Observable
final class Updater {
    /// The GitHub repository releases are read from.
    static let repo = "AndreyLqdn/bassotto"

    /// A published release newer than the running app.
    struct Release: Sendable, Equatable {
        /// Version without the leading "v", e.g. "0.3.0".
        let version: String
        /// Release notes (Markdown, as written on GitHub).
        let notes: String
        /// Download URL of the `Bassotto.zip` asset.
        let zipURL: URL
        /// The release page on GitHub.
        let page: URL
    }

    /// Version of the running app (CFBundleShortVersionString).
    var currentVersion: String =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    /// The newer release, if one was found.
    private(set) var available: Release?
    /// True while talking to GitHub.
    private(set) var isChecking = false
    /// True from the start of the download until relaunch (or failure).
    private(set) var isInstalling = false
    /// Download progress 0...1 while downloading, nil otherwise.
    private(set) var progress: Double?
    /// When the last check finished successfully.
    private(set) var lastChecked: Date?
    /// A short, friendly description of the last problem, nil when all is well.
    private(set) var lastError: String?

    /// Called on the main actor the first time each new version is found.
    var onAvailable: (Release) -> Void = { _ in }

    private var loop: Task<Void, Never>?
    private var notifiedVersion: String?

    init() {}

    // MARK: - Scheduling

    /// Checks about 20 seconds after launch, then every 6 hours. Safe to call twice.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    /// Stops the periodic checks.
    func stop() {
        loop?.cancel()
        loop = nil
    }

    // MARK: - Checking

    /// Asks GitHub for the latest release and updates ``available``.
    /// A repository with no releases yet is not an error.
    func check() async {
        guard !isChecking, !isInstalling else { return }
        isChecking = true
        defer { isChecking = false }

        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Bassotto-Updater", forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200:
                let latest = try Self.parseRelease(data)
                if let latest, Self.compareVersions(latest.version, currentVersion) == .orderedDescending {
                    available = latest
                    if notifiedVersion != latest.version {
                        notifiedVersion = latest.version
                        onAvailable(latest)
                    }
                } else {
                    available = nil
                }
                lastError = nil
                lastChecked = Date()
            case 404:
                // No published release yet.
                available = nil
                lastError = nil
                lastChecked = Date()
            case 403, 429:
                lastError = "GitHub asked us to slow down. I'll try again later."
            default:
                lastError = "Couldn't check for updates right now (\(status))."
            }
        } catch is DecodingError {
            lastError = "The latest release looked odd, so I skipped it."
        } catch {
            lastError = "Couldn't reach GitHub. Are you online?"
        }
    }

    /// Parses a GitHub "release" JSON object. Returns nil for drafts, prereleases
    /// and releases without a `Bassotto.zip` asset.
    nonisolated static func parseRelease(_ data: Data) throws -> Release? {
        let raw = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard raw.draft != true, raw.prerelease != true,
              let page = URL(string: raw.html_url),
              let asset = raw.assets.first(where: { $0.name == "Bassotto.zip" }),
              let zip = URL(string: asset.browser_download_url), zip.scheme == "https"
        else { return nil }
        return Release(version: normalized(raw.tag_name), notes: raw.body ?? "", zipURL: zip, page: page)
    }

    /// Compares dotted versions numerically ("0.10.0" > "0.9.9"; "v0.3" == "0.3.0").
    /// Anything after a "-" or "+" (e.g. "-beta") is ignored.
    nonisolated static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        let pa = components(a), pb = components(b)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private nonisolated static func normalized(_ version: String) -> String {
        var v = version.trimmingCharacters(in: .whitespaces)
        if v.first == "v" || v.first == "V" { v.removeFirst() }
        return v
    }

    private nonisolated static func components(_ version: String) -> [Int] {
        let core = normalized(version).split(whereSeparator: { $0 == "-" || $0 == "+" }).first ?? ""
        return core.split(separator: ".").map { part in
            Int(part.prefix(while: \.isNumber)) ?? 0
        }
    }

    // MARK: - Installing

    /// Downloads, verifies and installs ``available``, then relaunches the app.
    /// On any failure nothing is replaced and ``lastError`` explains what happened.
    func install() async {
        guard let release = available, !isInstalling else { return }
        isInstalling = true
        progress = 0
        lastError = nil

        let appURL = Bundle.main.bundleURL
        let ourBundleID = Bundle.main.bundleIdentifier ?? "dev.bassotto.app"

        // 1. Our own Team ID. Ad-hoc dev builds have none and never update.
        guard let ourTeam = Self.runningTeamIdentifier() else {
            fail("This copy isn't signed by a developer team, so it can't update itself. Grab the new version from GitHub.")
            return
        }

        do {
            // 2. Scratch space on the same volume as the app, so the swap is atomic.
            let fm = FileManager.default
            let work = (try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: appURL, create: true))
                ?? fm.temporaryDirectory.appendingPathComponent("Bassotto-update-\(UUID().uuidString)")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let zipURL = work.appendingPathComponent("Bassotto.zip")
            let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)

            // 3. Download with progress.
            try await Self.download(release.zipURL, to: zipURL) { [weak self] fraction in
                Task { @MainActor in
                    if self?.isInstalling == true { self?.progress = fraction }
                }
            }
            progress = nil

            // 4. Unpack.
            try await Self.run("/usr/bin/ditto", ["-x", "-k", zipURL.path, unpacked.path])
            guard let newApp = Self.findApp(in: unpacked) else { throw UpdateError.noAppInArchive }

            // 5. Verify signature, team, identifier and version (off the main thread).
            try await Task.detached(priority: .userInitiated) {
                try Self.verifyBundle(at: newApp, expectedTeamID: ourTeam,
                                      expectedBundleID: ourBundleID, expectedVersion: release.version)
            }.value

            // 6. Make sure Gatekeeper's quarantine flag doesn't come along.
            Self.removeQuarantine(at: newApp)

            // 7. Swap the bundle in place, or hand it to the user.
            do {
                _ = try fm.replaceItemAt(appURL, withItemAt: newApp, backupItemName: nil,
                                         options: .usingNewMetadataOnly)
            } catch {
                revealForManualInstall(newApp)
                return
            }
            Self.removeQuarantine(at: appURL)
            relaunch(appURL)
        } catch let error as UpdateError {
            fail(error.message)
        } catch {
            fail("The update didn't download properly. Let's try again later.")
        }
    }

    private func fail(_ message: String) {
        lastError = message
        progress = nil
        isInstalling = false
    }

    /// Couldn't write over the running app (permissions, read-only volume, App
    /// Translocation): park the verified copy in Downloads and show it in Finder.
    private func revealForManualInstall(_ newApp: URL) {
        let fm = FileManager.default
        var target = newApp
        if let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            var candidate = downloads.appendingPathComponent("Bassotto.app")
            var n = 2
            while fm.fileExists(atPath: candidate.path) {
                candidate = downloads.appendingPathComponent("Bassotto \(n).app")
                n += 1
            }
            if (try? fm.moveItem(at: newApp, to: candidate)) != nil { target = candidate }
        }
        NSWorkspace.shared.activateFileViewerSelecting([target])
        fail("I couldn't replace myself here. Drag the new Bassotto into Applications, and choose Replace.")
    }

    /// Starts a detached shell that reopens the app a second after we quit.
    private func relaunch(_ appURL: URL) {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", appURL.path]
        do {
            try shell.run()
        } catch {
            fail("Updated! Please reopen Bassotto to meet the new version.")
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: - Code signing

    /// The Team ID the running app is signed with, or nil for ad-hoc builds.
    nonisolated static func runningTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        return teamIdentifier(of: staticCode)
    }

    /// The Team ID a bundle on disk is signed with, or nil if unsigned or ad-hoc.
    nonisolated static func teamIdentifier(ofBundleAt url: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        return teamIdentifier(of: staticCode)
    }

    private nonisolated static func teamIdentifier(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty
        else { return nil }
        return team
    }

    /// Throws unless the bundle at `url` has a valid, strict signature (all
    /// architectures, nested code included) from an Apple-issued certificate of
    /// `expectedTeamID`, the bundle identifier `expectedBundleID`, and, when
    /// given, the version `expectedVersion`.
    nonisolated static func verifyBundle(at url: URL, expectedTeamID: String,
                                         expectedBundleID: String, expectedVersion: String?) throws {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { throw UpdateError.badSignature }

        // Signed by an Apple-issued certificate belonging to our team.
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(expectedTeamID)\""
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              let requirement else { throw UpdateError.badSignature }

        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess else {
            throw teamIdentifier(of: staticCode).map { $0 != expectedTeamID } == true
                ? UpdateError.wrongTeam : UpdateError.badSignature
        }
        guard teamIdentifier(of: staticCode) == expectedTeamID else { throw UpdateError.wrongTeam }

        guard let bundle = Bundle(url: url), bundle.bundleIdentifier == expectedBundleID else {
            throw UpdateError.wrongApp
        }
        if let expectedVersion {
            let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            guard compareVersions(version, expectedVersion) == .orderedSame else { throw UpdateError.wrongVersion }
        }
    }

    // MARK: - Helpers

    private nonisolated static func findApp(in folder: URL) -> URL? {
        let direct = folder.appendingPathComponent("Bassotto.app")
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.pathExtension == "app" }
    }

    /// Removes `com.apple.quarantine` from the bundle and everything inside it.
    nonisolated static func removeQuarantine(at url: URL) {
        let name = "com.apple.quarantine"
        removexattr(url.path, name, XATTR_NOFOLLOW)
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { return }
        for case let item as URL in walker {
            removexattr(item.path, name, XATTR_NOFOLLOW)
        }
    }

    /// Runs a tool and waits for it without blocking the main thread.
    private nonisolated static func run(_ tool: String, _ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: UpdateError.unpackFailed)
            }
        }
        guard status == 0 else { throw UpdateError.unpackFailed }
    }

    /// Downloads `url` to `destination`, reporting progress 0...1.
    private nonisolated static func download(_ url: URL, to destination: URL,
                                             progress: @escaping @Sendable (Double) -> Void) async throws {
        let delegate = DownloadDelegate(destination: destination, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("Bassotto-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 60
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.start(session.downloadTask(with: request), continuation: continuation)
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }
}

// MARK: - Private types

/// User-facing failures of ``Updater/install()``.
private enum UpdateError: Error {
    case noAppInArchive, unpackFailed, badSignature, wrongTeam, wrongApp, wrongVersion, downloadFailed

    var message: String {
        switch self {
        case .noAppInArchive: "The download didn't contain Bassotto. Nothing was changed."
        case .unpackFailed: "I couldn't unpack the update. Nothing was changed."
        case .badSignature: "The update's signature didn't check out, so I left everything as it was."
        case .wrongTeam: "The update wasn't signed by the same developer, so I didn't install it."
        case .wrongApp: "That download isn't Bassotto, so I didn't install it."
        case .wrongVersion: "The download wasn't the version I expected, so I didn't install it."
        case .downloadFailed: "The update didn't download properly. Let's try again later."
        }
    }
}

/// The parts of GitHub's release JSON we use.
private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: String
    }
    let tag_name: String
    let body: String?
    let html_url: String
    let draft: Bool?
    let prerelease: Bool?
    let assets: [Asset]
}

/// Bridges a URLSession download task to async/await with progress callbacks.
/// Mutable state is only touched under `lock`.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?
    private var lastReported = -1.0

    init(destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func start(_ task: URLSessionDownloadTask, continuation: CheckedContinuation<Void, Error>) {
        lock.withLock { self.continuation = continuation }
        task.resume()
    }

    private func finish(_ error: Error?) {
        let pending: CheckedContinuation<Void, Error>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        if let error { pending?.resume(throwing: error) } else { pending?.resume() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        let shouldReport: Bool = lock.withLock {
            guard fraction - lastReported >= 0.01 || fraction == 1 else { return false }
            lastReported = fraction
            return true
        }
        if shouldReport { progress(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // The temporary file disappears when this returns, so move it now.
        var error: Error?
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            error = UpdateError.downloadFailed
        } else {
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
            } catch let moveFailure {
                error = moveFailure
            }
        }
        lock.withLock { moveError = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let moveError = lock.withLock { self.moveError }
        finish(error ?? moveError)
    }
}
