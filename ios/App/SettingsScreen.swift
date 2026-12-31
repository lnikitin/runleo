import AsterleoCore
import SwiftUI

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var leaving: Leaving?
    @State private var remindersOff = false
    @State private var showingCode = false
    @State private var importing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {} label: {
                        Text(model.accountName)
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
                if model.db.allowsFiles, let room = model.db.room {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(tr("Space for files"))
                                Text(room.label).font(.footnote).foregroundStyle(.secondary)
                                ProgressView(value: min(1, Double(room.used) / Double(room.limit))).accessibilityHidden(true)
                            }
                        } icon: { Image(systemName: "paperclip").foregroundStyle(.tint) }
                    }
                }
                if model.keys != nil {
                    Section {
                        row(tr("Import from Microsoft To Do"), "square.and.arrow.down") { importing = true }
                            .accessibilityIdentifier("import")
                            .sheet(isPresented: $importing) { ImportScreen() }
                    }
                }
                Section(tr("Tasks")) { ChoiceToggles() }
                Section { ViewToggles() } header: { Text(tr("Smart lists")) } footer: { Text(tr("The same on all your devices")) }
                Section {
                    row(tr("Language"), "globe", value: Locale.current.localizedString(forLanguageCode: appLanguage)?.capitalizedFirst) { openSystemSettings() }
                    ActivityToggle()
                    if remindersOff {
                        Button { openSystemSettings() } label: {
                            Label {
                                Text(tr("Notifications are off")).foregroundStyle(Color.primary)
                                Text(tr("Reminders will not appear. Tap to turn notifications on.")).font(.footnote).foregroundStyle(.secondary)
                            } icon: { Image(systemName: "bell.slash").foregroundStyle(.red) }
                        }
                    }
                } footer: { Text(tr("Reminders set on another device reach this iPhone when Asterleo syncs. iOS decides how often that happens in the background.")) }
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
                    Text("Asterleo \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").frame(maxWidth: .infinity)
                }
            }
            .navigationTitle(tr("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .modifier(LeaveDialogs(leaving: $leaving) { dismiss() })
            .task { remindersOff = await Reminders.areOff() }
            .task { await model.askRoom() }
        }
    }

    private func row(_ title: String, _ icon: String, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LabeledContent {
                if let value { Text(value) }
            } label: { Label { Text(title).foregroundStyle(Color.primary) } icon: { Image(systemName: icon).foregroundStyle(.tint) } }
        }
    }

    private func openSystemSettings() { openURL(URL(string: UIApplication.openSettingsURLString)!) }
    private func page(_ name: String) { if let url = URL(string: "\(model.db.server)/\(name)") { openURL(url) } }
}
