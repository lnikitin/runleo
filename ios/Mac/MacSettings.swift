import AsterleoCore
import ServiceManagement
import SwiftUI

struct MacSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .ready = model.stage {
            TabView {
                Tab(tr("Account"), systemImage: "person.crop.circle") { AccountSettings() }
                Tab(tr("General"), systemImage: "gearshape") { GeneralSettings() }
                Tab(tr("Tasks"), systemImage: "checklist") {
                    Form {
                        Section { ChoiceToggles() }
                        Section { ViewToggles() } header: { Text(tr("Smart lists")) } footer: { Text(tr("The same on all your devices")) }
                    }
                }
                Tab("Claude, ChatGPT", systemImage: "sparkles") { ConnectorSettings() }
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
            if model.db.allowsFiles, let room = model.db.room {
                Section {
                    LabeledContent {
                        ProgressView(value: min(1, Double(room.used) / Double(room.limit))).frame(width: 160).accessibilityHidden(true)
                    } label: {
                        Text(tr("Space for files"))
                        Text(room.label)
                    }
                }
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
        .task { await model.askRoom() }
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
                    Text(tr("Reminders set on another device appear on this Mac only while Asterleo is running."))
                }
                .onChange(of: atLogin) {
                    try? atLogin ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                }
                ActivityToggle()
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

/// What other programs on this Mac may see and change. The connector is this program itself, started with --mcp.
private struct ConnectorSettings: View {
    @Environment(AppModel.self) private var model
    @State private var access = ConnectorAccess(folder: Shared.directory)
    @State private var told: String?

    private let program = Bundle.main.executablePath ?? ""

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $access.enabled) {
                    Text(tr("Claude and ChatGPT on this computer"))
                    Text(tr("They can read, add and change tasks when you ask them. What they read goes to Anthropic or OpenAI."))
                }
                .accessibilityIdentifier("connector")
            }
            if access.enabled {
                Section {
                    HStack {
                        Button(tr("Add to Claude")) { told = addToClaude() ? tr("Claude opens a window: confirm the installation there.") : tr("Claude is not installed on this computer.") }
                        Button(tr("Copy the command")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("\"\(program)\" --mcp", forType: .string)
                            told = tr("Copied. Paste it where the other program asks for the command of an MCP server.")
                        }
                    }
                    if let told { Text(told).foregroundStyle(.secondary) }
                }
                Section(tr("Lists that they can see")) {
                    ForEach(model.db.lists) { list in
                        Toggle(list.title, isOn: Binding { access.sees(list.id) } set: { if $0 != access.sees(list.id) { access.toggle(list.id) } })
                    }
                }
            }
        }
        .frame(maxHeight: 520)
        .onChange(of: access) { access.save(Shared.directory) }
    }

    /// Claude shows what it is going to install and asks the user.
    private func addToClaude() -> Bool {
        let file = Shared.directory.appendingPathComponent("Asterleo.mcpb"), icon = NSImage(named: NSImage.applicationIconName)?.tiffRepresentation
        let picture = icon.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) ?? Data()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        guard (try? connectorBundle(program: program, version: version, icon: picture).write(to: file)) != nil,
              let claude = NSWorkspace.shared.urlForApplication(toOpen: file) else { return false }
        NSWorkspace.shared.open([file], withApplicationAt: claude, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}
