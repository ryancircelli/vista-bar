import CoreVideo
import AppKit
import ScreenCaptureKit

/// Hides the right side of the macOS menu bar (other apps' status icons, Wi-Fi,
/// battery, Control Center, clock) while keeping the app menus on the left.
/// Instead of pushing the icons off-screen like Thaw/Ice (which stops macOS
/// drawing them, so the tray couldn't mirror them), a borderless window sits
/// just above the menu bar over the icon area and shows whatever is behind
/// the menu bar there (the wallpaper). The icons keep running and drawing
/// underneath, so the tray's live copies and clicks keep working; their
/// menus open above the cover. Toggle lives in Vista Bar's own bar menu.
final class MenuBarCover {
    static let shared = MenuBarCover()
    private static let key = "hideMenuBarIcons"

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key); refresh() }
    }

    private let panel: NSPanel
    private let layer = CALayer()
    /// Window shadows reaching up into the bar. ScreenCaptureKit leaves shadows
    /// out of the copy, so they're redrawn here from measured profiles.
    private let shadowLayer = CALayer()
    /// Left edge of the leftmost status icon, screen points from the left.
    private var leftX: CGFloat?
    private var busy = false
    /// The covered strip in top-left screen points, as of the last refresh.
    private var coverRect: CGRect?
    private var lastCasters: [Caster]?
    private var displayLink: CADisplayLink?
    private var fastUntil: CFTimeInterval = 0
    private struct Caster: Equatable { var rect: CGRect; var active: Bool }

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.hasShadow = false; panel.backgroundColor = .clear
        // Above the menu bar (24), below menus and popovers.
        panel.level = .statusBar + 1
        // No .fullScreenAuxiliary: full-screen spaces hide the menu bar, and this with it.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = false  // swallow clicks so hidden icons can't be hit by accident
        let view = NSView()
        view.wantsLayer = true
        layer.contentsGravity = .resize
        layer.wantsExtendedDynamicRangeContent = true  // keep the HDR values instead of clipping to SDR
        shadowLayer.contentsGravity = .resize
        shadowLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.addSublayer(shadowLayer)
        view.layer = CALayer()
        view.layer?.addSublayer(layer)
        panel.contentView = view
        // The wallpaper copy is a screen capture, and every capture lights
        // macOS's purple recording dots for ~3 s. So recapture only when the
        // wallpaper can have changed (spaces, wallpaper, appearance, the
        // covered area), with a slow backstop; shadows are drawn separately.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh(capture: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self?.refresh(capture: true) }  // after the slide settles
        }
        for name in ["com.apple.desktop", "AppleInterfaceThemeChangedNotification"] {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.refresh(capture: true) }
            }
        }
        // Backstops only; the events above do the real work.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.enabled, self.panel.isVisible else { return }
            self.updateShadow()
        }
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh(capture: false) }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh(capture: true) }
        // In HDR the live wallpaper re-renders as the display's EDR headroom
        // moves (brightness, ambient light), so the copy has to be retaken
        // as soon as it moves, not on the next 2 s tick.
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, UserDefaults.standard.bool(forKey: "coverHDR"),
                  let h = NSScreen.screens.first?.maximumExtendedDynamicRangeColorComponentValue else { return }
            if abs(h - self.lastHeadroom) > 0.02 * max(h, 1) { self.lastHeadroom = h; self.refresh(capture: true) }
        }  // aerial wallpapers drift; the tray keeps the dots lit anyway
        // Window shadows move with every frame of a drag, so follow them at the
        // display's refresh rate. The window list query is ~0.6 ms and the
        // overlay is only redrawn when a shadow actually changes.
        if let screen = NSScreen.screens.first {
            displayLink = screen.displayLink(target: self, selector: #selector(tick))
            displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            displayLink?.add(to: .main, forMode: .common)
            displayLink?.isPaused = true   // runs only while windows can be moving; see tick()
        }
        let wake: (NSEvent) -> Void = { [weak self] _ in
            guard let self else { return }
            self.fastUntil = CACurrentMediaTime() + 1.5
            self.displayLink?.isPaused = false
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], handler: wake)
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { wake($0); return $0 }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh(capture: false)
        }
    }

    /// Called by MenuExtras with the leftmost status icon's x.
    func update(leftX x: CGFloat?) {
        guard let x, abs((leftX ?? -1) - x) > 0.5 else { return }
        leftX = x
        refresh()
    }

    private var lastCaptureRect: CGRect?
    private var lastHeadroom: CGFloat = 0

    func refresh(capture: Bool = false) {
        guard enabled, let leftX, let screen = NSScreen.screens.first else { panel.orderOut(nil); return }
        let fullH = menuBarHeight()
        // Leave the bar's bottom device pixel uncovered (the panel is clear
        // there): a window right under the bar draws its dark outline in that
        // row, and the icons never reach it.
        let barH = fullH - 1 / screen.backingScaleFactor
        let rect = NSRect(x: leftX - 6, y: screen.frame.maxY - fullH, width: screen.frame.maxX - leftX + 6, height: fullH)
        panel.setFrame(rect, display: false)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.frame = CGRect(x: 0, y: fullH - barH, width: rect.width, height: barH)
        CATransaction.commit()
        coverRect = CGRect(x: rect.minX, y: 0, width: rect.width, height: barH)
        lastCasters = nil
        updateShadow()
        let src = CGRect(x: rect.minX, y: 0, width: rect.width, height: barH)
        if capture || src != lastCaptureRect || !panel.isVisible {
            lastCaptureRect = src
            grabBackground(src)
        }
    }

    @objc private func tick() {
        guard enabled, panel.isVisible else { return }
        // Every frame while windows can be moving (mouse or keys in use,
        // including window-manager hotkeys). Otherwise the link sleeps and the
        // 1 s refresh timer is the backstop, so an idle bar costs nothing here.
        guard CACurrentMediaTime() < fastUntil else { displayLink?.isPaused = true; return }
        updateShadow()
    }

    private func updateShadow() {
        guard let r = coverRect else { return }
        let casters = Self.casters(minX: r.minX, width: r.width, barH: r.height)
        guard casters != lastCasters else { return }
        lastCasters = casters
        CATransaction.begin(); CATransaction.setDisableActions(true)
        shadowLayer.frame = layer.bounds
        shadowLayer.contents = Self.shadowImage(casters, minX: r.minX, width: r.width, barH: r.height)
        CATransaction.commit()
    }

    // Shadow darkness (fraction of light removed, linear light) by distance in
    // points above a window's top edge, and the fade across its side edges by
    // points inside the window (negative = outside). Measured on macOS 26 by
    // comparing the bar with and without a Finder window beneath it.
    private static let activeDepth: [(CGFloat, CGFloat)] = [(0, 0.25), (1, 0.235), (3, 0.205), (5, 0.176), (7, 0.15), (9, 0.124), (11, 0.103), (13, 0.085), (15, 0.07), (17, 0.058), (19, 0.044), (21, 0.036), (23, 0.026), (25, 0.019), (27, 0.015), (29, 0.008), (31, 0)]
    private static let activeSide: [(CGFloat, CGFloat)] = [(-26, 0), (-18, 0.14), (-10, 0.28), (-2, 0.41), (6, 0.54), (14, 0.70), (22, 0.78), (30, 0.86), (38, 0.92), (46, 0.95), (60, 1)]
    private static let inactiveDepth: [(CGFloat, CGFloat)] = [(0, 0.14), (1, 0.13), (3, 0.099), (5, 0.064), (7, 0.044), (9, 0.019), (11, 0.013), (13, 0)]
    private static let inactiveSide: [(CGFloat, CGFloat)] = [(-10, 0), (-2, 0.25), (6, 0.45), (14, 0.76), (22, 0.88), (30, 0.94), (38, 1)]

    private static func lookup(_ t: [(CGFloat, CGFloat)], _ x: CGFloat) -> CGFloat {
        if x <= t[0].0 { return t[0].1 }
        for i in 1..<t.count where x <= t[i].0 {
            let (x0, y0) = t[i - 1], (x1, y1) = t[i]
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)
        }
        return t[t.count - 1].1
    }

    /// Black with per-pixel alpha matching the shadows that ordinary windows
    /// just below the bar cast up into the covered strip; nil when there are none.
    /// Ordinary windows close enough below the bar to shadow the covered strip.
    private static func casters(minX: CGFloat, width: CGFloat, barH: CGFloat) -> [Caster] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [NSDictionary] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var seenFront = false
        var casters: [Caster] = []
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let d = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let r = CGRect(dictionaryRepresentation: d as CFDictionary), r.width > 40, r.height > 40 else { continue }
            // The active window is the frontmost window of the frontmost app.
            let active = !seenFront && pid == front
            if pid == front { seenFront = true }
            // Skip system overlays that sit at window level, like the
            // WindowManager "Drag Guide Window" shown while dragging a window
            // to an edge: they're screen-sized, start inside the bar, and
            // cast no shadow. Real windows can't start above the bar's bottom.
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            if owner == "WindowManager" || owner == "Dock" || r.minY < barH - 1 { continue }
            guard r.minY - barH < 31, r.maxX > minX - 26, r.minX < minX + width + 26 else { continue }
            casters.append(Caster(rect: r, active: active))
        }
        return casters
    }

    private static func shadowImage(_ casters: [Caster], minX: CGFloat, width: CGFloat, barH: CGFloat) -> CGImage? {
        guard !casters.isEmpty else { return nil }
        let scale: CGFloat = 2
        let pw = Int(width * scale), ph = Int(barH * scale)
        var light = [CGFloat](repeating: 1, count: pw * ph)  // fraction of light left
        for c in casters {
            let r = c.rect, active = c.active
            let depth = active ? activeDepth : inactiveDepth, side = active ? activeSide : inactiveSide
            for py in 0..<ph {
                let y = (CGFloat(py) + 0.5) / scale  // points from the top of the screen
                let dv = lookup(depth, max(0, r.minY - y))
                guard dv > 0 else { continue }
                for px in 0..<pw {
                    let x = minX + (CGFloat(px) + 0.5) / scale
                    let h = lookup(side, x - r.minX) * lookup(side, r.maxX - x)
                    if h > 0 { light[py * pw + px] *= 1 - dv * h }
                }
            }
        }
        var bytes = [UInt8](repeating: 0, count: pw * ph * 4)
        var any = false
        for i in 0..<(pw * ph) where light[i] < 1 {
            // Premultiplied black: only alpha is set. The overlay blends in
            // gamma-encoded space, so convert the linear light ratio (checked
            // against the real shadow on screen).
            let a = UInt8(max(0, min(255, (1 - pow(light[i], 1 / 2.2)) * 255 + 0.5)))
            bytes[i * 4 + 3] = a; if a > 0 { any = true }
        }
        guard any, let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: pw, height: ph, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pw * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func menuBarHeight() -> CGFloat {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [NSDictionary] ?? []
        for w in list where (w[kCGWindowName as String] as? String) == "Menubar" {
            if let b = w[kCGWindowBounds as String] as? [String: CGFloat], let h = b["Height"], h > 0 { return h }
        }
        return 30
    }

    /// Captures the screen under the menu bar area: everything except the menu
    /// bar's own windows and ours, i.e. the wallpaper.
    private func grabBackground(_ src: CGRect) {
        guard !busy, CGPreflightScreenCaptureAccess() else { return }
        busy = true
        let me = self
        let pid = ProcessInfo.processInfo.processIdentifier
        Task.detached {
            var image: CGImage?
            if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
               let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) {
                let skip = content.windows.filter {
                    $0.owningApplication?.processID == pid
                        || ($0.frame.minY == 0 && $0.frame.height <= 40 && $0.windowLayer >= 24)  // Menubar, MenuBarAgent, status items
                        || $0.title == "Menubar"
                }
                let filter = SCContentFilter(display: display, excludingWindows: skip)
                let cfg = SCStreamConfiguration()
                cfg.sourceRect = src
                cfg.width = Int(src.width * 2); cfg.height = Int(src.height * 2)
                cfg.showsCursor = false
                // The display runs in HDR (EDR headroom > 1), so an 8-bit sRGB
                // copy comes out visibly duller than the live wallpaper next to
                // it. Capture in the display's HDR range and show it the same way.
                // (Screenshots tone-map, so this looks off in them but right on screen.)
                if UserDefaults.standard.bool(forKey: "coverHDR") {  // SDR matches the live wallpaper; HDR drifted as display brightness changed
                    if #available(macOS 15, *) { cfg.captureDynamicRange = .hdrLocalDisplay }
                    cfg.pixelFormat = kCVPixelFormatType_64RGBAHalf
                    cfg.colorSpaceName = CGColorSpace.extendedLinearDisplayP3
                }
                image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            }
            DispatchQueue.main.async {
                me.busy = false
                guard me.enabled else { return }
                if let image { me.layer.contents = image }
                me.panel.orderFrontRegardless()
            }
        }
    }
}
