import Foundation

public enum GlinkDateFormatter {
    /// Relative labels use elapsed time. The calendar determines the absolute date and year.
    public static func humanDate(
        _ date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let age = now.timeIntervalSince(date)
        let minute: TimeInterval = 60
        let hour = 60 * minute
        let day = 24 * hour

        switch age {
        case -minute..<minute:
            return "Just now"
        case minute..<hour:
            let minutes = Int(age / minute)
            return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago"
        case hour..<day:
            let hours = Int(age / hour)
            return hours == 1 ? "1 hour ago" : "\(hours) hours ago"
        case day..<(2 * day):
            return "Yesterday"
        case (2 * day)..<(7 * day):
            return "\(Int(age / day)) days ago"
        default:
            let month = date.formatted(Date.FormatStyle(
                locale: Locale(identifier: "en_US"),
                calendar: calendar,
                timeZone: calendar.timeZone
            ).month(.wide))
            let dayOfMonth = calendar.component(.day, from: date)
            let label = "\(month) \(dayOfMonth)\(ordinalSuffix(for: dayOfMonth))"
            let year = calendar.component(.year, from: date)
            return year == calendar.component(.year, from: now) ? label : "\(label), \(year)"
        }
    }

    private static func ordinalSuffix(for day: Int) -> String {
        switch day {
        case 1, 21, 31: "st"
        case 2, 22: "nd"
        case 3, 23: "rd"
        default: "th"
        }
    }
}
