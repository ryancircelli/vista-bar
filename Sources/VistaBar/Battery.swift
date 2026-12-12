import AppKit
import SwiftUI
import IOKit.ps

/// Snapshot of the internal battery from IOKit power sources.
struct BatteryState: Equatable {
    var percent: Int
    var charging: Bool
    var onAC: Bool
    var charged: Bool
    /// Minutes to empty (on battery) or to full (charging); nil while macOS is still estimating.
    var minutes: Int?

    static func read() -> BatteryState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  d[kIOPSIsPresentKey] as? Bool ?? true else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = max(d[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let onAC = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let charged = d[kIOPSIsChargedKey] as? Bool ?? false
            let t = (charging ? d[kIOPSTimeToFullChargeKey] : d[kIOPSTimeToEmptyKey]) as? Int ?? -1
            return BatteryState(percent: Int((Double(cur) / Double(max) * 100).rounded()), charging: charging, onAC: onAC,
                                charged: charged || (onAC && !charging && cur >= max), minutes: t > 0 ? t : nil)
        }
        return nil
    }

    static func duration(_ m: Int) -> String { String(format: "%d:%02d", m / 60, m % 60) }

    /// Tooltip text, Windows 7 wording.
    var summary: String {
        if charged { return "Fully charged (100%)" }
        if charging { return "\(percent)% available (plugged in, charging)" + (minutes.map { " — \(Self.duration($0)) until full" } ?? "") }
        if onAC { return "\(percent)% available (plugged in, not charging)" }
        return "\(percent)% remaining" + (minutes.map { " (\(Self.duration($0)))" } ?? "")
    }

    var status: String {
        if charged { return "Fully charged" }
        if charging { return minutes.map { "\(Self.duration($0)) until fully charged" } ?? "Charging" }
        if onAC { return "Plugged in, not charging" }
        return minutes.map { "\(Self.duration($0)) remaining" } ?? "Calculating time remaining…"
    }

    var symbol: String {
        let steps = [0, 25, 50, 75, 100]
        let s = steps.min { abs($0 - percent) < abs($1 - percent) } ?? 100
        return "battery.\(s)percent"
    }
}

/// Watches IOKit power-source notifications and Low Power Mode, on the main run loop.
final class BatteryMonitor: ObservableObject {
    static let shared = BatteryMonitor()
    @Published private(set) var state = BatteryState.read()
    @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var observers: [() -> Void] = []

    private init() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<BatteryMonitor>.fromOpaque(ctx).takeUnretainedValue().refresh()
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
    }

    func observe(_ f: @escaping () -> Void) { observers.append(f) }

    func refresh() {
        let s = BatteryState.read(), lp = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard s != state || lp != lowPower else { return }
        state = s; lowPower = lp
        observers.forEach { $0() }
    }
}

/// Notification-area battery meter (Windows 7 style): level glyph, plug/bolt
/// when charging, tooltip with time remaining, click for the power flyout.
final class BatteryItem: TrayItem {
    let id = "battery"
    var redraw: () -> Void = {}
    private let monitor = BatteryMonitor.shared

    /// False on desktops (no internal battery) — leave the item out of `systemItems`.
    static var available: Bool { BatteryState.read() != nil }

    init() { monitor.observe { [weak self] in self?.redraw() } }

    var tooltip: String? { monitor.state?.summary }

    func draw(in r: NSRect) {
        guard let s = monitor.state else { return }
        if s.charging || s.charged || s.onAC, s.percent >= 88 {
            drawTrayGlyph("battery.100percent.bolt", in: r)
            return
        }
        drawTrayGlyph(s.symbol, in: r)
        guard s.charging || s.onAC else { return }
        // No per-level bolt symbols exist; badge a small bolt at the lower right.
        let cfg = NSImage.SymbolConfiguration(pointSize: Theme.trayGlyph * 0.6, weight: .bold)
            .applying(.init(paletteColors: [NSColor(red: 1, green: 0.85, blue: 0.2, alpha: 1)]))
        guard let bolt = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let b = bolt.size
        drawTrayImage(bolt, in: NSRect(x: r.midX + 2, y: r.midY, width: b.width, height: b.height), maxSide: b.width.rounded(.up))
    }

    func click(anchor: NSRect) {
        Flyout.toggle(owner: id, anchor: anchor, width: 300) { BatteryFlyout(monitor: monitor) }
    }

    func rightClick(anchor: NSRect) {
        Flyout.close()
        openSettings(BatteryFlyout.pane)
    }
}

struct BatteryFlyout: View {
    static let pane = "com.apple.Battery-Settings.extension"
    @ObservedObject var monitor: BatteryMonitor
    private let accent = Color(red: 0.55, green: 0.78, blue: 1)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = monitor.state {
                HStack(spacing: 10) {
                    Image(systemName: s.charging || s.onAC ? "battery.100percent.bolt" : s.symbol)
                        .font(.system(size: 26)).foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(s.percent)%").font(.custom("Selawik", size: 22))
                        Text(s.status).foregroundStyle(accent)
                    }
                }
                ProgressView(value: Double(s.percent), total: 100).tint(s.percent <= 10 && !s.onAC ? .red : accent)
            } else {
                Text("No battery is detected")
            }
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutHeader(title: "Select a power plan:")
            // Setting Low Power Mode needs root (pmset); the rows open Battery settings instead.
            plan("Automatic", detail: "Balances performance with energy use", selected: !monitor.lowPower)
            plan("Low Power Mode", detail: "Saves energy by reducing performance", selected: monitor.lowPower)
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutLink(title: "Battery settings…") { openSettings(Self.pane) }
        }
    }

    private func plan(_ title: String, detail: String, selected: Bool) -> some View {
        FlyoutRow(selected: selected, action: { Flyout.close(); openSettings(Self.pane) }) {
            HStack(spacing: 8) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? accent : .white.opacity(0.7))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(detail).font(.custom("Selawik", size: 11)).foregroundStyle(.white.opacity(0.6))
                }
            }
        }
    }
}
