import RunLeoCore
import SwiftUI

/// Menu items for a due date.
struct DueChoices: View {
    let current: Day?
    let set: (Day?) -> Void
    let pick: () -> Void

    var body: some View {
        let today = Day.today
        Button(tr("Today"), systemImage: "calendar") { set(today) }
        Button(tr("Tomorrow"), systemImage: "calendar.badge.clock") { set(today + 1) }
        Button("\(tr("Next week")), \(today.nextMonday.shortWeekday)", systemImage: "calendar.badge.plus") { set(today.nextMonday) }
        Divider()
        Button(tr("Pick a date"), systemImage: "calendar.circle", action: pick)
        if current != nil { Button(tr("Remove due date"), systemImage: "calendar.badge.minus", role: .destructive) { set(nil) } }
    }
}

/// Menu items for a reminder.
struct ReminderChoices: View {
    let current: Date?
    let set: (Date?) -> Void
    let pick: () -> Void

    var body: some View {
        let now = Date(), today = Day(now), hour = Calendar.current.component(.hour, from: now) + 3
        if hour < 24 {
            Button("\(tr("Later today")), \(today.date(hour).timeText)", systemImage: "clock") { choose(today.date(hour)) }
        }
        Button("\(tr("Tomorrow")), \((today + 1).date(9).timeText)", systemImage: "sunrise") { choose((today + 1).date(9)) }
        Button("\(tr("Next week")), \(today.nextMonday.shortWeekday) \(today.nextMonday.date(9).timeText)", systemImage: "calendar.badge.plus") {
            choose(today.nextMonday.date(9))
        }
        Divider()
        Button(tr("Pick a date and time"), systemImage: "calendar.badge.clock", action: pick)
        if current != nil { Button(tr("Remove reminder"), systemImage: "bell.slash", role: .destructive) { set(nil) } }
    }

    private func choose(_ date: Date) {
        set(date)
        Task { await Reminders.askPermission() }
    }
}

/// Menu items for repeating.
struct RepeatChoices: View {
    let current: Recurrence?
    let set: (Recurrence?) -> Void
    let pick: () -> Void

    var body: some View {
        Button(tr("Daily")) { set(.init(.daily)) }
        Button(tr("Weekdays")) { set(.weekdays) }
        Button(tr("Weekly")) { set(.init(.weekly)) }
        Button(tr("Monthly")) { set(.init(.monthly)) }
        Button(tr("Yearly")) { set(.init(.yearly)) }
        Divider()
        Button(tr("Custom"), systemImage: "slider.horizontal.3", action: pick)
        if current != nil { Button(tr("Do not repeat"), systemImage: "xmark", role: .destructive) { set(nil) } }
    }
}

/// What the sheet with a calendar or a form is for.
enum Picking: String, Identifiable {
    case due, reminder, recurrence
    var id: String { rawValue }
}

struct PickerSheet: View {
    let what: Picking
    @State var date: Date
    @State var rule: Recurrence
    let save: (Date, Recurrence) -> Void
    @Environment(\.dismiss) private var dismiss

    init(_ what: Picking, due: Day?, reminder: Date?, rule: Recurrence?, save: @escaping (Date, Recurrence) -> Void) {
        self.what = what
        self.save = save
        let nextHour = Calendar.current.dateInterval(of: .hour, for: Date())!.end
        _date = State(initialValue: what == .due ? (due ?? .today).date(12) : reminder ?? nextHour)
        _rule = State(initialValue: rule ?? .init(.weekly))
    }

    var body: some View {
        NavigationStack {
            Group {
                switch what {
                case .due: calendar(.date)
                case .reminder: calendar([.date, .hourAndMinute])
                case .recurrence: form
                }
            }
            .environment(\.calendar, .monday)
            .navigationTitle(what == .due ? tr("Due date") : what == .reminder ? tr("Reminder") : tr("Repeat every"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        save(date, rule)
                        if what == .reminder { Task { await Reminders.askPermission() } }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.height(what == .recurrence ? 380 : what == .due ? 480 : 540)])
    }

    private func calendar(_ parts: DatePickerComponents) -> some View {
        DatePicker("", selection: $date, displayedComponents: parts).datePickerStyle(.graphical).padding(.horizontal)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    private var form: some View {
        Form {
            Section {
                Stepper(value: $rule.interval, in: 1...99) { Text("\(rule.interval)").font(.title3.weight(.semibold)).monospacedDigit() }
                Picker(tr("Repeat every"), selection: $rule.frequency) {
                    Text(tr("days")).tag(Recurrence.Frequency.daily)
                    Text(tr("weeks")).tag(Recurrence.Frequency.weekly)
                    Text(tr("months")).tag(Recurrence.Frequency.monthly)
                    Text(tr("years")).tag(Recurrence.Frequency.yearly)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if rule.frequency == .weekly {
                Section {
                    HStack(spacing: 4) {
                        ForEach(1...7, id: \.self) { n in
                            let on = rule.days.contains(n)
                            Button(Day.shortWeekdays[n - 1]) {
                                rule.days = on ? rule.days.filter { $0 != n } : (rule.days + [n]).sorted()
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: .circle)
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .onChange(of: rule.frequency) { if rule.frequency != .weekly { rule.days = [] } }
    }
}
