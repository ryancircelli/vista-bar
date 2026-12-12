import AppKit

/// One taskbar button: a pinned app, a running app, or both. Like Windows 11's
/// "always combine", every window of an app shares its one button.
struct TaskItem: Equatable {
    let bundleID: String
    let url: URL
    var pinned: Bool
    var app: NSRunningApplication?
    var windows: Int = 0
    /// Window title, for running programs without an app bundle (Minecraft's
    /// java), whose process name says nothing.
    var title: String? = nil

    var running: Bool { app != nil && !(app!.isTerminated) }
    var isApp: Bool { url.pathExtension == "app" }
    /// A bare process (no bundle id): shown while running, can't be pinned.
    var isProcess: Bool { bundleID.hasPrefix("pid:") }
    var name: String { title ?? FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }
}

/// Pinned list (UserDefaults) + live running apps + per-app window counts.
final class Apps {
    var onChange: () -> Void = {}
    private(set) var items: [TaskItem] = []
    private let defaults = UserDefaults.standard
    private var launchOrder: [String] = []
    private var timer: Timer?

    private static let defaultPins = ["com.apple.finder", "com.apple.Safari", "com.apple.mail"]

    var pinned: [String] {
        get { defaults.stringArray(forKey: "pinned") ?? Self.defaultPins }
        set { defaults.set(newValue, forKey: "pinned") }
    }

    init() {
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                  NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                  NSWorkspace.didUnhideApplicationNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.policyStamp = .distantPast; self?.refresh() }
        }
        // Window counts have no notification without Accessibility; poll the cheap window list.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private var seenBare = Set<pid_t>()
    private var policies: [pid_t: Bool] = [:]
    private var policyStamp = Date.distantPast

    func refresh() {
        let me = Bundle.main.bundleIdentifier
        // activationPolicy is a Launch Services round trip per app, so cache
        // it per process and re-ask everyone only every 10 s (apps can switch
        // between regular and accessory while running).
        let now = Date()
        if now.timeIntervalSince(policyStamp) > 10 { policies.removeAll(); policyStamp = now }
        let running = NSWorkspace.shared.runningApplications.filter {
            guard $0.bundleIdentifier != me, !$0.isTerminated else { return false }
            let pid = $0.processIdentifier
            if let p = policies[pid] { return p }
            let p = $0.activationPolicy == .regular
            policies[pid] = p
            return p
        }
        let byID = Dictionary(running.map { (Apps.key($0), $0) }, uniquingKeysWith: { a, _ in a })
        let (counts, titles) = Apps.windowInfo()
        for a in running where !launchOrder.contains(Apps.key(a)) { launchOrder.append(Apps.key(a)) }
        launchOrder.removeAll { byID[$0] == nil }

        var out: [TaskItem] = []
        let pins = pinned
        // Bare processes a pinned launcher started (e.g. a PrismLauncher script
        // running java): the pin lights up instead of adding a second button.
        var claimed = Set<pid_t>()
        let bare = running.filter { $0.bundleIdentifier == nil }
        for id in pins {
            // A pin is a bundle id, or a path for apps without one (e.g. script
            // wrappers) and for files and folders.
            if id.hasPrefix("/") {
                guard FileManager.default.fileExists(atPath: id) else { continue }
                let url = URL(fileURLWithPath: id)
                var app = running.first { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL }
                if app == nil, case let markers = Apps.launchMarkers(id), !markers.isEmpty {
                    app = bare.first { a in
                        !claimed.contains(a.processIdentifier) && markers.contains { Apps.commandLine(a.processIdentifier).contains($0) }
                    }
                }
                if let a = app, a.bundleIdentifier == nil { claimed.insert(a.processIdentifier) }
                out.append(TaskItem(bundleID: id, url: url, pinned: true, app: app))
                continue
            }
            guard let url = byID[id]?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            out.append(TaskItem(bundleID: id, url: url, pinned: true, app: byID[id]))
        }
        for id in launchOrder where !pins.contains(id) {
            guard let a = byID[id], !claimed.contains(a.processIdentifier), let url = a.bundleURL ?? a.executableURL else { continue }
            var item = TaskItem(bundleID: id, url: url, pinned: false, app: a)
            if a.bundleIdentifier == nil {
                // Bare processes count once they've shown a window, and stay
                // while minimized (minimized windows aren't on screen).
                if counts[a.processIdentifier] != nil { seenBare.insert(a.processIdentifier) }
                guard seenBare.contains(a.processIdentifier) else { continue }
                item.title = titles[a.processIdentifier] ?? a.localizedName
            }
            out.append(item)
        }
        for i in out.indices {
            guard let a = out[i].app else { continue }
            out[i].windows = counts[a.processIdentifier] ?? 0
            // Finder is always running; like Explorer it only counts as open with a window.
            if out[i].bundleID == "com.apple.finder" && out[i].windows == 0 { out[i].app = nil }
        }
        if out != items { items = out; onChange() }
    }

    func setPinned(_ id: String, _ on: Bool) {
        var p = pinned.filter { $0 != id }
        if on {  // pin in place: after the pinned items that sit before it on the bar
            let before = items.prefix { $0.bundleID != id }.filter { $0.pinned }.count
            p.insert(id, at: min(before, p.count))
        }
        pinned = p; refresh()
    }

    /// The pin key for a file: apps by bundle id (survives moves and
    /// updates); apps without one, files and folders by path. Aliases and
    /// symlinks resolve to what they point at.
    static func pinKey(_ url: URL) -> String {
        var url = url
        if let r = try? URL(resolvingAliasFileAt: url) { url = r }
        url = url.resolvingSymlinksInPath()
        return (url.pathExtension == "app" ? Bundle(url: url)?.bundleIdentifier : nil) ?? url.standardizedFileURL.path
    }

    func isPinned(url: URL) -> Bool { pinned.contains(Apps.pinKey(url)) }

    func setPinned(url: URL, _ on: Bool) {
        let id = Apps.pinKey(url)
        if on && pinned.contains(id) { return }  // keep its place
        if !on { setPinned(url.standardizedFileURL.path, false) }
        setPinned(id, on)
    }

    func movePinned(_ id: String, to index: Int) {
        var p = pinned.filter { $0 != id }
        p.insert(id, at: min(max(index, 0), p.count))
        pinned = p; refresh()
    }

    /// Normal app windows per pid (on-screen only: hidden and minimised windows
    /// need Accessibility to see).
    /// Strings in a game's command line that tie it to a pinned launcher
    /// script: for `prismlauncher --launch ID`, that instance's folder.
    private static var markerCache: [String: [String]] = [:]
    static func launchMarkers(_ appPath: String) -> [String] {
        if let m = markerCache[appPath] { return m }
        var m: [String] = []
        let exeDir = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS")
        let scripts = (try? FileManager.default.contentsOfDirectory(at: exeDir, includingPropertiesForKeys: nil)) ?? []
        for f in scripts {
            guard let text = try? String(contentsOf: f, encoding: .utf8), text.hasPrefix("#!"),
                  let r = text.range(of: #"--launch"?\s+"?([^"\s]+)"#, options: .regularExpression) else { continue }
            let id = text[r].replacingOccurrences(of: #"--launch"?\s+"?"#, with: "", options: .regularExpression)
            let base = NSHomeDirectory() + "/Library/Application Support/PrismLauncher/instances"
            for dir in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] {
                let cfg = (try? String(contentsOfFile: "\(base)/\(dir)/instance.cfg", encoding: .utf8)) ?? ""
                if dir == id || cfg.contains(id) { m.append("/instances/\(dir)/") }
            }
        }
        markerCache[appPath] = m
        return m
    }

    /// A process's full argument list (KERN_PROCARGS2), joined by spaces.
    private static var argsCache: [pid_t: String] = [:]
    static func commandLine(_ pid: pid_t) -> String {
        if let c = argsCache[pid] { return c }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return "" }
        let text = String(decoding: buf[4..<size].map { $0 == 0 ? 0x20 : $0 }, as: UTF8.self)
        argsCache[pid] = text
        return text
    }

    /// Running apps by bundle id; bare processes (java) by pid.
    static func key(_ a: NSRunningApplication) -> String { a.bundleIdentifier ?? "pid:\(a.processIdentifier)" }

    /// Window counts and first titles per app from one window-list query.
    static func windowInfo() -> ([pid_t: Int], [pid_t: String]) {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [NSDictionary]
        else { return ([:], [:]) }
        var c: [pid_t: Int] = [:], t: [pid_t: String] = [:]
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t else { continue }
            if t[pid] == nil, let name = w[kCGWindowName as String] as? String, !name.isEmpty { t[pid] = name }
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  (b["Width"] ?? 0) >= 80, (b["Height"] ?? 0) >= 60,
                  ((w[kCGWindowAlpha as String] as? CGFloat) ?? 1) > 0 else { continue }
            c[pid, default: 0] += 1
        }
        return (c, t)
    }
}
