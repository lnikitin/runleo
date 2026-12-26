import AsterleoCore
import SwiftUI

/// Asks for the name of a list or a group.
struct ListNaming: ViewModifier {
    enum What { case newList(group: String?), newGroup, list(TaskList), group(ListGroup) }

    @Binding var what: What?
    /// Gets the id of a new list.
    let added: (String) -> Void
    @Environment(AppModel.self) private var model
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert(question, isPresented: Binding(get: { what != nil }, set: { if !$0 { what = nil } }), presenting: what) { what in
                TextField(question, text: $name)
                Button(tr("Cancel"), role: .cancel) {}
                Button(tr("Save")) { save(what) }
            }
            .onChange(of: what != nil) {
                switch what {
                case .list(let list): name = list.name
                case .group(let group): name = group.name
                case .newList, .newGroup, nil: name = ""
                }
            }
    }

    private var question: String {
        switch what {
        case .newList: tr("New list")
        case .newGroup: tr("New group")
        case .group: tr("Group name")
        case .list, nil: tr("List name")
        }
    }

    private func save(_ what: What) {
        let text = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !text.isEmpty else { return }
        withAnimation {
            switch what {
            case .newList(let group): added(model.edit { $0.addList(text, group: group) })
            case .newGroup: model.edit { _ = $0.addGroup(text) }
            case .list(let list): model.rename(.lists, list.id, text)
            case .group(let group): model.rename(.groups, group.id, text)
            }
        }
    }
}

extension AppModel {
    func rename(_ table: DataTable, _ id: String?, _ name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        if let id, !name.isEmpty { edit { $0.edit(table, id, ["name": .string(name)]) } }
    }
}
