// Keeps windows from going below / under the bar, the way the macOS Dock
// reserves its strip (third-party apps can't reserve screen space). Watches
// every app's windows over Accessibility and, once the mouse is up, moves (or
// if too tall, shrinks) any window that reaches below the bar top.
import AppKit
import ApplicationServices

enum AX {
    static func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v as? T
    }
    static func point(_ e: AXUIElement) -> CGPoint? {
        guard let v: AXValue = attr(e, kAXPositionAttribute) else { return nil }
        var p = CGPoint.zero; AXValueGetValue(v, .cgPoint, &p); return p
    }
    static func size(_ e: AXUIElement) -> CGSize? {
        guard let v: AXValue = attr(e, kAXSizeAttribute) else { return nil }
        var s = CGSize.zero; AXValueGetValue(v, .cgSize, &s); return s
    }
    static func set(_ e: AXUIElement, _ p: CGPoint) {
        var p = p; AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
    }
    static func set(_ e: AXUIElement, _ s: CGSize) {
        var s = s; AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
    }
    /// Asks once (system prompt) and reports whether we're trusted.
    @discardableResult static func trusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }
}

final class WindowGuard {
    let reserve: CGFloat
    private var observers: [pid_t: AXObserver] = [:]
    private var started = false
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    init(reserve: CGFloat) { self.reserve = reserve }

    /// Starts as soon as Accessibility is granted (polls, so no relaunch needed).
    func start() {
        AX.trusted(prompt: true)
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            guard let self, AX.trusted() else { return }
            t.invalidate(); self.begin()
        }.fire()
    }

    private func begin() {
        guard !started else { return }
        started = true
        NSWorkspace.shared.runningApplications.forEach(watch)
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.watch(a) }
            }
        }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.observers[a.processIdentifier] = nil
            }
        }
        // A drag that ended below the bar: settle the frontmost app's windows.
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.clampApp(pid) }
            }
        }
    }

    private func watch(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != ownPID, observers[pid] == nil else { return }
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, element, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<WindowGuard>.fromOpaque(refcon).takeUnretainedValue()
            // Fill / zoom / programmatic moves land here; drags finish on mouse-up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { me.clamp(element) }
        }
        guard AXObserverCreate(pid, cb, &obs) == .success, let obs else { return }
        let el = AXUIElementCreateApplication(pid)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for n in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowCreatedNotification] {
            AXObserverAddNotification(obs, el, n as CFString, me)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observers[pid] = obs
        clampApp(pid)
    }

    private func clampApp(_ pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        for w in (AX.attr(app, kAXWindowsAttribute) as [AXUIElement]?) ?? [] { clamp(w) }
    }

    private func clamp(_ w: AXUIElement) {
        guard NSEvent.pressedMouseButtons == 0,               // never fight a drag
              (AX.attr(w, kAXSubroleAttribute) as String?) == kAXStandardWindowSubrole,
              (AX.attr(w, "AXFullScreen") as Bool?) != true,
              (AX.attr(w, kAXMinimizedAttribute) as Bool?) != true,
              let p = AX.point(w), let s = AX.size(w),
              let primary = NSScreen.screens.first else { return }
        // AX coordinates: origin at the primary display's top-left, y down.
        let f = primary.frame
        guard p.x < f.maxX, p.x + s.width > f.minX, p.y < f.height else { return } // on the bar's display
        let limit = f.height - reserve
        guard p.y + s.height > limit + 0.5 else { return }
        let menuBar = f.maxY - primary.visibleFrame.maxY
        let top = max(p.y, menuBar)
        if limit - top >= s.height {
            AX.set(w, CGPoint(x: p.x, y: limit - s.height))
        } else {
            AX.set(w, CGPoint(x: p.x, y: top))
            AX.set(w, CGSize(width: s.width, height: limit - top))
        }
    }
}
