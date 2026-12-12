import AppKit
import SwiftUI
import IOBluetooth
import IOKit
import Combine

/// Bluetooth badge (blue rounded tile with the white rune, like Windows 7's);
/// grey when the radio is off. Click lists paired devices.
final class BluetoothItem: TrayItem {
    let id = "bluetooth"
    var redraw: () -> Void = {}
    private let model = BluetoothModel()

    init() {
        model.onPowerChange = { [weak self] in self?.redraw() }
        model.pollPower()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.model.pollPower() }
    }

    var tooltip: String? {
        guard model.power else { return "Bluetooth is turned off" }
        let n = model.connectedCount
        return n == 0 ? "Bluetooth Devices" : "Bluetooth Devices\n\(n) connected"
    }

    func draw(in r: NSRect) {
        drawTrayImage(bluetoothBadge(height: Theme.trayGlyph + 4, on: model.power), in: r)
    }

    func click(anchor: NSRect) {
        let opening = Flyout.current?.owner != id
        if opening { model.refresh() }
        Flyout.toggle(owner: id, anchor: anchor, width: 290) { BluetoothFlyout(model: model) }
    }

    func rightClick(anchor: NSRect) {
        Flyout.close()
        openSettings("com.apple.BluetoothSettings")
    }
}

/// Bluetooth as a Control Center tile whose submenu is the device list.
final class BluetoothControl {
    private let model = BluetoothModel()

    init() {
        model.pollPower()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.model.pollPower() }
    }

    var tile: ControlTile {
        let m = model
        return ControlTile(
            id: "bluetooth", title: "Bluetooth", symbol: "",
            isOn: { m.power },
            subtitle: { !m.power ? "Off" : m.connectedCount == 0 ? "On" : "\(m.connectedCount) connected" },
            icon: AnyView(RuneShape().stroke(Color.white, style: StrokeStyle(lineWidth: 1.6, lineCap: .round)).frame(width: 8, height: 14)),
            action: {},
            page: { m.refresh(); return AnyView(BluetoothFlyout(model: m)) })
    }
}

// MARK: - Glyph

/// The rune in a unit square (y up): the two crossing chevrons on a stem.
fileprivate func runePath(in r: NSRect) -> NSBezierPath {
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
    let path = NSBezierPath()
    path.move(to: p(0.12, 0.27)); path.line(to: p(0.88, 0.73)); path.line(to: p(0.5, 1))
    path.line(to: p(0.5, 0)); path.line(to: p(0.88, 0.27)); path.line(to: p(0.12, 0.73))
    path.lineJoinStyle = .miter; path.lineCapStyle = .round
    return path
}

fileprivate func bluetoothBadge(height h: CGFloat, on: Bool) -> NSImage {
    let w = (h * 0.72).rounded()
    return NSImage(size: NSSize(width: w, height: h), flipped: false) { b in
        let tile = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: w * 0.42, yRadius: w * 0.42)
        let colors: [NSColor] = on
            ? [NSColor(red: 0.45, green: 0.68, blue: 0.98, alpha: 1), NSColor(red: 0.08, green: 0.33, blue: 0.75, alpha: 1)]
            : [NSColor(white: 0.62, alpha: 1), NSColor(white: 0.35, alpha: 1)]
        NSGradient(colors: colors)?.draw(in: tile, angle: -90)
        NSColor(white: 1, alpha: 0.55).setStroke(); tile.lineWidth = 0.75; tile.stroke()
        let rune = runePath(in: NSRect(x: b.midX - w * 0.2, y: b.minY + h * 0.2, width: w * 0.4, height: h * 0.6))
        rune.lineWidth = max(1.2, h * 0.085)
        NSColor.white.setStroke(); rune.stroke()
        return true
    }
}

fileprivate struct RuneShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + (1 - y) * rect.height) }
        var path = Path()
        path.move(to: p(0.12, 0.27)); path.addLine(to: p(0.88, 0.73)); path.addLine(to: p(0.5, 1))
        path.addLine(to: p(0.5, 0)); path.addLine(to: p(0.88, 0.27)); path.addLine(to: p(0.12, 0.73))
        return path
    }
}

// MARK: - Model

fileprivate struct BTDevice: Identifiable {
    let id: String          // address
    let name: String
    let connected: Bool
    let battery: Int?
    let symbol: String
    let device: IOBluetoothDevice
}

/// Power uses IOBluetooth's preference calls (what blueutil uses), resolved at
/// runtime; if setting doesn't take, the toggle falls back to Settings.
fileprivate enum BTPower {
    typealias Get = @convention(c) () -> Int32
    typealias Set = @convention(c) (Int32) -> Void
    static let lib = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_NOW)
    static let get: Get? = dlsym(lib, "IOBluetoothPreferenceGetControllerPowerState").map { unsafeBitCast($0, to: Get.self) }
    static let set: Set? = dlsym(lib, "IOBluetoothPreferenceSetControllerPowerState").map { unsafeBitCast($0, to: Set.self) }

    static var isOn: Bool {
        if let get { return get() != 0 }
        return IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
    }
}

fileprivate final class BluetoothModel: NSObject, ObservableObject {
    @Published var power = false
    @Published var devices: [BTDevice] = []
    @Published var busy: Set<String> = []
    @Published var failed: String?
    var onPowerChange: () -> Void = {}
    var connectedCount: Int { devices.filter(\.connected).count }

    func pollPower() {
        let on = BTPower.isOn
        if on != power { power = on; onPowerChange() }
        if Flyout.current?.owner == "bluetooth" || devices.isEmpty { refreshDevices() }
    }

    func refresh() { pollPower(); refreshDevices() }

    func refreshDevices() {
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        let hid = Self.hidBatteries()
        let list = paired.map { d -> BTDevice in
            let addr = Self.norm(d.addressString ?? "")
            let name = d.name ?? d.addressString ?? "Device"
            let connected = power && d.isConnected()
            return BTDevice(id: addr, name: name, connected: connected,
                            battery: connected ? Self.battery(d) ?? hid[addr] : nil,
                            symbol: Self.symbol(d, name: name), device: d)
        }
        // Connected first, then alphabetical, like the Bluetooth menu.
        devices = list.sorted { ($0.connected ? 0 : 1, $0.name.lowercased()) < ($1.connected ? 0 : 1, $1.name.lowercased()) }
        refitBluetooth()
    }

    func setPower(_ on: Bool) {
        guard let set = BTPower.set else { Flyout.close(); openSettings("com.apple.BluetoothSettings"); return }
        set(on ? 1 : 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.refresh()
            if self.power != on { Flyout.close(); openSettings("com.apple.BluetoothSettings") }
        }
    }

    func toggle(_ d: BTDevice) {
        guard power, !busy.contains(d.id) else { return }
        failed = nil
        if d.connected {
            d.device.closeConnection()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.refreshDevices() }
        } else {
            busy.insert(d.id)
            // Asynchronous: IOBluetooth calls connectionComplete(_:status:) on this run loop.
            let r = d.device.openConnection(self)
            if r != kIOReturnSuccess { busy.remove(d.id); failed = d.id }
        }
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        let id = Self.norm(device?.addressString ?? "")
        busy.remove(id)
        if status != kIOReturnSuccess { failed = id }
        refreshDevices()
    }

    // MARK: Helpers

    static func norm(_ a: String) -> String { a.lowercased().replacingOccurrences(of: ":", with: "-") }

    /// Apple accessories expose battery via (undocumented) properties on
    /// IOBluetoothDevice; zero means unknown.
    private static func battery(_ d: IOBluetoothDevice) -> Int? {
        func v(_ k: String) -> Int? {
            guard d.responds(to: Selector(k)), let n = d.value(forKey: k) as? NSNumber, n.intValue > 0 else { return nil }
            return n.intValue
        }
        if let c = v("batteryPercentCombined") ?? v("batteryPercentSingle") { return c }
        let lr = [v("batteryPercentLeft"), v("batteryPercentRight")].compactMap { $0 }
        return lr.min()
    }

    /// HID peripherals (Magic Mouse/Keyboard/Trackpad, many LE mice) publish
    /// BatteryPercent in the IORegistry, keyed by DeviceAddress.
    private static func hidBatteries() -> [String: Int] {
        var out: [String: Int] = [:]
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &it) == KERN_SUCCESS
        else { return out }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            if let p = prop("BatteryPercent") as? Int, let a = prop("DeviceAddress") as? String { out[norm(a)] = p }
        }
        return out
    }

    private static func symbol(_ d: IOBluetoothDevice, name: String) -> String {
        let n = name.lowercased()
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") || n.contains("headphone") || n.contains("buds") { return "headphones" }
        if n.contains("watch") { return "applewatch" }
        if n.contains("iphone") || n.contains("phone") { return "iphone" }
        if n.contains("ipad") { return "ipad" }
        if n.contains("keyboard") { return "keyboard" }
        if n.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        if n.contains("mouse") || n.hasPrefix("mx ") { return "computermouse" }
        if n.contains("controller") || n.contains("xbox") || n.contains("dualsense") || n.contains("joy-con") { return "gamecontroller" }
        switch d.deviceClassMajor {
        case 0x01: return "laptopcomputer"
        case 0x02: return "iphone"
        case 0x04: return "headphones"
        case 0x05:
            let minor = d.deviceClassMinor
            if minor & 0x10 != 0 { return "keyboard" }
            if minor & 0x20 != 0 { return "computermouse" }
            return "keyboard"
        default: return "dot.radiowaves.left.and.right"
        }
    }
}

fileprivate func refitBluetooth() {
    DispatchQueue.main.async { if Flyout.current?.owner == "bluetooth" { Flyout.refit() } }
}

// MARK: - Flyout

fileprivate let btAccent = Color(red: 0.55, green: 0.78, blue: 1)

fileprivate struct BluetoothFlyout: View {
    @ObservedObject var model: BluetoothModel
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RuneShape().stroke(Color.white, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .frame(width: 9, height: 15)
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(LinearGradient(
                        colors: model.power ? [Color(red: 0.45, green: 0.68, blue: 0.98), Color(red: 0.08, green: 0.33, blue: 0.75)]
                                            : [Color(white: 0.62), Color(white: 0.35)],
                        startPoint: .top, endPoint: .bottom)))
                Text("Bluetooth").font(.custom("Selawik", size: 14))
                Spacer()
                Toggle("", isOn: Binding(get: { model.power }, set: { model.setPower($0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small).tint(btAccent)
            }
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutHeader(title: "Devices")
            if !model.power {
                Text("Bluetooth is turned off").foregroundStyle(.white.opacity(0.6)).padding(.leading, 8)
            } else if model.devices.isEmpty {
                Text("No paired devices").foregroundStyle(.white.opacity(0.6)).padding(.leading, 8)
            } else {
                VStack(spacing: 2) { ForEach(model.devices) { row($0) } }
            }
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutLink(title: "Bluetooth settings…") { openSettings("com.apple.BluetoothSettings") }
        }
        .onReceive(tick) { _ in model.refresh() }
    }

    private func row(_ d: BTDevice) -> some View {
        FlyoutRow(action: { model.toggle(d) }) {
            HStack(spacing: 10) {
                Image(systemName: d.symbol).font(.system(size: 16)).frame(width: 24)
                    .opacity(d.connected ? 1 : 0.6)
                VStack(alignment: .leading, spacing: 1) {
                    Text(d.name).lineLimit(1)
                    Text(subtitle(d)).font(.custom("Selawik", size: 11))
                        .foregroundStyle(d.connected ? btAccent : .white.opacity(0.55))
                }
                Spacer(minLength: 4)
                if model.busy.contains(d.id) { ProgressView().controlSize(.mini) }
                else if let b = d.battery {
                    HStack(spacing: 3) {
                        Text("\(b)%").font(.custom("Selawik", size: 11)).foregroundStyle(.white.opacity(0.75))
                        Image(systemName: b > 87 ? "battery.100" : b > 62 ? "battery.75" : b > 37 ? "battery.50" : b > 12 ? "battery.25" : "battery.0")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
        }
        .help(d.connected ? "Click to disconnect" : "Click to connect")
    }

    private func subtitle(_ d: BTDevice) -> String {
        if model.busy.contains(d.id) { return "Connecting…" }
        if model.failed == d.id { return "Couldn't connect" }
        return d.connected ? "Connected" : "Not connected"
    }
}
