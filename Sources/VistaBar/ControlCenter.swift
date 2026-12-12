import AppKit
import SwiftUI

/// Presses one of Apple's own menu bar items (they live in MenuBarAgent on
/// macOS 26+), e.g. "com.apple.menuextra.controlcenter". Returns false when it
/// isn't found or Accessibility isn't granted.
@discardableResult func pressSystemExtra(_ identifier: String) -> Bool {
    guard AX.trusted() else { return false }
    for app in NSWorkspace.shared.runningApplications
    where ["com.apple.MenuBarAgent", "com.apple.controlcenter", "com.apple.systemuiserver"].contains(app.bundleIdentifier ?? "") {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        guard let bar: AXUIElement = AX.attr(el, "AXExtrasMenuBar") else { continue }
        if let hit = findAX(bar, identifier, depth: 3) {
            return AXUIElementPerformAction(hit, kAXPressAction as CFString) == .success
        }
    }
    return false
}

private func findAX(_ e: AXUIElement, _ ident: String, depth: Int) -> AXUIElement? {
    if (AX.attr(e, "AXIdentifier") as String?) == ident { return e }
    guard depth > 0, let kids: [AXUIElement] = AX.attr(e, kAXChildrenAttribute) else { return nil }
    for k in kids { if let f = findAX(k, ident, depth: depth - 1) { return f } }
    return nil
}

/// Opens the real macOS Control Center (for Focus, AirDrop, Screen Mirroring,
/// Stage Manager: things with no public API).
func openAppleControlCenter() {
    Flyout.close()
    // Let our flyout's close finish before macOS opens its own panel.
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) { _ = pressSystemExtra("com.apple.menuextra.controlcenter") }
}

/// A pluggable Control Center section; tray items contribute these.
/// Lets a section inside the Control Center flyout open a submenu page.
private struct OpenPageKey: EnvironmentKey { static let defaultValue: (String, AnyView) -> Void = { _, _ in } }
extension EnvironmentValues {
    var openControlPage: (String, AnyView) -> Void {
        get { self[OpenPageKey.self] } set { self[OpenPageKey.self] = newValue }
    }
}

/// A section header that opens a submenu, with a › like the tiles.
struct SubmenuHeader: View {
    let title: String
    let page: () -> AnyView
    @Environment(\.openControlPage) private var open
    @State private var hover = false
    var body: some View {
        Button { open(title, page()) } label: {
            HStack {
                FlyoutHeader(title: title)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            }
            .padding(.vertical, 2).padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(hover ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, -4)
        .onHover { hover = $0 }
    }
}

struct ControlSection: Identifiable {
    let id: String
    let view: AnyView
}

/// Windows-style quick settings: our own tiles and sliders, plus shortcuts
/// into Apple's Control Center for the rest.
final class ControlCenterItem: TrayItem {
    let id = "controlcenter"
    var redraw: () -> Void = {}
    var tooltip: String? { "Control Center" }
    /// Filled by main.swift from the other system items (volume, brightness...).
    var sections: () -> [ControlSection] = { [] }
    var tiles: () -> [ControlTile] = { [] }

    func draw(in r: NSRect) { drawTrayGlyph("switch.2", in: r) }

    func click(anchor: NSRect) {
        Flyout.toggle(owner: id, anchor: anchor, width: 340) {
            ControlCenterFlyout(tiles: tiles() + ControlTile.builtin, sections: sections())
        }
    }

    func rightClick(anchor: NSRect) { openAppleControlCenter() }
}

/// One square-ish toggle button in the grid.
struct ControlTile: Identifiable {
    let id: String
    let title: String
    let symbol: String
    /// nil = not a toggle (always drawn "off", acts as a shortcut).
    var isOn: () -> Bool? = { nil }
    var subtitle: () -> String? = { nil }
    /// Replaces the SF Symbol (for glyphs SF Symbols lacks, like Bluetooth's).
    var icon: AnyView? = nil
    let action: () -> Void
    /// A submenu: tapping the tile opens this page inside the flyout.
    var page: (() -> AnyView)? = nil

    static var builtin: [ControlTile] {
        [
            ControlTile(id: "dark", title: "Dark Mode", symbol: "circle.lefthalf.filled",
                        isOn: { NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua },
                        action: { toggleDarkMode() }),
            ControlTile(id: "focus", title: "Focus", symbol: "moon.fill", action: openAppleControlCenter),
            ControlTile(id: "airdrop", title: "AirDrop", symbol: "airplayaudio", action: openAppleControlCenter),
            ControlTile(id: "mirroring", title: "Screen Mirroring", symbol: "rectangle.on.rectangle", action: openAppleControlCenter),
        ]
    }
}

private func toggleDarkMode() {
    DispatchQueue.global(qos: .userInitiated).async {
        var err: NSDictionary?
        NSAppleScript(source: "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")?
            .executeAndReturnError(&err)
        if let err { NSLog("VistaBar dark mode: \(err)") }
    }
}

struct ControlCenterFlyout: View {
    let tiles: [ControlTile]
    let sections: [ControlSection]
    @State private var tick = 0  // re-reads toggle state after a tap
    @State private var page: (title: String, view: AnyView)?

    private func tileView(_ t: ControlTile) -> some View {
        TileView(tile: t, tick: tick) {
            if let p = t.page { page = (t.title, p()); return }
            t.action(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { tick += 1 }
        }
    }

    var body: some View {
        if let page {
            VStack(alignment: .leading, spacing: 8) {
                Button { self.page = nil; tick += 1 } label: {
                    HStack(spacing: 4) { Image(systemName: "chevron.left"); Text("Control Center") }
                        .foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().overlay(Color.white.opacity(0.2))
                page.view
            }
        } else {
            main.environment(\.openControlPage) { title, view in page = (title, view) }
        }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Plain stacks, not LazyVGrid: lazy grids only render the first
            // cell when hosted outside a scroll view.
            VStack(spacing: 8) {
                ForEach(Array(stride(from: 0, to: tiles.count, by: 2)), id: \.self) { i in
                    HStack(spacing: 8) {
                        tileView(tiles[i])
                        if i + 1 < tiles.count { tileView(tiles[i + 1]) } else { Color.clear.frame(maxWidth: .infinity) }
                    }
                }
            }
            ForEach(sections) { s in
                Divider().overlay(Color.white.opacity(0.2))
                s.view
            }
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutLink(title: "More controls…", action: openAppleControlCenter)
        }
    }
}

private struct TileView: View {
    let tile: ControlTile
    let tick: Int
    let tap: () -> Void
    @State private var hover = false
    private let accent = Color(red: 0.17, green: 0.49, blue: 0.8)

    var body: some View {
        let on = tile.isOn() ?? false
        Button(action: tap) {
            HStack(spacing: 8) {
                Group {
                    if let icon = tile.icon { icon } else { Image(systemName: tile.symbol).font(.system(size: 15)) }
                }
                .frame(width: 26, height: 26)
                .background(Circle().fill(on ? accent : Color.white.opacity(0.15)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(tile.title).lineLimit(1)
                    if let s = tile.subtitle() { Text(s).font(.custom("Selawik", size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if tile.page != nil { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.6)) }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 4).fill(LinearGradient(
            colors: hover ? [Color.white.opacity(0.22), accent.opacity(0.3)] : [Color.white.opacity(0.10), Color.white.opacity(0.04)],
            startPoint: .top, endPoint: .bottom)))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(hover ? 0.35 : 0.18), lineWidth: 1))
        .onHover { hover = $0 }
        .id(tick)
    }
}

/// Compact volume row for Control Center.
struct VolumeSection: View {
    @ObservedObject var model: SoundModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SubmenuHeader(title: "Sound: " + (model.deviceName.isEmpty ? "Speakers" : model.deviceName)) { [model] in
                AnyView(OutputPage(model: model))
            }
            HStack(spacing: 10) {
                Button { model.setMuted(!model.muted) } label: {
                    Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.3.fill",
                          variableValue: model.muted ? nil : Double(model.volume)).frame(width: 26)
                }.buttonStyle(.plain).disabled(!model.hasMute)
                Slider(value: Binding(get: { Double(model.volume) }, set: { model.setVolume(Float($0)) }), in: 0...1)
                    .tint(Color(red: 0.55, green: 0.78, blue: 1)).disabled(!model.hasVolume)
            }
        }
    }
}

/// Control Center submenu: pick the sound output device.
struct OutputPage: View {
    @ObservedObject var model: SoundModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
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
        .onAppear { model.refresh() }
    }
}
