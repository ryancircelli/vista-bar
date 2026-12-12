import AppKit
import SwiftUI

/// One icon in the notification area (right end of the bar).
/// Coordinates: `draw` gets a rect in the bar's flipped view space; `click`
/// gets the item's rect in screen space, for anchoring a flyout.
protocol TrayItem: AnyObject {
    var id: String { get }
    var width: CGFloat { get }
    var tooltip: String? { get }
    /// Set by the tray; call it when the icon needs redrawing.
    var redraw: () -> Void { get set }
    func draw(in r: NSRect)
    func click(anchor: NSRect)
    func rightClick(anchor: NSRect)
}

extension TrayItem {
    var width: CGFloat { Theme.trayItem }
    func rightClick(anchor: NSRect) { click(anchor: anchor) }
}

/// Draws an SF Symbol (or any template image) white, centred, with the same
/// soft shadow as the clock so it reads on the glass.
func drawTrayGlyph(_ name: String, in r: NSRect, size: CGFloat = Theme.trayGlyph, alpha: CGFloat = 1, variable: Double? = nil) {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
        .applying(.init(paletteColors: [.white]))
    let base = variable.map { NSImage(systemSymbolName: name, variableValue: $0, accessibilityDescription: nil) }
        ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)
    guard let img = base?.withSymbolConfiguration(cfg) else { return }
    drawTrayImage(img, in: r, alpha: alpha)
}

func drawTrayImage(_ img: NSImage, in r: NSRect, maxSide: CGFloat = Theme.trayGlyph + 4, alpha: CGFloat = 1) {
    let s = img.size, k = min(maxSide / max(s.width, 1), maxSide / max(s.height, 1), 1.5)
    let w = s.width * k, h = s.height * k
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowColor = NSColor(white: 0, alpha: 0.8); sh.shadowBlurRadius = 2; sh.shadowOffset = .zero; sh.set()
    img.draw(in: NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h), from: .zero,
             operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
}

/// Empty gap between the leading widgets and the icons.
private final class TraySpacer: TrayItem {
    let id = "spacer"
    var redraw: () -> Void = {}
    var width: CGFloat { 6 }
    var tooltip: String? { nil }
    func draw(in r: NSRect) {}
    func click(anchor: NSRect) {}
    func rightClick(anchor: NSRect) {}
}

/// Lays out tray items right-to-left from the clock and handles their mouse.
/// Like Windows 7, icons can be dragged into the "hidden icons" area behind the
/// ^ button (and dragged back out of it); the choice is remembered per item.
final class Tray {
    static let changed = Notification.Name("VistaTrayChanged")
    var items: [TrayItem] = [] { didSet { items.forEach { $0.redraw = { [weak self] in self?.changed() } }; changed() } }
    var onChange: () -> Void = {}
    private(set) var rects: [(TrayItem, NSRect)] = []
    var hover: String?, pressed: String?
    /// Icon being dragged along the bar: its id and horizontal offset.
    var drag: (id: String, dx: CGFloat)?
    private(set) lazy var chevron = OverflowItem(tray: self)
    /// Items that never hide (the clock, and the ^ button itself).
    private let pinnedIDs: Set<String> = ["clock", "overflow", "nowplaying"]
    /// Widgets that sit left of the ^ button and every icon (Now Playing).
    private let leadingIDs: Set<String> = ["nowplaying"]

    private var hiddenIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "trayHidden") ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: "trayHidden") }
    }
    func canHide(_ id: String) -> Bool { !pinnedIDs.contains(id) }
    func isHidden(_ id: String) -> Bool { hiddenIDs.contains(id) }
    var hiddenItems: [TrayItem] { items.filter { isHidden($0.id) } }
    func setHidden(_ id: String, _ hidden: Bool) {
        guard canHide(id) else { return }
        var h = hiddenIDs
        if hidden { h.insert(id) } else { h.remove(id) }
        hiddenIDs = h
        changed()
    }

    /// User's drag order for icons (ids); icons not in it keep their menu-bar position.
    private var savedOrder: [String] {
        get { UserDefaults.standard.stringArray(forKey: "trayOrder") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "trayOrder") }
    }
    func canMove(_ id: String) -> Bool { canHide(id) && !leadingIDs.contains(id) && id != "spacer" }
    private func ordered(_ list: [TrayItem]) -> [TrayItem] {
        let saved = Dictionary(savedOrder.enumerated().map { ($1, Double($0)) }, uniquingKeysWith: { a, _ in a })
        var last = -1.0
        let ranked = list.map { item -> (TrayItem, Double) in
            if !canMove(item.id) { return (item, .infinity) }  // clock stays at the end
            last = saved[item.id] ?? last + 0.001
            return (item, last)
        }
        return ranked.enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }
    /// Drop a dragged icon at bar x-position `x`.
    func move(_ id: String, toX x: CGFloat) {
        let shown = rects.filter { canMove($0.0.id) && $0.0.id != id }.sorted { $0.1.minX < $1.1.minX }  // left to right
        let before = shown.filter { $0.1.midX < x }.count
        var ids = shown.map(\.0.id)
        ids.insert(id, at: before)
        savedOrder = ids + savedOrder.filter { !ids.contains($0) }
        changed()
    }

    func changed() {
        onChange()
        NotificationCenter.default.post(name: Tray.changed, object: self)
    }

    /// Lays out in `bounds`, ending at `right`. Returns the tray's left edge.
    @discardableResult func layout(in bounds: NSRect, right: CGFloat) -> CGFloat {
        var shown = ordered(items.filter { !isHidden($0.id) && !leadingIDs.contains($0.id) })
        if !hiddenItems.isEmpty || drag != nil { shown.insert(chevron, at: 0) }
        let leading = items.filter { leadingIDs.contains($0.id) && $0.width > 0 }
        if !leading.isEmpty { shown = leading + [TraySpacer()] + shown }
        var x = right
        rects = shown.reversed().map { item in
            x -= item.width
            return (item, NSRect(x: x, y: 0, width: item.width, height: bounds.height))
        }
        return x
    }

    func draw() {
        for (item, var r) in rects {
            let dragging = drag?.id == item.id
            if dragging { r.origin.x += drag!.dx }
            let flyoutOpen = Flyout.current?.owner == item.id  // stays lit while its flyout is up
            if hover == item.id || pressed == item.id || flyoutOpen || (drag != nil && item.id == chevron.id && hover == chevron.id) {
                let box = r.insetBy(dx: 1, dy: 3)
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radius, yRadius: Theme.radius)
                fillGradient(Theme.stops(pressed == item.id && !dragging ? .active : .hover), in: box, clip: path)
                if BarGlass.current == .classic { Theme.border.setStroke(); path.stroke() }
            }
            item.draw(in: r)
        }
    }

    func item(at p: NSPoint) -> (TrayItem, NSRect)? { rects.first { $0.0.id != "spacer" && $0.1.contains(p) } }
    var chevronRect: NSRect? { rects.first { $0.0.id == chevron.id }?.1 }
}

/// Renders a tray item on its own (overflow grid, drag ghost).
func trayImage(_ item: TrayItem, size: NSSize) -> NSImage {
    NSImage(size: size, flipped: true) { r in item.draw(in: r); return true }
}

/// The ^ button that opens the hidden-icons flyout.
final class OverflowItem: TrayItem {
    let id = "overflow"
    var redraw: () -> Void = {}
    var tooltip: String? { "Show hidden icons" }
    var width: CGFloat { (Theme.trayItem * 0.8).rounded() }  // room around the small ^ for the pressed box
    unowned let tray: Tray
    init(tray: Tray) { self.tray = tray }

    func draw(in r: NSRect) {
        let open = Flyout.current?.owner == id
        drawTrayGlyph(open ? "chevron.down" : "chevron.up", in: r, size: Theme.trayGlyph * 0.5)
    }

    func click(anchor: NSRect) {
        // Windows 7 keeps the hidden-icons box roughly square: 5 icons → 3 + 2.
        let n = max(tray.hiddenItems.count, 1)
        let cols = Int(ceil(Double(n).squareRoot()))
        let w = CGFloat(cols) * OverflowGridView.cellSize(tray).width + 24  // + FlyoutChrome padding
        Flyout.toggle(owner: id, anchor: anchor, width: w) { OverflowGrid(tray: tray, cols: cols) }
        tray.changed()  // flip the chevron
    }
}

/// SwiftUI wrapper so the AppKit grid sits inside the glass flyout.
struct OverflowGrid: NSViewRepresentable {
    let tray: Tray
    let cols: Int
    func makeNSView(context: Context) -> OverflowGridView { OverflowGridView(tray: tray, cols: cols) }
    func updateNSView(_ v: OverflowGridView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView v: OverflowGridView, context: Context) -> CGSize? { v.intrinsicContentSize }
}

/// The hidden icons: click to use, drag back onto the bar to show again.
final class OverflowGridView: NSView {
    unowned let tray: Tray
    let cols: Int
    private var hover: String?
    private var down: (id: String, start: NSPoint)?
    private var ghost: NSPanel?
    /// Every cell is as wide as the widest hidden icon (some menu bar icons are wide).
    static func cellSize(_ tray: Tray) -> NSSize {
        NSSize(width: max(Theme.trayItem, tray.hiddenItems.map(\.width).max() ?? 0) + 4, height: Theme.bar * 0.8)
    }
    private var cell: NSSize { Self.cellSize(tray) }

    init(tray: Tray, cols: Int) {
        self.tray = tray; self.cols = cols
        super.init(frame: .zero)
        NotificationCenter.default.addObserver(forName: Tray.changed, object: tray, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.tray.hiddenItems.isEmpty && self.ghost == nil { Flyout.close(); return }
            self.invalidateIntrinsicContentSize(); self.needsDisplay = true; Flyout.refit()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize {
        let rows = max(1, (tray.hiddenItems.count + cols - 1) / cols)
        return NSSize(width: CGFloat(cols) * cell.width, height: CGFloat(rows) * cell.height)
    }
    private func rect(_ i: Int) -> NSRect {
        NSRect(x: CGFloat(i % cols) * cell.width, y: CGFloat(i / cols) * cell.height, width: cell.width, height: cell.height)
    }
    private func hit(_ p: NSPoint) -> (TrayItem, NSRect)? {
        for (i, it) in tray.hiddenItems.enumerated() where rect(i).contains(p) { return (it, rect(i)) }
        return nil
    }

    override func draw(_ dirty: NSRect) {
        for (i, it) in tray.hiddenItems.enumerated() {
            let r = rect(i)
            if hover == it.id && ghost == nil {
                let box = r.insetBy(dx: 1, dy: 1)
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radius, yRadius: Theme.radius)
                fillGradient(Theme.stops(down?.id == it.id ? .active : .hover), in: box, clip: path)
                Theme.border.setStroke(); path.stroke()
            }
            if ghost != nil && down?.id == it.id { continue }  // it's on the cursor
            it.draw(in: r)
        }
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let h = hit(convert(e.locationInWindow, from: nil))
        if hover != h?.0.id { hover = h?.0.id; toolTip = h?.0.tooltip; needsDisplay = true }
    }
    override func mouseExited(with e: NSEvent) { hover = nil; needsDisplay = true }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let (it, _) = hit(p) { down = (it.id, p); needsDisplay = true }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let d = down, let it = tray.hiddenItems.first(where: { $0.id == d.id }) else { return }
        let p = convert(e.locationInWindow, from: nil)
        if ghost == nil, hypot(p.x - d.start.x, p.y - d.start.y) > 4 {
            let g = NSPanel(contentRect: NSRect(origin: .zero, size: cell), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            g.isOpaque = false; g.backgroundColor = .clear; g.level = .popUpMenu + 1; g.ignoresMouseEvents = true
            g.contentView = NSImageView(image: trayImage(it, size: cell))
            ghost = g; g.orderFrontRegardless(); needsDisplay = true
        }
        if let g = ghost {
            let m = NSEvent.mouseLocation
            g.setFrameOrigin(NSPoint(x: m.x - cell.width / 2, y: m.y - cell.height / 2))
        }
    }

    override func mouseUp(with e: NSEvent) {
        defer {
            down = nil; ghost?.orderOut(nil); ghost = nil; needsDisplay = true
            if tray.hiddenItems.isEmpty { Flyout.close() }
        }
        guard let d = down else { return }
        if ghost != nil {  // dropped: onto the bar → show it there again
            let m = NSEvent.mouseLocation
            if let s = NSScreen.screens.first, m.y < s.frame.minY + Theme.bar { tray.setHidden(d.id, false) }
            return
        }
        let p = convert(e.locationInWindow, from: nil)
        if let (it, r) = hit(p), it.id == d.id, let w = window {
            it.click(anchor: w.convertToScreen(convert(r, to: nil)))
        }
    }

    override func rightMouseDown(with e: NSEvent) {
        guard let (it, r) = hit(convert(e.locationInWindow, from: nil)) else { return }
        it.rightClick(anchor: window?.convertToScreen(convert(r, to: nil)) ?? r)
    }
}
