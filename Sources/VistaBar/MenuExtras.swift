import AppKit
import ScreenCaptureKit

/// Other apps' menu bar icons (Tailscale, VPNs, utilities, ...) mirrored into
/// the tray. Found over Accessibility (each app's AXExtrasMenuBar). The real
/// icons are copied live from the menu bar window (needs Screen Recording), so
/// live icon state changes show up; without the permission, or for an item
/// macOS isn't drawing, the app's own icon is used instead. Clicking presses
/// the real item, so its menu opens from the menu bar as usual. Apple's own
/// items (MenuBarAgent, Control Center) are replaced by our system items.
final class MenuExtras {
    var onChange: ([TrayItem]) -> Void = { _ in }
    private var items: [String: ExtraItem] = [:]
    private var order: [String] = []
    private let skipBundles: Set<String> = {
        var s: Set<String> = ["com.apple.MenuBarAgent", "com.apple.controlcenter", "com.apple.systemuiserver",
                              "com.apple.Spotlight", "com.apple.TextInputMenuAgent"]
        if let me = Bundle.main.bundleIdentifier { s.insert(me) }
        return s
    }()

    /// AX calls block until the target app answers (up to 6s by default), and
    /// some apps are slow, so scanning runs off the main thread with a short
    /// per-app timeout; only the result is handed back to the main thread.
    private let queue = DispatchQueue(label: "menu-extras", qos: .utility)

    func start() {
        // Each scan asks every running app over Accessibility (waking them all),
        // so scan when apps come and go, with a slow backstop for apps that
        // add an icon later.
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.scanAsync() }.fire()
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                for d in [1.0, 4.0] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { self?.scanAsync() } }
            }
        }
        // Icons change dynamically (e.g. VPN/status indicators), so re-copy them periodically.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshImages() }
    }

    private func refreshImages() {
        let list = order.compactMap { items[$0] }.filter { $0.frame.width > 0 && $0.frame.minX >= 0 }
        scanPills()
        MenuBarCover.shared.update(leftX: (list.map(\.frame.minX) + [pillMinX].compactMap { $0 }).min())
        guard !list.isEmpty else { return }
        capture.capture(list.map(\.frame)) { images in
            // Hidden menu bar: nothing to copy, keep the last image.
            let hidden = MenuBarCapture.menuBarHidden()
            for (it, img) in zip(list, images) where img != nil || !hidden { it.setSnapshot(img) }
        }
    }

    /// Left edge of macOS's live-activity pills (Now Playing etc.), which sit
    /// left of the status icons and must be covered with them.
    private var pillMinX: CGFloat?

    private func scanPills() {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first else { pillMinX = nil; return }
        queue.async { [weak self] in
            guard AX.trusted() else { return }
            let el = AXUIElementCreateApplication(agent.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.3)
            var minX: CGFloat?
            if let bar: AXUIElement = AX.attr(el, "AXExtrasMenuBar"), let kids: [AXUIElement] = AX.attr(bar, kAXChildrenAttribute) {
                // Live-activity pills and macOS's "Show Hidden Menu Bar Items" « button
                // (shown when icons don't fit) sit left of the status icons; cover them too.
                for k in kids where { let id = (AX.attr(k, "AXIdentifier") as String?) ?? ""; return id.hasPrefix("live-activity-pill") || id == "menu-bar-overflow-indicator" }() {
                    if let x = AX.point(k)?.x, (AX.size(k)?.width ?? 0) > 4 { minX = min(minX ?? x, x) }
                }
            }
            DispatchQueue.main.async {
                guard let self, self.pillMinX != minX else { return }
                self.pillMinX = minX
                self.refreshImages()
            }
        }
    }

    private struct Found { let key: String; let app: NSRunningApplication; let element: AXUIElement; let frame: CGRect; let tooltip: String? }
    private let capture = MenuBarCapture()

    private func scanAsync() {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier.map { !skipBundles.contains($0) } ?? false }
        queue.async { [weak self] in
            guard AX.trusted() else { return }
            var found: [Found] = []
            for app in apps {
                let bid = app.bundleIdentifier!
                let el = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(el, 0.3)
                let barX: AXUIElement? = AX.attr(el, "AXExtrasMenuBar")
                let kidsX: [AXUIElement]? = barX.flatMap { AX.attr($0, kAXChildrenAttribute) }
                guard barX != nil, let kids = kidsX else { continue }
                for (i, k) in kids.enumerated() {
                    let ident = (AX.attr(k, "AXIdentifier") as String?) ?? ""
                    if ident.hasPrefix("Thaw.ControlItem") || ident.hasPrefix("Ice.ControlItem") { continue }
                    let size = AX.size(k) ?? .zero
                    if size.width < 4 { continue }
                    let tip = (AX.attr(k, kAXTitleAttribute) as String?).flatMap { $0.isEmpty ? nil : $0 }
                        ?? (AX.attr(k, kAXDescriptionAttribute) as String?).flatMap { $0.isEmpty ? nil : $0 }
                    let key = ident.isEmpty ? "\(bid)#\(i)" : "\(bid)#\(ident)"  // stable across launches for the hidden list
                    found.append(Found(key: key, app: app, element: k, frame: CGRect(origin: AX.point(k) ?? .zero, size: size), tooltip: tip))
                }
            }
            found.sort { $0.frame.minX < $1.frame.minX }  // the menu bar's left-to-right order
            DispatchQueue.main.async { self?.apply(found) }
        }
    }

    /// The live AX element for a tray key ("bundle#identifier" or "bundle#index").
    static func element(pid: pid_t, key: String) -> AXUIElement? {
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, 0.3)
        guard let bar: AXUIElement = AX.attr(el, "AXExtrasMenuBar"),
              let kids: [AXUIElement] = AX.attr(bar, kAXChildrenAttribute),
              let suffix = key.split(separator: "#", maxSplits: 1).last.map(String.init) else { return nil }
        for (i, k) in kids.enumerated() {
            let ident = (AX.attr(k, "AXIdentifier") as String?) ?? ""
            if ident.isEmpty ? suffix == "\(i)" : suffix == ident { return k }
        }
        return nil
    }

    private func apply(_ found: [Found]) {
        var next: [String: ExtraItem] = [:]
        for f in found {
            let it = items[f.key] ?? ExtraItem(key: f.key, app: f.app, element: f.element)
            it.element = f.element; it.axTooltip = f.tooltip; it.frame = f.frame
            next[f.key] = it
        }
        // With the menu bar auto-hidden, apps stop exposing their status
        // items to Accessibility. Keep the ones we already know about (same
        // element, last image) until the menu bar shows again.
        var keys = found.map(\.key)
        if MenuBarCapture.menuBarHidden() {
            for k in order where next[k] == nil {
                guard let it = items[k], !it.app.isTerminated else { continue }
                next[k] = it; keys.append(k)
            }
            keys.sort { (next[$0]?.frame.minX ?? 0) < (next[$1]?.frame.minX ?? 0) }
        }
        items = next
        if keys != order { order = keys; onChange(order.compactMap { items[$0] }); refreshImages() }
    }
}

final class ExtraItem: TrayItem {
    let id: String
    let app: NSRunningApplication
    var element: AXUIElement
    var redraw: () -> Void = {}
    private lazy var icon: NSImage? = app.icon
    var axTooltip: String?
    /// Where the item sits in the real menu bar (screen points, top-left origin).
    var frame: CGRect = .zero
    /// The item as the menu bar draws it right now; nil = use the app icon.
    private var snapshot: NSImage?
    private var snapshotData: Data?
    var width: CGFloat { snapshot.map { max(Theme.trayItem, $0.size.width + 4) } ?? Theme.trayItem }

    func setSnapshot(_ img: NSImage?) {
        let data = img?.tiffRepresentation
        guard data != snapshotData else { return }
        snapshot = img; snapshotData = data
        redraw()  // re-lays out the tray too, in case the width changed
    }
    var tooltip: String? { axTooltip ?? app.localizedName }

    init(key: String, app: NSRunningApplication, element: AXUIElement) {
        id = key; self.app = app; self.element = element
    }

    func draw(in r: NSRect) {
        if let snapshot {
            let s = snapshot.size  // drawn 1:1, as in the menu bar
            snapshot.draw(in: NSRect(x: (r.midX - s.width / 2).rounded(), y: (r.midY - s.height / 2).rounded(), width: s.width, height: s.height))
        } else if let icon { drawTrayImage(icon, in: r) }
    }

    // Pressing waits for the app to answer, which can take a second for
    // apps that run their menu modally, so it happens off the main thread.
    private static let pressQueue = DispatchQueue(label: "menu-extras-press", qos: .userInitiated)

    func click(anchor: NSRect) {
        Flyout.close()
        withLiveElement { e in AXUIElementPerformAction(e, kAXPressAction as CFString) }
    }

    /// While the menu bar is auto-hidden its items aren't reachable (and their
    /// menus have nowhere to open), so slide it in first: nudge the pointer
    /// to the top edge, wait for the item to come back to Accessibility, act,
    /// then put the pointer back. The open menu keeps the menu bar shown.
    private func withLiveElement(_ act: @escaping (AXUIElement) -> Void) {
        guard MenuBarCapture.menuBarHidden() else {
            let e = element
            Self.pressQueue.async { act(e) }
            return
        }
        let screenH = NSScreen.screens.first?.frame.height ?? 0
        let back = NSEvent.mouseLocation
        let backCG = CGPoint(x: back.x, y: screenH - back.y)
        func move(_ p: CGPoint) {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        let top = CGPoint(x: backCG.x, y: 0)
        move(top)
        let pid = app.processIdentifier, key = id
        Self.pressQueue.async { [weak self] in
            var found: AXUIElement?
            // macOS reveals the menu bar after the pointer dwells at the top
            // edge; wait until it's fully down, then find the item.
            for i in 0..<50 {
                usleep(50_000)
                DispatchQueue.main.sync { move(CGPoint(x: top.x, y: CGFloat(i % 2))) }  // small moves keep it coming
                guard !MenuBarCapture.menuBarHidden() else { continue }
                if let e = MenuExtras.element(pid: pid, key: key) { found = e; break }
            }
            usleep(150_000)  // let the slide finish so the menu anchors in place
            if let found {
                DispatchQueue.main.async { self?.element = found }
                act(found)
            }
            DispatchQueue.main.async { move(backCG) }
        }
    }

    func rightClick(anchor: NSRect) {
        Flyout.close()
        withLiveElement { e in
            if AXUIElementPerformAction(e, kAXShowMenuAction as CFString) != .success {
                AXUIElementPerformAction(e, kAXPressAction as CFString)
            }
        }
    }
}

/// Copies menu bar items out of the WindowServer "Menubar" window, which on
/// macOS 26+ composites every status item (when nothing like Thaw or Ice is
/// hiding them). Needs Screen Recording; asks once.
final class MenuBarCapture {
    private var window: SCWindow?
    private var busy = false
    private var asked = false

    /// frames: item rects in screen points (top-left origin). Completion runs
    /// on the main thread with one image (or nil) per frame.
    func capture(_ frames: [CGRect], done: @escaping ([NSImage?]) -> Void) {
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            if !asked { asked = true; CGRequestScreenCaptureAccess() }
            return
        }
        busy = true
        let me = self
        Task.detached {
            let images = await me.grab(frames)
            DispatchQueue.main.async { me.busy = false; done(images) }
        }
    }

    /// True while macOS's auto-hidden menu bar is tucked away above the screen.
    static func menuBarHidden() -> Bool {
        let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [NSDictionary] ?? []
        for w in l where (w[kCGWindowName as String] as? String) == "Menubar" {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat], (b["Width"] ?? 0) >= 400 else { continue }
            return (b["Y"] ?? 0) < 0
        }
        return true
    }

    private func grab(_ frames: [CGRect]) async -> [NSImage?] {
        let none: [NSImage?] = frames.map { _ in nil }
        if window == nil {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return none }
            // Auto-hide parks the menu bar just above the screen (y = -height).
            window = content.windows.first { $0.title == "Menubar" && $0.owningApplication == nil && $0.frame.width >= 400 }
                ?? content.windows.first { $0.title == "Menubar" }
        }
        guard let w = window else { return none }
        let union = frames.reduce(CGRect.null) { $0.union($1) }
        let src = CGRect(x: union.minX - w.frame.minX, y: 0, width: union.width, height: w.frame.height)
        let scale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = src
        cfg.width = Int(src.width * scale); cfg.height = Int(src.height * scale)
        cfg.showsCursor = false; cfg.ignoreShadowsSingleWindow = true; cfg.backgroundColor = .clear
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg) else {
            window = nil  // menu bar window can be recreated (display change); look it up again
            return none
        }
        return frames.map { f in
            let x = (f.minX - w.frame.minX - src.minX) * scale
            guard let raw = img.cropping(to: CGRect(x: x, y: 0, width: f.width * scale, height: src.height * scale)) else { return nil }
            let crop = Self.keyOutBackground(raw)
            guard Self.hasInk(crop) else { return nil }
            return NSImage(cgImage: crop, size: NSSize(width: f.width, height: src.height))
        }
    }

    /// With auto-hide on, the menu bar slides in on its own frosted backdrop,
    /// which the copy picks up as a box behind each icon. Estimate that
    /// backdrop from the crop's top and bottom rows and unblend it, leaving
    /// the icon on transparency. Crops that are already transparent pass through.
    static func keyOutBackground(_ img: CGImage) -> CGImage {
        let w = img.width, h = img.height
        guard w > 2, h > 4 else { return img }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = [Double](repeating: 0, count: 4), n = 0.0
        for y in [0, 1, h - 2, h - 1] { for x in 0..<w { let i = (y * w + x) * 4; for c in 0..<4 { sum[c] += Double(px[i + c]) }; n += 1 } }
        guard sum[3] / n > 200 else { return img }  // transparent menu bar: nothing to remove
        let bg = (0..<3).map { sum[$0] / n }
        let range = max(1, bg.map { 255 - $0 }.max()!)  // icons are drawn light on the dark-mode bar
        for i in stride(from: 0, to: px.count, by: 4) {
            let p = (0..<3).map { Double(px[i + $0]) }
            let d = (0..<3).map { abs(p[$0] - bg[$0]) }.max()!
            var a = min(1, d / range)
            if a < 0.06 { a = 0 }
            for c in 0..<3 {
                let f = a > 0 ? min(255, max(0, bg[c] + (p[c] - bg[c]) / a)) : 0
                px[i + c] = UInt8((f * a).rounded())
            }
            px[i + 3] = UInt8((a * 255).rounded())
        }
        guard let out = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage() else { return img }
        return out
    }

    /// False for an empty (fully transparent) crop: item not drawn right now.
    private static func hasInk(_ img: CGImage) -> Bool {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return stride(from: 3, to: px.count, by: 4).contains { px[$0] > 40 }
    }
}

