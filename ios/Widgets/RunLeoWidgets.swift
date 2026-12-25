import AppIntents
import RunLeoCore
import SwiftUI
import WidgetKit

@main
struct RunLeoWidgets: WidgetBundle {
    var body: some Widget {
        MyDayWidget()
        ListWidget()
        PlansWidget()
        AddTaskWidget()
    }
}

struct Snapshot: TimelineEntry {
    let date: Date
    let db: Database
    var list: String?
    var today: Day { Day(date) }

    /// Now and at midnight, when My Day starts fresh. The app reloads the widgets after every change.
    static func timeline(list: String? = nil) -> Timeline<Snapshot> {
        let now = Date(), db = Shared.storage.read()
        return Timeline(entries: [Snapshot(date: now, db: db, list: list), Snapshot(date: (Day(now) + 1).date(), db: db, list: list)], policy: .atEnd)
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Snapshot { Snapshot(date: Date(), db: Database()) }
    func getSnapshot(in context: Context, completion: @escaping (Snapshot) -> Void) { completion(Snapshot(date: Date(), db: Shared.storage.read())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Snapshot>) -> Void) { completion(Snapshot.timeline()) }
}

// MARK: My Day

struct MyDayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "myday", provider: Provider()) { MyDayView(entry: $0) }
            .configurationDisplayName("My Day")
            .description("Tasks for today with check marks.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct MyDayView: View {
    let entry: Snapshot
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let open = entry.db.open(in: .myDay, today: entry.today), done = entry.db.done(in: .myDay, today: entry.today).count
        Group {
            switch family {
            case .accessoryInline:
                Label(open.first?.title ?? tr("My Day"), systemImage: "sun.max")
            case .accessoryCircular:
                Gauge(value: Double(done), in: 0...Double(max(1, done + open.count))) { Image(systemName: "sun.max") } currentValueLabel: { Text("\(open.count)") }
                    .gaugeStyle(.accessoryCircular)
                    .widgetAccentable()
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(tr("My Day")) · \(open.count)").font(.headline).widgetAccentable()
                    ForEach(open.prefix(2)) { Text([$0.title, detail($0)].compactMap(\.self).joined(separator: ", ")).lineLimit(1) }
                    if open.isEmpty { Text(tr("Plan your day")) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                let accent = entry.db.listTheme(.myDay).accent(scheme)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: "sun.max.fill")
                        Text(tr("My Day")).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(open.count)").font(.title2.weight(.semibold))
                    }
                    .foregroundStyle(accent)
                    .widgetAccentable()
                    TaskRows(entry: entry, tasks: open, limit: family == .systemLarge ? 8 : 3, accent: accent) { detail($0) }
                }
            }
        }
        .privacySensitive()
        .containerBackground(for: .widget) { Color(.secondarySystemGroupedBackground) }
        .widgetURL(ViewRef.myDay.url)
    }

    private func detail(_ t: TaskItem) -> String? {
        if let r = t.reminder, Day(r) == entry.today { return r.timeText }
        if let due = t.due, due < entry.today { return due.text(today: entry.today) }
        return nil
    }
}

/// Tasks with working check marks.
private struct TaskRows: View {
    let entry: Snapshot
    let tasks: [TaskItem]
    let limit: Int
    let accent: Color
    let detail: (TaskItem) -> String?
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if tasks.isEmpty {
            Text(entry.db.hasAccount ? tr("No tasks") : tr("Sign-in required")).font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        ForEach(tasks.prefix(limit)) { t in
            HStack(spacing: 8) {
                Button(intent: ToggleTaskIntent(task: t.id)) {
                    Image(systemName: "circle").font(.system(size: 20, weight: .light)).foregroundStyle(accent).widgetAccentable()
                        .frame(minHeight: 34).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Mark as completed"))
                .accessibilityValue(t.title)
                Link(destination: URL(string: "runleo://task/\(t.id)")!) {
                    HStack(spacing: 8) {
                        Text(t.title).font(.subheadline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        if family != .systemSmall, let text = detail(t) {
                            Text(text).font(.footnote).foregroundStyle(t.due.map { $0 < entry.today } == true ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        }
                    }
                }
            }
        }
        if !tasks.isEmpty { Spacer(minLength: 0) }
    }
}

// MARK: One list

struct ListEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
    static let defaultQuery = ListQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ list: TaskList) { (id, name) = (list.id, list.title) }
}

struct ListQuery: EntityQuery {
    private var all: [ListEntity] { Shared.storage.read().lists.map(ListEntity.init) }
    func entities(for ids: [String]) async throws -> [ListEntity] { all.filter { ids.contains($0.id) } }
    func suggestedEntities() async throws -> [ListEntity] { all }
    func defaultResult() async -> ListEntity? { all.first }
}

struct ChooseList: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "List"
    @Parameter(title: "List") var list: ListEntity?
}

struct ListProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Snapshot { Snapshot(date: Date(), db: Database()) }
    func snapshot(for intent: ChooseList, in context: Context) async -> Snapshot { Snapshot(date: Date(), db: Shared.storage.read(), list: intent.list?.id) }
    func timeline(for intent: ChooseList, in context: Context) async -> Timeline<Snapshot> { Snapshot.timeline(list: intent.list?.id) }
}

struct ListWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "list", intent: ChooseList.self, provider: ListProvider()) { ListView(entry: $0) }
            .configurationDisplayName("List")
            .description("One of your lists with its theme.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

private struct ListView: View {
    let entry: Snapshot
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var margins
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let db = entry.db
        // A widget that has not been set up shows the first list; one whose list was deleted says so.
        if let list = entry.list == nil ? db.lists.first : db.list(entry.list!) {
            let view = ViewRef.list(list.id), theme = db.listTheme(view), open = db.open(in: view, today: entry.today)
            Group {
                if family == .systemSmall { cover(list, theme, open.count) } else { rows(list, theme, open) }
            }
            .privacySensitive()
            .containerBackground(for: .widget) {
                if family == .systemSmall { ThemeSample(theme: theme) } else { Color(.secondarySystemGroupedBackground) }
            }
            .widgetURL(view.url)
        } else {
            Text(db.hasAccount ? tr("Choose a list in the widget settings") : tr("Sign-in required"))
                .font(.subheadline).multilineTextAlignment(.center).padding()
                .containerBackground(for: .widget) { Color(.secondarySystemGroupedBackground) }
        }
    }

    private func cover(_ list: TaskList, _ theme: ListTheme, _ count: Int) -> some View {
        let picture = theme.kind == .picture && mode == .fullColor
        return VStack(alignment: .leading, spacing: 4) {
            Text(list.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            Text(count == 0 ? tr("No tasks") : taskCount(count)).font(.footnote)
        }
        .foregroundStyle(theme.kind == .light ? Color(hex: theme.tint) : .white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, margins.leading)
        .padding(.top, 10)
        .padding(.bottom, margins.bottom)
        .background(picture ? Color(hex: 0x06182C).opacity(0.86) : .clear)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func rows(_ list: TaskList, _ theme: ListTheme, _ open: [TaskItem]) -> some View {
        HStack(spacing: 0) {
            if family == .systemMedium, theme.kind == .picture { ThemeSample(theme: theme).frame(width: 84) }
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(list.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text("\(open.count)").font(.title2.weight(.semibold))
                }
                .foregroundStyle(theme.accent(scheme))
                .widgetAccentable()
                TaskRows(entry: entry, tasks: open, limit: family == .systemLarge ? 8 : 3, accent: theme.accent(scheme)) { $0.due?.text(today: entry.today) }
            }
            .padding(margins)
        }
    }
}

// MARK: Week

struct PlansWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "plans", provider: Provider()) { PlansView(entry: $0) }
            .configurationDisplayName("Plans")
            .description("This week and the nearest tasks with a due date.")
            .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct PlansView: View {
    let entry: Snapshot
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let open = entry.db.open(in: .planned, today: entry.today), busy = Set(open.compactMap(\.due))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                ForEach(0..<7) { n in
                    let day = entry.today.monday + n, isToday = day == entry.today
                    VStack(spacing: 1) {
                        Text(day.shortWeekday).font(.caption2).foregroundStyle(.secondary)
                        Text("\(day.parts.day)").font(.system(size: 15, weight: isToday ? .semibold : .regular))
                            .foregroundStyle(isToday ? .white : .primary)
                            .frame(width: 27, height: 27)
                            .background { if isToday { Circle().fill(Color(hex: 0x0F766E)).widgetAccentable() } }
                        Circle().fill(Color.brand).frame(width: 4, height: 4).opacity(busy.contains(day) ? 1 : 0)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                TaskRows(entry: entry, tasks: open, limit: family == .systemLarge ? 7 : 2, accent: entry.db.listTheme(.planned).accent(scheme)) {
                    $0.due?.text(today: entry.today)
                }
            }
        }
        .privacySensitive()
        .containerBackground(for: .widget) { Color(.secondarySystemGroupedBackground) }
        .widgetURL(ViewRef.planned.url)
    }
}

// MARK: New task

struct AddTaskWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "add", provider: Provider()) { _ in AddTaskView() }
            .configurationDisplayName("Add a task")
            .description("Opens the entry of a new task.")
            .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

private struct AddTaskView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "plus").font(.title.weight(.medium)).widgetAccentable()
                }
                .accessibilityLabel(tr("Add a task"))
            } else {
                VStack(alignment: .leading) {
                    Image(systemName: "plus").font(.title2.weight(.medium)).frame(width: 48, height: 48).background(.white.opacity(0.2), in: .circle)
                    Spacer()
                    Text(tr("Add a task")).font(.headline)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerBackground(for: .widget) { Color(hex: 0x0F766E) }
        .widgetURL(URL(string: "runleo://add"))
    }
}
