import Foundation
import GlinkKit
import XCTest

final class GlinkDateFormatterTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "pl_PL")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    func testElapsedTimeBoundaries() {
        let now = date(2026, 12, 19)
        let cases: [(TimeInterval, String)] = [
            (0, "Just now"),
            (59.99, "Just now"),
            (60, "1 minute ago"),
            (119.99, "1 minute ago"),
            (120, "2 minutes ago"),
            (3599.99, "59 minutes ago"),
            (3600, "1 hour ago"),
            (7199.99, "1 hour ago"),
            (7200, "2 hours ago"),
            (86_399.99, "23 hours ago"),
            (86_400, "Yesterday"),
            (172_799.99, "Yesterday"),
            (172_800, "2 days ago"),
            (259_200, "3 days ago"),
            (345_600, "4 days ago"),
            (432_000, "5 days ago"),
            (518_400, "6 days ago"),
            (604_799.99, "6 days ago"),
            (604_800, "December 12th"),
        ]
        for (age, expected) in cases {
            let timestamp = now.addingTimeInterval(-age)
            XCTAssertEqual(GlinkDateFormatter.humanDate(timestamp, now: now, calendar: calendar),
                           expected, "Age in seconds: \(age)")
        }
    }

    func testFutureSkew() {
        let now = date(2026, 12, 12)
        for seconds in [0.01, 30, 60] {
            XCTAssertEqual(GlinkDateFormatter.humanDate(now.addingTimeInterval(seconds), now: now, calendar: calendar),
                           "Just now")
        }
        XCTAssertEqual(GlinkDateFormatter.humanDate(now.addingTimeInterval(60.01), now: now, calendar: calendar),
                       "December 12th")
        XCTAssertEqual(GlinkDateFormatter.humanDate(date(2027, 1, 1), now: now, calendar: calendar),
                       "January 1st, 2027")
    }

    func testEnglishMonthAndOrdinalDays() {
        let now = date(2026, 9, 15)
        let ordinals = [
            "1st", "2nd", "3rd", "4th", "5th", "6th", "7th", "8th", "9th", "10th",
            "11th", "12th", "13th", "14th", "15th", "16th", "17th", "18th", "19th", "20th",
            "21st", "22nd", "23rd", "24th", "25th", "26th", "27th", "28th", "29th", "30th", "31st",
        ]
        for (index, ordinal) in ordinals.enumerated() {
            let timestamp = date(2026, 8, index + 1)
            XCTAssertEqual(GlinkDateFormatter.humanDate(timestamp, now: now, calendar: calendar),
                           "August \(ordinal)")
        }
    }

    func testRecentDatesStayRelativeAcrossNewYear() {
        let now = date(2026, 1, 2)
        XCTAssertEqual(GlinkDateFormatter.humanDate(date(2025, 12, 31), now: now, calendar: calendar),
                       "2 days ago")
        XCTAssertEqual(GlinkDateFormatter.humanDate(date(2025, 12, 12), now: now, calendar: calendar),
                       "December 12th, 2025")
    }

    func testCalendarTimeZoneDeterminesMonthDayAndYear() {
        var west = calendar
        west.timeZone = TimeZone(secondsFromGMT: -3600)!
        let timestamp = date(2026, 1, 1)
        let now = date(2026, 2, 1)
        XCTAssertEqual(GlinkDateFormatter.humanDate(timestamp, now: now, calendar: west),
                       "December 31st, 2025")
    }
}
