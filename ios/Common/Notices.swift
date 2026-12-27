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

/// Appears when changes cannot be sent, when the app needs an update and when the recovery code has not been saved.
struct SyncNotice: View {
    private enum Sheet: Identifiable {
        case signIn, enterCode, code
        var id: Self { self }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openPage
    @State private var open: Sheet?
    @State private var moving = false

    #if os(iOS)
    private static let store = Shared.service.stores["ios"].flatMap(URL.init(string:))
    #else
    private static let store = Shared.service.stores["mac"].flatMap(URL.init(string:))
    #endif

    private var news: Notice? { model.signedIn && model.syncError != .needsKey ? model.db.notice(model.syncError, today: model.today) : nil }
    private var newAddress: String? { if case .moved(let to) = news { to } else { nil } }

    private var text: String? {
        if !model.signedIn { return tr("Sign in again to sync") }
        switch news {
        case .outdated: return tr("Update the app to keep syncing")
        case .behind: return tr("Some tasks were changed in a newer version of Asterleo. Update the app to see the changes.")
        case .ends(let day): return tr("This version of the app will stop syncing after {0}. Update it in time.", day.dateText)
        case .moved(let to): return tr("Your server is now at another address: {0}", to)
        case nil: break
        }
        if let error = model.syncError { return error.text }
        return model.db.settings[Syncer.codeSaved] == false ? tr("Save the recovery code: without it you may lose your tasks") : nil
    }

    var body: some View {
        if let text {
            Button {
                if !model.signedIn { open = .signIn } else if model.syncError == .needsKey { open = .enterCode } else if newAddress != nil { moving = true } else if news != nil {
                    if let store = Self.store { openPage(store) }
                } else if model.syncError == nil {
                    Task { if await isOwner() { open = .code } }
                } else { Task { await model.sync() } }
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(text)
                        if model.db.pending > 0 {
                            Text(tr("Waiting to be sent: {0}", model.db.pending)).font(.footnote).foregroundStyle(.secondary)
                        }
                        if newAddress != nil || news != nil && Self.store != nil {
                            Text(newAddress != nil ? tr("Use the new address") : tr("Update")).font(.footnote.weight(.semibold)).foregroundStyle(.tint)
                        }
                    }
                } icon: { Image(systemName: newAddress != nil ? "globe" : news != nil ? "arrow.down.circle" : model.signedIn && model.syncError == nil ? "key" : "icloud.slash") }
            }
            .sheet(item: $open) { what in
                switch what {
                case .signIn: SignInScreen()
                case .enterCode: EnterCodeScreen()
                case .code: if let keys = model.keys { CodeScreen(keys: keys) }
                }
            }
            .accessibilityIdentifier("notice")
            .alert(tr("Use the new address?"), isPresented: $moving, presenting: newAddress) { to in
                Button(tr("Use the new address")) { Task { await model.move(to: to) } }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { to in
                Text(tr("The server {0} says that it is now at {1}. Agree only if you or its administrator have moved it. You keep all your tasks.", model.db.server, to))
            }
            .onChange(of: model.signedIn) { if model.signedIn { open = nil } }
        }
    }
}

/// Shown for a few seconds after tasks are deleted.
struct UndoBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tasks = model.deleted
        if !tasks.isEmpty {
            HStack {
                Text(tasks.count > 1 ? tr("Tasks deleted: {0}", tasks.count) : tr("Task deleted"))
                Spacer()
                Button(tr("Undo")) {
                    withAnimation {
                        model.edit { db in tasks.forEach { db.restore($0) } }
                        model.deleted = []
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
            .task(id: tasks.map(\.id)) {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { withAnimation { model.deleted = [] } }
            }
        }
    }
}
