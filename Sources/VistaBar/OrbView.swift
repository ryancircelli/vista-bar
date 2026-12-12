import AppKit

/// The Start orb: Vista-style glass ⌘ orb (normal / hover / pressed, stacked in one sprite; tools/make-orb.swift),
/// round hit area, opens the Start menu on click (lit while it's open).
final class OrbView: NSView {
    /// Coloured (opaque) or glass sprite, per the Start button setting; both cached once loaded.
    private static var cache: [Bool: [NSImage]] = [:]
    private static var frames: [NSImage] {
        let opaque = BarGlass.orbBodyOpaque
        if let f = cache[opaque] { return f }
        let f = load(opaque ? "orb-sprite.png" : "orb-sprite-glass.png")
        cache[opaque] = f
        return f
    }
    private static func load(_ sprite: String) -> [NSImage] {
        let candidates = [Bundle.main.resourceURL?.appendingPathComponent(sprite),
                          URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                              .appendingPathComponent("../../Resources/" + sprite)]
        guard let url = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let rep = NSImage(contentsOf: url)?.representations.first as? NSBitmapImageRep,
              let cg = rep.cgImage else { return [] }
        let fh = cg.height / 3
        return (0..<3).compactMap { i in
            guard let crop = cg.cropping(to: CGRect(x: 0, y: i * fh, width: cg.width, height: fh)) else { return nil }
            return NSImage(cgImage: crop, size: .zero)
        }
    }
    /// The sprite frame has transparent margins; this is the orb's share of it,
    /// measured from the art (75px orb in a 106x80 frame).
    private static let orbFraction: CGFloat = 75.0 / 106.0

    private enum State: Int { case normal, hover, pressed }
    private var state = State.normal { didSet { if state != oldValue { needsDisplay = true } } }
    private var shown: State { state == .normal && StartMenu.isOpen ? .hover : state }
    private var observer: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: StartMenu.visibilityChanged, object: nil, queue: .main) { [weak self] _ in
            self?.needsDisplay = true
        }
    }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var center: NSPoint { NSPoint(x: bounds.midX, y: Theme.bar / 2) }  // bar centre, from the screen edge

    override func draw(_ r: NSRect) {
        guard Self.frames.count == 3 else { return }
        let img = Self.frames[shown.rawValue]
        let w = Theme.orb / Self.orbFraction, h = w * img.size.height / img.size.width
        let r = NSRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        // Darkness setting: 0.5 is the art as drawn; below fades the orb,
        // above shades it toward black (only where the sprite has pixels).
        let k = Settings.orbDarkness
        if k <= 0.5 {
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: max(0.15, k / 0.5))
        } else {
            let shaded = NSImage(size: img.size, flipped: false) { b in
                img.draw(in: b)
                NSColor(white: 0, alpha: CGFloat(k - 0.5) / 0.5 * 0.85).setFill()
                b.fill(using: .sourceAtop)
                return true
            }
            shaded.draw(in: r)
        }
    }

    private func inside(_ p: NSPoint) -> Bool { hypot(p.x - center.x, p.y - center.y) <= Theme.orb / 2 }
    override func hitTest(_ p: NSPoint) -> NSView? { inside(convert(p, from: superview)) ? self : nil }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { state = inside(convert(e.locationInWindow, from: nil)) ? .hover : .normal }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
    override func mouseExited(with e: NSEvent) { state = .normal }
    override func mouseDown(with e: NSEvent) { state = .pressed }
    override func rightMouseDown(with e: NSEvent) {
        guard inside(convert(e.locationInWindow, from: nil)) else { return }
        let m = NSMenu()
        m.addItem(MenuAction("Properties") { SettingsWindow.show() })
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }
    override func mouseUp(with e: NSEvent) {
        let over = inside(convert(e.locationInWindow, from: nil))
        state = over ? .hover : .normal
        if over { StartMenu.toggle() }
    }

    /// Cmd+Space, tagged so StartKey lets it through to Spotlight (needs our Accessibility grant, which the window guard asks for).
    static func openSpotlight() {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: down)
            e?.flags = .maskCommand
            e?.setIntegerValueField(.eventSourceUserData, value: StartKey.passThrough)
            e?.post(tap: .cghidEventTap)
        }
    }
}
