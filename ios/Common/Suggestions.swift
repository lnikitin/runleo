import AsterleoCore
import SwiftUI

extension TaskSort {
    var label: String {
        switch self {
        case .important: tr("By importance")
        case .due: tr("By due date")
        case .my_day: tr("Added to My Day")
        case .title: tr("Alphabetically")
        case .created: tr("By creation date")
        }
    }
}

/// Tasks that may be worth adding to My Day.
struct SuggestionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let s = model.db.suggestions(today: model.today)
        NavigationStack {
            List {
                section(tr("Due today or earlier"), s.due)
                section(tr("Not finished on previous days"), s.earlier)
                section(tr("Recently added"), s.recent)
            }
            .overlay { if s.isEmpty { ContentUnavailableView(tr("No suggestions"), systemImage: "lightbulb") } }
            .sheetTitle(tr("Suggestions"), width: 340, height: 420)
            #if os(iOS)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            #endif
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func section(_ title: String, _ tasks: [TaskItem]) -> some View {
        if !tasks.isEmpty {
            Section(title) {
                ForEach(tasks) { t in
                    Button { withAnimation { model.edit { $0.setMyDay(t.id, true, today: model.today) } } } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(t.title).foregroundStyle(.primary)
                                Text([model.db.list(t.listID)?.title, t.due?.text(today: model.today)].compactMap(\.self).joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(.tint)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(tr("Add to My Day"))
                }
            }
        }
    }
}
