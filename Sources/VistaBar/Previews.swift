import AppKit
import ScreenCaptureKit
import SwiftUI

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ el: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Windows 7 taskbar thumbnails: hover a running button and a glass strip of
/// live window previews rises above it. Click one to switch to that window,
/// × to close it. Moving along the bar swaps the strip without the delay.
final class Previews: NSPanel {
    static let shared = Previews()

    private let model = PreviewModel()
    private var pid: pid_t?
    private var showTimer: Timer?
    private var hideTimer: Timer?
    private var refreshTimer: Timer?
    private var anchor: NSRect = .zero

    override var canBecomeKey: Bool { false }

    private init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        isMovable = false
        model.dismiss = { [weak self] in self?.hideNow() }
        model.sizeChanged = { [weak self] in self?.place() }
        let host = NSHostingView(rootView: PreviewStrip(model: model).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        contentView = host
        // Leaving the strip itself also hides it.
        let tracker = HoverTracker { [weak self] inside in
            if inside { self?.hideTimer?.invalidate() } else { self?.scheduleHide() }
        }
        host.addSubview(tracker)
        tracker.frame = host.bounds
        tracker.autoresizingMask = [.width, .height]
    }

    /// Called by the bar as the pointer moves over buttons; nil = off them.
    func hover(app: NSRunningApplication?, name: String, anchor: NSRect) {
        guard let app, !StartMenu.isOpen, Flyout.current == nil else {
            showTimer?.invalidate(); showTimer = nil
            if isVisible { scheduleHide() }
            return
        }
        hideTimer?.invalidate()
        if pid == app.processIdentifier && (isVisible || showTimer != nil) { return }
        showTimer?.invalidate()
        let go = { [weak self] in self?.show(app: app, name: name, anchor: anchor) }
        if isVisible { go() } else {
            showTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in go() }
        }
    }

    /// Clicks and drags on the bar dismiss the strip at once.
    func hideNow() {
        showTimer?.invalidate(); showTimer = nil
        hideTimer?.invalidate(); hideTimer = nil
        refreshTimer?.invalidate(); refreshTimer = nil
        pid = nil
        model.clear()
        orderOut(nil)
    }

    private func scheduleHide() {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            guard let self else { return }
            // Still over the strip: keep it.
            if self.isVisible && self.frame.contains(NSEvent.mouseLocation) { return }
            self.hideNow()
        }
    }

    private func show(app: NSRunningApplication, name: String, anchor: NSRect) {
        showTimer = nil
        pid = app.processIdentifier
        self.anchor = anchor
        model.load(app: app, name: name)
        place()
        orderFrontRegardless()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.model.refresh() }
    }

    private func place() {
        guard let s = NSScreen.screens.first else { return }
        let size = model.size
        var x = anchor.midX - size.width / 2
        x = min(max(x, s.frame.minX + 4), s.frame.maxX - size.width - 4)
        setFrame(NSRect(x: x, y: s.frame.minY + Theme.bar, width: size.width, height: size.height), display: true)
    }
}

/// Tells the panel when the pointer enters or leaves it.
private final class HoverTracker: NSView {
    let changed: (Bool) -> Void
    init(_ changed: @escaping (Bool) -> Void) { self.changed = changed; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { changed(true) }
    override func mouseExited(with event: NSEvent) { changed(false) }
}

// MARK: - Model

struct PreviewWindow: Identifiable {
    let id: CGWindowID
    let element: AXUIElement
    var title: String
    var minimized: Bool
    var size: CGSize
    var image: NSImage?
}

final class PreviewModel: ObservableObject {
    @Published private(set) var windows: [PreviewWindow] = []
    @Published private(set) var appName = ""
    @Published private(set) var appIcon: NSImage?
    private var app: NSRunningApplication?
    private var generation = 0
    var dismiss: () -> Void = {}
    var sizeChanged: () -> Void = {}

    static let thumbH: CGFloat = 120
    static let maxThumbW: CGFloat = 200
    static let pad: CGFloat = 8
    static let titleH: CGFloat = 22

    func thumbSize(_ w: PreviewWindow) -> CGSize {
        let aspect = w.size.height > 0 ? w.size.width / w.size.height : 1.6
        var t = CGSize(width: Self.thumbH * aspect, height: Self.thumbH)
        if t.width > Self.maxThumbW { t = CGSize(width: Self.maxThumbW, height: Self.maxThumbW / aspect) }
        if t.width < 80 { t.width = 80 }
        return t
    }

    var size: NSSize {
        if windows.isEmpty { return NSSize(width: 180, height: Self.titleH + 2 * Self.pad + 8) }
        let w = windows.map { thumbSize($0).width + 2 * Self.pad }.reduce(0, +) + Self.pad
        return NSSize(width: max(w, 160), height: Self.titleH + Self.thumbH + 3 * Self.pad + 4)
    }

    func clear() { generation += 1; windows = []; app = nil }

    func load(app: NSRunningApplication, name: String) {
        generation += 1
        self.app = app
        appName = name
        appIcon = app.icon
        windows = Self.axWindows(app.processIdentifier)
        sizeChanged()
        capture()
    }

    func refresh() {
        guard let app else { return }
        let fresh = Self.axWindows(app.processIdentifier)
        let images = Dictionary(windows.map { ($0.id, $0.image) }, uniquingKeysWith: { a, _ in a })
        let changed = fresh.map(\.id) != windows.map(\.id)
        windows = fresh.map { var w = $0; w.image = images[w.id] ?? nil; return w }
        if changed { sizeChanged() }
        if windows.isEmpty && app.isTerminated { dismiss(); return }
        capture()
    }

    /// The app's standard windows, in AX (front-to-back) order.
    static func axWindows(_ pid: pid_t) -> [PreviewWindow] {
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, 0.3)
        guard let wins: [AXUIElement] = AX.attr(el, kAXWindowsAttribute) else { return [] }
        // Subroles aren't reliable (Mail's main window says AXDialog), so keep
        // whatever lives on the normal window layer and isn't a floating panel.
        let cg = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [NSDictionary] ?? []
        let normal = Set(cg.compactMap { w -> CGWindowID? in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0 else { return nil }
            return w[kCGWindowNumber as String] as? CGWindowID
        })
        var out: [PreviewWindow] = []
        for w in wins {
            let sub: String = AX.attr(w, kAXSubroleAttribute) ?? ""
            if sub == kAXFloatingWindowSubrole as String || sub == kAXSystemFloatingWindowSubrole as String { continue }
            var id: CGWindowID = 0
            guard _AXUIElementGetWindow(w, &id) == .success, id != 0, normal.contains(id) else { continue }
            let size = AX.size(w) ?? .zero
            if size.width < 80 || size.height < 60 { continue }
            out.append(PreviewWindow(id: id, element: w, title: AX.attr(w, kAXTitleAttribute) ?? "",
                                     minimized: (AX.attr(w, kAXMinimizedAttribute) as Bool?) ?? false,
                                     size: size, image: nil))
        }
        return out
    }

    /// Live window images from ScreenCaptureKit. Minimized windows included:
    /// ScreenCaptureKit still renders them, and Windows 7 previews them too.
    /// A window it can't capture keeps the app icon.
    private func capture() {
        let gen = generation
        let wanted = windows.map { ($0.id, thumbSize($0)) }
        guard !wanted.isEmpty else { return }
        Task { [weak self] in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return }
            let scale = NSScreen.screens.first?.backingScaleFactor ?? 2
            for (id, t) in wanted {
                guard let sw = content.windows.first(where: { $0.windowID == id }) else { continue }
                let cfg = SCStreamConfiguration()
                cfg.width = Int(t.width * scale); cfg.height = Int(t.height * scale)
                cfg.showsCursor = false
                cfg.ignoreShadowsSingleWindow = true
                guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: sw), configuration: cfg) else { continue }
                let img = NSImage(cgImage: cg, size: t)
                await MainActor.run {
                    guard let self, self.generation == gen, let i = self.windows.firstIndex(where: { $0.id == id }) else { return }
                    self.windows[i].image = img
                }
            }
        }
    }

    func focus(_ w: PreviewWindow) {
        if w.minimized { AXUIElementSetAttributeValue(w.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(w.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        app?.unhide()
        app?.activate()
        dismiss()
    }

    func close(_ w: PreviewWindow) {
        if let b: AXUIElement = AX.attr(w.element, kAXCloseButtonAttribute) {
            AXUIElementPerformAction(b, kAXPressAction as CFString)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refresh() }
    }
}

// MARK: - View

struct PreviewStrip: View {
    @ObservedObject var model: PreviewModel

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if model.windows.isEmpty {
                HStack(spacing: 6) {
                    if let i = model.appIcon { Image(nsImage: i).resizable().frame(width: 16, height: 16) }
                    Text(model.appName).lineLimit(1)
                }
                .padding(PreviewModel.pad + 4)
            }
            ForEach(model.windows) { w in
                PreviewTile(window: w, model: model)
            }
        }
        .padding(.horizontal, model.windows.isEmpty ? 0 : PreviewModel.pad / 2)
        .padding(.vertical, PreviewModel.pad / 2)
        .frame(width: model.size.width, height: model.size.height)
        .background(
            ZStack {
                VisualEffect()
                LinearGradient(colors: [Color(white: 0.24, opacity: 0.8), Color(white: 0.05, opacity: 0.9)], startPoint: .top, endPoint: .bottom)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.3), lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 5).inset(by: 1).strokeBorder(Color.black.opacity(0.6), lineWidth: 1))
        .font(.custom("Selawik", size: 12.5))
        .foregroundStyle(.white)
    }
}

private struct PreviewTile: View {
    let window: PreviewWindow
    @ObservedObject var model: PreviewModel
    @State private var hover = false

    var body: some View {
        let t = model.thumbSize(window)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if let i = model.appIcon { Image(nsImage: i).resizable().frame(width: 14, height: 14) }
                Text(window.title.isEmpty ? model.appName : window.title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if hover {
                    Button { model.close(window) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            .frame(width: 18, height: 15)
                            .background(RoundedRectangle(cornerRadius: 3).fill(LinearGradient(colors: [Color(red: 0.9, green: 0.45, blue: 0.4), Color(red: 0.7, green: 0.15, blue: 0.1)], startPoint: .top, endPoint: .bottom)))
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.black.opacity(0.5), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                }
            }
            .frame(width: t.width, height: PreviewModel.titleH - 4)
            ZStack {
                if let img = window.image {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                } else if let i = model.appIcon {
                    Image(nsImage: i).resizable().frame(width: 48, height: 48).opacity(0.85)
                }
            }
            .frame(width: t.width, height: PreviewModel.thumbH)
        }
        .padding(PreviewModel.pad / 2 + 2)
        .background(
            Group {
                if hover {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.06)], startPoint: .top, endPoint: .bottom))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
                }
            }
        )
        .padding(.horizontal, PreviewModel.pad / 2 - 2)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.focus(window) }
    }
}
