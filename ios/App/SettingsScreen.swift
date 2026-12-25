import RunLeoCore
import SwiftUI

struct SettingsScreen: View {
    private enum Leaving: Identifiable {
        case signOut, everywhere, delete
        var id: Self { self }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var leaving: Leaving?
    @State private var working = false
    @State private var error: String?
    @State private var remindersOff = false
    @State private var showingCode = false
    @State private var importing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {} label: {
                        Text(account)
                        Text(URL(string: model.db.server)?.host() ?? model.db.server)
                    }
                    SyncNotice()
                }
                if let keys = model.keys {
                    Section {
                        row(tr("Recovery code"), "key") { Task { if await isOwner() { showingCode = true } } }
                            .accessibilityIdentifier("recovery-code")
                            .sheet(isPresented: $showingCode) { CodeScreen(keys: keys) }
                    } footer: { Text(tr("Needed to connect a new device")) }
                }
                if model.keys != nil {
                    Section {
                        row(tr("Import from Microsoft To Do"), "square.and.arrow.down") { importing = true }
                            .accessibilityIdentifier("import")
                            .sheet(isPresented: $importing) { ImportScreen() }
                    }
                }
                Section {
                    row(tr("Language"), "globe", value: Locale.current.localizedString(forLanguageCode: appLanguage)?.capitalizedFirst) { openSystemSettings() }
                    if remindersOff {
                        Button { openSystemSettings() } label: {
                            Label {
                                Text(tr("Notifications are off")).foregroundStyle(Color.primary)
                                Text(tr("Reminders will not appear. Tap to turn notifications on.")).font(.footnote).foregroundStyle(.secondary)
                            } icon: { Image(systemName: "bell.slash").foregroundStyle(.red) }
                        }
                    }
                } footer: { Text(tr("Reminders set on another device reach this iPhone when RunLeo syncs. iOS decides how often that happens in the background.")) }
                Section {
                    if model.db.settings["terms"]?.bool == true {
                        row(tr("Privacy policy"), "hand.raised") { page("privacy") }
                        row(tr("Terms of service"), "doc.text") { page("terms") }
                    }
                    row(tr("Source code"), "chevron.left.forwardslash.chevron.right") { openURL(URL(string: "https://github.com/lnikitin/runleo")!) }
                }
                Section {
                    row(tr("Sign out"), "rectangle.portrait.and.arrow.right") { leaving = .signOut }
                    if model.signedIn {
                        row(tr("Sign out on all devices"), "iphone.slash") { leaving = .everywhere }
                        Button(role: .destructive) { leaving = .delete } label: {
                            Label(tr("Delete account"), systemImage: "person.crop.circle.badge.xmark").foregroundStyle(.red)
                        }
                    }
                } footer: {
                    Text("RunLeo \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").frame(maxWidth: .infinity)
                }
            }
            .disabled(working)
            .navigationTitle(tr("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .alert(title, isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), presenting: leaving) { what in
                Button(tr("Cancel"), role: .cancel) {}
                Button(what == .delete ? tr("Delete") : tr("Sign out"), role: .destructive) { leave(what) }
            } message: { Text(message($0)) }
            .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} }
            .task { remindersOff = await Reminders.areOff() }
        }
    }

    /// Apple may hide the real address behind a random one.
    private var account: String { model.db.username.hasSuffix("@privaterelay.appleid.com") ? tr("Apple account") : model.db.username }

    private func row(_ title: String, _ icon: String, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LabeledContent {
                if let value { Text(value) }
            } label: { Label { Text(title).foregroundStyle(Color.primary) } icon: { Image(systemName: icon).foregroundStyle(.tint) } }
        }
    }

    private func openSystemSettings() { openURL(URL(string: UIApplication.openSettingsURLString)!) }
    private func page(_ name: String) { if let url = URL(string: "\(model.db.server)/\(name)") { openURL(url) } }

    private var title: String {
        switch leaving {
        case .everywhere: tr("Sign out on all devices?")
        case .delete: tr("Delete account?")
        case .signOut, nil: tr("Sign out?")
        }
    }

    private func message(_ what: Leaving) -> String {
        switch what {
        case .signOut: model.db.pending == 0 ? tr("Your data stays on the server.")
            : tr("Changes not sent yet: {0}. They will be lost if you sign out.", model.db.pending)
        case .everywhere: tr("You will need to sign in again everywhere. Changes that a device has not sent yet will be lost.")
        case .delete: tr("Your account and all your lists and tasks will be deleted permanently. This cannot be undone.")
        }
    }

    private func leave(_ what: Leaving) {
        working = true
        Task {
            defer { working = false }
            do {
                switch what {
                case .signOut: await model.signOut()
                case .everywhere: try await model.signOutEverywhere()
                case .delete: try await model.deleteAccount()
                }
                dismiss()
            } catch { self.error = (error as? APIError)?.text }
        }
    }
}
