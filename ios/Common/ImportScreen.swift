import AuthenticationServices
import AsterleoCore
import SwiftUI

/// Copies everything from Microsoft To Do.
struct ImportScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access: TodoAccess?
    @State private var missing = false
    @State private var error: String?
    @State private var attempt = 0
    #if os(iOS)
    @State private var opened: Router.OpenTask?
    #else
    @Environment(Router.self) private var router
    #endif

    var body: some View {
        NavigationStack {
            Form {
                if let (data, brought) = model.brought { finished(data, brought) } else if let reading = model.reading { progress(reading) } else { start }
            }
            .sheetTitle(model.brought == nil ? tr("Import from Microsoft To Do") : tr("Import finished"), height: 440)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        model.brought = nil
                        dismiss()
                    }
                    .accessibilityIdentifier("import-close")
                }
            }
            #if os(iOS)
            .sheet(item: $opened) { TaskScreen(id: $0.id) }
            #endif
        }
    }

    @ViewBuilder private var start: some View {
        Section {
            Text(tr("Lists, tasks, steps, notes, files, due dates, reminders and recurrences are copied. Nothing changes in Microsoft To Do."))
            Text(tr("This device gets the tasks directly from Microsoft and encrypts them. The Asterleo server sees neither the tasks nor the permission to read them."))
            Text(tr("You can repeat the import at any time: there will be no duplicates, and what you have changed in Asterleo stays."))
        } footer: { Text(tr("Groups of lists, My Day and themes are not copied.")) }
        .task(id: attempt) {
            do {
                access = try await API(server: model.db.server).authOptions().todo
                missing = access == nil
                error = nil
            } catch { self.error = (error as? APIError)?.text }
        }
        Section {
            if let access {
                Button { Task { await open(access) } } label: { Text(tr("Continue with Microsoft")).frame(maxWidth: .infinity) }
                    .accessibilityIdentifier("with-microsoft")
            } else if missing {
                Text(tr("This server is not set up for the import. Its administrator can turn it on."))
                Button(tr("Instructions")) { openURL(URL(string: "https://github.com/lnikitin/runleo#3-moving-from-microsoft-to-do")!) }
            } else if error != nil {
                Button(tr("Try again")) { attempt += 1 }
            } else { ProgressView().frame(maxWidth: .infinity) }
        } footer: {
            if let text = model.importError?.text ?? error { Text(text).foregroundStyle(.red).accessibilityIdentifier("import-error") }
        }
    }

    private func progress(_ reading: AppModel.Reading) -> some View {
        Section {
            VStack(spacing: 12) {
                ProgressView(value: Double(reading.done), total: Double(max(1, reading.all)))
                Text(reading.files ? tr("Copying the files…") : tr("Reading your tasks…")).font(.headline)
                if reading.files {
                    Text(tr("Tasks with files: {0} of {1}", reading.done, reading.all)).foregroundStyle(.secondary)
                } else if reading.all > 0 {
                    Text(tr("Lists: {0} of {1}", reading.done, reading.all)).foregroundStyle(.secondary)
                    Text(tr("Tasks: {0}", reading.tasks)).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            if reading.files {
                Button { model.skipFiles() } label: { Text(tr("Skip the files")).frame(maxWidth: .infinity) }.disabled(!model.filesGoOn)
            } else {
                Button { model.stopImport() } label: { Text(tr("Cancel")).frame(maxWidth: .infinity) }
            }
        }
    }

    @ViewBuilder private func finished(_ data: TodoData, _ brought: Brought) -> some View {
        Section {
            Label(tr("Tasks added: {0}", brought.added), systemImage: "checkmark.circle.fill").font(.headline).accessibilityIdentifier("import-added")
            if brought.files > 0 { Text(tr("Files added: {0}", brought.files)).accessibilityIdentifier("import-files") }
            if brought.changed > 0 { Text(tr("Tasks updated: {0}", brought.changed)) }
            if brought.same > 0 { Text(tr("Already up to date: {0}", brought.same)) }
            if brought.deleted > 0 {
                Text(tr("Deleted in Asterleo and not brought back: {0}", brought.deleted))
                Button(tr("Bring back")) { model.bringBack() }
            }
        }
        tasks(tr("Check the recurrence of these tasks: Asterleo repeats them in a simpler way."), data.recurrence)
        tasks(tr("Not all files of these tasks were copied. They are still in Microsoft To Do."), data.attachments)
    }

    /// Tasks that need a look.
    @ViewBuilder private func tasks(_ title: String, _ ids: [String]) -> some View {
        let tasks = ids.compactMap(model.db.task)
        if !tasks.isEmpty {
            Section {
                ForEach(tasks) { t in Button(t.title) { show(t) }.foregroundStyle(Color.primary) }
            } header: { Text(title).textCase(nil) }
        }
    }

    private func show(_ task: TaskItem) {
        #if os(iOS)
        opened = Router.OpenTask(id: task.id)
        #else
        model.brought = nil
        dismiss()
        router.show(task: task.id)
        #endif
    }

    /// Microsoft opens in the system browser, so the app never sees the password.
    private func open(_ access: TodoAccess) async {
        model.importError = nil
        let microsoft = AppModel.microsoft(access), state = secret(), verifier = secret()
        guard let page = microsoft.signInURL(state: state, verifier: verifier) else { return }
        do {
            let result = try await browser.authenticate(using: page, callback: .customScheme("asterleo"), additionalHeaderFields: [:])
            let items = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard value("state") == state else { throw ImportError.refused }
            guard let code = value("code") else { throw value("error") == "access_denied" ? ImportError.cancelled : ImportError.refused }
            model.importTasks(from: microsoft, code: code, verifier: verifier)
        } catch ASWebAuthenticationSessionError.canceledLogin {} catch { model.importError = error as? ImportError ?? .refused }
    }
}

extension ImportError {
    var text: String {
        switch self {
        case .offline: tr("Cannot reach Microsoft")
        case .cancelled: tr("Sign-in was cancelled")
        case .refused: tr("Microsoft did not allow access to the tasks. A work or school account may need the permission of its administrator.")
        case .failed(let status): tr("Microsoft answered with an error: {0}. Please try again later.", status)
        }
    }
}
