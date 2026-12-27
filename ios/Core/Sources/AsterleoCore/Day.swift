import Foundation

/// A calendar date without time or time zone. Written as 2026-12-25.
public struct Day: Hashable, Comparable, Sendable, Identifiable {
    /// Days since 1 January 1970.
    public let number: Int

    public init(number: Int) { self.number = number }

    /// Months outside 1...12 move the year, and day 0 is the last day of the month before.
    public init(_ year: Int, _ month: Int, _ day: Int) {
        // Days from civil, by Howard Hinnant.
        let months = year * 12 + month - 1
        let y0 = Self.floorDiv(months, 12), m = months - y0 * 12 + 1
        let y = m <= 2 ? y0 - 1 : y0
        let era = Self.floorDiv(y, 400), yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5
        number = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468 + day - 1
    }

    public init?(iso: String) {
        let parts = iso.prefix(10).split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let y = parts[0], let m = parts[1], let d = parts[2], (1...12).contains(m), (1...31).contains(d)
        else { return nil }
        self.init(y, m, d)
    }

    public init(_ date: Date, in zone: TimeZone = .current) {
        let c = Self.calendar(zone).dateComponents([.year, .month, .day], from: date)
        self.init(c.year!, c.month!, c.day!)
    }

    public static var today: Day { Day(Date()) }

    public var id: Int { number }

    public var parts: (year: Int, month: Int, day: Int) {
        let z = number + 719_468
        let era = Self.floorDiv(z, 146_097), doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, doy - (153 * mp + 2) / 5 + 1)
    }

    /// 1 = Monday.
    public var weekday: Int { (number % 7 + 10) % 7 + 1 }

    public var iso: String {
        let p = parts
        func pad(_ n: Int, _ width: Int) -> String { String(repeating: "0", count: max(0, width - "\(n)".count)) + "\(n)" }
        return "\(pad(p.year, 4))-\(pad(p.month, 2))-\(pad(p.day, 2))"
    }

    public func date(_ hour: Int = 0, _ minute: Int = 0, in zone: TimeZone = .current) -> Date {
        let p = parts
        return Self.calendar(zone).date(from: DateComponents(year: p.year, month: p.month, day: p.day, hour: hour, minute: minute))!
    }

    public var monday: Day { self - (weekday - 1) }
    public var nextMonday: Day { self + (8 - weekday) }

    public static func < (a: Day, b: Day) -> Bool { a.number < b.number }
    public static func + (a: Day, n: Int) -> Day { Day(number: a.number + n) }
    public static func - (a: Day, n: Int) -> Day { Day(number: a.number - n) }
    public static func - (a: Day, b: Day) -> Int { a.number - b.number }

    private static func floorDiv(_ a: Int, _ b: Int) -> Int { (a >= 0 ? a : a - b + 1) / b }
    static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }
}

extension Date {
    public var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
    public init(milliseconds: Int64) { self.init(timeIntervalSince1970: Double(milliseconds) / 1000) }

    /// The same clock time [days] later, whatever daylight saving does in between.
    public func adding(days: Int, in zone: TimeZone = .current) -> Date {
        Day.calendar(zone).date(byAdding: .day, value: days, to: self) ?? self
    }
}
