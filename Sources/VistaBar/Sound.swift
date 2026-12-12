import AppKit
import SwiftUI
import CoreAudio

/// Volume icon in the tray, like Windows 7's: the glyph tracks the default
/// output's volume; click opens the volume flyout (device, slider, mute, output
/// picker); right-click toggles mute.
final class SoundItem: TrayItem {
    let id = "sound"
    var redraw: () -> Void = {}
    let model = SoundModel()

    init() { model.onChange = { [weak self] in self?.redraw() } }

    var tooltip: String? {
        let name = model.deviceName.isEmpty ? "Speakers" : model.deviceName
        if !model.hasVolume { return name }
        return model.muted ? "\(name): Muted" : "\(name): \(Int((model.volume * 100).rounded()))%"
    }

    func draw(in r: NSRect) {
        if model.muted {
            drawTrayGlyph("speaker.slash.fill", in: r)
        } else {
            drawTrayGlyph("speaker.wave.3.fill", in: r, variable: model.hasVolume ? Double(model.volume) : 1)
        }
    }

    func click(anchor: NSRect) {
        model.refresh()
        Flyout.toggle(owner: id, anchor: anchor, width: 290) { SoundFlyout(model: model) }
    }

    func rightClick(anchor: NSRect) { model.setMuted(!model.muted) }
}

struct OutputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
    let symbol: String
}

/// Default-output state from CoreAudio, kept current by property listeners.
final class SoundModel: ObservableObject {
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var current: AudioDeviceID = 0
    @Published private(set) var deviceName = ""
    @Published private(set) var volume: Float = 0
    @Published private(set) var muted = false
    @Published private(set) var hasVolume = false
    @Published private(set) var hasMute = false
    var onChange: () -> Void = {}

    private var watched: AudioDeviceID = 0
    private var deviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    init() {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        for sel in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var a = CA.addr(sel)
            AudioObjectAddPropertyListenerBlock(sys, &a, .main) { [weak self] _, _ in self?.refresh() }
        }
        refresh()
    }

    /// Re-reads everything; re-targets the per-device listeners if the default output changed.
    func refresh() {
        let dev = CA.defaultOutput()
        if dev != watched { watch(dev) }
        let list = CA.outputDevices()
        if list != devices { devices = list }
        current = dev
        deviceName = CA.name(dev)
        readLevels()
    }

    private func readLevels() {
        let v = CA.volume(current), m = CA.mute(current)
        hasVolume = v != nil; volume = v ?? 0
        hasMute = m != nil; muted = m ?? false
        onChange()
    }

    private func watch(_ dev: AudioDeviceID) {
        for (a, block) in deviceListeners {
            var a = a
            AudioObjectRemovePropertyListenerBlock(watched, &a, .main, block)
        }
        deviceListeners = []
        watched = dev
        guard dev != 0 else { return }
        for sel in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            for el in CA.elements {
                var a = CA.addr(sel, kAudioDevicePropertyScopeOutput, el)
                guard AudioObjectHasProperty(dev, &a) else { continue }
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readLevels() }
                if AudioObjectAddPropertyListenerBlock(dev, &a, .main, block) == noErr { deviceListeners.append((a, block)) }
            }
        }
    }

    func setVolume(_ v: Float) {
        CA.setVolume(current, max(0, min(1, v)))
        if muted && v > 0 { CA.setMute(current, false) }  // Windows unmutes when you move the slider
        readLevels()
    }

    func setMuted(_ m: Bool) {
        guard hasMute else { return }
        CA.setMute(current, m)
        readLevels()
    }

    func select(_ dev: AudioDeviceID) {
        CA.setDefaultOutput(dev)
        refresh()
    }
}

/// Thin CoreAudio wrappers. Volume and mute use the main element when the
/// device has one, else channels 1 and 2 (left/right).
enum CA {
    static let elements: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain, 1, 2]

    static func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                     _ el: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: el)
    }

    static func get<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var a = a, v = initial, size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(obj, &a), withUnsafeMutablePointer(to: &v, { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0) }) == noErr else { return nil }
        return v
    }

    @discardableResult static func set<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var a = a, v = value, settable: DarwinBoolean = false
        guard AudioObjectHasProperty(obj, &a), AudioObjectIsPropertySettable(obj, &a, &settable) == noErr, settable.boolValue
        else { return false }
        return withUnsafePointer(to: &v) { AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0) } == noErr
    }

    static func defaultOutput() -> AudioDeviceID {
        get(AudioObjectID(kAudioObjectSystemObject), addr(kAudioHardwarePropertyDefaultOutputDevice), AudioDeviceID(0)) ?? 0
    }

    static func setDefaultOutput(_ dev: AudioDeviceID) {
        set(AudioObjectID(kAudioObjectSystemObject), addr(kAudioHardwarePropertyDefaultOutputDevice), dev)
    }

    static func name(_ dev: AudioDeviceID) -> String {
        var a = addr(kAudioObjectPropertyName)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let err = withUnsafeMutablePointer(to: &ref) { AudioObjectGetPropertyData(dev, &a, 0, nil, &size, $0) }
        guard err == noErr, let ref else { return "" }
        return ref.takeRetainedValue() as String
    }

    static func outputDevices() -> [OutputDevice] {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var a = addr(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var s = addr(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var n: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr, n > 0 else { return nil }
            if get(id, addr(kAudioDevicePropertyIsHidden), UInt32(0)) == 1 { return nil }
            return OutputDevice(id: id, name: name(id), symbol: symbol(id))
        }
    }

    static func symbol(_ dev: AudioDeviceID) -> String {
        switch get(dev, addr(kAudioDevicePropertyTransportType), UInt32(0)) ?? 0 {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "waveform"
        default: return "hifispeaker.fill"
        }
    }

    /// Main-element volume, else the mean of channels 1/2. nil: no software volume (e.g. HDMI).
    static func volume(_ dev: AudioDeviceID) -> Float? {
        let sel = kAudioDevicePropertyVolumeScalar, out = kAudioDevicePropertyScopeOutput
        if let v = get(dev, addr(sel, out), Float32(0)) { return v }
        let ch = [1, 2].compactMap { get(dev, addr(sel, out, $0), Float32(0)) }
        return ch.isEmpty ? nil : ch.reduce(0, +) / Float(ch.count)
    }

    static func setVolume(_ dev: AudioDeviceID, _ v: Float) {
        let sel = kAudioDevicePropertyVolumeScalar, out = kAudioDevicePropertyScopeOutput
        if set(dev, addr(sel, out), Float32(v)) { return }
        for ch: AudioObjectPropertyElement in [1, 2] { set(dev, addr(sel, out, ch), Float32(v)) }
    }

    static func mute(_ dev: AudioDeviceID) -> Bool? {
        let sel = kAudioDevicePropertyMute, out = kAudioDevicePropertyScopeOutput
        if let m = get(dev, addr(sel, out), UInt32(0)) { return m != 0 }
        let ch = [1, 2].compactMap { get(dev, addr(sel, out, $0), UInt32(0)) }
        return ch.isEmpty ? nil : ch.allSatisfy { $0 != 0 }
    }

    static func setMute(_ dev: AudioDeviceID, _ m: Bool) {
        let sel = kAudioDevicePropertyMute, out = kAudioDevicePropertyScopeOutput
        if set(dev, addr(sel, out), UInt32(m ? 1 : 0)) { return }
        for ch: AudioObjectPropertyElement in [1, 2] { set(dev, addr(sel, out, ch), UInt32(m ? 1 : 0)) }
    }
}

struct SoundFlyout: View {
    @ObservedObject var model: SoundModel
    private let accent = Color(red: 0.55, green: 0.78, blue: 1)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlyoutHeader(title: model.deviceName.isEmpty ? "Speakers" : model.deviceName)
            HStack(spacing: 10) {
                Button { model.setMuted(!model.muted) } label: {
                    Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.3.fill",
                          variableValue: model.muted ? nil : Double(model.volume))
                        .font(.system(size: 16)).frame(width: 26, height: 22)
                }
                .buttonStyle(.plain)
                .disabled(!model.hasMute)
                .help(model.muted ? "Unmute" : "Mute")
                Slider(value: Binding(get: { Double(model.volume) }, set: { model.setVolume(Float($0)) }), in: 0...1)
                    .tint(accent)
                    .disabled(!model.hasVolume)
                Text(model.hasVolume ? "\(Int((model.volume * 100).rounded()))" : "–")
                    .monospacedDigit().frame(width: 28, alignment: .trailing)
            }
            .opacity(model.hasVolume || model.hasMute ? 1 : 0.5)
            if !model.hasVolume {
                Text("This device has no software volume control.").font(.custom("Selawik", size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutHeader(title: "Output device")
            VStack(spacing: 1) {
                ForEach(model.devices) { d in
                    FlyoutRow(selected: d.id == model.current, action: { model.select(d.id) }) {
                        HStack(spacing: 8) {
                            Image(systemName: d.symbol).frame(width: 18)
                            Text(d.name).lineLimit(1)
                        }
                    }
                }
            }
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutLink(title: "Sound settings…") { openSettings("com.apple.Sound-Settings.extension") }
        }
        .onChange(of: model.devices.count) { DispatchQueue.main.async { Flyout.refit() } }
        .onChange(of: model.hasVolume) { DispatchQueue.main.async { Flyout.refit() } }
    }
}
