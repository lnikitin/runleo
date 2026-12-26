import AsterleoCore
import SwiftUI

extension AppModel {
    /// What comes before the tasks.
    enum Stage { case signIn, saveCode(Keys), enterCode, firstSync, ready }

    var stage: Stage {
        if !db.hasAccount { return .signIn }
        if let keys, db.settings[Syncer.codeSaved] == false, db.settings[codeLater] != true { return .saveCode(keys) }
        if db.defaultList != nil { return .ready }
        return syncError == .needsKey ? .enterCode : .firstSync
    }
}

/// The first sync after signing in brings the lists.
struct FirstSync: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let error = model.syncError {
            ContentUnavailableView {
                Label(error.text, systemImage: "icloud.slash")
            } actions: {
                Button(tr("Try again")) { Task { await model.sync() } }.buttonStyle(.glassProminent)
                Button(tr("Sign out")) { Task { await model.signOut() } }
            }
        } else {
            ProgressView().controlSize(.large).task { await model.sync() }
        }
    }
}

/// Appears when changes cannot be sent or the recovery code has not been saved.
struct SyncNotice: View {
    private enum Sheet: Identifiable {
        case signIn, enterCode, code
        var id: Self { self }
    }

    @Environment(AppModel.self) private var model
    @State private var open: Sheet?

    private var text: String? {
        if !model.signedIn { return tr("Sign in again to sync") }
        if let error = model.syncError { return error.text }
        return model.db.settings[Syncer.codeSaved] == false ? tr("Save the recovery code: without it you may lose your tasks") : nil
    }

    var body: some View {
        if let text {
            Button {
                if !model.signedIn { open = .signIn } else if model.syncError == .needsKey { open = .enterCode } else if model.syncError == nil {
                    Task { if await isOwner() { open = .code } }
                } else { Task { await model.sync() } }
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(text)
                        if model.db.pending > 0 {
                            Text(tr("Waiting to be sent: {0}", model.db.pending)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } icon: { Image(systemName: model.signedIn && model.syncError == nil ? "key" : "icloud.slash") }
            }
            .sheet(item: $open) { what in
                switch what {
                case .signIn: SignInScreen()
                case .enterCode: EnterCodeScreen()
                case .code: if let keys = model.keys { CodeScreen(keys: keys) }
                }
            }
            .onChange(of: model.signedIn) { if model.signedIn { open = nil } }
        }
    }
}

/// Shown for a few seconds after a task is deleted.
struct UndoBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let task = model.deleted {
            HStack {
                Text(tr("Task deleted"))
                Spacer()
                Button(tr("Undo")) {
                    withAnimation {
                        model.edit { $0.restore(task) }
                        model.deleted = nil
                    }
                }
                .fontWeight(.semibold)
            }
            .padding(.horizontal, 20)
            .frame(height: 50)
            .glassEffect()
            #if os(iOS)
            .padding(.horizontal, 21)
            .padding(.bottom, 132)
            #else
            .frame(width: 300)
            .padding(.bottom, 76)
            #endif
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: task.id) {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { withAnimation { model.deleted = nil } }
            }
        }
    }
}
