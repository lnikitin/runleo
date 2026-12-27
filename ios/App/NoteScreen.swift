import AsterleoCore
import SwiftUI

/// The note on a screen of its own, with the buttons for its formatting above the keyboard
struct NoteScreen: View {
    let id: String
    @Environment(AppModel.self) private var model
    @State private var editing: NoteEditing?

    var body: some View {
        Group { if let editing { NoteField(editing: editing, draft: editing.draft) } else { Color.clear } }
            .background(Color.plate)
            .safeAreaBar(edge: .bottom) {
                if let editing {
                    NoteTools(editing: editing).padding(.horizontal, 10).glassEffect(.regular, in: .capsule).padding(.horizontal, 14).padding(.bottom, 8)
                }
            }
            .navigationTitle(tr("Note"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if editing == nil { editing = NoteEditing(model.db.task(id)?.note ?? "") { [id, model] text, from in model.edit { $0.setNote(id, text, from: from) } } } }
            .onChange(of: model.db.task(id)?.note) { _, note in if let note { editing?.follow(note) } }
            .onDisappear { editing?.commit() }
    }
}
