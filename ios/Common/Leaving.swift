import AsterleoCore
import SwiftUI

enum Leaving { case signOut, everywhere, delete }

extension AppModel {
    /// Apple may hide the real address behind a random one.
    var accountName: String { db.username.hasSuffix("@privaterelay.appleid.com") ? tr("Apple account") : db.username }
}

/// Asks before the user signs out or deletes the account.
struct LeaveDialogs: ViewModifier {
    @Binding var leaving: Leaving?
    let left: () -> Void
    @Environment(AppModel.self) private var model
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), presenting: leaving) { what in
                Button(tr("Cancel"), role: .cancel) {}
                Button(what == .delete ? tr("Delete") : tr("Sign out"), role: .destructive) { leave(what) }
            } message: { Text(message($0)) }
            .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} }
    }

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
        Task {
            do {
                switch what {
                case .signOut: await model.signOut()
                case .everywhere: try await model.signOutEverywhere()
                case .delete: try await model.deleteAccount()
                }
                left()
            } catch { self.error = (error as? APIError)?.text }
        }
    }
}
