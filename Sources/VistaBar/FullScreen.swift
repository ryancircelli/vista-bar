// Hides the bar while a full-screen window is in front, like the Windows
// taskbar. The bar's panels join every Space and sit at Dock level, so macOS
// keeps them over full-screen apps (and over borderless "fullscreen" games,
// which never get their own Space). Detection: the frontmost normal-level
// window covers the whole primary display, menu bar strip included; windows
// the user sized themselves stop short of the menu bar and the bar.
import AppKit

final class FullScreenWatcher {
    private let onChange: (Bool) -> Void
    private(set) var active = false
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange }

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification,
                  NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                self?.check()
                // The Space slide and the full-screen zoom take a moment to settle.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.check() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self?.check() }
            }
        }
        // Entering full screen within the same app sends no notification.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.check() }
        check()
    }

    func check() {
        let now = Self.frontWindowIsFullScreen(ignoring: ownPID)
        guard now != active else { return }
        active = now
        onChange(now)
    }

    static func frontWindowIsFullScreen(ignoring pid: pid_t) -> Bool {
        guard let screen = NSScreen.screens.first else { return false }
        // CG window bounds: origin at the primary display's top-left.
        let full = CGRect(origin: .zero, size: screen.frame.size)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [NSDictionary] ?? []
        for w in list {  // front to back
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? pid_t) != pid,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let d = w[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: d),
                  b.width > 100, b.height > 100 else { continue }
            guard b.intersects(full) else { continue }  // on another display
            return b.minX <= full.minX + 1 && b.minY <= full.minY + 1
                && b.maxX >= full.maxX - 1 && b.maxY >= full.maxY - 1
        }
        return false
    }
}
