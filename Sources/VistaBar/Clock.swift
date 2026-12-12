import AppKit
import SwiftUI
import Combine

/// Time over day and date (Windows 7 layout, menu-bar date style); click opens
/// a calendar flyout like Vista's.
final class ClockItem: TrayItem {
    let id = "clock"
    var redraw: () -> Void = {}
    var tooltip: String? { Self.long.string(from: Date()) }
    private let timeFormat: DateFormatter = { let f = DateFormatter(); f.timeStyle = .short; return f }()
    private let dateFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE MMM d"; return f }()
    static let long: DateFormatter = { let f = DateFormatter(); f.dateStyle = .full; return f }()

    init() { schedule() }

    private func schedule() {  // redraw on each minute boundary
        let next = (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 + 60.05
        Timer.scheduledTimer(withTimeInterval: next - Date().timeIntervalSince1970, repeats: false) { [weak self] _ in
            self?.redraw(); self?.schedule()
        }
    }

    private var text: NSAttributedString {
        let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.8); shadow.shadowBlurRadius = 2; shadow.shadowOffset = .zero
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.font: Theme.clockFont, .foregroundColor: NSColor.white, .shadow: shadow, .paragraphStyle: para]
        let now = Date()
        // macOS puts a narrow no-break space before AM/PM; Windows uses a plain one.
        let lines = [timeFormat.string(from: now), dateFormat.string(from: now)].map { $0.replacingOccurrences(of: "\u{202F}", with: " ") }
        return NSAttributedString(string: lines.joined(separator: "\n"), attributes: attrs)
    }

    var width: CGFloat {
        ceil(text.boundingRect(with: NSSize(width: 400, height: 200), options: .usesLineFragmentOrigin).width) + 16
    }

    func draw(in r: NSRect) {
        let t = text
        let size = t.boundingRect(with: NSSize(width: 400, height: 200), options: .usesLineFragmentOrigin).size
        t.draw(with: NSRect(x: r.midX - ceil(size.width) / 2, y: r.midY - size.height / 2, width: ceil(size.width), height: size.height),
               options: .usesLineFragmentOrigin)
    }

    func click(anchor: NSRect) {
        Flyout.toggle(owner: id, anchor: anchor, width: 260) { CalendarFlyout() }
    }

    func rightClick(anchor: NSRect) {
        Flyout.close()
        openSettings("com.apple.Date-Time-Settings.extension")
    }
}

struct CalendarFlyout: View {
    @State private var month = Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: Date()))!
    @State private var now = Date()
    private let cal = Calendar.current
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(now, format: .dateTime.hour().minute().second()).font(.custom("Selawik", size: 26))
            Text(ClockItem.long.string(from: now)).foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1))
            Divider().overlay(Color.white.opacity(0.2))
            HStack {
                Text(month, format: .dateTime.month(.wide).year()).font(.custom("Selawik", size: 14))
                Spacer()
                Button { shift(-1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain)
                Button { shift(1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain)
            }
            let days = grid()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 2) {
                ForEach(weekdaySymbols(), id: \.self) { Text($0).font(.custom("Selawik", size: 11)).foregroundStyle(.white.opacity(0.6)) }
                ForEach(days, id: \.self) { d in
                    let inMonth = cal.isDate(d, equalTo: month, toGranularity: .month)
                    let today = cal.isDateInToday(d)
                    Text("\(cal.component(.day, from: d))")
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .foregroundStyle(inMonth ? .white : .white.opacity(0.35))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color(red: 0.36, green: 0.62, blue: 0.9), lineWidth: today ? 1.5 : 0))
                }
            }
            Divider().overlay(Color.white.opacity(0.2))
            FlyoutLink(title: "Change date and time settings…") { openSettings("com.apple.Date-Time-Settings.extension") }
        }
        .onReceive(tick) { now = $0 }
    }

    private func shift(_ n: Int) { month = cal.date(byAdding: .month, value: n, to: month)! }
    private func weekdaySymbols() -> [String] {
        let s = cal.veryShortStandaloneWeekdaySymbols
        let f = cal.firstWeekday - 1
        return Array(s[f...] + s[..<f]).enumerated().map { "\($0.element)\(String(repeating: "\u{200B}", count: $0.offset))" }
    }
    private func grid() -> [Date] {
        let first = month
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let start = cal.date(byAdding: .day, value: -lead, to: first)!
        return (0..<42).map { cal.date(byAdding: .day, value: $0, to: start)! }
    }
}
