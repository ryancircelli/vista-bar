import AppKit

/// Spotlight's own search engine (the private Spotlight.framework that
/// Spotlight.app runs ⌘Space queries through), so the Start menu gets the same
/// results: apps, files, dictionary, and calculations like "1+1=".
///
/// Everything goes through the Objective-C runtime; if a class or selector is
/// missing (a future macOS), `isAvailable` is false and callers fall back.
final class SpotlightEngine: NSObject {
    struct Hit {
        let title: String
        let url: URL?
        let filePath: String?
        let appPath: String?
        let inputString: String?
        let isCalculation: Bool
    }
    struct Group { let key: String; let hits: [Hit] }

    static let shared = SpotlightEngine()

    private static let loaded: Bool = {
        let base = "/System/Library/PrivateFrameworks/"
        for f in ["SearchFoundation", "SpotlightServices", "Spotlight"] {
            guard dlopen(base + f + ".framework/Versions/A/" + f, RTLD_NOW) != nil else { return false }
        }
        return true
    }()

    static var isAvailable: Bool {
        guard loaded, let ctx = NSClassFromString("SPSearchQueryContext"), let session = NSClassFromString("SPClientSession") else { return false }
        return (ctx as AnyObject).responds(to: NSSelectorFromString("queryContextWithSearchString:"))
            && session.instancesRespond(to: NSSelectorFromString("queryTaskWithContext:"))
            && session.instancesRespond(to: NSSelectorFromString("activateSync"))
    }

    private var session: NSObject?
    private var task: NSObject?
    private var onUpdate: (([Group]) -> Void)?

    /// Starts a query, replacing any running one. `update` is called on the
    /// main thread each time Spotlight adds results.
    func search(_ text: String, update: @escaping ([Group]) -> Void) {
        cancel()
        guard Self.isAvailable else { return }
        if session == nil {
            guard let cls = NSClassFromString("SPClientSession") as? NSObject.Type else { return }
            let s = cls.init()
            s.perform(NSSelectorFromString("activateSync"))
            session = s
        }
        guard let session, let ctxClass = NSClassFromString("SPSearchQueryContext") as? NSObject.Type,
              let ctx = ctxClass.perform(NSSelectorFromString("queryContextWithSearchString:"), with: text)?
                .takeUnretainedValue() as? NSObject else { return }
        // Without a keyboard language the query builder inserts nil into a
        // dictionary and throws.
        let lang = Locale.preferredLanguages.first.map { String($0.prefix(while: { $0 != "-" })) } ?? "en"
        for key in ["keyboardLanguage", "keyboardPrimaryLanguage"]
        where ctx.responds(to: NSSelectorFromString("set" + key.prefix(1).uppercased() + key.dropFirst() + ":")) {
            ctx.setValue(lang, forKey: key)
        }
        guard let t = session.perform(NSSelectorFromString("queryTaskWithContext:"), with: ctx)?
            .takeUnretainedValue() as? NSObject else { return }
        onUpdate = update
        task = t
        t.perform(NSSelectorFromString("setDelegate:"), with: self)
        t.perform(NSSelectorFromString("start"))
        // The delegate isn't told about every change; read the sections as
        // they fill in, too.
        for delay in [0.12, 0.3, 0.6, 1.0, 1.6, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak t] in
                if let t { self?.publish(t) }
            }
        }
    }

    func cancel() {
        if let task {
            task.perform(NSSelectorFromString("setDelegate:"), with: nil)
            if task.responds(to: NSSelectorFromString("cancel")) { task.perform(NSSelectorFromString("cancel")) }
        }
        task = nil; onUpdate = nil
    }

    private func publish(_ t: AnyObject) {
        guard let t = t as? NSObject, t === task else { return }
        let groups = Self.groups(of: t)
        DispatchQueue.main.async { [weak self] in
            guard let self, t === self.task else { return }
            self.onUpdate?(groups)
        }
    }

    private static func string(_ o: NSObject, _ key: String) -> String? {
        guard o.responds(to: NSSelectorFromString(key)) else { return nil }
        let v = o.value(forKey: key)
        if let s = v as? String { return s.isEmpty ? nil : s }
        if let v = v as? NSObject, v.responds(to: NSSelectorFromString("text")), let s = v.value(forKey: "text") as? String { return s }
        return nil
    }

    private static func groups(of task: NSObject) -> [Group] {
        guard let sections = task.value(forKey: "sections") as? [NSObject] else { return [] }
        return sections.compactMap { s in
            let key = string(s, "bundleIdentifier") ?? string(s, "title") ?? ""
            let results = (s.value(forKey: "results") as? [NSObject]) ?? []
            let hits: [Hit] = results.compactMap { r in
                let calc = NSStringFromClass(type(of: r)).contains("Calculation") || NSStringFromClass(type(of: r)).contains("Calculator")
                guard let title = string(r, "targetString") ?? string(r, "title") else { return nil }
                return Hit(title: title,
                           url: r.responds(to: NSSelectorFromString("URL")) ? r.value(forKey: "URL") as? URL : nil,
                           filePath: string(r, "filePath"),
                           appPath: string(r, "pathForApplicationToOpen"),
                           inputString: calc ? string(r, "inputString") : nil,
                           isCalculation: calc)
            }
            return hits.isEmpty ? nil : Group(key: key, hits: hits)
        }
    }

    // SPQueryTaskDelegate
    @objc func queryTaskUpdatedResults(_ t: AnyObject) { publish(t) }
    @objc func queryTaskClearedResults(_ t: AnyObject) { publish(t) }
    @objc func queryTaskReceivedSuggestions(_ t: AnyObject) {}
    @objc func processQueryResponse(_ r: AnyObject) {}
}
