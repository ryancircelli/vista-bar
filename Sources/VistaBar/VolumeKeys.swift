import AppKit
import SwiftUI
import CoreAudio

/// Volume Up/Down keys step 1% instead of macOS's 1/16 (6.25%), and speed up
/// while held (1% -> 2% -> 5% per repeat). Mute and the brightness keys are
/// handled here too so every one of them shows the Vista HUD instead of
/// macOS's. Holding a modifier (Option opens Sound/Displays settings,
/// Option+Shift fine-steps) passes the key through to macOS untouched.
final class VolumeKeys {
    static let shared = VolumeKeys()
    private var tap: CFMachPort?
    private var repeats = 0

    /// Step in whole percent for the nth auto-repeat of a held key.
    private static func step(forRepeat n: Int) -> Float {
        n < 6 ? 1 : n < 14 ? 2 : 5
    }

    func start() {
        guard tap == nil else { return }
        let mask = CGEventMask(1) << 14  // NSEvent.EventType.systemDefined
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = VolumeKeys.shared.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return VolumeKeys.shared.handle(event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: nil)
        guard let tap else { NSLog("VolumeKeys: no event tap (Accessibility?)"); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }

    /// true = consumed.
    private func handle(_ cg: CGEvent) -> Bool {
        guard let e = NSEvent(cgEvent: cg), e.type == .systemDefined, e.subtype.rawValue == 8 else { return false }
        let key = (e.data1 & 0xFFFF_0000) >> 16, down = (e.data1 & 0xFF00) >> 8 == 0x0A, isRepeat = e.data1 & 0x1 != 0
        guard [0, 1, 2, 3, 7].contains(key) else { return false }  // SOUND_UP/_DOWN, BRIGHTNESS_UP/_DOWN, MUTE
        if !e.modifierFlags.intersection([.option, .shift, .command, .control]).isEmpty { return false }
        if key == 2 || key == 3 { return brightness(up: key == 2, down: down) }
        if key == 7 { return mute(down: down) }
        let dev = CA.defaultOutput()
        guard let cur = CA.volume(dev) else { return false }  // no software volume: let macOS say so
        if down {
            repeats = isRepeat ? repeats + 1 : 0
            // Snap onto the step's grid in the direction pressed (13% at a 5% step -> 15 up, 10 down).
            let s = Self.step(forRepeat: repeats), g = cur * 100 / s
            let n = key == 0 ? (g + 0.01).rounded(.down) + 1 : (g - 0.01).rounded(.up) - 1
            let v = max(0, min(1, n * s / 100))
            CA.setVolume(dev, v)
            if v > 0, CA.mute(dev) == true { CA.setMute(dev, false) }
            if v == 0 { CA.setMute(dev, true) }
            VolumeHUD.show(v, muted: v == 0)
        }
        return true
    }

    private func mute(down: Bool) -> Bool {
        let dev = CA.defaultOutput()
        guard let m = CA.mute(dev) else { return false }
        if down {
            CA.setMute(dev, !m)
            VolumeHUD.show(CA.volume(dev) ?? 0, muted: !m)
        }
        return true
    }

    /// Built-in panel only, in macOS's 1/16 steps; external monitors fall through to macOS.
    private func brightness(up: Bool, down: Bool) -> Bool {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let id = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              CGDisplayIsBuiltin(id) != 0, let cur = BuiltinBrightness.get(id) else { return false }
        if down {
            let g = cur * 16
            let n = up ? (g + 0.01).rounded(.down) + 1 : (g - 0.01).rounded(.up) - 1
            let v = max(0, min(1, n / 16))
            BuiltinBrightness.set(id, v)
            VolumeHUD.show(Float(v), icon: v < 0.34 ? "sun.min.fill" : "sun.max.fill")
        }
        return true
    }
}

/// macOS 27 dropped the OSDManager overlay other apps used, and swallowing
/// the key hides macOS's own, so show a small Vista-style one above the bar.
enum VolumeHUD {
    private static let panel: NSPanel = {
        let p = makePanel()
        p.ignoresMouseEvents = true
        p.level = .popUpMenu
        return p
    }()
    private static var hide: DispatchWorkItem?

    static func show(_ v: Float, muted: Bool) {
        show(v, icon: muted ? "speaker.slash.fill" : v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill", dim: muted)
    }

    static func show(_ v: Float, icon: String, dim: Bool = false) {
        let size = NSSize(width: 230, height: 44)
        panel.contentView = NSHostingView(rootView: VolumeHUDView(value: Double(v), icon: icon, dim: dim).frame(width: size.width, height: size.height))
        if let s = NSScreen.screens.first {
            panel.setFrame(NSRect(x: s.frame.midX - size.width / 2, y: s.frame.minY + Theme.bar + 24, width: size.width, height: size.height), display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hide?.cancel()
        let w = DispatchWorkItem { NSAnimationContext.runAnimationGroup { $0.duration = 0.3; panel.animator().alphaValue = 0 } completionHandler: { panel.orderOut(nil) } }
        hide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
    }
}

private struct VolumeHUDView: View {
    let value: Double, icon: String, dim: Bool
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15)).foregroundColor(.white).frame(width: 22)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(LinearGradient(colors: [Color(red: 0.55, green: 0.85, blue: 1), Color(red: 0.15, green: 0.5, blue: 0.9)], startPoint: .top, endPoint: .bottom))
                        .frame(width: g.size.width * value)
                        .opacity(dim ? 0.35 : 1)
                }
            }.frame(height: 6)
            Text("\(Int((value * 100).rounded()))").font(.system(size: 13, weight: .medium)).foregroundColor(.white).frame(width: 30, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(LinearGradient(colors: [Color(white: 0.24, opacity: 0.92), Color(white: 0.04, opacity: 0.94)], startPoint: .top, endPoint: .bottom)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.25)))
    }
}
