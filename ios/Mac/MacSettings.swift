import RunLeoCore
import ServiceManagement
import SwiftUI

struct MacSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .ready = model.stage {
            TabView {
                Tab(tr("Account"), systemImage: "person.crop.circle") { AccountSettings() }
                Tab(tr("General"), systemImage: "gearshape") { GeneralSettings() }
            }
            .formStyle(.grouped)
            .frame(width: 520)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(tr("Sign-in required")).padding(40)
        }
    }
}

private struct AccountSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showingCode = false
    @State private var leaving: Leaving?

    var body: some View {
        Form {
            Section {
                LabeledContent(model.accountName) { Text(URL(string: model.db.server)?.host() ?? model.db.server) }
                SyncNotice()
            }
            if let keys = model.keys {
                Section {
                    LabeledContent {
                        Button(tr("Show")) { Task { if await isOwner() { showingCode = true } } }.accessibilityIdentifier("recovery-code")
                    } label: {
                        Text(tr("Recovery code"))
                        Text(tr("Needed to connect a new device"))
                    }
                }
                .sheet(isPresented: $showingCode) { CodeScreen(keys: keys) }
            }
            Section {
                HStack {
                    Button(tr("Sign out")) { leaving = .signOut }
                    if model.signedIn {
                        Button(tr("Sign out on all devices")) { leaving = .everywhere }
                        Spacer()
                        Button(tr("Delete account"), role: .destructive) { leaving = .delete }
                    }
                }
            }
        }
        .modifier(LeaveDialogs(leaving: $leaving) {})
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var remindersOff = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $atLogin) {
                    Text(tr("Open at login"))
                    Text(tr("Reminders set on another device appear on this Mac only while RunLeo is running."))
                }
                .onChange(of: atLogin) {
                    try? atLogin ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                }
                if remindersOff {
                    LabeledContent {
                        Button(tr("Turn on")) { open("x-apple.systempreferences:com.apple.Notifications-Settings.extension") }
                    } label: { Label(tr("Notifications are off"), systemImage: "bell.slash").foregroundStyle(.red) }
                }
                LabeledContent(tr("Language")) {
                    Button(Locale.current.localizedString(forLanguageCode: appLanguage)?.capitalizedFirst ?? appLanguage) {
                        open("x-apple.systempreferences:com.apple.Localization-Settings.extension")
                    }
                }
            }
            Section {
                if model.db.settings["terms"]?.bool == true {
                    Link(tr("Privacy policy"), destination: URL(string: "\(model.db.server)/privacy")!)
                    Link(tr("Terms of service"), destination: URL(string: "\(model.db.server)/terms")!)
                }
                Link(tr("Source code"), destination: URL(string: "https://github.com/lnikitin/runleo")!)
            }
        }
        .task { remindersOff = await Reminders.areOff() }
    }

    private func open(_ address: String) { if let url = URL(string: address) { openURL(url) } }
}
