import SwiftUI

/// The few places where a phone and a Mac need different words for the same thing.
extension View {
    /// The title of a sheet. On a Mac a sheet has no title bar and does not know its size.
    func sheetTitle(_ title: String, width: CGFloat = 460, height: CGFloat? = nil) -> some View {
        #if os(iOS)
        navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        #else
        formStyle(.grouped)
            .safeAreaInset(edge: .top, spacing: 0) { Text(title).font(.title3.bold()).padding(.top, 20).accessibilityAddTraits(.isHeader) }
            .frame(minWidth: width, idealWidth: width, minHeight: height, idealHeight: height)
        #endif
    }

    /// Text that is not a sentence: addresses, names, passwords, codes.
    func plainText(address: Bool = false, ascii: Bool = false, capitals: Bool = false) -> some View {
        #if os(iOS)
        keyboardType(address ? .URL : ascii ? .asciiCapable : .default).textInputAutocapitalization(capitals ? .characters : .never).autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }
}

@MainActor var deviceName: String {
    #if os(iOS)
    UIDevice.current.name
    #else
    Host.current().localizedName ?? "Mac"
    #endif
}

@MainActor func copy(_ text: String) {
    #if os(iOS)
    UIPasteboard.general.string = text
    #else
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #endif
}

/// The recovery code does not go to other devices and does not stay in the clipboard.
@MainActor func copySecret(_ text: String) {
    #if os(iOS)
    UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 300)])
    #else
    let board = NSPasteboard.general
    board.prepareForNewContents(with: .currentHostOnly)
    board.setString(text, forType: .string)
    board.setString("", forType: .init("org.nspasteboard.ConcealedType"))  // clipboard managers skip it
    let change = board.changeCount
    Task {
        try? await Task.sleep(for: .seconds(300))
        if board.changeCount == change { board.clearContents() }
    }
    #endif
}
