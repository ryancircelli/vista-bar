import AppKit

/// Hides the bar while Mission Control (all windows) is open: macOS shows its
/// own Dock there, and two docks look wrong. Mission Control has no public
/// notification (the Dock's AXExpose* ones don't fire on this macOS), but while
/// it's open the Dock puts up a full-screen window named "Dock" at layer 20,
/// so a cheap window-list poll spots it.
final class MissionControlWatcher {
    private let onChange: (Bool) -> Void
    private(set) var active = false

    init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange }

    func start() {
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.check() }
    }

    func check() {
        let now = Self.isOpen(above: active ? nil : above?())
        guard now != active else { return }
        active = now
        onChange(now)
    }

    /// The bar's window: while it's up, only windows above it need checking,
    /// which keeps the per-tick query tiny.
    var above: (() -> CGWindowID?)?

    static func isOpen(above id: CGWindowID? = nil) -> Bool {
        let opts: CGWindowListOption = id == nil ? [.optionOnScreenOnly] : [.optionOnScreenAboveWindow]
        guard let list = CGWindowListCopyWindowInfo(opts, id ?? kCGNullWindowID) as? [NSDictionary] else { return false }
        return list.contains {
            ($0[kCGWindowOwnerName as String] as? String) == "Dock"
                && ($0[kCGWindowLayer as String] as? Int) == 20
                && ($0[kCGWindowName as String] as? String) == "Dock"
        }
    }
}
