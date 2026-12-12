// Vista Bar: a Windows Vista taskbar for macOS. The bar sits flush with the
// bottom of the main display; the orb is its own window so it can overhang
// the bar's top edge.
import AppKit
import SwiftUI

/// Borderless, non-activating panel at Dock level on every Space.
func makePanel() -> NSPanel {
    let p = BarPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
    p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
    p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    p.hidesOnDeactivate = false
    p.acceptsMouseMovedEvents = true
    return p
}

/// AppKit drops left clicks in the last few points at the screen's edge
/// before they reach the view (Show Desktop sits right there, and clicks
/// into the corner are the natural way to hit it), so deliver the bar's
/// clicks to its view ourselves.
final class BarPanel: NSPanel {
    private weak var mouseTarget: BarView?
    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown:
            mouseTarget = contentView?.hitTest(e.locationInWindow) as? BarView
            if let v = mouseTarget { v.mouseDown(with: e); return }
        case .leftMouseDragged:
            if let v = mouseTarget { v.mouseDragged(with: e); return }
        case .leftMouseUp:
            if let v = mouseTarget { mouseTarget = nil; v.mouseUp(with: e); return }
        default: break
        }
        super.sendEvent(e)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let apps = Apps()
    let bar = makePanel(), orb = makePanel()
    let guardian = WindowGuard(reserve: Theme.bar)
    lazy var fullScreen = FullScreenWatcher { [weak self] _ in self?.updateHidden() }
    lazy var missionControl = MissionControlWatcher { [weak self] _ in self?.updateHidden() }
    let extras = MenuExtras()
    let sound = SoundModel()
    let control = ControlCenterItem()
    let bluetooth = BluetoothControl()
    // Left to right; from the clock leftward: Control Center, Wi-Fi, battery,
    // then everything else. Bluetooth, sound and brightness live in Control Center.
    lazy var systemItems: [TrayItem] = [NowPlayingItem()]
        + (BatteryItem.available ? [BatteryItem()] : []) + [NetworkItem(), control, ClockItem()]

    lazy var services = TaskbarServices(apps: apps)

    func applicationDidFinishLaunching(_ n: Notification) {
        StartKey.shared.start()
        VolumeKeys.shared.start()
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        let view = BarView(apps: apps)
        barView = view
        bar.contentView = BarGlass.host(view)
        control.tiles = { [bluetooth] in
            [bluetooth.tile] + (NightShift.enabled == nil ? [] : [ControlTile(
                id: "nightshift", title: "Night Shift", symbol: "sunset.fill",
                isOn: { NightShift.enabled }, action: { NightShift.set(!(NightShift.enabled ?? false)) })])
        }
        control.sections = { [sound] in
            let b = BrightnessModel(); b.load()
            return [ControlSection(id: "volume", view: AnyView(VolumeSection(model: sound))),
                    ControlSection(id: "brightness", view: AnyView(BrightnessFlyout(model: b, showsNightShift: false)))]
        }
        view.tray.items = systemItems
        extras.onChange = { [weak self, weak view] found in
            guard let self, let view else { return }
            view.tray.items = found + self.systemItems
        }
        extras.start()
        let over = (Theme.orb - Theme.bar) / 2
        orbView = OrbView(frame: NSRect(x: 0, y: 0, width: Theme.orbSlot, height: Theme.bar + over))
        orb.contentView = hostOrb()
        glassSignature = Self.currentGlassSignature
        Settings.startObserving()
        NotificationCenter.default.addObserver(forName: Settings.changed, object: nil, queue: .main) { [weak self] _ in
            self?.settingsChanged()
        }
        orb.level = NSWindow.Level(rawValue: bar.level.rawValue + 1)
        place()
        guardian.start()
        bar.orderFrontRegardless(); orb.orderFrontRegardless()
        fullScreen.start()
        missionControl.above = { [weak self] in self.map { CGWindowID($0.orb.windowNumber) } }
        missionControl.start()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.place() }
    }

    // MARK: live settings
    private var barView: BarView!
    private var orbView: OrbView!
    private var glassSignature: [String] = []
    /// What the backdrops are built from; a change means rebuilding them.
    private static var currentGlassSignature: [String] {
        ["\(BarGlass.current)", "\(ClearGlass.blur)", "\(ClearGlass.saturation)", "\(Settings.orbIsGlass)", "\(Settings.orbBlur)", "\(Settings.orbSaturation)"]
    }
    private func hostOrb() -> NSView {
        BarGlass.hostOrb(orbView, center: NSPoint(x: Theme.orbSlot / 2, y: Theme.bar / 2), diameter: Theme.orb - 6)
    }
    private func settingsChanged() {
        let sig = Self.currentGlassSignature
        if sig != glassSignature {
            glassSignature = sig
            bar.contentView = NSView(); barView.removeFromSuperview()
            bar.contentView = BarGlass.host(barView)
            orb.contentView = NSView(); orbView.removeFromSuperview()
            orb.contentView = hostOrb()
            // The Start menu's glass is built once per hosting view; rebuild it on next open.
            if let m = StartMenu.shared, !m.isVisible { m.contentView = nil }
        }
        barView.fixedHover = nil
        barView.needsDisplay = true
        orbView.needsDisplay = true
    }

    /// Out of the way while a full-screen window is in front or Mission Control is open.
    func updateHidden() { setHidden(fullScreen.active || missionControl.active) }
    func setHidden(_ hidden: Bool) {
        if hidden { bar.orderOut(nil); orb.orderOut(nil) }
        else { bar.orderFrontRegardless(); orb.orderFrontRegardless() }
    }

    func place() {
        guard let s = NSScreen.screens.first else { return }
        bar.setFrame(NSRect(x: s.frame.minX, y: s.frame.minY, width: s.frame.width, height: Theme.bar), display: true)
        // Orb centred on the bar: overhangs the top; the screen edge clips the bottom.
        let over = (Theme.orb - Theme.bar) / 2
        orb.setFrame(NSRect(x: s.frame.minX, y: s.frame.minY, width: Theme.orbSlot, height: Theme.bar + over), display: true)
    }
}

/// The LaunchAgent that keeps the bar running (relaunches it if it quits).
enum Agent {
    static let label = Bundle.main.bundleIdentifier ?? "com.ryancircelli.vista-bar"
    static let plist = NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist"
    static var target: String { "gui/\(getuid())" }

    @discardableResult static func launchctl(_ args: [String], wait: Bool = true) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        if wait { p.waitUntilExit(); return p.terminationStatus }
        return 0
    }

    /// Quit for real: unload the agent (launchd stops us). It loads again at
    /// the next login, or when Vista Bar.app is opened.
    static func exit() {
        guard FileManager.default.fileExists(atPath: plist) else { NSApp.terminate(nil); return }
        launchctl(["bootout", "\(target)/\(label)"], wait: false)
    }

    /// Opened by hand (Finder, Spotlight) rather than by launchd: hand over to
    /// the agent so it keeps the bar alive, and don't run a second copy.
    static func adoptIfLaunchedByHand() {
        guard ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] != label,
              FileManager.default.fileExists(atPath: plist) else { return }
        if launchctl(["bootstrap", target, plist]) == 0 { Foundation.exit(0) }  // launchd starts its own copy
        if launchctl(["print", "\(target)/\(label)"]) == 0 { Foundation.exit(0) }  // already running under launchd
    }
}

Agent.adoptIfLaunchedByHand()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
