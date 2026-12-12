import AppKit

/// What sits behind the taskbar's drawing. `defaults write <bundle id> BarGlass aero|liquid|classic`.
enum BarGlass: String {
    case aero, liquid, classic
    static var current: BarGlass { BarGlass(rawValue: UserDefaults.standard.string(forKey: "BarGlass") ?? "") ?? .aero }

    /// Wraps the bar view: a backdrop (blur or Liquid Glass) with the bar drawn on top.
    static func host(_ bar: NSView) -> NSView {
        let box = NSView()
        // The backdrop goes in a holder with a hole under a glass orb: the orb's
        // own backdrop sees through to the desktop instead of picking up the
        // bar's blur and saturation.
        let back = OrbHole(); back.autoresizingMask = [.width, .height]
        // Zero frames all round, so a re-host (settings changed) autoresizes
        // the bar with its backdrop from the same starting size.
        bar.frame = .zero
        bar.autoresizingMask = [.width, .height]
        switch current {
        case .classic:
            return bar
        case .aero where UserDefaults.standard.string(forKey: "BarGlassBackdrop") != "material" && ClearGlass.make() != nil:
            let g = ClearGlass.make(sheen: true)!
            g.autoresizingMask = [.width, .height]
            back.addSubview(g)
        case .aero:
            let blur = NSVisualEffectView()
            blur.material = material
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.appearance = NSAppearance(named: UserDefaults.standard.bool(forKey: "BarGlassLight") ? .vibrantLight : .vibrantDark)
            blur.autoresizingMask = [.width, .height]
            back.addSubview(blur)
        case .liquid:
            if #available(macOS 26, *) {
                // Liquid Glass alone greys and frosts what's behind; giving it our
                // clear, saturated backdrop to look through keeps the colour.
                if let under = ClearGlass.make() {
                    under.autoresizingMask = [.width, .height]
                    back.addSubview(under)
                }
                let glass = NSGlassEffectView()
                glass.cornerRadius = 0
                glass.style = .clear
                glass.autoresizingMask = [.width, .height]
                back.addSubview(glass)
                if let sheen = ClearGlass.make(sheen: true, base: false) {
                    sheen.autoresizingMask = [.width, .height]
                    back.addSubview(sheen)
                }
            } else { return bar }
        }
        box.addSubview(back)
        box.addSubview(bar)
        return box
    }

    /// Masks its contents everywhere except a circle where a glass orb sits.
    private final class OrbHole: NSView {
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            guard Settings.orbIsGlass else { layer?.mask = nil; return }
            let d = Theme.orb - 6, c = CGPoint(x: Theme.orbSlot / 2, y: bounds.height / 2)
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addEllipse(in: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
            let m = (layer?.mask as? CAShapeLayer) ?? CAShapeLayer()
            m.frame = bounds; m.fillRule = .evenOdd; m.path = path
            layer?.mask = m
        }
    }

    /// The orb: a round backdrop under its see-through glass body.
    static func hostOrb(_ orb: NSView, center: NSPoint, diameter d: CGFloat) -> NSView {
        let box = PassThrough(frame: orb.frame)
        let frame = NSRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        switch Settings.orbIsGlass {
        case false: return orb
        case true:
            // The orb gets clearer, more colourful glass than the bar so it
            // stands out (and no Liquid Glass frosting on top).
            if let g = ClearGlass.make(frame: frame, blur: Settings.orbBlur, saturation: Settings.orbSaturation) {
                g.layer?.cornerRadius = d / 2; g.layer?.masksToBounds = true
                box.addSubview(g)
            } else {
                let blur = NSVisualEffectView(frame: frame)
                blur.material = material; blur.blendingMode = .behindWindow; blur.state = .active
                blur.appearance = NSAppearance(named: .vibrantDark)
                blur.maskImage = NSImage(size: frame.size, flipped: false) { r in NSBezierPath(ovalIn: r).fill(); return true }
                box.addSubview(blur)
            }
        }
        orb.autoresizingMask = [.width, .height]
        box.addSubview(orb)
        return box
    }
    /// Container whose backdrop never takes clicks (only the orb view does).
    private final class PassThrough: NSView {
        override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v === self || !(v is OrbView) ? nil : v }
    }
    /// Sprite body opacity per style: classic is solid, glass styles see-through.
    static var orbBodyOpaque: Bool { !Settings.orbIsGlass }

    static var material: NSVisualEffectView.Material {
        NSVisualEffectView.Material(rawValue: UserDefaults.standard.integer(forKey: "BarGlassMaterial")) ?? .hudWindow
    }

    /// Fill drawn by the bar itself over the backdrop.
    static var stops: [(CGFloat, UInt32)] {
        switch current {
        case .classic: return Settings.darken(Theme.barStops, Settings.barDarkness)
        case .aero, .liquid: return Settings.darken(glassStops, Settings.barDarkness)
        }
    }
    // Colourless smoke (the colour comes from what's behind) shaded like a
    // cylinder: darkest at the top and bottom edges, lightest a third of the
    // way down, so the bar looks rounded.
    private static let glassStops: [(CGFloat, UInt32)] = [(0, 0x88000000), (0.3, 0x58000000), (0.6, 0x68000000), (1, 0x90000000)]
}

/// Clear glass: Core Animation's private backdrop layer (what NSVisualEffectView
/// is built on) with our own light blur and a saturation boost, and none of the
/// grey frosting the public materials add. nil if the private classes are gone.
final class ClearGlass: NSView {
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let band = layer?.value(forKey: "vistaSheen") as? CALayer {
            band.frame = layer!.bounds; band.mask?.frame = band.bounds
        }
        CATransaction.commit()
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    static var blur: Double { UserDefaults.standard.object(forKey: "BarGlassBlur") as? Double ?? 10 }
    static var saturation: Double { UserDefaults.standard.object(forKey: "BarGlassSaturation") as? Double ?? 1.8 }

    /// `base: false` gives just the sheen, for laying over Liquid Glass.
    static func make(frame: NSRect = .zero, sheen: Bool = false, base: Bool = true, blur blurRadius: Double? = nil, saturation satAmount: Double? = nil) -> ClearGlass? {
        guard let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type,
              let filterClass = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
        func filter(_ type: String) -> NSObject? {
            let sel = NSSelectorFromString("filterWithType:")
            guard filterClass.responds(to: sel) else { return nil }
            return filterClass.perform(sel, with: type)?.takeUnretainedValue() as? NSObject
        }
        guard let blur = filter("gaussianBlur"), let sat = filter("colorSaturate") else { return nil }
        blur.setValue(blurRadius ?? Self.blur, forKey: "inputRadius")
        blur.setValue(true, forKey: "inputNormalizeEdges")
        sat.setValue(satAmount ?? Self.saturation, forKey: "inputAmount")
        let layer = base ? backdropClass.init() : CALayer()
        if base {
            layer.setValue(true, forKey: "windowServerAware")   // sample what's behind the window
            layer.setValue("vista-bar", forKey: "groupName")
            layer.filters = (blurRadius ?? Self.blur) > 0 ? [blur, sat] : [sat]
        }
        // Sheen: a soft band near the top where the same backdrop is brightened,
        // so the highlight is the colour behind the glass, not white. With the
        // dark edges this makes the bar read as a rounded glass tube.
        if sheen, let blur2 = filter("gaussianBlur"), let sat2 = filter("colorSaturate"), let bright = filter("colorBrightness") {
            blur2.setValue(Self.blur, forKey: "inputRadius"); blur2.setValue(true, forKey: "inputNormalizeEdges")
            sat2.setValue(Self.saturation, forKey: "inputAmount")
            bright.setValue(0.08, forKey: "inputAmount")
            let band = backdropClass.init()
            band.setValue(true, forKey: "windowServerAware")
            band.setValue("vista-bar-sheen", forKey: "groupName")
            band.filters = [blur2, sat2, bright]
            band.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            let mask = CAGradientLayer()
            mask.colors = [NSColor(white: 0, alpha: 0).cgColor, NSColor(white: 0, alpha: 1).cgColor, NSColor(white: 0, alpha: 0.25).cgColor, NSColor(white: 0, alpha: 0).cgColor]
            mask.locations = [0.38, 0.72, 0.9, 1]   // layer y runs bottom to top
            mask.startPoint = CGPoint(x: 0.5, y: 0); mask.endPoint = CGPoint(x: 0.5, y: 1)
            mask.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            band.mask = mask
            layer.addSublayer(band)
            layer.setValue(band, forKey: "vistaSheen")
        }
        let v = ClearGlass(frame: frame)
        v.layer = layer
        v.wantsLayer = true
        return v
    }
}

extension NSWindow {
    /// The orb's window (its OrbView may sit inside a glass backdrop container).
    var isOrbWindow: Bool { contentView is OrbView || contentView?.subviews.contains { $0 is OrbView } == true }
}

/// The bar's glass for SwiftUI (the Start menu), in the current BarGlass style.
import SwiftUI
struct BarGlassBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        switch BarGlass.current {
        case .classic:
            let v = NSVisualEffectView(); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active
            v.autoresizingMask = [.width, .height]; box.addSubview(v)
        case .aero, .liquid:
            if let g = ClearGlass.make() { g.autoresizingMask = [.width, .height]; box.addSubview(g) }
            if BarGlass.current == .liquid, #available(macOS 26, *) {
                let glass = NSGlassEffectView(); glass.cornerRadius = 0; glass.style = .clear
                glass.autoresizingMask = [.width, .height]; box.addSubview(glass)
            }
        }
        return box
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
