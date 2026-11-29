import Carbon.HIToolbox
import Foundation

@MainActor
final class HotKey {
    static let defaultKeyCode = UInt32(kVK_Space)
    static let defaultModifiers = UInt32(controlKey | optionKey)

    private let id: UInt32
    nonisolated(unsafe) private var ref: EventHotKeyRef?

    init?(keyCode: UInt32, modifiers: UInt32, handler: @escaping @MainActor () -> Void) {
        guard HotKeyRegistry.shared.installIfNeeded() else { return nil }
        let id = HotKeyRegistry.shared.nextID()
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: HotKeyRegistry.signature, id: id)
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard status == noErr, let hotKeyRef else { return nil }
        self.id = id
        self.ref = hotKeyRef
        HotKeyRegistry.shared.set(handler, for: id)
    }

    deinit {
        if let ref {
            UnregisterEventHotKey(ref)
        }
        HotKeyRegistry.shared.remove(id)
    }
}

private final class HotKeyRegistry: @unchecked Sendable {
    static let shared = HotKeyRegistry()
    static let signature: OSType = 0x4253_544F

    private let lock = NSLock()
    private var handlers: [UInt32: @MainActor () -> Void] = [:]
    private var counter: UInt32 = 0
    private var installed = false

    func installIfNeeded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if installed { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyEventHandler,
            1,
            &eventType,
            nil,
            nil
        )
        installed = status == noErr
        return installed
    }

    func nextID() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        counter &+= 1
        return counter
    }

    func set(_ handler: @escaping @MainActor () -> Void, for id: UInt32) {
        lock.lock()
        handlers[id] = handler
        lock.unlock()
    }

    func remove(_ id: UInt32) {
        lock.lock()
        handlers[id] = nil
        lock.unlock()
    }

    func handler(for id: UInt32) -> (@MainActor () -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[id]
    }
}

private func hotKeyEventHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr,
          hotKeyID.signature == HotKeyRegistry.signature,
          let handler = HotKeyRegistry.shared.handler(for: hotKeyID.id)
    else { return OSStatus(eventNotHandledErr) }

    if Thread.isMainThread {
        MainActor.assumeIsolated { handler() }
    } else {
        Task { @MainActor in handler() }
    }
    return noErr
}
