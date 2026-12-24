import RunLeoCore
import SwiftUI

struct SearchScreen: View {
    enum Filter: CaseIterable { case important, due, note }

    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filters: Set<Filter> = []

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        let found = model.db.search(text)
        // The filters also work without a text.
        let tasks = (text.isEmpty && !filters.isEmpty ? model.db.tasks.filter { !$0.isDone } : found.tasks).filter(passes)
        let inside = found.inside.filter { passes($0.task) }
        List {
            Section {
                ScrollView(.horizontal) {
                    HStack { ForEach(Filter.allCases, id: \.self, content: chip) }
                }
                .scrollIndicators(.hidden)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            if !tasks.isEmpty {
                Section { ForEach(tasks) { TaskRow(task: $0, view: .completed, theme: .teal, query: text) } } header: { title(tr("Tasks"), tasks.count) }
            }
            if !inside.isEmpty {
                Section {
                    ForEach(inside, id: \.task.id) { TaskRow(task: $0.task, view: .completed, theme: .teal, found: $0.text, query: text) }
                } header: { title(tr("In steps and notes"), inside.count) }
            }
        }
        .overlay {
            if tasks.isEmpty, inside.isEmpty {
                if text.isEmpty, filters.isEmpty {
                    ContentUnavailableView(tr("Search tasks, steps and notes"), systemImage: "magnifyingglass")
                } else {
                    ContentUnavailableView(tr("Nothing found"), systemImage: "magnifyingglass")
                }
            }
        }
        .listSectionSpacing(14)
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle(tr("Search"))
        .searchable(text: $query, prompt: tr("Search tasks, steps and notes"))
    }

    private func title(_ text: String, _ count: Int) -> some View {
        HStack {
            Text(text).fontWeight(.semibold).foregroundStyle(Color.primary)
            Spacer()
            Text("\(count)")
        }
        .font(.subheadline)
        .textCase(nil)
    }

    private func chip(_ f: Filter) -> some View {
        let on = filters.contains(f)
        let name = switch f {
        case .important: tr("Important tasks")
        case .due: tr("With a due date")
        case .note: tr("With a note")
        }
        return Button(name) { withAnimation { filters.formSymmetricDifference([f]) } }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(on ? AnyShapeStyle(Color(hex: 0x0F766E)) : AnyShapeStyle(Color(.secondarySystemGroupedBackground)), in: .capsule)
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func passes(_ t: TaskItem) -> Bool {
        filters.allSatisfy { f in
            switch f {
            case .important: t.isImportant
            case .due: t.due != nil
            case .note: !t.note.isEmpty
            }
        }
    }
}
