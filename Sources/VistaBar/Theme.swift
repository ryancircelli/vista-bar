import AppKit

/// Every size is a fraction of the bar height, following Windhawk's Windows 7
/// proportions (40px bar, 50px button pitch, 24px icons), with full-height
/// button outlines separated by a small gap.
enum Theme {
    static let bar: CGFloat = 48
    static let pitch = (bar * 1.25).rounded()           // button slot width
    static let gap: CGFloat = 2                          // between outlines
    static let icon = (bar * 0.79).rounded()             // icon size
    static let radius: CGFloat = 3
    static let orb = (bar * 1.37).rounded()              // orb diameter (Vista: 41px orb on a 30px bar)
    static let orbSlot = (orb * 1.3).rounded()           // room for the orb before the first button
    static let stackOffset: CGFloat = 3                  // second outline behind a multi-window button
    /// Selawik: Microsoft's open-source (OFL) metric match for Segoe UI, Vista's font.
    static let clockFont: NSFont = {
        let size = (bar * 0.26).rounded()
        if let url = Bundle.main.url(forResource: "selawik", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return NSFont(name: "Selawik", size: size) ?? .systemFont(ofSize: size)
    }()
    static let taskView = (bar * 1.0).rounded()          // Task View (Mission Control) button after the orb
    static let showDesktop: CGFloat = 15                  // Windows 7 Show Desktop strip at the far right
    static var trayMargin: CGFloat { 4 + (Settings.showDesktop ? showDesktop : 0) }  // tray to the screen's right edge
    static let trayItem = (bar * 0.6).rounded()          // tray icon slot width
    static let trayGlyph = (bar * 0.33).rounded()        // tray SF Symbol point size

    // Windhawk windows-11-taskbar-styler, Windows7 preset, aeroOpacity 0.
    static let border = NSColor(argb: 0x40FFFFFF)
    // Darker than the stock Windhawk fill for higher contrast against bright wallpapers.
    static let barStops: [(CGFloat, UInt32)] = [(0, 0xE04A4A4A), (0.5, 0xE0222222), (0.5, 0xE6000000), (1, 0xEE000000)]
    static let barSpan = 35 * bar / 40                   // the bar gradient is absolute: 0..35px of a 40px bar
    static let strokeTop = NSColor(argb: 0xE5303030), strokeSecond = NSColor(argb: 0xD0808080)

    enum Button { case running, active, hover, activeHover }
    static func stops(_ b: Button) -> [(CGFloat, UInt32)] {
        if BarGlass.current != .classic {
            // Glass bar: flat lifts/darkening of the colour behind; no white
            // gloss, no blue.
            switch b {
            case .running: return [(0, 0x12FFFFFF), (1, 0x0AFFFFFF)]
            case .hover: return [(0, 0x34FFFFFF), (1, 0x24FFFFFF)]
            case .active: return [(0, 0x2CFFFFFF), (1, 0x1CFFFFFF)]
            case .activeHover: return [(0, 0x40FFFFFF), (1, 0x2CFFFFFF)]
            }
        }
        switch b {
        case .hover: return [(0, 0x73FFFFFF), (0.5, 0x2BFFFFFF), (0.5, 0x202C7ECC), (1, 0x802C7ECC)]
        case .active: return [(0, 0x66000000), (0.5, 0x60000000), (0.5, 0x8C000000), (1, 0x8C000000)]
        case .activeHover: return [(0, 0x55000000), (0.5, 0x50000000), (0.5, 0x7A000000), (1, 0x7A000000)]
        case .running: return [(0, 0x59FFFFFF), (0.5, 0x1BFFFFFF), (0.5, 0x00FFFFFF), (1, 0x00FFFFFF)]
        }
    }
}

extension NSColor {
    convenience init(argb v: UInt32) {
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: CGFloat(v >> 24) / 255)
    }
}

/// Vertical gradient drawn top-to-bottom over `rect` (flipped view coordinates).
/// Stops at the same offset make the hard Aero midline.
func fillGradient(_ stops: [(CGFloat, UInt32)], in rect: NSRect, span: CGFloat? = nil, clip: NSBezierPath? = nil) {
    var locs = stops.map(\.0)
    for i in locs.indices.dropLast() where locs[i] == locs[i + 1] { locs[i] -= 0.0001 }
    guard let g = NSGradient(colors: stops.map { NSColor(argb: $0.1) }, atLocations: locs, colorSpace: .sRGB)
    else { return }
    NSGraphicsContext.saveGraphicsState()
    (clip ?? NSBezierPath(rect: rect)).addClip()
    let h = span ?? rect.height
    g.draw(from: NSPoint(x: rect.minX, y: rect.minY), to: NSPoint(x: rect.minX, y: rect.minY + h), options: [.drawsAfterEndingLocation])
    NSGraphicsContext.restoreGraphicsState()
}
