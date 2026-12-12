import AppKit

/// The whole bar: Aero background plus one button per TaskItem, drawn by hand
/// so every outline can be full height and the icons sit on the bar's centre.
final class BarView: NSView {
    let apps: Apps
    let tray = Tray()
    private var hover: Int?
    private var pressed: Int?
    private var drag: (id: String, startX: CGFloat, x: CGFloat)?
    private var icons: [String: NSImage] = [:]

    init(apps: Apps) {
        self.apps = apps
        super.init(frame: .zero)
        apps.onChange = { [weak self] in self?.needsDisplay = true }
        tray.onChange = { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: layout
    var firstX: CGFloat { Theme.orbSlot + (Settings.showTaskView ? Theme.taskView : 0) }

    // Fixed buttons: Task View (all windows, like a three-finger swipe up)
    // between the orb and the apps, Show Desktop at the far right.
    enum Fixed { case taskView, showDesktop }
    var fixedHover: Fixed?, fixedPressed: Fixed?
    func rect(_ f: Fixed) -> NSRect {
        switch f {
        case .taskView: return NSRect(x: Theme.orbSlot, y: 0, width: Theme.taskView, height: bounds.height)
        case .showDesktop: return NSRect(x: bounds.maxX - Theme.showDesktop, y: 0, width: Theme.showDesktop, height: bounds.height)
        }
    }
    /// The fixed buttons switched on in settings.
    var shownFixed: [Fixed] { (Settings.showTaskView ? [.taskView] : []) + (Settings.showDesktop ? [.showDesktop] : []) }
    func fixed(at p: NSPoint) -> Fixed? { shownFixed.first { rect($0).contains(p) } }
    /// Ask the Dock directly, as the trackpad gestures do. (The Mission Control
    /// binary is killed when launched by another app.)
    static func dock(_ note: String) {
        typealias Send = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Int32
        guard let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW),
              let f = dlsym(h, "CoreDockSendNotification") else {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app")); return
        }
        _ = unsafeBitCast(f, to: Send.self)(note as CFString, nil)
    }
    func slot(_ i: Int) -> NSRect { NSRect(x: firstX + CGFloat(i) * Theme.pitch, y: 0, width: Theme.pitch, height: bounds.height) }
    func index(at p: NSPoint) -> Int? {
        guard p.x >= firstX else { return nil }
        let i = Int((p.x - firstX) / Theme.pitch)
        return i < apps.items.count ? i : nil
    }

    // MARK: drawing
    override func draw(_ dirty: NSRect) {
        // Leave the bar's tint out from under a see-through orb, so the orb
        // takes its colour from the desktop, not from the bar's darkness.
        if Settings.orbIsGlass {
            NSGraphicsContext.saveGraphicsState()
            let d = Theme.orb - 6, c = NSPoint(x: Theme.orbSlot / 2, y: Theme.bar / 2)
            let clip = NSBezierPath(rect: bounds)
            clip.append(NSBezierPath(ovalIn: NSRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)))
            clip.windingRule = .evenOdd; clip.addClip()
            fillGradient(BarGlass.stops, in: bounds, span: Theme.barSpan)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            fillGradient(BarGlass.stops, in: bounds, span: Theme.barSpan)
        }
        Theme.strokeTop.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        (BarGlass.current == .aero ? NSColor(white: 1, alpha: 0.12) : Theme.strokeSecond).setFill(); NSRect(x: 0, y: 1, width: bounds.width, height: 1).fill()
        tray.layout(in: bounds, right: bounds.maxX - Theme.trayMargin)
        tray.draw()
        drawFixed()

        let front = NSWorkspace.shared.frontmostApplication
        for (i, item) in apps.items.enumerated() {
            var r = slot(i)
            if let d = drag, d.id == item.bundleID { r.origin.x += d.x - d.startX }
            let isFront = item.running && item.app == front
            let hovered = hover == i && drag == nil
            let style: Theme.Button? = isFront ? (hovered || pressed == i ? .activeHover : .active)
                : hovered ? .hover : item.running ? .running : nil
            if let style { drawButton(r, style, stacked: item.windows > 1) }
            let img = icon(item)
            let s = Theme.icon
            img.draw(in: NSRect(x: r.midX - s / 2, y: r.midY - s / 2 + (pressed == i ? 1 : 0), width: s, height: s),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func drawFixed() {
        let shown = shownFixed
        // Task View: a button outline only on hover/press, like the app buttons.
        let tv = rect(.taskView)
        if shown.contains(.taskView) {
            if fixedHover == .taskView || fixedPressed == .taskView {
                drawBox(tv.insetBy(dx: Theme.gap / 2, dy: 0), fixedPressed == .taskView ? .active : .hover)
            }
            let cfg = NSImage.SymbolConfiguration(pointSize: Theme.trayGlyph + 3, weight: .regular)
                .applying(.init(paletteColors: [.white]))
            if let img = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "Task View")?.withSymbolConfiguration(cfg) {
                let s = img.size
                img.draw(in: NSRect(x: tv.midX - s.width / 2, y: tv.midY - s.height / 2 + (fixedPressed == .taskView ? 1 : 0), width: s.width, height: s.height),
                         from: .zero, operation: .sourceOver, fraction: 0.9, respectFlipped: true, hints: nil)
            }
        }
        guard shown.contains(.showDesktop) else { return }
        // Show Desktop: Windows 7's glass strip with a divider line on its left.
        let sd = rect(.showDesktop)
        NSColor(white: 1, alpha: 0.18).setFill(); NSRect(x: sd.minX, y: 2, width: 1, height: sd.height - 2).fill()
        NSColor(white: 0, alpha: 0.35).setFill(); NSRect(x: sd.minX + 1, y: 2, width: 1, height: sd.height - 2).fill()
        if fixedHover == .showDesktop || fixedPressed == .showDesktop {
            let a: CGFloat = fixedPressed == .showDesktop ? 0.08 : 0.18
            NSColor(white: 1, alpha: a).setFill(); NSRect(x: sd.minX + 2, y: 2, width: sd.width - 2, height: sd.height - 2).fill()
        }
    }

    private func drawButton(_ slot: NSRect, _ style: Theme.Button, stacked: Bool) {
        var box = slot.insetBy(dx: Theme.gap / 2, dy: 0)
        if stacked {  // Windows 7: a second button edge peeks out behind on the right
            box.size.width -= Theme.stackOffset
            let back = box.offsetBy(dx: Theme.stackOffset, dy: 0).insetBy(dx: 0, dy: Theme.stackOffset / 2)
            drawBox(back, style)
        }
        drawBox(box, style)
    }

    private func drawBox(_ box: NSRect, _ style: Theme.Button) {
        if BarGlass.current != .classic {
            // Rounded fill inside the bar, 4pt below the top (which has the bar's edge
            // lines) and 2pt above the screen edge, so both gaps look the same.
            var box = box; box.origin.y += 4; box.size.height -= 6
            let path = NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5)
            fillGradient(Theme.stops(style), in: box, clip: path)
            return
        }
        let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radius, yRadius: Theme.radius)
        fillGradient(Theme.stops(style), in: box, clip: path)
        Theme.border.setStroke(); path.lineWidth = 1; path.stroke()
    }

    private func icon(_ item: TaskItem) -> NSImage {
        if let i = icons[item.bundleID] { return i }
        // A pin lit by a process it launched keeps the pin's own icon.
        let i = (item.pinned ? nil : item.app?.icon) ?? NSWorkspace.shared.icon(forFile: item.url.path)
        icons[item.bundleID] = i
        return i
    }

    // MARK: mouse
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let t = tray.item(at: p)
        if tray.hover != t?.0.id { tray.hover = t?.0.id; toolTip = t?.0.tooltip; needsDisplay = true }
        let f = t == nil ? fixed(at: p) : nil
        if f != fixedHover { fixedHover = f; needsDisplay = true }
        if t == nil {
            let tip: String? = f == .taskView ? "Task View" : f == .showDesktop ? "Show desktop" : nil
            if toolTip != tip { toolTip = tip }
        }
        setHover(index(at: p))
    }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
    override func mouseExited(with e: NSEvent) { tray.hover = nil; fixedHover = nil; setHover(nil); needsDisplay = true }
    private func setHover(_ i: Int?) {
        if i != hover { hover = i; needsDisplay = true }
        // Window previews for running buttons (not while dragging one).
        if let i, drag == nil, apps.items.indices.contains(i), apps.items[i].running {
            let it = apps.items[i]
            Previews.shared.hover(app: it.app, name: it.name, anchor: screenRect(slot(i)))
        } else {
            Previews.shared.hover(app: nil, name: "", anchor: .zero)
        }
    }

    private func screenRect(_ r: NSRect) -> NSRect { window?.convertToScreen(convert(r, to: nil)) ?? r }

    override func mouseDown(with e: NSEvent) {
        Previews.shared.hideNow()
        let p = convert(e.locationInWindow, from: nil)
        if let (item, _) = tray.item(at: p) { tray.pressed = item.id; trayDragStart = p.x; needsDisplay = true; return }
        if let f = fixed(at: p) { Flyout.close(); fixedPressed = f; needsDisplay = true; return }
        pressed = index(at: p)
        if let i = pressed, apps.items[i].pinned { drag = (apps.items[i].bundleID, p.x, p.x) }
        needsDisplay = true
    }

    private var trayDragStart: CGFloat = 0
    override func mouseDragged(with e: NSEvent) {
        if let id = tray.pressed, tray.canHide(id) {  // drag a tray icon toward the ^ to hide it
            let p = convert(e.locationInWindow, from: nil)
            if tray.drag != nil || abs(p.x - trayDragStart) > 4 || p.y < 0 {
                tray.drag = (id, p.x - trayDragStart)
                tray.hover = tray.chevronRect.map { $0.insetBy(dx: -4, dy: 0).contains(NSPoint(x: p.x, y: max(p.y, 1))) } == true ? tray.chevron.id : nil
                needsDisplay = true
            }
            return
        }
        guard var d = drag else { return }
        d.x = convert(e.locationInWindow, from: nil).x
        drag = d; needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        defer { pressed = nil; drag = nil; fixedPressed = nil; needsDisplay = true }
        let p = convert(e.locationInWindow, from: nil)
        if let f = fixedPressed {
            if fixed(at: p) == f {
                Self.dock(f == .showDesktop ? "com.apple.showdesktop.awake" : "com.apple.expose.awake")
            }
            return
        }
        if let id = tray.pressed {
            tray.pressed = nil
            if tray.drag != nil {
                tray.drag = nil
                // Dropped on the ^, or up into the open hidden-icons flyout: hide it.
                let onChevron = tray.chevronRect.map { $0.insetBy(dx: -4, dy: 0).contains(NSPoint(x: p.x, y: max(p.y, 1))) } ?? false
                let intoFlyout = Flyout.current?.owner == tray.chevron.id && Flyout.current!.frame.contains(NSEvent.mouseLocation)
                if onChevron || intoFlyout { tray.setHidden(id, true) }
                else if tray.canMove(id), bounds.contains(p) { tray.move(id, toX: p.x) }  // reorder along the tray
                tray.hover = nil
                needsDisplay = true
                return
            }
            if let (item, r) = tray.item(at: p), item.id == id { item.click(anchor: screenRect(r)) }
            return
        }
        if let d = drag, abs(d.x - d.startX) > 6 {  // reorder among pinned buttons
            let pinnedCount = apps.items.filter(\.pinned).count
            let target = Int(((p.x - firstX) / Theme.pitch).rounded(.down))
            apps.movePinned(d.id, to: min(max(target, 0), pinnedCount - 1))
            return
        }
        guard let i = pressed, index(at: p) == i else { return }
        click(apps.items[i])
    }

    static func unminimize(_ pid: pid_t) {
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, 0.5)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &v) == .success,
              let wins = v as? [AXUIElement] else { return }
        for w in wins {
            var m: CFTypeRef?
            if AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &m) == .success, (m as? Bool) == true {
                AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            }
        }
    }

    /// Windows behaviour: launch; bring forward; or, if already in front, hide.
    func click(_ item: TaskItem) {
        if let a = item.app, a == NSWorkspace.shared.frontmostApplication, item.windows > 0 {
            a.hide(); return
        }
        // openApplication on a running app activates it and sends "reopen", so
        // an app with no windows (or hidden ones) shows one, like the Dock.
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
        item.app?.unhide()
        if item.isProcess || (item.app != nil && item.app?.bundleIdentifier == nil) {
            // A bare process (or one a pinned launcher started): bring it
            // forward rather than running the launcher again.
            // There's no "reopen" for a bare process, so un-minimize its
            // windows ourselves (Minecraft minimized to the Dock otherwise
            // has no way back).
            if let a = item.app { BarView.unminimize(a.processIdentifier) }
            item.app?.activate()
        } else if item.isApp {
            NSWorkspace.shared.openApplication(at: item.url, configuration: cfg)
        } else {  // a pinned file or folder: open it in its default app
            NSWorkspace.shared.open(item.url)
        }
    }

    override func rightMouseDown(with e: NSEvent) {
        Previews.shared.hideNow()
        if let (item, r) = tray.item(at: convert(e.locationInWindow, from: nil)) { item.rightClick(anchor: screenRect(r)); return }
        guard let i = index(at: convert(e.locationInWindow, from: nil)) else {
            // Empty bar: Vista Bar's own settings, like the Windows taskbar menu.
            let m = NSMenu()
            m.addItem(MenuAction("Taskbar settings…") { SettingsWindow.show() })
            m.addItem(.separator())
            // The LaunchAgent relaunches it.
            m.addItem(MenuAction("Restart Vista Bar") { NSApp.terminate(nil) })
            m.addItem(MenuAction("Exit Vista Bar") { Agent.exit() })
            NSMenu.popUpContextMenu(m, with: e, for: self)
            return
        }
        let item = apps.items[i]
        let m = NSMenu()
        let title = NSMenuItem(title: item.name, action: nil, keyEquivalent: ""); title.isEnabled = false
        m.addItem(title); m.addItem(.separator())
        if !item.running || item.bundleID == "com.apple.finder" {
            m.addItem(MenuAction(item.running ? "New window" : "Open") { [weak self] in self?.click(item) })
        }
        if !item.isProcess {
            m.addItem(MenuAction(item.pinned ? "Unpin from taskbar" : "Pin to taskbar") { [weak self] in
                self?.apps.setPinned(item.bundleID, !item.pinned)
            })
        }
        if let a = item.app {
            m.addItem(MenuAction("Quit") { a.terminate() })
        }
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }
}

/// NSMenuItem with a closure.
final class MenuAction: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}
