import Foundation

/// alpha.165 (user): every date PhotoLab shows reads year-month-day ("2026-12-13 15:40"), never the
/// locale's month-first short style ("12/13/26"). One place, so every list, inspector and window agrees.
/// DateFormatter is thread-safe for formatting (macOS 10.9+), so the shared formatters are safe anywhere.
enum DisplayDate {
    private static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
    private static let dayF = make("yyyy-MM-dd")
    private static let minuteF = make("yyyy-MM-dd HH:mm")
    private static let secondF = make("yyyy-MM-dd HH:mm:ss")
    private static let timeF = make("HH:mm")

    /// "2026-12-13"
    static func day(_ d: Date) -> String { return dayF.string(from: d) }
    /// "2026-12-13 15:40"
    static func minute(_ d: Date) -> String { return minuteF.string(from: d) }
    /// "2026-12-13 15:40:07"
    static func second(_ d: Date) -> String { return secondF.string(from: d) }
    /// "15:40"
    static func time(_ d: Date) -> String { return timeF.string(from: d) }

    static func day(_ t: Double) -> String { return day(Date(timeIntervalSince1970: t)) }
    static func minute(_ t: Double) -> String { return minute(Date(timeIntervalSince1970: t)) }
    static func second(_ t: Double) -> String { return second(Date(timeIntervalSince1970: t)) }

    /// "15:40" today, "2026-12-13 15:40" on any other day.
    static func recent(_ d: Date) -> String {
        return Calendar.current.isDateInToday(d) ? time(d) : minute(d)
    }

    /// An EXIF date ("2026:11:29 14:05:09", maybe with a zone or fraction) as "2026-11-29 14:05:09".
    /// Anything that doesn't start like an EXIF date is returned as it is.
    static func exif(_ s: String) -> String {
        let c = Array(s)
        guard c.count >= 10, c[4] == ":", c[7] == ":",
              c[0..<4].allSatisfy({ $0.isNumber }) else { return s }
        var out = c
        out[4] = "-"; out[7] = "-"
        return String(out)
    }
}
