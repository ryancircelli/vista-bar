import AppKit
import SwiftUI

/// The Windows Vista Start menu, opened by the orb.
///
/// Left: a white pane with pinned programs (Internet, E-mail, your pins), the
/// programs you used most recently, and All Programs; under it the Start
/// Search box. Right, on the glass: your folders and system places, with your
/// account picture above. Typing replaces the left pane with search results
/// straight from Spotlight (NSMetadataQuery over the same index), grouped like
/// Vista's: Programs, then Files.
final class StartMenu: NSPanel {
    static private(set) var shared: StartMenu?
    static let visibilityChanged = Notification.Name("VistaStartMenuVisibility")
    static var isOpen: Bool { shared?.isVisible ?? false }

    private var monitors: [Any] = []
    private var orbLevel: NSWindow.Level?
    let model = StartModel()

    override var canBecomeKey: Bool { true }

    static func toggle(fromKey: Bool = false) {
        if isOpen { shared?.dismiss() } else { show(fromKey: fromKey) }
    }

    static func show(fromKey: Bool = false) {
        let m = shared ?? StartMenu()
        shared = m
        m.model.reset()
        m.place()
        // Same level as the orb, ordered just under it, so the orb sits on top
        // of the menu's corner like Vista's.
        let orb = NSApp.windows.first { $0.isOrbWindow }
        // Above everything ordinary (floating and always-on-top windows, the
        // menu bar) like the flyouts; the orb is lifted just above it while
        // open and put back on close.
        m.level = .popUpMenu
        if let orb {
            if m.orbLevel == nil { m.orbLevel = orb.level }
            orb.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        }
        NSApp.activate(ignoringOtherApps: true)
        m.makeKeyAndOrderFront(nil)
        // From the keyboard shortcut there's no click to hand us activation,
        // so take keyboard focus the way window switchers do.
        if fromKey { TakeFocus.window(m) }
        // A hosting view made before the panel is on screen never re-renders,
        // so build it now, once the panel is visible.
        if m.contentView as? NSHostingView<StartMenuView> == nil {
            m.contentView = NSHostingView(rootView: StartMenuView(model: m.model))
        }
        orb?.orderFrontRegardless()
        m.watch()
        NotificationCenter.default.post(name: visibilityChanged, object: nil)
    }

    private init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .transient]
        isMovable = false
        hidesOnDeactivate = false
        model.close = { [weak self] in self?.dismiss() }
    }

    private func place() {
        guard let s = NSScreen.screens.first else { return }
        let size = StartMenuView.size
        setFrame(NSRect(x: s.frame.minX, y: s.frame.minY + Theme.bar, width: size.width, height: size.height), display: true)
    }

    private func watch() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.dismiss()
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] e in
            guard let self else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 { self.model.escape(); return nil }
                return e
            }
            // The orb toggles the menu itself; menus we pop up are their own windows.
            if e.window === self || e.window?.isOrbWindow == true || e.window?.className.contains("Menu") == true { return e }
            self.dismiss()
            return e
        } as Any)
    }

    func dismiss() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        orderOut(nil)
        if let l = orbLevel, let orb = NSApp.windows.first(where: { $0.isOrbWindow }) { orb.level = l }
        orbLevel = nil
        NotificationCenter.default.post(name: StartMenu.visibilityChanged, object: nil)
    }
}

// MARK: - Model

struct StartEntry: Identifiable, Equatable {
    var id: String { url.path + "|" + title }
    let url: URL
    var title: String
    var subtitle: String? = nil
    var bold = false
    /// For results that aren't files (a calculation, a definition): whose
    /// icon to show.
    var iconURL: URL? = nil
    /// A calculation: Enter copies the answer, like Spotlight.
    var copyText: String? = nil

    var isApp: Bool { url.isFileURL && url.pathExtension == "app" && copyText == nil }
    var isSettingsPane: Bool { url.pathExtension == "appex" }
    var icon: NSImage { StartModel.icon(iconURL ?? url) }

    static func file(_ url: URL) -> StartEntry {
        StartEntry(url: url, title: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }
}

struct StartSection: Identifiable {
    var id: String { title }
    let title: String
    let entries: [StartEntry]
}

final class StartModel: ObservableObject {
    enum Page { case home, allPrograms }

    @Published var query = "" { didSet { if query != oldValue { search() } } }
    @Published private(set) var sections: [StartSection] = []
    @Published private(set) var searching = false
    @Published var page = Page.home
    @Published private(set) var pinned: [StartEntry] = []
    @Published private(set) var recent: [StartEntry] = []
    @Published private(set) var recentFiles: [StartEntry] = []
    @Published private(set) var allPrograms: [StartEntry] = []
    @Published var utilitiesOpen = false
    @Published var selection = 0
    /// The picture frame shows the hovered right-pane item's icon, like Vista.
    @Published var pictureOverride: NSImage?
    var close: () -> Void = {}

    let userName = NSFullUserName().isEmpty ? NSUserName() : NSFullUserName()
    @Published private(set) var userPicture: NSImage?

    init() { reloadPicture() }

    /// Re-read on every open so a new account picture shows up right away.
    /// dscl is a subprocess; never wait on it from a SwiftUI body.
    private var pictureData: Data?
    func reloadPicture() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let data = Self.loadUserPictureData()
            DispatchQueue.main.async {
                guard let self, data != self.pictureData else { return }
                self.pictureData = data
                self.userPicture = data.flatMap(NSImage.init(data:))
            }
        }
    }

    private var queries: [NSMetadataQuery] = []
    private var pending: DispatchWorkItem?
    private var generation = 0

    private static var iconCache: [String: NSImage] = [:]
    static func icon(_ url: URL) -> NSImage {
        if let i = iconCache[url.path] { return i }
        let i = url.pathExtension == "appex"
            ? NSWorkspace.shared.icon(forFile: "/System/Applications/System Settings.app")
            : NSWorkspace.shared.icon(forFile: url.path)
        iconCache[url.path] = i
        return i
    }

    // MARK: Pins ("Pin to Start Menu"), stored as pin keys like the taskbar's.

    private static let pinsKey = "startPinned"
    private var pinKeys: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.pinsKey) ?? ["internet", "email"] }
        set { UserDefaults.standard.set(newValue, forKey: Self.pinsKey); loadPinned() }
    }

    func isStartPinned(_ e: StartEntry) -> Bool {
        pinned.contains { $0.url.standardizedFileURL == e.url.standardizedFileURL }
    }

    func setStartPinned(_ e: StartEntry, _ on: Bool) {
        if on {
            let key = Apps.pinKey(e.url)
            if !pinKeys.contains(key) { pinKeys.append(key) }
        } else {
            let path = e.url.standardizedFileURL.path
            pinKeys = pinKeys.filter { key in
                guard let u = Self.resolve(key) else { return true }
                return u.standardizedFileURL.path != path
            }
        }
    }

    private static func resolve(_ key: String) -> URL? {
        switch key {
        case "internet": return NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
        case "email": return NSWorkspace.shared.urlForApplication(toOpen: URL(string: "mailto:someone@example.com")!)
        default:
            if key.hasPrefix("/") { return FileManager.default.fileExists(atPath: key) ? URL(fileURLWithPath: key) : nil }
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: key)
        }
    }

    private func loadPinned() {
        pinned = pinKeys.compactMap { key in
            guard let url = Self.resolve(key) else { return nil }
            let name = StartEntry.file(url).title
            switch key {
            case "internet": return StartEntry(url: url, title: "Internet", subtitle: name, bold: true)
            case "email": return StartEntry(url: url, title: "E-mail", subtitle: name, bold: true)
            default: return StartEntry(url: url, title: name, bold: true)
            }
        }
    }

    // MARK: Opening

    func reset() {
        query = ""; sections = []; page = .home; utilitiesOpen = false; selection = 0; pictureOverride = nil
        loadPinned()
        loadRecent()
        reloadPicture()
    }

    func escape() {
        if !query.isEmpty { query = "" } else if page != .home { page = .home } else { close() }
    }

    func open(_ e: StartEntry) {
        close()
        if let text = e.copyText {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } else if e.isSettingsPane, let id = Bundle(url: e.url)?.bundleIdentifier,
           let u = URL(string: "x-apple.systempreferences:\(id)") {
            NSWorkspace.shared.open(u)
        } else if e.isApp {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            NSWorkspace.shared.openApplication(at: e.url, configuration: cfg)
        } else {
            NSWorkspace.shared.open(e.url)
        }
    }

    func reveal(_ e: StartEntry) {
        close()
        NSWorkspace.shared.activateFileViewerSelecting([e.url])
    }

    // MARK: Spotlight

    /// Runs Spotlight queries and hands back the result URLs, in Spotlight's
    /// relevance order unless sort descriptors are given.
    private func spotlight(_ query: String, scopes: [Any], sort: [NSSortDescriptor] = [], limit: Int,
                           done: @escaping ([URL]) -> Void) {
        guard let pred = NSPredicate(fromMetadataQueryString: query) else { done([]); return }
        let q = NSMetadataQuery()
        q.predicate = pred
        q.searchScopes = scopes
        q.sortDescriptors = sort
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { [weak self] _ in
            q.stop()
            if let token { NotificationCenter.default.removeObserver(token) }
            self?.queries.removeAll { $0 === q }
            var urls: [URL] = []
            q.disableUpdates()
            for i in 0..<q.resultCount {
                guard let item = q.result(at: i) as? NSMetadataItem,
                      let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
                if Self.isJunk(path) { continue }
                urls.append(URL(fileURLWithPath: path))
                if urls.count >= limit * 3 { break }
            }
            done(urls)
        }
        queries.append(q)
        q.start()
    }

    /// Things Spotlight indexes that Vista's menu wouldn't show: hidden and
    /// Library internals, and pieces inside app bundles.
    private static func isJunk(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        if path.contains("/.") { return true }
        if path.hasPrefix(home + "/Library/") { return true }
        let inner = path.dropLast(path.hasSuffix(".app") ? 4 : 0)
        if inner.contains(".app/") { return true }  // helpers inside other apps
        if path.hasPrefix("/System/Library/") || path.hasPrefix("/Library/") || path.hasPrefix("/private/") { return true }
        return false
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "*", with: "")
    }

    private static let appTypes = "(kMDItemContentType == \"com.apple.application-bundle\")"

    private func loadRecent() {
        let me = Bundle.main.bundleURL.standardizedFileURL
        spotlight("\(Self.appTypes) && kMDItemLastUsedDate >= $time.today(-60)",
                  scopes: [NSMetadataQueryLocalComputerScope],
                  sort: [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)], limit: 10) { [weak self] urls in
            guard let self else { return }
            let pinnedPaths = Set(self.pinned.map { $0.url.standardizedFileURL.path })
            self.recent = Array(urls.filter { $0.standardizedFileURL != me && !pinnedPaths.contains($0.standardizedFileURL.path) }
                .prefix(9).map(StartEntry.file))
        }
        spotlight("kMDItemLastUsedDate >= $time.today(-14) && kMDItemContentTypeTree == \"public.content\" && !\(Self.appTypes)",
                  scopes: [NSMetadataQueryUserHomeScope],
                  sort: [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)], limit: 15) { [weak self] urls in
            self?.recentFiles = Array(urls.prefix(15).map(StartEntry.file))
        }
    }

    func loadAllPrograms() {
        let fm = FileManager.default
        func apps(in dir: String) -> [URL] {
            ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: dir).appendingPathComponent($0) }
        }
        var seen = Set<String>(), list: [StartEntry] = []
        for u in apps(in: "/Applications") + apps(in: "/System/Applications") + apps(in: NSHomeDirectory() + "/Applications") {
            let e = StartEntry.file(u)
            if seen.insert(e.title.lowercased()).inserted { list.append(e) }
        }
        allPrograms = list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        utilities = apps(in: "/System/Applications/Utilities").map(StartEntry.file)
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    @Published private(set) var utilities: [StartEntry] = []

    /// System Settings panes. Spotlight lists them but doesn't index them, so
    /// read them from the Settings extensions, under their localized names.
    private static let settingsPanes: [StartEntry] = {
        let dir = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions")
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var seen = Set<String>()
        return items.compactMap { u -> StartEntry? in
            guard u.pathExtension == "appex", let b = Bundle(url: u),
                  let attrs = b.object(forInfoDictionaryKey: "EXAppExtensionAttributes") as? [String: Any],
                  attrs["EXExtensionPointIdentifier"] as? String == "com.apple.Settings.extension.ui" else { return nil }
            let name = (b.localizedInfoDictionary?["CFBundleDisplayName"] ?? b.object(forInfoDictionaryKey: "CFBundleDisplayName")) as? String
            guard let name, !name.hasSuffix("Extension"), seen.insert(name).inserted else { return nil }
            return StartEntry(url: u, title: name, subtitle: "System Settings")
        }
    }()

    private func search() {
        pending?.cancel()
        queries.forEach { $0.stop() }; queries = []
        SpotlightEngine.shared.cancel()
        generation += 1
        let text = query.trimmingCharacters(in: .whitespaces)
        selection = 0
        guard !text.isEmpty else { sections = []; searching = false; return }
        searching = true
        let gen = generation
        let work = DispatchWorkItem { [weak self] in self?.runSearch(text, gen) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    /// Spotlight's own engine; its groups, in its order. Settings panes are
    /// added after Programs because the engine doesn't return them to us.
    private func runEngineSearch(_ text: String, _ gen: Int) {
        let lowerWords = text.lowercased().split(separator: " ").map(String.init)
        let settings = Array(Self.settingsPanes
            .filter { p in lowerWords.allSatisfy { p.title.lowercased().contains($0) } }
            .sorted { ($0.title.lowercased().hasPrefix(lowerWords.first ?? "") ? 0 : 1, $0.title) < ($1.title.lowercased().hasPrefix(lowerWords.first ?? "") ? 0 : 1, $1.title) }
            .prefix(3))
        SpotlightEngine.shared.search(text) { [weak self] groups in
            guard let self, gen == self.generation else { return }
            var out: [StartSection] = []
            // Budget in 24pt lines: a header is one, a row with a subtitle
            // (34pt) about one and a half, the calculation (40pt) about two.
            var rows = 0.0
            func height(_ e: [StartEntry]) -> Double { e.reduce(0) { $0 + ($1.copyText != nil ? 2 : $1.subtitle != nil ? 1.45 : 1) } }
            for g in groups {
                let (title, cap) = Self.groupTitle(g.key)
                var seen = Set<String>()
                let entries: [StartEntry] = g.hits.compactMap { h in
                    if h.isCalculation {
                        let calc = URL(fileURLWithPath: "/System/Applications/Calculator.app")
                        return StartEntry(url: calc, title: h.title, subtitle: h.inputString.map { "\($0) =" }, bold: true, iconURL: calc, copyText: h.title)
                    }
                    if let path = h.filePath {
                        if Self.isJunk(path) { return nil }
                        var e = StartEntry.file(URL(fileURLWithPath: path))
                        guard seen.insert(e.url.path).inserted else { return nil }
                        if e.isApp { e.title = h.title }
                        return e
                    }
                    guard let url = h.url else { return nil }
                    return StartEntry(url: url, title: h.title, subtitle: title, iconURL: h.appPath.map { URL(fileURLWithPath: $0) })
                }
                var take: [StartEntry] = []
                for e in entries.prefix(cap) where rows + 1 + height(take + [e]) <= 17 { take.append(e) }
                if take.isEmpty { if rows >= 15 { break } else { continue } }
                out.append(StartSection(title: title, entries: take)); rows += 1 + height(take)
                if g.key == "com.apple.applications", !settings.isEmpty {
                    out.append(StartSection(title: "Settings", entries: settings)); rows += 1 + height(settings)
                }
            }
            if !settings.isEmpty, !out.contains(where: { $0.title == "Settings" }) {
                out.insert(StartSection(title: "Settings", entries: settings), at: out.first?.entries.first?.copyText != nil ? 1 : 0)
            }
            self.sections = out
            self.searching = false
            if self.selection >= self.flatResults.count { self.selection = 0 }
        }
    }

    /// Spotlight's group ids, under the names Vista's search used.
    private static func groupTitle(_ key: String) -> (String, Int) {
        switch key {
        case "com.apple.calculator": return ("Calculator", 1)
        case "com.apple.applications": return ("Programs", 5)
        case "com.apple.dictionary": return ("Definition", 1)
        case "com.apple.directories": return ("Folders", 3)
        case "com.apple.documents": return ("Documents", 4)
        case "com.apple.pdfs": return ("PDF Documents", 3)
        case "com.apple.photos": return ("Pictures", 3)
        case "com.apple.music": return ("Music", 3)
        case "com.apple.video": return ("Videos", 3)
        case "com.apple.developer": return ("Developer", 3)
        case "com.apple.systempreferences": return ("Settings", 3)
        case "com.apple.other": return ("Other", 3)
        default:
            let name = key.split(separator: ".").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Other"
            return (name, 3)
        }
    }

    private func runSearch(_ text: String, _ gen: Int) {
        if SpotlightEngine.isAvailable { runEngineSearch(text, gen); return }
        let words = text.split(separator: " ").map { Self.escape(String($0)) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return }
        let nameMatch = words.map { "kMDItemDisplayName == \"*\($0)*\"cd" }.joined(separator: " && ")
        let anyMatch = words.map { "(kMDItemDisplayName == \"*\($0)*\"cd || kMDItemTextContent == \"\($0)*\"cdw)" }.joined(separator: " && ")
        var programs: [StartEntry]?, files: [StartEntry]?
        let lowerWords = words.map { $0.lowercased() }
        let settings = Array(Self.settingsPanes
            .filter { p in lowerWords.allSatisfy { p.title.lowercased().contains($0) } }
            .sorted { ($0.title.lowercased().hasPrefix(lowerWords[0]) ? 0 : 1, $0.title) < ($1.title.lowercased().hasPrefix(lowerWords[0]) ? 0 : 1, $1.title) }
            .prefix(3))
        let publish = { [weak self] in
            guard let self, gen == self.generation, let programs, let files else { return }
            // Spotlight's groups, in its order; about 14 rows fit.
            let folders = files.filter { (try? $0.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            let docs = files.filter { !folders.contains($0) }
            let room = max(3, 14 - programs.count - settings.count)
            var s: [StartSection] = []
            if !programs.isEmpty { s.append(StartSection(title: "Programs", entries: programs)) }
            if !settings.isEmpty { s.append(StartSection(title: "Settings", entries: settings)) }
            let f = Array(folders.prefix(min(3, room))), d = Array(docs.prefix(room - f.count))
            if !f.isEmpty { s.append(StartSection(title: "Folders", entries: f)) }
            if !d.isEmpty { s.append(StartSection(title: "Files", entries: d)) }
            self.sections = s
            self.searching = false
            self.selection = 0
        }
        let lower = text.lowercased()
        spotlight("\(Self.appTypes) && \(nameMatch)", scopes: [NSMetadataQueryLocalComputerScope],
                  sort: [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)], limit: 6) { urls in
            var seen = Set<String>()
            let entries = urls.map(StartEntry.file).filter { seen.insert($0.title.lowercased()).inserted }
            // Names that start with what you typed come first, like Spotlight.
            let ranked = entries.filter { $0.title.lowercased().hasPrefix(lower) } + entries.filter { !$0.title.lowercased().hasPrefix(lower) }
            programs = Array(ranked.prefix(5))
            publish()
        }
        spotlight("\(anyMatch) && !\(Self.appTypes)", scopes: [NSMetadataQueryUserHomeScope],
                  sort: [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)], limit: 12) { urls in
            // Name matches before matches that are only inside the file.
            let named = urls.filter { u in words.allSatisfy { u.lastPathComponent.localizedCaseInsensitiveContains($0) } }
            let ranked = named + urls.filter { !named.contains($0) }
            files = Array(ranked.prefix(12).map(StartEntry.file))
            publish()
        }
    }

    var flatResults: [StartEntry] { sections.flatMap(\.entries) }

    func moveSelection(_ d: Int) {
        let n = flatResults.count
        guard n > 0 else { return }
        selection = (selection + d + n) % n
    }

    func submit() {
        let r = flatResults
        if r.indices.contains(selection) { open(r[selection]) }
        else if !query.isEmpty { searchEverywhere() }
    }

    /// "See all results": Spotlight itself, with the same text.
    func searchEverywhere() {
        let text = query
        close()
        OrbView.openSpotlight()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            let src = CGEventSource(stateID: .hidSystemState)
            let chars = Array(text.utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: chars)
                e?.post(tap: .cghidEventTap)
            }
        }
    }

    func searchInternet() {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        close()
        if let u = URL(string: "https://www.google.com/search?q=\(q)") { NSWorkspace.shared.open(u) }
    }

    // MARK: Account picture

    private static func loadUserPictureData() -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/dscl")
        p.arguments = [".", "-read", "/Users/\(NSUserName())", "JPEGPhoto"]
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let hex = text.replacingOccurrences(of: "JPEGPhoto:", with: "").filter(\.isHexDigit)
        var bytes = Data(capacity: hex.count / 2)
        var it = hex.makeIterator()
        while let a = it.next(), let b = it.next() { bytes.append(UInt8(String([a, b]), radix: 16)!) }
        return bytes.isEmpty ? nil : bytes
    }
}

// MARK: - Power

enum Power {
    static func sleep() {
        run("tell application \"System Events\" to sleep")
    }
    static func lock() {
        // login.framework's SACLockScreenImmediate: what the menu bar's Lock Screen uses.
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let f = dlsym(h, "SACLockScreenImmediate") {
            typealias Fn = @convention(c) () -> Int32
            _ = unsafeBitCast(f, to: Fn.self)()
        }
    }
    static func logOut() { run("tell application \"System Events\" to log out") }
    static func restart() { run("tell application \"System Events\" to restart") }
    static func shutDown() { run("tell application \"System Events\" to shut down") }

    private static func run(_ src: String) {
        DispatchQueue.global().async {
            var err: NSDictionary?
            NSAppleScript(source: src)?.executeAndReturnError(&err)
            if let err { NSLog("VistaBar power: %@", err) }
        }
    }
}

// MARK: - View

private enum VistaStart {
    static let left: CGFloat = 300
    static let right: CGFloat = 196
    static let body: CGFloat = 600            // glass frame height
    static let overhang: CGFloat = 22         // the account picture pokes above the frame
    static let text = Color.black
    static let grey = Color(red: 0.43, green: 0.43, blue: 0.43)
    static let groupBlue = Color(red: 0.12, green: 0.2, blue: 0.53)
    static let hoverFill = LinearGradient(colors: [Color(red: 0.86, green: 0.92, blue: 0.99), Color(red: 0.76, green: 0.86, blue: 0.99)], startPoint: .top, endPoint: .bottom)
    static let hoverBorder = Color(red: 0.49, green: 0.64, blue: 0.81)
    static func font(_ size: CGFloat, bold: Bool = false) -> Font { .custom(bold ? "Selawik Semibold" : "Selawik", size: size).weight(bold ? .semibold : .regular) }
}

struct StartMenuView: View {
    @ObservedObject var model: StartModel
    @FocusState private var searchFocused: Bool
    static var size: NSSize { NSSize(width: VistaStart.left + VistaStart.right + 18, height: VistaStart.body + VistaStart.overhang) }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            glass
                .frame(height: VistaStart.body)
                .frame(maxHeight: .infinity, alignment: .bottom)
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 8) {
                    leftPane
                    searchBox
                }
                .frame(width: VistaStart.left)
                .padding(.leading, 8)
                rightPane
                    .frame(width: VistaStart.right)
            }
            .padding(.top, VistaStart.overhang + 8)
            .padding(.bottom, 8)
            picture
                .padding(.trailing, (VistaStart.right - 64) / 2 + 2)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear { searchFocused = true }
        .onChange(of: model.query) { _, _ in searchFocused = true }
    }

    // Black Vista glass with the faint diagonal highlight across the top-left.
    private var glass: some View {
        ZStack {
            if BarGlass.current == .classic {
                VisualEffect()
                LinearGradient(colors: [Color(white: 0.18, opacity: 0.82), Color(white: 0.02, opacity: 0.9)], startPoint: .top, endPoint: .bottom)
                LinearGradient(stops: [.init(color: .white.opacity(0.16), location: 0), .init(color: .white.opacity(0.03), location: 0.35), .init(color: .clear, location: 0.36)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            } else {
                // Same glass and smoke as the bar: colour from behind, no white shine.
                BarGlassBackdrop()
                LinearGradient(colors: [Color.black.opacity(0.55), Color.black.opacity(0.68)], startPoint: .top, endPoint: .bottom)
            }
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 7, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 7))
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 7, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 7).strokeBorder(Color.white.opacity(BarGlass.current == .classic ? 0.35 : 0.14), lineWidth: 1))
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 6).inset(by: 1).strokeBorder(Color.black.opacity(0.55), lineWidth: 1))
    }

    // MARK: Account picture

    private var picture: some View {
        let img = model.pictureOverride ?? model.userPicture
        return ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(LinearGradient(colors: [Color(white: 0.95), Color(white: 0.62)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.black.opacity(0.5), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
            Group {
                if let img {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: model.pictureOverride == nil ? .fill : .fit)
                        .padding(model.pictureOverride == nil ? 0 : 4)
                } else {
                    Image(systemName: "person.fill").font(.system(size: 30)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(red: 0.4, green: 0.55, blue: 0.75))
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .frame(width: 64, height: 64)
        .padding(.top, 0)
    }

    // MARK: Left pane

    private var leftPane: some View {
        VStack(spacing: 0) {
            Group {
                if !model.query.isEmpty {
                    results
                } else if model.page == .allPrograms {
                    allPrograms
                } else {
                    home
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color(white: 0.2, opacity: 0.8), lineWidth: 1))
    }

    private var home: some View {
        VStack(spacing: 0) {
            VStack(spacing: 1) {
                ForEach(model.pinned) { e in ProgramRow(entry: e, model: model, large: true) }
            }
            .padding(.top, 6).padding(.horizontal, 4)
            if !model.pinned.isEmpty { Separator().padding(.vertical, 4) }
            VStack(spacing: 1) {
                ForEach(model.recent) { e in ProgramRow(entry: e, model: model, large: true) }
            }
            .padding(.horizontal, 4)
            Spacer(minLength: 0)
            Separator().padding(.bottom, 2)
            AllProgramsRow(title: "All Programs", forward: true) { model.loadAllPrograms(); model.page = .allPrograms }
                .padding(.horizontal, 4).padding(.bottom, 4)
        }
    }

    private var allPrograms: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.allPrograms) { e in ProgramRow(entry: e, model: model, large: false) }
                    FolderRow(title: "Utilities", open: model.utilitiesOpen) { model.utilitiesOpen.toggle() }
                    if model.utilitiesOpen {
                        ForEach(model.utilities) { e in ProgramRow(entry: e, model: model, large: false).padding(.leading, 16) }
                    }
                }
                .padding(4)
            }
            Separator().padding(.bottom, 2)
            AllProgramsRow(title: "Back", forward: false) { model.page = .home }
                .padding(.horizontal, 4).padding(.bottom, 4)
        }
    }

    private var results: some View {
        let flat = model.flatResults
        return VStack(alignment: .leading, spacing: 0) {
            if model.sections.isEmpty {
                Text(model.searching ? "Searching…" : "No items match your search.")
                    .font(VistaStart.font(13)).foregroundStyle(VistaStart.grey)
                    .padding(12)
            }
            ForEach(model.sections) { s in
                // A calculation is the answer itself, shown big with no
                // group header, like Spotlight's top result.
                let isCalc = s.entries.first?.copyText != nil
                if isCalc {
                    Color.clear.frame(height: 6)
                } else {
                    HStack(spacing: 6) {
                        Text(s.title).font(VistaStart.font(13, bold: true)).foregroundStyle(VistaStart.groupBlue)
                        Rectangle().fill(Color(red: 0.84, green: 0.88, blue: 0.93)).frame(height: 1)
                    }
                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 3)
                }
                ForEach(s.entries) { e in
                    ProgramRow(entry: e, model: model, large: isCalc, selected: flat.firstIndex(of: e) == model.selection)
                        .padding(.horizontal, 4)
                }
            }
            Spacer(minLength: 0)
            Separator().padding(.bottom, 2)
            VStack(spacing: 1) {
                LinkRow(symbol: "magnifyingglass", title: "See all results") { model.searchEverywhere() }
                LinkRow(symbol: "globe", title: "Search the Internet") { model.searchInternet() }
            }
            .padding(.horizontal, 4).padding(.bottom, 4)
        }
    }

    // MARK: Search box

    private var searchBox: some View {
        HStack(spacing: 4) {
            ZStack(alignment: .leading) {
                if model.query.isEmpty {
                    Text("Start Search").italic().foregroundStyle(VistaStart.grey).font(VistaStart.font(13))
                        .allowsHitTesting(false)
                }
                TextField("", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(VistaStart.font(13))
                    .foregroundStyle(.black)
                    .focused($searchFocused)
                    .onSubmit { model.submit() }
                    .onKeyPress(.downArrow) { model.moveSelection(1); return .handled }
                    .onKeyPress(.upArrow) { model.moveSelection(-1); return .handled }
            }
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 0.25, green: 0.4, blue: 0.62))
        }
        .padding(.horizontal, 7)
        .frame(height: 28)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color(white: 0.45), lineWidth: 1))
    }

    // MARK: Right pane

    private var rightPane: some View {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return VStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 54)  // under the picture
            PlaceRow(title: NSUserName(), url: home, model: model, bold: true)
            PlaceRow(title: "Documents", url: home.appendingPathComponent("Documents"), model: model)
            PlaceRow(title: "Pictures", url: home.appendingPathComponent("Pictures"), model: model)
            PlaceRow(title: "Music", url: home.appendingPathComponent("Music"), model: model)
            PlaceRow(title: "Downloads", url: home.appendingPathComponent("Downloads"), model: model)
            GlassSeparator()
            PlaceRow(title: "Search", symbol: "magnifyingglass", model: model) { model.searchEverywhere() }
            RecentItemsRow(model: model)
            PlaceRow(title: "Computer", symbol: "desktopcomputer", model: model) {
                Finder.run("open computer container")
            }
            PlaceRow(title: "Network", symbol: "network", model: model) { Finder.run("open (POSIX file \"/Network\" as alias)") }
            PlaceRow(title: "Connect To", symbol: "wifi", model: model) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension")!)
            }
            GlassSeparator()
            PlaceRow(title: "Control Panel", app: "/System/Applications/System Settings.app", model: model)
            PlaceRow(title: "Default Programs", symbol: "checkmark.seal", model: model) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!)
            }
            PlaceRow(title: "Taskbar Settings", symbol: "slider.horizontal.3", model: model) { SettingsWindow.show() }
            PlaceRow(title: "Help and Support", app: "/System/Applications/Tips.app", model: model)
            Spacer(minLength: 0)
            PowerButtons(model: model)
        }
        .padding(.horizontal, 8)
    }
}

// MARK: - Rows

private struct ProgramRow: View {
    let entry: StartEntry
    @ObservedObject var model: StartModel
    var large: Bool
    var selected = false
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: entry.icon).resizable().interpolation(.high).frame(width: large ? 32 : 18, height: large ? 32 : 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.title).font(VistaStart.font(large ? 13.5 : 13, bold: entry.bold)).foregroundStyle(VistaStart.text).lineLimit(1)
                if let s = entry.subtitle { Text(s).font(VistaStart.font(12)).foregroundStyle(VistaStart.grey).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: large ? 40 : entry.subtitle == nil ? 24 : 34)
        .background(Highlight(on: hover || selected))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.open(entry) }
        .contextMenu {
            Button("Open") { model.open(entry) }
            Button("Open file location") { model.reveal(entry) }
            Divider()
            if model.isStartPinned(entry) {
                Button("Unpin from Start Menu") { model.setStartPinned(entry, false) }
            } else {
                Button("Pin to Start Menu") { model.setStartPinned(entry, true) }
            }
            if let apps = (NSApp.delegate as? AppDelegate)?.apps {
                if apps.isPinned(url: entry.url) {
                    Button("Unpin from Taskbar") { apps.setPinned(url: entry.url, false) }
                } else {
                    Button("Pin to Taskbar") { apps.setPinned(url: entry.url, true) }
                }
            }
        }
    }
}

/// Vista's light-blue selection: soft gradient, blue rim, rounded.
private struct Highlight: View {
    var on: Bool
    var body: some View {
        if on {
            RoundedRectangle(cornerRadius: 3).fill(VistaStart.hoverFill)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(VistaStart.hoverBorder, lineWidth: 1))
                .overlay(RoundedRectangle(cornerRadius: 2).inset(by: 1).strokeBorder(Color.white.opacity(0.6), lineWidth: 1))
        }
    }
}

private struct AllProgramsRow: View {
    let title: String
    let forward: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 6) {
            if !forward { Image(systemName: "arrowtriangle.left.fill").font(.system(size: 8)).foregroundStyle(Color(white: 0.2)) }
            Text(title).font(VistaStart.font(13, bold: true)).foregroundStyle(.black)
            if forward { Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8)).foregroundStyle(Color(red: 0.13, green: 0.5, blue: 0.13)) }
            Spacer()
        }
        .padding(.horizontal, 10).frame(height: 26)
        .background(Highlight(on: hover))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
    }
}

private struct FolderRow: View {
    let title: String
    let open: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(for: .folder)).resizable().frame(width: 18, height: 18)
            Text(title).font(VistaStart.font(13)).foregroundStyle(.black)
            Spacer()
        }
        .padding(.horizontal, 6).frame(height: 24)
        .background(Highlight(on: hover || open))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
    }
}

private struct LinkRow: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Color(red: 0.25, green: 0.4, blue: 0.62)).frame(width: 18)
            Text(title).font(VistaStart.font(13)).foregroundStyle(.black)
            Spacer()
        }
        .padding(.horizontal, 6).frame(height: 24)
        .background(Highlight(on: hover))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
    }
}

/// The left pane's faded rule.
private struct Separator: View {
    var body: some View {
        LinearGradient(colors: [.clear, Color(red: 0.8, green: 0.85, blue: 0.91), Color(red: 0.8, green: 0.85, blue: 0.91), .clear],
                       startPoint: .leading, endPoint: .trailing)
            .frame(height: 1).padding(.horizontal, 10)
    }
}

/// The right pane's etched rule on glass.
private struct GlassSeparator: View {
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.black.opacity(0.45)).frame(height: 1)
            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
        }
        .padding(.vertical, 5).padding(.horizontal, 6)
    }
}

/// Dark-glass hover for the right pane.
private struct GlassHighlight: View {
    var on: Bool
    var body: some View {
        if on {
            let glass = BarGlass.current != .classic   // flat lift of the colour behind, no white shine
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: glass ? [Color.white.opacity(0.12), Color.white.opacity(0.10)] : [Color.white.opacity(0.24), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(glass ? 0.2 : 0.4), lineWidth: 1))
                .overlay(RoundedRectangle(cornerRadius: 2).inset(by: 1).strokeBorder(Color.black.opacity(0.3), lineWidth: 1))
        }
    }
}

private struct PlaceRow: View {
    let title: String
    var url: URL? = nil
    var symbol: String? = nil
    var app: String? = nil
    @ObservedObject var model: StartModel
    var bold = false
    var action: (() -> Void)? = nil
    @State private var hover = false

    init(title: String, url: URL, model: StartModel, bold: Bool = false) {
        self.title = title; self.url = url; self.model = model; self.bold = bold
    }
    init(title: String, symbol: String, model: StartModel, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.model = model; self.action = action
    }
    init(title: String, app: String, model: StartModel) {
        self.title = title; self.app = app; self.model = model
    }

    private var icon: NSImage {
        if let p = url?.path ?? app { return NSWorkspace.shared.icon(forFile: p) }
        let cfg = NSImage.SymbolConfiguration(pointSize: 36, weight: .regular).applying(.init(paletteColors: [.white]))
        return NSImage(systemSymbolName: symbol ?? "folder", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage()
    }

    var body: some View {
        Text(title)
            .font(VistaStart.font(13.5, bold: bold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.9), radius: 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).frame(height: 27)
            .background(GlassHighlight(on: hover))
            .contentShape(Rectangle())
            .onHover { h in
                hover = h
                if h { model.pictureOverride = icon } else if model.pictureOverride != nil { model.pictureOverride = nil }
            }
            .onTapGesture {
                model.close()
                if let action { action() }
                else if let url { NSWorkspace.shared.open(url) }
                else if let app { NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: .init()) }
            }
    }
}

/// "Recent Items ▸": the files you used lately, from Spotlight.
private struct RecentItemsRow: View {
    @ObservedObject var model: StartModel
    @State private var hover = false
    var body: some View {
        Menu {
            if model.recentFiles.isEmpty { Text("No recent items") }
            ForEach(model.recentFiles) { e in
                Button { model.open(e) } label: {
                    Label { Text(e.title) } icon: { Image(nsImage: Self.small(e.icon)) }
                }
            }
        } label: {
            HStack {
                Text("Recent Items").font(VistaStart.font(13.5)).foregroundStyle(.white).shadow(color: .black.opacity(0.9), radius: 2)
                Spacer()
                Image(systemName: "arrowtriangle.right.fill").font(.system(size: 7)).foregroundStyle(.white.opacity(0.85))
            }
            .padding(.horizontal, 8).frame(height: 27)
            .background(GlassHighlight(on: hover))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .onHover { hover = $0 }
    }

    static func small(_ i: NSImage) -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in i.draw(in: r); return true }
        return img
    }
}

private struct PowerButtons: View {
    @ObservedObject var model: StartModel
    var body: some View {
        HStack(spacing: 3) {
            GlassButton(tint: Color(red: 0.95, green: 0.6, blue: 0.15), symbol: "power", help: "Sleep") {
                model.close(); Power.sleep()
            }
            GlassButton(tint: Color(white: 0.75), symbol: "lock.fill", help: "Lock this computer") {
                model.close(); Power.lock()
            }
            Menu {
                Button("Log Off") { model.close(); Power.logOut() }
                Button("Lock") { model.close(); Power.lock() }
                Divider()
                Button("Restart") { model.close(); Power.restart() }
                Button("Sleep") { model.close(); Power.sleep() }
                Button("Shut Down") { model.close(); Power.shutDown() }
            } label: {
                Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8)).foregroundStyle(.white)
                    .frame(width: 22, height: 28)
                    .background(RoundedRectangle(cornerRadius: 3).fill(LinearGradient(colors: [Color.white.opacity(0.25), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom)))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.leading, 4)
        .frame(height: 36)
    }
}

/// Vista's round-cornered glass buttons under the right pane.
private struct GlassButton: View {
    let tint: Color
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 1)
            .frame(width: 40, height: 28)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 4).fill(LinearGradient(colors: [tint.opacity(hover ? 1 : 0.9), tint.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                    RoundedRectangle(cornerRadius: 4).fill(LinearGradient(stops: [.init(color: .white.opacity(0.45), location: 0), .init(color: .white.opacity(0.1), location: 0.5), .init(color: .clear, location: 0.51)], startPoint: .top, endPoint: .bottom))
                }
            )
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.black.opacity(0.6), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 3).inset(by: 1).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(perform: action)
            .help(help)
    }
}

enum Finder {
    static func run(_ command: String) {
        DispatchQueue.global().async {
            var err: NSDictionary?
            NSAppleScript(source: "tell application \"Finder\"\nactivate\n\(command)\nend tell")?.executeAndReturnError(&err)
            if let err { NSLog("VistaBar Finder: %@", err) }
        }
    }
}

// MARK: - Focus without a click

/// Makes our window the key window of the front process via SkyLight, as
/// AltTab and yabai do; macOS ignores activate() without a user click on us.
enum TakeFocus {
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> CGError
    private typealias PostRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private static let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    private static let setFront = sl.flatMap { dlsym($0, "_SLPSSetFrontProcessWithOptions") }.map { unsafeBitCast($0, to: SetFront.self) }
    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private static let getPSN = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices", RTLD_NOW).flatMap { dlsym($0, "GetProcessForPID") }.map { unsafeBitCast($0, to: GetPSN.self) }
    private static let post = sl.flatMap { dlsym($0, "SLPSPostEventRecordTo") }.map { unsafeBitCast($0, to: PostRecord.self) }

    static func window(_ w: NSWindow) {
        guard let setFront, let post, let getPSN else { return }
        var psn = ProcessSerialNumber()
        guard getPSN(getpid(), &psn) == noErr else { return }
        var wid = UInt32(w.windowNumber)
        _ = setFront(&psn, wid, 0x200)  // kCPSUserGenerated
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8; bytes[0x3a] = 0x10
        withUnsafeBytes(of: &wid) { for i in 0..<4 { bytes[0x3c + i] = $0[i] } }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01; _ = post(&psn, &bytes)
        bytes[0x08] = 0x02; _ = post(&psn, &bytes)
        w.makeKey()
    }
}

// MARK: - Start key

/// Command+Space opens and closes the Start menu instead of Spotlight, like
/// the Windows key. Only plain Command+Space is taken; our own "See all
/// results" posts it tagged so it still reaches Spotlight. Quitting Vista Bar
/// gives the shortcut back to Spotlight.
final class StartKey {
    static let shared = StartKey()
    /// eventSourceUserData on Command+Space we post for Spotlight.
    static let passThrough: Int64 = 0x5653_5354  // "VSST"
    private var tap: CFMachPort?

    func start() {
        guard tap == nil else { return }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = StartKey.shared.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard event.getIntegerValueField(.keyboardEventKeycode) == 49,
                  event.getIntegerValueField(.eventSourceUserData) != StartKey.passThrough else { return Unmanaged.passUnretained(event) }
            let mods = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
            guard mods == .maskCommand else { return Unmanaged.passUnretained(event) }
            if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                DispatchQueue.main.async { StartMenu.toggle(fromKey: true) }
            }
            return nil
        }, userInfo: nil)
        guard let tap else { NSLog("StartKey: no event tap (Accessibility?)"); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }
}

