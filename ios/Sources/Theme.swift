import SwiftUI

enum Theme {
    static let background = Color(red: 0.067, green: 0.067, blue: 0.075)    // #111113
    static let surface = Color(red: 0.102, green: 0.102, blue: 0.114)       // #1A1A1D
    static let raised = Color(red: 0.153, green: 0.153, blue: 0.169)        // #27272B
    static let text = Color(red: 0.949, green: 0.949, blue: 0.953)          // #F2F2F3
    static let secondary = Color.white.opacity(0.58)
    static let tertiary = Color.white.opacity(0.34)
    static let hairline = Color.white.opacity(0.08)
    static let record = Color(red: 0.949, green: 0.282, blue: 0.247)       // #F2483F
    static let waiting = Color(red: 0.910, green: 0.706, blue: 0.369)      // #E8B45E
}

enum Format {
    private static let czech = Locale(identifier: "cs_CZ")

    /// 0:07, 12:34, 1:02:03
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: czech))
    }

    /// Dnes, Včera, Středa 3. prosince (a rok, když není letošní).
    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Dnes" }
        if calendar.isDateInYesterday(date) { return "Včera" }
        var style = Date.FormatStyle(locale: czech).weekday(.wide).day().month(.wide)
        if !calendar.isDate(date, equalTo: Date(), toGranularity: .year) { style = style.year() }
        let text = date.formatted(style)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Středa 10. prosince 2026, 21:30
    static func full(_ date: Date) -> String {
        let text = date.formatted(Date.FormatStyle(locale: czech).weekday(.wide).day().month(.wide).year())
        return text.prefix(1).uppercased() + text.dropFirst() + ", " + time(date)
    }

    /// 1 nahrávka čeká, 3 nahrávky čekají, 5 nahrávek čeká
    static func waiting(_ n: Int) -> String {
        switch n {
        case 1: return "1 nahrávka čeká na Mac"
        case 2...4: return "\(n) nahrávky čekají na Mac"
        default: return "\(n) nahrávek čeká na Mac"
        }
    }

    /// 1×, 1,25×, 1,5×, 2×
    static func rate(_ rate: Float) -> String {
        let text = rate == rate.rounded() ? String(Int(rate)) : String(format: "%g", rate).replacingOccurrences(of: ".", with: ",")
        return text + "×"
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
