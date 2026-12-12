import AppKit
// Regenerate: swiftc -O tools/make-orb.swift -o /tmp/make-orb && /tmp/make-orb Resources/orb-sprite.png [body opacity, e.g. 0.5]
// Vista-style glass orb with a ⌘ glyph: 3 stacked frames (normal / hover / pressed), 106x80 frame layout, 75px orb, at scale S.
let S: CGFloat = 4
// Glass body opacity: below 1 the body is see-through so the blur behind the orb shows (BarGlass).
let BODY: CGFloat = Double(CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "1") ?? 1
let FW = 106 * S, FH = 80 * S, R = 37.5 * S
let W = Int(FW), H = Int(FH * 3)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// The see-through variant is colourless (grey) so whatever is behind the orb gives it its colour.
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    if BODY < 1 { let y = 0.3 * r + 0.59 * g + 0.11 * b; return CGColor(srgbRed: y, green: y, blue: y, alpha: a) }
    return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}
func radial(_ colors: [CGColor], _ locs: [CGFloat], _ p0: CGPoint, _ r0: CGFloat, _ p1: CGPoint, _ r1: CGFloat) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
    ctx.drawRadialGradient(g, startCenter: p0, startRadius: r0, endCenter: p1, endRadius: r1, options: [.drawsAfterEndLocation])
}
func linear(_ colors: [CGColor], _ locs: [CGFloat], _ p0: CGPoint, _ p1: CGPoint) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
    ctx.drawLinearGradient(g, start: p0, end: p1, options: [])
}
// glyph mask: SF Symbol "command"
func glyph(_ size: CGFloat) -> CGImage {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
    let sym = NSImage(systemSymbolName: "command", accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
    var rect = NSRect(origin: .zero, size: sym.size)
    return sym.cgImage(forProposedRect: &rect, context: nil, hints: nil)!
}
// frames top to bottom in the sprite: normal, hover, pressed (CG origin is bottom-left)
for (i, state) in ["normal", "hover", "pressed"].enumerated() {
    let oy = CGFloat(2 - i) * FH
    let ctr = CGPoint(x: FW / 2, y: oy + FH / 2)
    let hover = state == "hover", pressed = state == "pressed"
    let circle = CGRect(x: ctr.x - R, y: ctr.y - R, width: 2 * R, height: 2 * R)
    ctx.saveGState()
    // soft outer shadow + glow
    ctx.setShadow(offset: CGSize(width: 0, height: -1.5 * S), blur: 4 * S, color: c(0, 0, 0, 0.55))
    ctx.setFillColor(c(0.05, 0.12, 0.18)); ctx.fillEllipse(in: circle)
    ctx.restoreGState()
    if hover {  // outer cyan halo
        ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 7 * S, color: c(0.35, 0.85, 1, 0.9))
        ctx.setFillColor(c(0.05, 0.12, 0.18)); ctx.fillEllipse(in: circle); ctx.restoreGState()
    }
    // rim: metallic ring
    ctx.saveGState(); ctx.addEllipse(in: circle); ctx.clip()
    let rk: CGFloat = BODY < 1 ? 0.85 : 1   // glass variant: darker rim, to match the smoked bar
    linear([c(0.62 * rk, 0.78 * rk, 0.86 * rk), c(0.16, 0.30, 0.40), c(0.08, 0.16, 0.22), c(0.40 * rk, 0.66 * rk, 0.78 * rk)], [0, 0.35, 0.65, 1],
           CGPoint(x: ctr.x, y: ctr.y + R), CGPoint(x: ctr.x, y: ctr.y - R))
    ctx.restoreGState()
    // glass body
    let r2 = R - 3.2 * S
    let body = CGRect(x: ctr.x - r2, y: ctr.y - r2, width: 2 * r2, height: 2 * r2)
    if BODY < 1 {  // punch out the shadow fill so the body can be see-through
        ctx.saveGState(); ctx.setBlendMode(.clear); ctx.fillEllipse(in: body); ctx.restoreGState()
    }
    ctx.saveGState(); ctx.addEllipse(in: body); ctx.clip()
    let k: CGFloat = pressed ? 0.6 : 1, A = pressed ? min(1, BODY + 0.2) : BODY
    linear([c(0.10 * k, 0.20 * k, 0.30 * k, A), c(0.02, 0.05 * k, 0.09 * k, A), c(0.01, 0.04, 0.07, A)], [0, 0.55, 1],
           CGPoint(x: ctr.x, y: ctr.y + r2), CGPoint(x: ctr.x, y: ctr.y - r2))
    // bottom glow (Vista's cyan underlight)
    let ga: CGFloat = (hover ? 1 : pressed ? 0.45 : 0.75) * (BODY < 1 ? 0.85 : 1)
    radial([c(0.30, 0.90, 1, ga), c(0.10, 0.55, 0.85, ga * 0.55), c(0.02, 0.20, 0.40, 0)], [0, 0.45, 1],
           CGPoint(x: ctr.x, y: ctr.y - r2 * 1.05), 0, CGPoint(x: ctr.x, y: ctr.y - r2 * 1.05), r2 * 1.25)
    if BODY < 1 {  // sphere shading: edges fall off into shadow so the glass reads as a dome
        radial([c(0, 0, 0, 0), c(0, 0, 0, 0.12), c(0, 0, 0, 0.55)], [0, 0.6, 1],
               CGPoint(x: ctr.x, y: ctr.y + r2 * 0.15), 0, ctr, r2)
        // light caught along the lower inside edge, as in a glass marble
        ctx.saveGState()
        ctx.addEllipse(in: body.insetBy(dx: 1.2 * S, dy: 1.2 * S)); ctx.addEllipse(in: body.insetBy(dx: 3.2 * S, dy: 3.2 * S).offsetBy(dx: 0, dy: 1.6 * S))
        ctx.clip(using: .evenOdd)
        linear([c(1, 1, 1, 0), c(1, 1, 1, 0), c(1, 1, 1, 0.28)], [0, 0.5, 1],
               CGPoint(x: ctr.x, y: ctr.y + r2), CGPoint(x: ctr.x, y: ctr.y - r2))
        ctx.restoreGState()
    }
    // glyph
    let gi = glyph(r2 * 0.95)
    let gs = CGSize(width: CGFloat(gi.width), height: CGFloat(gi.height))
    let scale = (r2 * 1.02) / max(gs.width, gs.height)
    let gr = CGRect(x: ctr.x - gs.width * scale / 2, y: ctr.y - gs.height * scale / 2 + (pressed ? -0.6 * S : 0.3 * S),
                    width: gs.width * scale, height: gs.height * scale)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: (hover ? 6 : 3.5) * S, color: c(0.45, 0.85, 1, hover ? 1 : 0.7))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.clip(to: gr, mask: gi)
    linear([c(1, 1, 1), c(0.86, 0.94, 1), c(0.62, 0.84, 0.98)], [0, 0.5, 1],
           CGPoint(x: gr.midX, y: gr.maxY), CGPoint(x: gr.midX, y: gr.minY))
    ctx.endTransparencyLayer()
    ctx.restoreGState()
    // top gloss
    // glass variant: a tighter, higher cap that follows the dome
    let gw = r2 * (BODY < 1 ? 1.3 : 1.55), gh = r2 * (BODY < 1 ? 0.78 : 1.0)
    let gloss = CGRect(x: ctr.x - gw / 2, y: ctr.y + r2 * (BODY < 1 ? 0.16 : 0.02), width: gw, height: gh)
    ctx.saveGState(); ctx.addEllipse(in: gloss); ctx.clip()
    let ta: CGFloat = (pressed ? 0.30 : 0.55) * (BODY < 1 ? 0.75 : 1)   // glass variant: faint gloss, no white shine
    linear([c(1, 1, 1, ta), c(1, 1, 1, ta * 0.35), c(1, 1, 1, 0.02)], [0, 0.55, 1],
           CGPoint(x: ctr.x, y: gloss.maxY), CGPoint(x: ctr.x, y: gloss.minY))
    ctx.restoreGState()
    ctx.restoreGState()
    // inner edge line
    ctx.setStrokeColor(c(0, 0, 0, 0.6)); ctx.setLineWidth(0.8 * S); ctx.strokeEllipse(in: body.insetBy(dx: 0.4 * S, dy: 0.4 * S))
    ctx.setStrokeColor(c(1, 1, 1, BODY < 1 ? 0.22 : 0.25)); ctx.setLineWidth(0.6 * S); ctx.strokeEllipse(in: circle.insetBy(dx: 0.3 * S, dy: 0.3 * S))
}
let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("ok \(W)x\(H)")
