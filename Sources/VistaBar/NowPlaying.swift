import AppKit
import Combine
import SwiftUI

/// A Now Playing widget in the tray: artwork, title/artist and transport
/// buttons for whatever app holds the system's now-playing session (Music,
/// Spotify, browsers, anything that shows in macOS's own Now Playing).
///
/// Since macOS 15.4 MediaRemote's now-playing API is entitlement-gated for
/// third-party apps. ungive/mediaremote-adapter (BSD-3, vendored in
/// Vendor/mediaremote-adapter) works around that by loading a small framework
/// into /usr/bin/perl, which is entitled; we run its `stream` command as a
/// child process and read JSON lines, and use `send` for transport commands.
final class NowPlayingItem: TrayItem {
    let id = "nowplaying"
    var redraw: () -> Void = {}
    let model = NowPlayingModel()

    private static let art: CGFloat = (Theme.bar * 0.62).rounded()
    private static let button: CGFloat = (Theme.bar * 0.5).rounded()
    private static let textMax: CGFloat = 170
    private static let titleFont = NSFont(name: "Selawik", size: (Theme.bar * 0.26).rounded()) ?? .systemFont(ofSize: 12)
    private static let artistFont = NSFont(name: "Selawik", size: (Theme.bar * 0.22).rounded()) ?? .systemFont(ofSize: 10)
    private enum Part { case info, previous, playPause, next }

    init() { model.onChange = { [weak self] in self?.redraw() } }

    /// Zero width hides the slot while no app has a now-playing session.
    var width: CGFloat {
        guard model.active else { return 0 }
        return 6 + Self.art + 8 + textWidth + 4 + Self.button * 3 + 4
    }

    private var textWidth: CGFloat {
        let t = (model.title as NSString).size(withAttributes: [.font: Self.titleFont]).width
        let a = (model.subtitle as NSString).size(withAttributes: [.font: Self.artistFont]).width
        return min(Self.textMax, max(60, ceil(max(t, a))))
    }

    var tooltip: String? {
        guard model.active else { return nil }
        return [model.title, model.artist, model.appName].filter { !$0.isEmpty }.joined(separator: " – ")
    }

    private func layout(_ r: NSRect) -> (art: NSRect, text: NSRect, buttons: [(Part, NSRect)]) {
        let art = NSRect(x: r.minX + 6, y: r.midY - Self.art / 2, width: Self.art, height: Self.art)
        let text = NSRect(x: art.maxX + 8, y: r.minY, width: textWidth, height: r.height)
        var x = text.maxX + 4
        var buttons: [(Part, NSRect)] = []
        for p in [Part.previous, .playPause, .next] {
            buttons.append((p, NSRect(x: x, y: r.midY - Self.button / 2, width: Self.button, height: Self.button)))
            x += Self.button
        }
        return (art, text, buttons)
    }

    func draw(in r: NSRect) {
        guard model.active else { return }
        let l = layout(r)
        // Artwork in a thin Vista-style frame; the player's icon when there's none.
        NSGraphicsContext.saveGraphicsState()
        let clip = NSBezierPath(roundedRect: l.art, xRadius: 2, yRadius: 2)
        clip.addClip()
        if let img = model.artwork {
            let s = img.size, k = max(l.art.width / max(s.width, 1), l.art.height / max(s.height, 1))
            let d = NSRect(x: l.art.midX - s.width * k / 2, y: l.art.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
            img.draw(in: d, from: .zero, operation: .sourceOver, fraction: 1)
        } else {
            NSColor(white: 1, alpha: 0.08).setFill(); l.art.fill()
            model.appIcon?.draw(in: l.art.insetBy(dx: 3, dy: 3), from: .zero, operation: .sourceOver, fraction: 1)
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 1, alpha: 0.3).setStroke()
        let frame = NSBezierPath(roundedRect: l.art.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2)
        frame.lineWidth = 1; frame.stroke()

        // Two lines, truncated, with the Vista tray's soft drop shadow.
        let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.8); shadow.shadowBlurRadius = 2; shadow.shadowOffset = .init(width: 0, height: -1)
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        let alpha: CGFloat = model.playing ? 1 : 0.65
        let title = NSAttributedString(string: model.title, attributes: [.font: Self.titleFont, .foregroundColor: NSColor(white: 1, alpha: alpha), .shadow: shadow, .paragraphStyle: para])
        let sub = NSAttributedString(string: model.subtitle, attributes: [.font: Self.artistFont, .foregroundColor: NSColor(white: 0.8, alpha: alpha), .shadow: shadow, .paragraphStyle: para])
        let th = title.size().height, sh = sub.size().height
        // The tray view is flipped (y grows downward).
        let flipped = NSGraphicsContext.current?.isFlipped ?? false
        let top = flipped ? r.midY - (th + sh) / 2 : r.midY + (th + sh) / 2
        let titleY = flipped ? top : top - th, subY = flipped ? top + th : top - th - sh
        title.draw(with: NSRect(x: l.text.minX, y: titleY, width: l.text.width, height: th), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        sub.draw(with: NSRect(x: l.text.minX, y: subY, width: l.text.width, height: sh), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        for (p, br) in l.buttons {
            let name: String
            switch p {
            case .previous: name = "backward.fill"
            case .next: name = "forward.fill"
            default: name = model.playing ? "pause.fill" : "play.fill"
            }
            drawTrayGlyph(name, in: br, size: (Theme.trayGlyph * (p == .playPause ? 0.95 : 0.75)).rounded())
        }
    }

    private func part(at anchor: NSRect) -> Part {
        let p = NSEvent.mouseLocation
        let local = NSPoint(x: p.x - anchor.minX, y: p.y - anchor.minY)
        let l = layout(NSRect(origin: .zero, size: anchor.size))
        // Buttons hit-test over the full bar height so they're easy to click.
        return l.buttons.first { local.x >= $0.1.minX && local.x < $0.1.maxX }?.0 ?? .info
    }

    func click(anchor: NSRect) {
        switch part(at: anchor) {
        case .previous: model.send(.previous)
        case .playPause: model.send(.playPause)
        case .next: model.send(.next)
        case .info:
            guard model.active || Flyout.current?.owner == id else { return }
            Flyout.toggle(owner: id, anchor: anchor, width: 320) { NowPlayingFlyout(model: model) }
        }
    }

    func rightClick(anchor: NSRect) { model.openPlayer() }
}

final class NowPlayingModel: ObservableObject {
    enum Command: Int { case play = 0, pause = 1, playPause = 2, next = 4, previous = 5 }

    @Published private(set) var active = false
    @Published private(set) var playing = false
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var album = ""
    @Published private(set) var artwork: NSImage?
    @Published private(set) var appName = ""
    @Published private(set) var appIcon: NSImage?
    @Published private(set) var duration: Double = 0
    private var elapsed: Double = 0, elapsedAt = Date(), rate: Double = 0
    private var bundleID = ""
    var onChange: () -> Void = {}

    var subtitle: String { artist.isEmpty ? appName : artist }
    /// Live position, extrapolated from the last report.
    var position: Double { min(duration, elapsed + (playing ? Date().timeIntervalSince(elapsedAt) * rate : 0)) }

    private var process: Process?
    private var buffer = Data()
    private let framework = Bundle.main.privateFrameworksURL?.appendingPathComponent("MediaRemoteAdapter.framework").path ?? ""
    private let script = Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl")?.path ?? ""

    init() {
        start()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.process?.terminationHandler = nil
            self?.process?.terminate()
        }
    }

    private func start() {
        guard FileManager.default.fileExists(atPath: framework), FileManager.default.fileExists(atPath: script) else {
            NSLog("VistaBar now playing: adapter missing from the app bundle"); return
        }
        // A stream left behind by a previous Vista Bar (killed, crashed) keeps
        // running as an orphan; end it before starting ours.
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        kill.arguments = ["-f", "\(script) \(framework) stream"]
        try? kill.run(); kill.waitUntilExit()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [script, framework, "stream", "--no-diff", "--debounce=100"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            DispatchQueue.main.async { self?.receive(d) }
        }
        p.terminationHandler = { [weak self] _ in
            out.fileHandleForReading.readabilityHandler = nil
            // The adapter dies with media daemons restarting; come back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.start() }
        }
        do { try p.run(); process = p } catch { NSLog("VistaBar now playing: %@", "\(error)") }
    }

    private func receive(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  obj["type"] as? String == "data" else { continue }
            apply(obj["payload"] as? [String: Any] ?? [:])
        }
    }

    private func apply(_ p: [String: Any]) {
        let t = p["title"] as? String ?? ""
        active = !t.isEmpty
        playing = p["playing"] as? Bool ?? false
        title = t
        artist = p["artist"] as? String ?? ""
        album = p["album"] as? String ?? ""
        duration = p["duration"] as? Double ?? 0
        elapsed = p["elapsedTime"] as? Double ?? 0
        rate = p["playbackRate"] as? Double ?? (playing ? 1 : 0)
        elapsedAt = (p["timestamp"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
        if let s = p["artworkData"] as? String, let d = Data(base64Encoded: s, options: .ignoreUnknownCharacters) {
            artwork = NSImage(data: d)
        } else {
            artwork = nil
        }
        let bid = p["bundleIdentifier"] as? String ?? ""
        if bid != bundleID {
            bundleID = bid
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
            appIcon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            appName = url.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleName") as? String }
                ?? url?.deletingPathExtension().lastPathComponent ?? ""
        }
        onChange()
    }

    func send(_ c: Command) {
        guard !script.isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [script, framework, "send", "\(c.rawValue)"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
        // Feel instant; the stream confirms (or corrects) a moment later.
        if c == .playPause { playing.toggle(); onChange() }
    }

    func openPlayer() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return }
        app.activate()
    }
}

struct NowPlayingFlyout: View {
    @ObservedObject var model: NowPlayingModel
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlyoutHeader(title: model.appName.isEmpty ? "Now Playing" : model.appName)
            HStack(alignment: .center, spacing: 12) {
                Group {
                    if let img = model.artwork {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    } else if let icon = model.appIcon {
                        ZStack { Color.white.opacity(0.08); Image(nsImage: icon).resizable().padding(10) }
                    } else {
                        ZStack { Color.white.opacity(0.08); Image(systemName: "music.note").font(.system(size: 28)).foregroundStyle(.white.opacity(0.5)) }
                    }
                }
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.title.isEmpty ? "Nothing playing" : model.title).font(.custom("Selawik", size: 15)).lineLimit(2)
                    Text(model.artist).foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1)).lineLimit(1)
                    Text(model.album).font(.custom("Selawik", size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.duration > 0 {
                let pos = model.position
                VStack(spacing: 2) {
                    ProgressView(value: pos, total: model.duration).progressViewStyle(.linear).tint(Color(red: 0.4, green: 0.7, blue: 1))
                    HStack {
                        Text(Self.time(pos)); Spacer(); Text(Self.time(model.duration))
                    }
                    .font(.custom("Selawik", size: 11)).foregroundStyle(.white.opacity(0.6))
                }
                .id(now)
            }
            HStack(spacing: 24) {
                Spacer()
                transport("backward.fill", .previous)
                transport(model.playing ? "pause.fill" : "play.fill", .playPause, size: 22)
                transport("forward.fill", .next)
                Spacer()
            }
        }
        .onReceive(tick) { now = $0 }
    }

    private static func time(_ s: Double) -> String {
        let t = Int(s.rounded(.down))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    private func transport(_ symbol: String, _ c: NowPlayingModel.Command, size: CGFloat = 16) -> some View {
        Button { model.send(c) } label: {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 36, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
