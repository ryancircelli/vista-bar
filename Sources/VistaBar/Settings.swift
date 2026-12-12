import AppKit
import SwiftUI

/// User settings, all in the app's standard defaults domain, so
/// `defaults write` still works. Changes apply live: `Settings.changed` is
/// posted when any of the appearance keys below actually changes value.
enum Settings {
    static let changed = Notification.Name("VistaBarSettingsChanged")
    private static var d: UserDefaults { .standard }

    // Keys
    static let barGlassKey = "BarGlass"                  // aero | liquid | classic
    static let orbStyleKey = "OrbStyle"                  // glass | classic (old "auto" = glass)
    static let barDarknessKey = "BarDarkness"            // 0...1, 0.5 = stock
    static let orbDarknessKey = "OrbDarkness"            // 0...1, 0.5 = stock
    static let blurKey = "BarGlassBlur"                  // points, default 10
    static let saturationKey = "BarGlassSaturation"      // multiplier, default 1.8
    static let orbBlurKey = "OrbBlur"                    // points, default 3
    static let orbSaturationKey = "OrbSaturation"        // multiplier, default 2.6
    static let showTaskViewKey = "ShowTaskView"          // Bool, default true
    static let showDesktopKey = "ShowDesktopButton"      // Bool, default true

    enum OrbStyle: String, CaseIterable { case auto, glass, classic }

    static var orbStyle: OrbStyle { OrbStyle(rawValue: d.string(forKey: orbStyleKey) ?? "") ?? .auto }
    /// The orb has its own settings, independent of the bar ("Match taskbar" copies them once).
    static var orbIsGlass: Bool { orbStyle != .classic }
    static var orbBlur: Double { d.object(forKey: orbBlurKey) as? Double ?? 3 }
    static var orbSaturation: Double { d.object(forKey: orbSaturationKey) as? Double ?? 2.6 }

    /// One-shot copy of the taskbar's look onto the Start button.
    static func matchOrbToBar() {
        d.set(BarGlass.current == .classic ? OrbStyle.classic.rawValue : OrbStyle.glass.rawValue, forKey: orbStyleKey)
        d.set(barDarkness, forKey: orbDarknessKey)
        d.set(Double(ClearGlass.blur), forKey: orbBlurKey)
        d.set(Double(ClearGlass.saturation), forKey: orbSaturationKey)
    }
    static var barDarkness: Double { double(barDarknessKey, 0.5) }
    static var orbDarkness: Double { double(orbDarknessKey, 0.5) }
    static var showTaskView: Bool { d.object(forKey: showTaskViewKey) as? Bool ?? true }
    static var showDesktop: Bool { d.object(forKey: showDesktopKey) as? Bool ?? true }

    private static func double(_ k: String, _ def: Double) -> Double {
        min(max(d.object(forKey: k) as? Double ?? def, 0), 1)
    }

    /// Darkness 0...1 applied to an alpha: 0.5 leaves it alone, below fades it
    /// toward clear, above pushes it toward opaque (1 = solid).
    static func alpha(_ a: CGFloat, darkness k: Double) -> CGFloat {
        let k = CGFloat(k)
        return k <= 0.5 ? a * k / 0.5 : a + (1 - a) * (k - 0.5) / 0.5
    }
    static func darken(_ stops: [(CGFloat, UInt32)], _ k: Double) -> [(CGFloat, UInt32)] {
        guard k != 0.5 else { return stops }
        return stops.map { loc, argb in
            let a = (alpha(CGFloat(argb >> 24) / 255, darkness: k) * 255).rounded()
            return (loc, UInt32(min(max(a, 0), 255)) << 24 | (argb & 0xFFFFFF))
        }
    }

    // MARK: change detection (no polling: only on a defaults change)
    static let keys = [barGlassKey, orbStyleKey, barDarknessKey, orbDarknessKey, blurKey, saturationKey, orbBlurKey, orbSaturationKey, showTaskViewKey, showDesktopKey]
    private static var last: [String] = []
    private static var observer: Any?
    private static let kvo = KVO()
    private static var snapshot: [String] { keys.map { "\(d.object(forKey: $0) ?? "-")" } }
    /// In-process writes (the settings window) arrive as didChangeNotification;
    /// `defaults write` from Terminal arrives through KVO. Both just compare.
    static func startObserving() {
        guard observer == nil else { return }
        last = snapshot
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in check() }
        for k in keys { d.addObserver(kvo, forKeyPath: k, options: [], context: nil) }
    }
    private static func check() {
        let now = snapshot
        guard now != last else { return }
        last = now
        NotificationCenter.default.post(name: changed, object: nil)
    }
    private final class KVO: NSObject {
        override func observeValue(forKeyPath: String?, of: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
            DispatchQueue.main.async { Settings.check() }
        }
    }
}

// MARK: - Window

final class SettingsWindow: NSWindow {
    private static var shared: SettingsWindow?

    static func show() {
        StartMenu.shared?.dismiss()
        let w = shared ?? SettingsWindow()
        shared = w
        NSApp.activate(ignoringOtherApps: true)
        if !w.isVisible { w.center() }
        w.makeKeyAndOrderFront(nil)
    }

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 10),
                   styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        title = "Taskbar Settings"
        isReleasedWhenClosed = false
        level = .floating   // the bar sits at Dock level; keep this visible above ordinary windows
        let host = NSHostingView(rootView: SettingsView())
        contentView = host
        setContentSize(host.fittingSize)
    }
}

struct SettingsView: View {
    @AppStorage(Settings.barGlassKey) private var barGlass = "aero"
    @AppStorage(Settings.orbStyleKey) private var orbStyle = "glass"
    @AppStorage(Settings.orbBlurKey) private var orbBlur = 3.0
    @AppStorage(Settings.orbSaturationKey) private var orbSaturation = 2.6
    @AppStorage(Settings.barDarknessKey) private var barDarkness = 0.5
    @AppStorage(Settings.orbDarknessKey) private var orbDarkness = 0.5
    @AppStorage(Settings.blurKey) private var blur = 10.0
    @AppStorage(Settings.saturationKey) private var saturation = 1.8
    @AppStorage(Settings.showTaskViewKey) private var showTaskView = true
    @AppStorage(Settings.showDesktopKey) private var showDesktop = true
    @AppStorage("hideMenuBarIcons") private var hideMenuBarIcons = true

    var body: some View {
        Form {
            Section("Taskbar") {
                Picker("Style", selection: $barGlass) {
                    Text("Aero glass").tag("aero")
                    if #available(macOS 26, *) { Text("Liquid Glass").tag("liquid") }
                    Text("Classic (opaque)").tag("classic")
                }
                slider("Darkness", $barDarkness, 0...1, percent: true)
                if barGlass != "classic" {
                    slider("Blur", $blur, 0...30, format: "%.0f")
                    slider("Saturation", $saturation, 0.5...3, format: "%.1f×")
                }
            }
            Section("Start button") {
                Picker("Style", selection: Binding(get: { orbStyle == "classic" ? "classic" : "glass" }, set: { orbStyle = $0 })) {
                    Text("Glass (colour from behind)").tag("glass")
                    Text("Classic (coloured)").tag("classic")
                }
                slider("Darkness", $orbDarkness, 0...1, percent: true)
                if orbStyle != "classic" {
                    slider("Blur", $orbBlur, 0...30, format: "%.0f")
                    slider("Saturation", $orbSaturation, 0.5...3, format: "%.1f×")
                }
                HStack {
                    Spacer()
                    Button("Match taskbar") { Settings.matchOrbToBar() }
                        .help("Copy the taskbar's style, darkness, blur and saturation to the Start button")
                }
            }
            Section("Buttons") {
                Toggle("Show Task View button", isOn: $showTaskView)
                Toggle("Show Desktop button", isOn: $showDesktop)
            }
            Section("Menu bar") {
                Toggle("Hide icons on the macOS menu bar", isOn: Binding(
                    get: { hideMenuBarIcons }, set: { MenuBarCover.shared.enabled = $0; hideMenuBarIcons = $0 }))
            }
            HStack {
                Spacer()
                Button("Restore Defaults") {
                    Settings.keys.forEach(UserDefaults.standard.removeObject(forKey:))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func slider(_ title: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, percent: Bool = false, format: String = "%.2f") -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: v, in: range)
                Text(percent ? "\(Int((v.wrappedValue * 100).rounded()))%" : String(format: format, v.wrappedValue))
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
    }
}
