import Foundation
import AsterleoCore

/// Translates an English text and fills in {1} and {0}, which may be any text of the user and comes last. Translations are made by
/// ios/tools/strings.py.
func tr(_ key: String, _ args: any CustomStringConvertible...) -> String {
    var s = Bundle.main.localizedString(forKey: key, value: key, table: nil)
    for (i, a) in args.enumerated().reversed() { s = s.replacingOccurrences(of: "{\(i)}", with: a.description) }
    return s
}

/// Language of the interface: ru, en or uz.
var appLanguage: String { Bundle.main.preferredLocalizations.first ?? "en" }
var appLocale: Locale { .current }

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    /// Inside a phrase, where Russian and Uzbek need a small letter.
    var inPhrase: String { appLanguage == "en" ? self : prefix(1).lowercased() + dropFirst() }
}

extension Day {
    /// Today, Tomorrow or a date.
    func text(today: Day = .today) -> String {
        switch self - today {
        case 0: tr("Today")
        case 1: tr("Tomorrow")
        case -1: tr("Yesterday")
        default: weekdayAndDate(today: today)
        }
    }

    private func weekdayAndDate(today: Day) -> String {
        let style = Date.FormatStyle(locale: appLocale).weekday(.abbreviated).day().month(.wide)
        return date(12).formatted(parts.year == today.parts.year ? style : style.year()).capitalizedFirst
    }

    /// 25 December
    var dateText: String { date(12).formatted(Date.FormatStyle(locale: appLocale).day().month(.wide)) }
    /// Friday, 25 December
    var fullText: String { date(12).formatted(Date.FormatStyle(locale: appLocale).weekday(.wide).day().month(.wide)).capitalizedFirst }
    var weekdayText: String { date(12).formatted(Date.FormatStyle(locale: appLocale).weekday(.wide)).capitalizedFirst }
    var shortWeekday: String { Day.shortWeekdays[weekday - 1] }

    /// Monday first.
    static var shortWeekdays: [String] {
        switch appLanguage {
        case "ru": ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
        case "uz": ["Du", "Se", "Cho", "Pa", "Ju", "Sha", "Ya"]
        default: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        }
    }
}

extension Date {
    var timeText: String { formatted(Date.FormatStyle(locale: appLocale).hour().minute()) }
    /// The time alone today, otherwise with the date.
    func reminderText(today: Day = .today) -> String {
        Day(self) == today ? timeText : "\(Day(self).text(today: today)), \(timeText)"
    }
}

extension Recurrence {
    var label: String {
        if isWeekdays { return tr("Weekdays") }
        let base: String = switch frequency {
        case .daily: interval == 1 ? tr("Daily") : tr("Every {0} days", interval)
        case .weekly: interval == 1 ? tr("Weekly") : tr("Every {0} weeks", interval)
        case .monthly: interval == 1 ? tr("Monthly") : tr("Every {0} months", interval)
        case .yearly: interval == 1 ? tr("Yearly") : tr("Every {0} years", interval)
        }
        return days.isEmpty ? base : "\(base): \(days.map { Day.shortWeekdays[$0 - 1].lowercased() }.joined(separator: ", "))"
    }
}

extension ViewRef {
    func title(_ db: Database) -> String {
        switch self {
        case .myDay: tr("My Day")
        case .important: tr("Important")
        case .planned: tr("Planned")
        case .assigned: tr("Assigned to me")
        case .all: tr("All")
        case .completed: tr("Completed")
        case .list(let id): db.list(id)?.title ?? ""
        }
    }

    /// Links used by the widgets.
    var url: URL {
        URL(string: listID.map { "asterleo://list/\($0)" } ?? "asterleo://\(kind)")!
    }
}

extension Person {
    /// Not every member gives a name.
    var title: String { name.isEmpty ? tr("Without a name") : name }
}

extension TaskList {
    /// The default list cannot be renamed, so its name follows the interface language.
    var title: String { isDefault ? tr("Tasks") : name }
}

func taskCount(_ n: Int) -> String { String(localized: "\(n) tasks") }
func doneCount(_ n: Int) -> String { String(localized: "\(n) completed") }

// Files

func sizeLabel(_ bytes: Int64) -> String {
    let (number, isMB) = sizeText(bytes), own = appLanguage == "en" ? number : number.replacingOccurrences(of: ".", with: ",")
    return isMB ? tr("{0} MB", own) : tr("{0} KB", own)
}

extension Room {
    var label: String { tr("{0} of {1} are taken", sizeLabel(used), sizeLabel(limit)) }
}

extension NoRoom {
    /// Why the file [name] cannot be added to a task
    func text(_ name: String, _ room: Room) -> String {
        switch self {
        case .large: tr("“{0}” is too large. A file can take up to {1}.", name, sizeLabel(room.file))
        case .task: tr("The files of one task can take up to {0} together.", sizeLabel(room.task))
        case .full: tr("There is no more room for files: {0} of {1} are taken. Delete files you no longer need.", sizeLabel(room.used), sizeLabel(room.limit))
        case .unreadable: tr("“{0}” cannot be read.", name)
        }
    }

    /// The same in short, for a file that is on its way
    var short: String {
        switch self {
        case .large: tr("The file is too large")
        case .task, .full: tr("No room for this file")
        case .unreadable: tr("The file cannot be read")
        }
    }
}
