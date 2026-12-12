import AppKit
import SwiftUI
import CoreWLAN
import CoreLocation
import SystemConfiguration

/// Network icon: Wi-Fi strength (or a cable when Ethernet is the primary
/// interface). Click opens the Windows 7 "Currently connected to" flyout.
final class NetworkItem: TrayItem {
    let id = "network"
    var redraw: () -> Void = {}
    private let model = NetworkModel()

    init() {
        model.onLinkChange = { [weak self] in self?.redraw() }
        model.poll()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.model.poll() }
    }

    var tooltip: String? { model.tooltip }

    func draw(in r: NSRect) {
        switch model.link {
        case .wired: drawTrayGlyph("cable.connector.horizontal", in: r)
        case .wifi(let q): drawTrayGlyph("wifi", in: r, variable: q)
        case .off, .disconnected: drawTrayGlyph("wifi.slash", in: r, alpha: 0.85)
        }
    }

    func click(anchor: NSRect) {
        let opening = Flyout.current?.owner != id
        Flyout.toggle(owner: id, anchor: anchor, width: 300) { NetworkFlyout(model: model) }
        if opening {
            model.selected = nil; model.needsPassword = nil; model.joinError = nil
            model.requestLocation()
            model.poll()
            model.scan()
        }
    }

    func rightClick(anchor: NSRect) {
        Flyout.close()
        openSettings("com.apple.Network-Settings.extension")
    }
}

// MARK: - Model

fileprivate enum NetLink: Equatable { case off, disconnected, wifi(Double), wired(String) }

fileprivate struct WiFiNet: Identifiable {
    let id: String
    let ssid: String?
    let rssi: Int
    let secure: Bool       // needs a password
    let enterprise: Bool   // 802.1X: user name + password, leave to Settings
    let network: CWNetwork

    var bars: Int { rssi >= -55 ? 4 : rssi >= -65 ? 3 : rssi >= -75 ? 2 : 1 }
}

fileprivate final class NetworkModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var link: NetLink = .disconnected
    @Published var power = false
    @Published var currentSSID: String?
    @Published var internet = false
    @Published var networks: [WiFiNet] = []
    @Published var scanning = false
    @Published var authorized = false
    @Published var denied = false
    @Published var selected: String?
    @Published var needsPassword: String?
    @Published var joining: String?
    @Published var joinError: String?
    var onLinkChange: () -> Void = {}

    private let client = CWWiFiClient.shared()
    private let store = SCDynamicStoreCreate(nil, "VistaBar.Network" as CFString, nil, nil)
    private let location = CLLocationManager()

    override init() {
        super.init()
        location.delegate = self
        updateAuth()
    }

    var iface: CWInterface? { client.interface() }

    var tooltip: String {
        switch link {
        case .off: return "Wi-Fi is turned off"
        case .disconnected: return "Not connected"
        case .wired(let name): return "\(name)\n\(internet ? "Internet access" : "No Internet access")"
        case .wifi: return "\(currentSSID ?? "Wi-Fi network")\n\(internet ? "Internet access" : "No Internet access")"
        }
    }

    // MARK: State

    func poll() {
        let i = iface
        let on = i?.powerOn() ?? false
        let rssi = i?.rssiValue() ?? 0
        let associated = on && rssi != 0 && i?.wlanChannel() != nil
        let primary = primaryInterface()
        let virtualIF = primary.map { ["utun", "ipsec", "ppp", "gif", "stf"].contains(where: $0.hasPrefix) } ?? false
        let wired = primary != nil && primary != i?.interfaceName && !(virtualIF && associated)

        let new: NetLink
        if wired, let primary { new = .wired(Self.displayName(bsd: primary)) }
        else if !on { new = .off }
        else if associated { new = .wifi(min(max(Double(rssi + 90) / 40, 0.05), 1)) }
        else { new = .disconnected }

        power = on
        currentSSID = associated ? i?.ssid() : nil
        internet = primary != nil
        if new != link { link = new; onLinkChange() }
    }

    private func primaryInterface() -> String? {
        guard let store,
              let g = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return nil }
        return g["PrimaryInterface"] as? String
    }

    /// "Ethernet", "USB 10/100/1000 LAN", "Thunderbolt Bridge"...
    private static func displayName(bsd: String) -> String {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        for x in all where SCNetworkInterfaceGetBSDName(x) as String? == bsd {
            if let n = SCNetworkInterfaceGetLocalizedDisplayName(x) as String? { return n }
        }
        return bsd.hasPrefix("utun") || bsd.hasPrefix("ipsec") ? "VPN" : "Ethernet"
    }

    func setPower(_ on: Bool) {
        guard let i = iface else { return }
        power = on
        DispatchQueue.global(qos: .userInitiated).async {
            try? i.setPower(on)
            DispatchQueue.main.async {
                self.poll()
                if on { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.scan() } } else { self.networks = [] }
                refitNetwork()
            }
        }
    }

    func scan() {
        guard !scanning, let i = iface, i.powerOn() else { return }
        scanning = true
        let named = authorized
        DispatchQueue.global(qos: .userInitiated).async {
            let found = (try? i.scanForNetworks(withName: nil)) ?? []
            let list = Self.collate(Array(found), named: named)
            DispatchQueue.main.async {
                self.networks = list
                self.scanning = false
                refitNetwork()
            }
        }
    }

    /// One row per SSID (strongest BSS), strongest first. Without Location
    /// access every SSID is nil, so keep the strongest few anonymous ones.
    private static func collate(_ found: [CWNetwork], named: Bool) -> [WiFiNet] {
        var best: [String: CWNetwork] = [:]
        var anon: [CWNetwork] = []
        for n in found {
            if let s = n.ssid, !s.isEmpty {
                if (best[s]?.rssiValue ?? .min) < n.rssiValue { best[s] = n }
            } else if !named { anon.append(n) }
        }
        let nets = Array(best.values) + anon.sorted { $0.rssiValue > $1.rssiValue }.prefix(6)
        return nets.sorted { $0.rssiValue > $1.rssiValue }.prefix(12).enumerated().map { k, n in
            let open = n.supportsSecurity(.none) || n.supportsSecurity(.OWE) || n.supportsSecurity(.oweTransition)
            let ent = [CWSecurity.wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .wpa3Enterprise, .enterprise, .dynamicWEP]
                .contains(where: n.supportsSecurity)
            return WiFiNet(id: n.ssid ?? "anon-\(k)-\(n.rssiValue)", ssid: n.ssid, rssi: n.rssiValue,
                           secure: !open, enterprise: ent, network: n)
        }
    }

    // MARK: Joining

    private func isKnown(_ n: WiFiNet) -> Bool {
        guard let data = n.network.ssidData,
              let profiles = iface?.configuration()?.networkProfiles.array as? [CWNetworkProfile] else { return false }
        return profiles.contains { $0.ssidData == data }
    }

    func select(_ n: WiFiNet) {
        guard n.ssid != nil else { return }
        if selected == n.id { selected = nil } else { selected = n.id }
        needsPassword = nil; joinError = nil
        refitNetwork()
    }

    /// Connect button. Open and remembered networks join directly (airportd
    /// uses the stored key); new secured ones ask for the key inline.
    func connect(_ n: WiFiNet, password: String?) {
        if n.enterprise { Flyout.close(); openSettings("com.apple.wifi-settings-extension"); return }
        if password == nil && n.secure && !isKnown(n) { needsPassword = n.id; refitNetwork(); return }
        guard let i = iface else { return }
        joining = n.id; joinError = nil
        refitNetwork()
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: Error?
            do { try i.associate(to: n.network, password: password) } catch { failure = error }
            DispatchQueue.main.async {
                self.joining = nil
                if let failure {
                    if password == nil && n.secure { self.needsPassword = n.id }
                    else { self.joinError = password == nil ? failure.localizedDescription : "Couldn't connect. Check the security key and try again." }
                } else {
                    self.selected = nil; self.needsPassword = nil
                }
                self.poll()
                refitNetwork()
            }
        }
    }

    func disconnect() {
        iface?.disassociate()
        selected = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.poll(); refitNetwork() }
    }

    // MARK: Location (SSIDs are location data on modern macOS)

    func requestLocation() {
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
    }

    private func updateAuth() {
        let s = location.authorizationStatus
        authorized = s == .authorizedAlways || s == .authorized
        denied = s == .denied || s == .restricted
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async {
            let was = self.authorized
            self.updateAuth()
            if self.authorized != was { self.poll(); self.scan() }
        }
    }
}

fileprivate func refitNetwork() {
    DispatchQueue.main.async { if Flyout.current?.owner == "network" { Flyout.refit() } }
}

// MARK: - Flyout

fileprivate let netAccent = Color(red: 0.55, green: 0.78, blue: 1)

fileprivate struct NetworkFlyout: View {
    @ObservedObject var model: NetworkModel
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlyoutHeader(title: "Currently connected to:")
            current
            HStack {
                Text("Wi-Fi")
                Spacer()
                Toggle("", isOn: Binding(get: { model.power }, set: { model.setPower($0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small).tint(netAccent)
            }
            Divider().overlay(Color.white.opacity(0.2))
            HStack {
                FlyoutHeader(title: "Wireless Network Connection")
                if model.scanning { ProgressView().controlSize(.mini) }
                else if model.power {
                    Button { model.scan() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7)).help("Refresh")
                }
            }
            if !model.power {
                Text("Wi-Fi is turned off").foregroundStyle(.white.opacity(0.6)).padding(.leading, 8)
            } else if model.networks.isEmpty && !model.scanning {
                Text("No networks found").foregroundStyle(.white.opacity(0.6)).padding(.leading, 8)
            } else {
                VStack(spacing: 2) { ForEach(model.networks) { row($0) } }
            }
            if model.power && !model.authorized { locationHint }
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutLink(title: "Network settings…") { openSettings("com.apple.Network-Settings.extension") }
        }
    }

    @ViewBuilder private var current: some View {
        HStack(spacing: 10) {
            switch model.link {
            case .wired(let name):
                Image(systemName: "cable.connector.horizontal").font(.system(size: 20)).frame(width: 28)
                status(name)
            case .wifi(let q):
                Image(systemName: "wifi", variableValue: q).font(.system(size: 20)).frame(width: 28)
                status(model.currentSSID ?? "Wi-Fi network")
            case .off, .disconnected:
                Image(systemName: "wifi.slash").font(.system(size: 20)).frame(width: 28).opacity(0.7)
                Text("Not connected").foregroundStyle(.white.opacity(0.75))
            }
        }
        .padding(.leading, 4)
    }

    private func status(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).lineLimit(1)
            Text(model.internet ? "Internet access" : "No Internet access")
                .font(.custom("Selawik", size: 11)).foregroundStyle(netAccent)
        }
    }

    private func row(_ n: WiFiNet) -> some View {
        let isCurrent = n.ssid != nil && n.ssid == model.currentSSID
        let isSelected = model.selected == n.id
        return VStack(alignment: .leading, spacing: 0) {
            FlyoutRow(selected: isSelected, action: { password = ""; model.select(n) }) {
                HStack(spacing: 6) {
                    Text(n.ssid ?? "Wi-Fi network").lineLimit(1)
                        .foregroundStyle(n.ssid == nil ? .white.opacity(0.7) : .white)
                    if isCurrent { Text("Connected").font(.custom("Selawik", size: 11)).foregroundStyle(netAccent) }
                    Spacer(minLength: 4)
                    if n.secure { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.75)) }
                    SignalBars(level: n.bars)
                }
            }
            if isSelected { detail(n, isCurrent: isCurrent).padding(.horizontal, 8).padding(.vertical, 6) }
        }
    }

    @ViewBuilder private func detail(_ n: WiFiNet, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.needsPassword == n.id {
                Text("Type the network security key").font(.custom("Selawik", size: 11)).foregroundStyle(.white.opacity(0.7))
                SecureField("Security key", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if !password.isEmpty { model.connect(n, password: password) } }
            }
            if let e = model.joinError {
                Text(e).font(.custom("Selawik", size: 11)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if n.enterprise && !isCurrent {
                    Text("Needs a user name; finish in Settings").font(.custom("Selawik", size: 11)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                if model.joining == n.id { ProgressView().controlSize(.small); Text("Connecting…").foregroundStyle(.white.opacity(0.7)) }
                else if isCurrent { Button("Disconnect") { model.disconnect() }.buttonStyle(NetGlassButton()) }
                else {
                    Button("Connect") {
                        model.connect(n, password: model.needsPassword == n.id ? password : nil)
                    }
                    .buttonStyle(NetGlassButton())
                    .disabled(model.needsPassword == n.id && password.isEmpty)
                }
            }
        }
    }

    private var locationHint: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.denied ? "Network names are hidden. Allow Location Services for Vista Bar to see them."
                              : "Network names need Location Services access.")
                .font(.custom("Selawik", size: 11)).foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            if model.denied {
                FlyoutLink(title: "Location Services settings…") {
                    openSettings("com.apple.settings.PrivacySecurity.extension?Privacy_LocationServices")
                }.font(.custom("Selawik", size: 11))
            }
        }
        .padding(.leading, 8)
    }
}

/// Windows 7 signal bars: four rising bars, lit up to `level`.
fileprivate struct SignalBars: View {
    let level: Int
    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(1...4, id: \.self) { b in
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(b <= level ? Color.white : Color.white.opacity(0.22))
                    .frame(width: 3, height: CGFloat(3 + b * 3))
            }
        }
        .frame(height: 15, alignment: .bottom)
    }
}

fileprivate struct NetGlassButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 3).fill(LinearGradient(
                colors: configuration.isPressed ? [Color.white.opacity(0.12), Color.white.opacity(0.25)]
                                                : [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                startPoint: .top, endPoint: .bottom)))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(0.4), lineWidth: 1))
            .contentShape(Rectangle())
    }
}
