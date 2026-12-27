import AsterleoCore
import SwiftUI

/// Everything with a due date, day by day, under a strip with weeks.
struct PlansScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var scheme
    @State private var week: Int?
    @State private var showsMonth = false
    @State private var showsThemes = false

    private static let overdue = "overdue"

    var body: some View {
        let theme = model.db.listTheme(.planned), today = model.today
        let open = model.db.open(in: .planned)
        let late = open.filter { $0.due! < today }
        let days = Dictionary(grouping: open.filter { $0.due! >= today }) { $0.due! }.sorted { $0.key < $1.key }
        let busy = Set(open.compactMap(\.due))
        ScrollViewReader { scroll in
            List(selection: router.chosen) {
                if !late.isEmpty {
                    Section {
                        ForEach(late) { TaskRow(task: $0, view: .planned, theme: theme) }
                    } header: { title(tr("Overdue"), "\(late.count)", theme, red: true) }
                    .id(Self.overdue)
                }
                ForEach(days, id: \.key) { day, tasks in
                    Section {
                        ForEach(tasks) { TaskRow(task: $0, view: .planned, theme: theme) }
                    } header: {
                        title(day - today < 2 ? day.text(today: today) : day.weekdayText, day.dateText, theme)
                    }
                    .id(day)
                }
                if open.isEmpty {
                    ContentUnavailableView {
                        Label(tr("Nothing planned"), systemImage: "calendar")
                    } description: { Text(tr("Tasks with a due date appear here.")) }
                    .listRowBackground(theme.card(scheme))
                }
                SyncNotice().listRowBackground(theme.card(scheme))
            }
            .choosing(router.selection != nil)
            .listSectionSpacing(14)
            .contentMargins(.top, 8, for: .scrollContent)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background { Backdrop(theme: theme).opacity(isPlain ? 0 : 1).background(Color.ground.ignoresSafeArea()) }
            .refreshable { await model.sync() }
            .safeAreaBar(edge: .top, spacing: 0) {
                WeekStrip(week: $week, busy: busy, color: isPlain ? .primary : theme.foreground(scheme)) { day in
                    choose(day, days.map(\.key), hasLate: !late.isEmpty, scroll)
                }
            }
            .sheet(isPresented: $showsMonth) {
                MonthSheet(day: router.plansDay) { day in
                    withAnimation { week = day.monday.number }
                    choose(day, days.map(\.key), hasLate: !late.isEmpty, scroll)
                }
            }
        }
        .navigationTitle(tr("Plans"))
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbarColorScheme(isPlain ? nil : theme.bars(scheme), for: .navigationBar)
        .toolbar {
            if router.selection != nil { SelectionToolbar(color: isPlain ? .primary : theme.foreground(scheme)) } else {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(tr("Show a month"), systemImage: "calendar") { showsMonth = true }
                    Menu(tr("List options"), systemImage: "ellipsis") {
                        Button(tr("Select tasks"), systemImage: "checkmark.circle") { withAnimation { router.selection = [] } }
                        Button(tr("Theme"), systemImage: "paintpalette") { showsThemes = true }
                    }
                }
            }
        }
        .sheet(isPresented: $showsThemes) { ThemeSheet(view: .planned) }
        .onAppear { if week == nil { week = today.monday.number } }
    }

    /// Without a chosen theme the screen stays in the system colors.
    private var isPlain: Bool { model.db.theme(of: .planned) == nil && model.db.settings[Database.photoKey(.planned)] == nil }

    private func title(_ left: String, _ right: String, _ theme: ListTheme, red: Bool = false) -> some View {
        HStack {
            if isPlain {
                Text(left).fontWeight(.semibold).foregroundStyle(red ? .red : .primary)
                Spacer()
                Text(right).foregroundStyle(.secondary)
            } else {
                SectionTitle(text: "\(left) · \(right)", theme: theme)
            }
        }
        .font(.subheadline)
        .textCase(nil)
    }

    /// Scrolls to the chosen day or to the next one with tasks.
    private func choose(_ day: Day, _ days: [Day], hasLate: Bool, _ scroll: ScrollViewProxy) {
        router.plansDay = day
        withAnimation {
            if day < model.today, hasLate {
                scroll.scrollTo(Self.overdue, anchor: .top)
            } else if let target = days.first(where: { $0 >= day }) ?? days.last {
                scroll.scrollTo(target, anchor: .top)
            }
        }
    }
}

private struct WeekStrip: View {
    /// Number of the week's Monday.
    @Binding var week: Int?
    let busy: Set<Day>
    let color: Color
    let choose: (Day) -> Void

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        let first = model.today.monday
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(-8..<54) { n in
                    HStack(spacing: 0) { ForEach(0..<7) { cell(first + n * 7 + $0) } }
                        .containerRelativeFrame(.horizontal)
                        .id((first + n * 7).number)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $week)
        .scrollIndicators(.hidden)
        .frame(height: 74)
        .padding(.bottom, 4)
        .foregroundStyle(color)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)  // seven columns have no room for more
    }

    private func cell(_ day: Day) -> some View {
        let isToday = day == model.today, chosen = day == router.plansDay
        return Button { choose(day) } label: {
            VStack(spacing: 3) {
                Text(day.shortWeekday).font(.caption).opacity(0.7)
                Text("\(day.parts.day)")
                    .font(.system(size: 19, weight: isToday ? .semibold : .regular))
                    .foregroundStyle(isToday ? AnyShapeStyle(.white) : AnyShapeStyle(color.opacity(day < model.today ? 0.6 : 1)))
                    .frame(width: 38, height: 38)
                    .background { if isToday { Circle().fill(Color(hex: 0x0F766E)) } }
                    .overlay { if chosen, !isToday { Circle().strokeBorder(color, lineWidth: 1.5) } }
                Circle().frame(width: 5, height: 5).opacity(busy.contains(day) ? 0.9 : 0)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.fullText)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct MonthSheet: View {
    @State var day: Day
    let choose: (Day) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DatePicker("", selection: Binding(get: { day.date(12) }, set: {
            day = Day($0)
            choose(day)
            dismiss()
        }), displayedComponents: .date)
        .datePickerStyle(.graphical)
        .environment(\.calendar, .monday)
        .padding(.horizontal)
        .padding(.top, 28)
        .presentationDetents([.height(420)])
        .presentationDragIndicator(.visible)
    }
}
