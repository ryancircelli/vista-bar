import AppKit

/// "Pin to Taskbar" / "Unpin from Taskbar" in Finder's right-click menu (and
/// the Services menu) for selected apps, files and folders, declared as NSServices in Info.plist.
final class TaskbarServices: NSObject {
    private let apps: Apps
    init(apps: Apps) { self.apps = apps }

    @objc func pinToTaskbar(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        apply(pboard, pin: true)
    }

    @objc func unpinFromTaskbar(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        apply(pboard, pin: false)
    }

    private func apply(_ pboard: NSPasteboard, pin: Bool) {
        let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        NSLog("VistaBar services: %@ %@", pin ? "pin" : "unpin", urls.map(\.path).joined(separator: ", "))
        for url in urls { apps.setPinned(url: url, pin) }
    }
}
