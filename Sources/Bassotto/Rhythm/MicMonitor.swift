import CoreAudio
import CoreMediaIO
import Foundation

/// Tells whether any app is using the microphone, which is a good hint that
/// she's on a call.
///
/// It only reads CoreAudio's "is running somewhere" flag on the default input
/// device. The mic itself is never opened, so no permission prompt appears.
@MainActor
final class MicMonitor {
    /// `true` while some process is capturing from the default input device.
    private(set) var inCall = false

    /// Called on the main thread whenever `inCall` flips.
    var onChange: (Bool) -> Void = { _ in }

    private var inputDevice = AudioObjectID(kAudioObjectUnknown)
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var runningListener: AudioObjectPropertyListenerBlock?
    private var pollTimer: Timer?

    init() {}

    /// Starts listening. Safe to call more than once.
    func start() {
        guard deviceListener == nil else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.rebindInputDevice() }
        }
        var address = Self.defaultInputAddress
        if AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, .main, block
        ) == noErr {
            deviceListener = block
        }

        rebindInputDevice()

        // Cheap safety net in case a notification is missed.
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    /// Stops listening and releases every CoreAudio listener.
    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil

        if let block = deviceListener {
            var address = Self.defaultInputAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, .main, block
            )
            deviceListener = nil
        }
        unbindRunningListener()
    }

    // MARK: - Camera

    /// `true` when any camera is in use by some app.
    ///
    /// Reads CoreMediaIO's `kCMIODevicePropertyDeviceIsRunningSomewhere` for
    /// every video device. Like the mic check, it never opens the camera, so
    /// no permission is needed.
    nonisolated static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size > 0 else { return false }

        let count = Int(size) / MemoryLayout<CMIOObjectID>.size
        var devices = [CMIOObjectID](repeating: 0, count: count)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr
        else { return false }

        address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for device in devices {
            var running: UInt32 = 0
            let dataSize = UInt32(MemoryLayout<UInt32>.size)
            var dataUsed: UInt32 = 0
            if CMIOObjectGetPropertyData(device, &address, 0, nil, dataSize, &dataUsed, &running) == noErr,
               running != 0 {
                return true
            }
        }
        return false
    }

    // MARK: - Private

    private static var defaultInputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static var runningAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    /// Moves the "running" listener onto the current default input device.
    private func rebindInputDevice() {
        let device = Self.currentInputDevice()
        if device != inputDevice {
            unbindRunningListener()
            inputDevice = device
            if device != kAudioObjectUnknown {
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
                var address = Self.runningAddress
                if AudioObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr {
                    runningListener = block
                }
            }
        }
        refresh()
    }

    private func unbindRunningListener() {
        guard let block = runningListener, inputDevice != kAudioObjectUnknown else {
            runningListener = nil
            return
        }
        var address = Self.runningAddress
        AudioObjectRemovePropertyListenerBlock(inputDevice, &address, .main, block)
        runningListener = nil
    }

    /// Re-reads the running flag and reports a change if there is one.
    private func refresh() {
        // The default device can change without a notification (rare), so
        // the poll also checks it.
        if Self.currentInputDevice() != inputDevice {
            rebindInputDevice()
            return
        }
        // The device's "running somewhere" flag is also set when it only plays sound: AirPods,
        // headsets and USB/Bluetooth speakerphones are one device for both directions, so
        // music or a video counted as a call and the message woof was silenced. When macOS can
        // tell (CoreAudio process objects), only an app actually capturing input counts.
        let now = Self.isRunning(inputDevice) && (Self.someProcessCapturesInput() ?? true)
        guard now != inCall else { return }
        inCall = now
        onChange(now)
    }

    private static func currentInputDevice() -> AudioObjectID {
        var address = defaultInputAddress
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        return status == noErr ? device : AudioObjectID(kAudioObjectUnknown)
    }

    /// Whether any app is recording from an input right now, from CoreAudio's per-process
    /// "running input" flag (no permission needed, nothing is opened). Nil if it can't be read.
    private static func someProcessCapturesInput() -> Bool? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard !processes.isEmpty,
              AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return nil }

        address.mSelector = kAudioProcessPropertyIsRunningInput
        var readAny = false
        for process in processes {
            var running: UInt32 = 0
            var valueSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(process, &address, 0, nil, &valueSize, &running) == noErr else { continue }
            readAny = true
            if running != 0 { return true }
        }
        return readAny ? false : nil
    }

    private static func isRunning(_ device: AudioObjectID) -> Bool {
        guard device != kAudioObjectUnknown else { return false }
        var address = runningAddress
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running)
        return status == noErr && running != 0
    }
}
