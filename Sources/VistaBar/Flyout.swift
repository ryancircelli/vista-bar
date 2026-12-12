import AppKit
import SwiftUI

/// A Windows 7-style flyout above the bar (volume, Wi-Fi, calendar...):
/// dark Aero glass frame around SwiftUI content. One open at a time; closes on
/// a click elsewhere, Esc, or clicking its tray icon again.
final class Flyout: NSPanel {
    static private(set) var current: Flyout?
    private(set) var owner = ""
    private var monitors: [Any] = []

    override var canBecomeKey: Bool { true }  // text fields (Wi-Fi password)

    /// Toggles: a second click on the same tray icon closes it.
    static func toggle<V: View>(owner: String, anchor: NSRect, width: CGFloat = 300, @ViewBuilder content: () -> V) {
        if let c = current, c.owner == owner { c.dismiss(); return }
        current?.dismiss()
        let f = Flyout(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        f.owner = owner
        f.isOpaque = false; f.backgroundColor = .clear; f.hasShadow = true
        f.level = .popUpMenu
        f.collectionBehavior = [.canJoinAllSpaces, .transient]
        f.isMovable = false
        let host = FlyoutHost(rootView: AnyView(FlyoutChrome { content() }.frame(width: width).environment(\.colorScheme, .dark)))
        // NSHostingView would resize the window itself, keeping the top edge
        // fixed and pushing the bottom down over the bar; we size it instead.
        host.sizingOptions = [.intrinsicContentSize]
        f.contentView = host
        let size = host.fittingSize
        f.place(size: size, anchor: anchor)
        current = f
        NotificationCenter.default.post(name: Tray.changed, object: nil)
        f.orderFrontRegardless()
        f.makeKey()
        f.watch()
    }

    /// Re-measure after the content changes height (lists loading, etc.).
    static func refit() {
        guard let f = current, let host = f.contentView else { return }
        let size = host.fittingSize
        var fr = f.frame  // bottom stays on the bar; grows upward
        guard abs(fr.size.height - size.height) > 0.5 else { return }
        fr.size.height = size.height
        f.setFrame(fr, display: true)
    }

    static func close() { current?.dismiss() }

    private func place(size: NSSize, anchor: NSRect) {
        guard let s = NSScreen.screens.first else { return }
        let margin: CGFloat = 8
        var x = anchor.midX - size.width / 2
        x = min(max(x, s.frame.minX + margin), s.frame.maxX - size.width - margin)
        // Sits directly on top of the bar, like Windows 7 flyouts.
        setFrame(NSRect(x: x, y: s.frame.minY + Theme.bar, width: size.width, height: size.height), display: true)
    }

    private func watch() {
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            // Clicks on our own bar arrive as local events; anything global is outside.
            self?.dismiss()
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] e in
            guard let self else { return e }
            if e.type == .keyDown { if e.keyCode == 53 { self.dismiss(); return nil }; return e }
            if e.window !== self && !(e.window is NSPanel && e.window?.level == NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))) {
                self.dismiss()
            }
            return e
        } as Any)
    }

    func dismiss() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        orderOut(nil)
        if Flyout.current === self { Flyout.current = nil }
        NotificationCenter.default.post(name: Tray.changed, object: nil)  // un-light its tray button
    }
}

/// The glass frame: dark translucent body, light 1px rim, rounded corners.
struct FlyoutChrome<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    VisualEffect()
                    LinearGradient(colors: [Color(white: 0.22, opacity: 0.85), Color(white: 0.05, opacity: 0.92)],
                                   startPoint: .top, endPoint: .bottom)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 6).inset(by: 1).strokeBorder(Color.black.opacity(0.6), lineWidth: 1))
            .font(.custom("Selawik", size: 13))
            .foregroundStyle(.white)
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Section header in flyouts ("Speakers", "Wireless Network Connection").
struct FlyoutHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.custom("Selawik", size: 12)).foregroundStyle(.white.opacity(0.65))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Row button used in lists (networks, devices): hover glass like the bar.
struct FlyoutRow<Label: View>: View {
    var selected = false
    let action: () -> Void
    @ViewBuilder var label: Label
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            label.padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: hover || selected
                                     ? [Color.white.opacity(0.25), Color(red: 0.17, green: 0.49, blue: 0.8).opacity(selected ? 0.45 : 0.3)]
                                     : [.clear, .clear], startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(hover || selected ? 0.3 : 0), lineWidth: 1))
        .onHover { hover = $0 }
    }
}

/// Bottom link ("Open Sound settings...").
struct FlyoutLink: View {
    let title: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: { action(); Flyout.close() }) {
            Text(title).underline(hover).foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1))
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

func openSettings(_ pane: String) {
    // e.g. "com.apple.Sound-Settings.extension"
    if let u = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(u) }
}


/// Re-fits the flyout whenever its SwiftUI content changes size (lists
/// loading, rows expanding), keeping the bottom edge on the bar.
final class FlyoutHost: NSHostingView<AnyView> {
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { Flyout.refit() }
    }
}
