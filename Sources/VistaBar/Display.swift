import AppKit
import SwiftUI
import IOKit
import ObjectiveC

/// Notification-area brightness control: one slider per display (built-in via
/// the DisplayServices private framework, externals via DDC/CI), plus a Night
/// Shift toggle when CoreBrightness offers it.
final class BrightnessItem: TrayItem {
    let id = "brightness"
    var redraw: () -> Void = {}
    var tooltip: String? { "Brightness" }

    init() {}

    func draw(in r: NSRect) { drawTrayGlyph("sun.max.fill", in: r) }

    func click(anchor: NSRect) {
        let model = BrightnessModel()
        Flyout.toggle(owner: id, anchor: anchor, width: 300) { BrightnessFlyout(model: model) }
        model.load()
    }

    func rightClick(anchor: NSRect) {
        Flyout.close()
        openSettings(BrightnessFlyout.pane)
    }
}

// MARK: - Built-in panel (DisplayServices)

enum BuiltinBrightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let getFn = lib.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Get.self) }
    private static let setFn = lib.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Set.self) }

    static func get(_ d: CGDirectDisplayID) -> Double? {
        var v: Float = -1
        guard let getFn, getFn(d, &v) == 0, v >= 0 else { return nil }
        return Double(v)
    }

    static func set(_ d: CGDirectDisplayID, _ v: Double) { _ = setFn?(d, Float(min(max(v, 0), 1))) }
}

enum HDRMode {
    private typealias Fn = @convention(c) (UInt32) -> Bool
    private static let fn = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
        .flatMap { dlsym($0, "SLSDisplayIsHDRModeEnabled") }.map { unsafeBitCast($0, to: Fn.self) }
    static func enabled(_ d: CGDirectDisplayID) -> Bool { fn?(d) ?? false }
}

// MARK: - External monitors (DDC/CI over IOAVService, Apple silicon)
//
// Packet format, timing and the IOAVService entry points follow MonitorControl's
// Arm64DDC (https://github.com/MonitorControl/MonitorControl, MIT License,
// Copyright (c) 2017 The MonitorControl authors).

final class DDCDisplay {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias I2C = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private static let h = dlopen(nil, RTLD_NOW)  // IOKit is linked; the symbols are exported but not in headers
    private static let create = dlsym(h, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: Create.self) }
    private static let readI2C = dlsym(h, "IOAVServiceReadI2C").map { unsafeBitCast($0, to: I2C.self) }
    private static let writeI2C = dlsym(h, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: I2C.self) }

    /// All DDC traffic for one monitor is serialised here (each exchange sleeps ~60 ms).
    private let queue = DispatchQueue(label: "vistabar.ddc")
    private let av: CFTypeRef
    private var pending: UInt16?
    private let lock = NSLock()
    private(set) var maxValue: UInt16 = 100

    private init(av: CFTypeRef) { self.av = av }

    /// IOAVServices for displays the DCP reports as external.
    static func externalServices() -> [DDCDisplay] {
        guard let create else { return [] }
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [DDCDisplay] = []
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let loc = IORegistryEntryCreateCFProperty(s, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            if loc == "External", let av = create(kCFAllocatorDefault, s)?.takeRetainedValue() { out.append(DDCDisplay(av: av)) }
        }
        return out
    }

    /// VCP 0x10 (luminance) as 0...1, read off the main thread.
    func readBrightness(_ done: @escaping (Double?) -> Void) {
        queue.async {
            let r = self.read(vcp: 0x10)
            if let r { self.maxValue = max(r.max, 1) }
            DispatchQueue.main.async { done(r.map { Double($0.cur) / Double(max($0.max, 1)) }) }
        }
    }

    /// Coalesces slider drags: only the latest value waiting in the queue is sent.
    func setBrightness(_ v: Double) {
        let value = UInt16((min(max(v, 0), 1) * Double(maxValue)).rounded())
        lock.lock(); let idle = pending == nil; pending = value; lock.unlock()
        guard idle else { return }
        queue.async {
            self.lock.lock(); let v = self.pending; self.pending = nil; self.lock.unlock()
            if let v { self.write(vcp: 0x10, value: v) }
        }
    }

    private func exchange(_ send: [UInt8], replyCount: Int) -> [UInt8]? {
        guard let readI2C = Self.readI2C, let writeI2C = Self.writeI2C else { return nil }
        // [0x80 | length, opcode (1 = get VCP, 3 = set VCP), payload..., checksum]
        var packet = [UInt8(0x80 | (send.count + 1)), UInt8(send.count)] + send + [0]
        packet[packet.count - 1] = packet.dropLast().reduce(0x6E ^ 0x51, ^)
        for _ in 0..<4 {
            var wrote = false
            for _ in 0..<2 {  // MonitorControl writes twice; some monitors drop the first
                usleep(10_000)
                if writeI2C(av, 0x37, 0x51, &packet, UInt32(packet.count)) == kIOReturnSuccess { wrote = true }
            }
            guard wrote else { continue }
            if replyCount == 0 { return [] }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: replyCount)
            if readI2C(av, 0x37, 0x51, &reply, UInt32(replyCount)) == kIOReturnSuccess,
               reply.dropLast().reduce(0x50, ^) == reply[replyCount - 1] {
                return reply
            }
        }
        return nil
    }

    private func read(vcp: UInt8) -> (cur: UInt16, max: UInt16)? {
        // Reply: 6E 88 02 result vcp type maxH maxL curH curL checksum
        guard let r = exchange([vcp], replyCount: 11), r[3] == 0, r[4] == vcp else { return nil }
        return (UInt16(r[8]) << 8 | UInt16(r[9]), UInt16(r[6]) << 8 | UInt16(r[7]))
    }

    private func write(vcp: UInt8, value: UInt16) {
        _ = exchange([vcp, UInt8(value >> 8), UInt8(value & 0xFF)], replyCount: 0)
    }
}

// MARK: - Night Shift (CoreBrightness CBBlueLightClient, private)

enum NightShift {
    private static let client: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        return (NSClassFromString("CBBlueLightClient") as? NSObject.Type)?.init()
    }()

    /// `nil` when Night Shift isn't supported here. Status struct starts
    /// { BOOL active; BOOL enabled; BOOL sunSchedulePermitted; int mode; ... }.
    static var enabled: Bool? {
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard let c = client, c.responds(to: sel) else { return nil }
        typealias F = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        var status = [UInt8](repeating: 0, count: 64)
        let sup = NSSelectorFromString("supportsBlueLightReduction")
        if let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type, cls.responds(to: sup) {
            typealias S = @convention(c) (AnyObject, Selector) -> Bool
            guard unsafeBitCast(cls.method(for: sup), to: S.self)(cls, sup) else { return nil }
        }
        guard unsafeBitCast(c.method(for: sel), to: F.self)(c, sel, &status) else { return nil }
        return status[1] != 0
    }

    static func set(_ on: Bool) {
        let sel = NSSelectorFromString("setEnabled:")
        guard let c = client, c.responds(to: sel) else { return }
        typealias F = @convention(c) (AnyObject, Selector, Bool) -> Bool
        _ = unsafeBitCast(c.method(for: sel), to: F.self)(c, sel, on)
    }
}

// MARK: - Flyout

final class BrightnessModel: ObservableObject {
    struct Slider: Identifiable {
        let id: CGDirectDisplayID
        let name: String
        var value: Double
        let ddc: DDCDisplay?
    }

    @Published var sliders: [Slider] = []
    @Published var loadingExternal = false
    @Published var nightShift: Bool? = NightShift.enabled

    func load() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return }
        let online = ids.prefix(Int(n)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        let names = Dictionary(NSScreen.screens.compactMap { s -> (CGDirectDisplayID, String)? in
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            return (id, s.localizedName)
        }, uniquingKeysWith: { a, _ in a })

        sliders = online.filter { CGDisplayIsBuiltin($0) != 0 }.compactMap { id in
            BuiltinBrightness.get(id).map { Slider(id: id, name: names[id] ?? "Built-in Display", value: $0, ddc: nil) }
        }

        // Pairing an IOAVService to a CGDirectDisplayID in general needs EDID/IORegistry
        // path matching; we only pair when there's exactly one external on each side.
        let externals = online.filter { CGDisplayIsBuiltin($0) == 0 }
        // In HDR mode monitors lock their backlight and ignore DDC writes (many
        // ack them and keep their value). macOS dims SDR content in software
        // instead, the same control System Settings shows, so use it.
        for id in externals where HDRMode.enabled(id) {
            if let v = BuiltinBrightness.get(id) { sliders.append(Slider(id: id, name: names[id] ?? "External Display", value: v, ddc: nil)) }
        }
        if externals.contains(where: HDRMode.enabled) { return }
        guard externals.count == 1 else { return }
        let services = DDCDisplay.externalServices()
        guard services.count == 1, let ddc = services.first, let id = externals.first else { return }
        loadingExternal = true
        ddc.readBrightness { [weak self] v in
            guard let self else { return }
            self.loadingExternal = false
            if let v { self.sliders.append(Slider(id: id, name: names[id] ?? "External Display", value: v, ddc: ddc)) }
            Flyout.refit()
        }
    }

    func set(_ id: CGDirectDisplayID, _ v: Double) {
        guard let i = sliders.firstIndex(where: { $0.id == id }) else { return }
        sliders[i].value = v
        if let ddc = sliders[i].ddc { ddc.setBrightness(v) } else { BuiltinBrightness.set(id, v) }
    }

    func toggleNightShift() {
        guard let on = nightShift else { return }
        NightShift.set(!on)
        nightShift = NightShift.enabled
    }
}

struct BrightnessFlyout: View {
    static let pane = "com.apple.Displays-Settings.extension"
    @ObservedObject var model: BrightnessModel
    /// Off inside Control Center, which has a Night Shift tile instead.
    var showsNightShift = true
    private let accent = Color(red: 0.55, green: 0.78, blue: 1)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.sliders) { s in
                FlyoutHeader(title: s.name)
                HStack(spacing: 8) {
                    Image(systemName: "sun.min").foregroundStyle(.white.opacity(0.7))
                    Slider(value: Binding(get: { s.value }, set: { model.set(s.id, $0) }), in: 0...1).tint(accent)
                    Image(systemName: "sun.max.fill")
                    Text("\(Int((s.value * 100).rounded()))").monospacedDigit().frame(width: 28, alignment: .trailing)
                }
            }
            if model.loadingExternal {
                Text("Contacting display…").foregroundStyle(.white.opacity(0.6))
            } else if model.sliders.isEmpty {
                Text("Brightness can't be adjusted on this display").foregroundStyle(.white.opacity(0.6))
            }
            if showsNightShift, let on = model.nightShift {
                Divider().overlay(Color.white.opacity(0.2))
                FlyoutRow(selected: on, action: { model.toggleNightShift() }) {
                    HStack(spacing: 8) {
                        Image(systemName: on ? "moon.fill" : "moon").foregroundStyle(on ? accent : .white)
                        Text("Night Shift")
                        Spacer()
                        Text(on ? "On" : "Off").foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutLink(title: "Display settings…") { openSettings(Self.pane) }
        }
    }
}
