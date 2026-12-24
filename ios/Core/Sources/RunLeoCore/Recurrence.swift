import Foundation

public struct Recurrence: Equatable, Hashable, Sendable {
    public enum Frequency: String, CaseIterable, Sendable { case daily, weekly, monthly, yearly }

    public var frequency: Frequency
    public var interval: Int
    /// 1 = Monday.
    public var days: [Int]
    /// Original day of the month: Jan 31, Feb 28, Mar 31.
    public var day: Int?

    public init(_ frequency: Frequency, every interval: Int = 1, on days: [Int] = [], day: Int? = nil) {
        self.frequency = frequency
        self.interval = max(1, interval)
        self.days = Array(Set(days.filter { (1...7).contains($0) })).sorted()
        self.day = day
    }

    public init?(_ text: String?) {
        guard let text, let o = try? JSONValue.parse(Data(text.utf8)).object,
              let f = o["freq"]?.string.flatMap(Frequency.init(rawValue:)) else { return nil }
        self.init(f, every: Int(o["interval"]?.int ?? 1), on: (o["days"]?.array ?? []).compactMap { $0.int.map(Int.init) },
                  day: o["day"]?.int.map(Int.init))
    }

    public static let weekdays = Recurrence(.weekly, on: [1, 2, 3, 4, 5])
    public var isWeekdays: Bool { frequency == .weekly && interval == 1 && days == [1, 2, 3, 4, 5] }

    public var encoded: String {
        var s = "{\"freq\":\"\(frequency.rawValue)\",\"interval\":\(interval)"
        if !days.isEmpty { s += ",\"days\":[\(days.map(String.init).joined(separator: ","))]" }
        if let day { s += ",\"day\":\(day)" }
        return s + "}"
    }

    /// Remembers the day of the month if it is not set yet.
    public func anchored(to due: Day) -> Recurrence {
        guard frequency == .monthly || frequency == .yearly, day == nil else { return self }
        var r = self
        r.day = due.parts.day
        return r
    }

    private func step(_ from: Day) -> Day {
        switch frequency {
        case .daily: return from + interval
        case .weekly:
            guard let first = days.first else { return from + 7 * interval }
            if let later = days.first(where: { $0 > from.weekday }) { return from + (later - from.weekday) }
            return from + (7 * interval - from.weekday + first)
        case .monthly, .yearly:
            let months = frequency == .yearly ? 12 * interval : interval
            let p = from.parts, last = Day(p.year, p.month + months + 1, 0).parts
            return Day(last.year, last.month, min(day ?? p.day, last.day))
        }
    }

    /// The next date after [due], but no earlier than [today].
    public func next(after due: Day, today: Day) -> Day {
        var d = step(due)
        while d < today { d = step(d) }
        return d
    }
}
