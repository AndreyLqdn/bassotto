import AppKit

extension NSApplication {
    /// Brings Bassotto to the front so its windows get the keyboard, while it stays a
    /// menu-bar-only ("accessory") app with no Dock icon.
    ///
    /// Since macOS 14, `activate()` is cooperative: macOS refuses it for an accessory app while
    /// another app is in front, so text fields in the dashboard didn't get the keys. The older
    /// `activate(ignoringOtherApps: true)` still works (checked on macOS 26), but it's marked
    /// deprecated, so it's called through its selector to keep the build free of warnings;
    /// `activate()` stays as the fallback should that call ever become a no-op.
    func activateIgnoringOtherApps() {
        let selector = NSSelectorFromString("activateIgnoringOtherApps:")
        if responds(to: selector) {
            typealias Activate = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(method(for: selector), to: Activate.self)(self, selector, true)
        }
        if !isActive { activate() }
    }
}
