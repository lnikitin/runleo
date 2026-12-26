import CoreImage.CIFilterBuiltins
import LocalAuthentication
import AsterleoCore
import SwiftUI
#if os(iOS)
import VisionKit
#endif

/// The user has put off writing down the recovery code; a notice reminds of it.
let codeLater = "code_later"

/// Asks for Face ID or the passcode before the code is shown. An iPhone without a passcode goes on at once.
func isOwner() async -> Bool {
    let context = LAContext()
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return true }
    return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: tr("Confirm that it is you"))) ?? false
}

/// Shows the recovery code of the account.
struct CodeScreen: View {
    let keys: Keys
    /// Right after this iPhone has made the key.
    var first = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                if first {
                    Section { Text(tr("Your tasks are encrypted on this device before they are sent. Nobody else can read them, not even the server.")) }
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                }
                Section {
                    VStack(spacing: 16) {
                        QRCode(text: keys.qrText)
                        Text(lines).font(.system(.title3, design: .monospaced, weight: .semibold)).multilineTextAlignment(.center)
                            .accessibilityLabel(keys.recoveryCode).accessibilityIdentifier("code")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    Button(copied ? tr("Copied") : tr("Copy"), systemImage: copied ? "checkmark" : "doc.on.doc") {
                        copySecret(keys.recoveryCode)
                        copied = true
                    }
                    ShareLink(item: "Asterleo (\(model.db.username)): \(keys.recoveryCode)") { Label(tr("Save to…"), systemImage: "square.and.arrow.up") }
                } footer: { Text(tr("Do not show this code to anyone: it opens all your tasks.")) }
                Section {
                    Text(tr("If you lose all your devices, only this code brings your tasks back. Keep it in a password manager or on paper."))
                    Text(tr("To connect a new device, sign in on it and scan this QR code or type the code."))
                } footer: { Text(tr("Your other Apple devices get the key through iCloud Keychain.")) }
            }
            .sheetTitle(first ? tr("Save your recovery code") : tr("Recovery code"), height: 640)
            .toolbar { if !first { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } } }
            .safeAreaInset(edge: .bottom) {
                if model.db.settings[Syncer.codeSaved] == false {
                    VStack(spacing: 8) {
                        Button {
                            model.edit { $0.set(Syncer.codeSaved, true) }
                            dismiss()
                        } label: { Text(tr("I have saved the code")).frame(maxWidth: .infinity) }
                            .buttonStyle(.glassProminent).accessibilityIdentifier("code-saved")
                        if first { Button { model.edit { $0.set(codeLater, true) } } label: { Text(tr("Later")).frame(maxWidth: .infinity) }.buttonStyle(.glass) }
                    }
                    .controlSize(.large)
                    .padding(.horizontal, 20)
                    #if os(macOS)
                    .padding(.vertical, 16)
                    #endif
                }
            }
        }
    }

    private var lines: String {
        let parts = keys.recoveryCode.split(separator: "-")
        return parts.prefix(4).joined(separator: " ") + "\n" + parts.dropFirst(4).joined(separator: " ")
    }

}

/// White also in the dark mode, or cameras cannot read it.
struct QRCode: View {
    let text: String

    var body: some View {
        if let picture { Image(decorative: picture, scale: 1).interpolation(.none).resizable().scaledToFit().frame(width: 176).padding(14).background(.white, in: .rect(cornerRadius: 16)) }
    }

    private var picture: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}

/// A new device needs the key of the account.
struct EnterCodeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false
    @State private var scanning = false
    @State private var startingOver = false

    var body: some View {
        NavigationStack {
            Form {
                Section { Text(tr("Your tasks are encrypted, and only your devices have the key. On a device where you are already signed in, open Settings → Recovery code.")) }
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                #if os(iOS)
                if DataScannerViewController.isSupported {
                    Section { Button(tr("Scan the QR code"), systemImage: "qrcode.viewfinder") { scanning = true } }
                }
                #endif
                Section {
                    TextField(tr("Recovery code"), text: $code, axis: .vertical)
                        .font(.system(.body, design: .monospaced)).plainText(ascii: true, capitals: true)
                        .accessibilityIdentifier("code-entry")
                        .onChange(of: code) {
                            guard code.contains("\n") else { return }
                            code.removeAll { $0 == "\n" }
                            enter(code)
                        }
                    Button(busy ? tr("Connecting…") : tr("Continue")) { enter(code) }.disabled(code.isEmpty).accessibilityIdentifier("code-continue")
                } footer: { if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("code-error") } }
                Section {
                    Button(tr("I do not have the code")) { startingOver = true }
                    if model.db.defaultList == nil { Button(tr("Sign out"), role: .destructive) { run { await model.signOut() } } }
                }
            }
            .disabled(busy)
            .sheetTitle(tr("Enter the recovery code"), height: 420)
            .toolbar { if model.db.defaultList != nil { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } } }
            .alert(tr("Start over?"), isPresented: $startingOver) {
                Button(tr("Cancel"), role: .cancel) {}
                Button(tr("Delete and start over"), role: .destructive) {
                    run {
                        try await model.replaceKey()
                        dismiss()
                    }
                }
            } message: {
                Text(tr("Without the code nobody can read the tasks on the server. They will be deleted, and you will get a new code. Tasks that are still on your other devices will come back when you enter the new code there."))
            }
            #if os(iOS)
            .sheet(isPresented: $scanning) {
                Scanner { text in
                    guard Keys(code: text) != nil else { return }
                    scanning = false
                    enter(text)
                }
                .ignoresSafeArea()
                .overlay(alignment: .bottom) {
                    Text(tr("Point the camera at the QR code on your other device")).font(.headline).multilineTextAlignment(.center).padding(20).glassEffect().padding(24)
                }
            }
            #endif
        }
    }

    private func enter(_ text: String) {
        guard let keys = Keys(code: text) else {
            error = tr("There is a mistake in the code. Check the characters.")
            return
        }
        run { if try await model.unlock(keys) { dismiss() } else { error = tr("This is the code of another account") } }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await action() } catch { self.error = (error as? APIError ?? .offline).text }
        }
    }
}

#if os(iOS)
/// The picture of the camera; [found] gets the text of every QR code in it.
private struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) { if !scanner.isScanning { try? scanner.startScanning() } }
    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd new: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in new { if let text = code.payloadStringValue { found(text) } }
        }
    }
}
#endif
