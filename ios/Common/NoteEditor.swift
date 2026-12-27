import AsterleoCore
import SwiftUI
#if os(iOS)
import UIKit
private typealias SystemFont = UIFont
private typealias SystemColor = UIColor
#else
import AppKit
private typealias SystemFont = NSFont
private typealias SystemColor = NSColor
#endif

// MARK: Reading

/// The note as it is read, with links that can be opened
struct NoteText: View {
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(readNote(note).enumerated()), id: \.offset) { _, line in
                let heading = line.kind == .heading || line.kind == .subheading
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if line.kind == .bullet { Text("•").frame(width: 18, alignment: .leading) }
                    if line.kind == .number { Text("\(line.number).").monospacedDigit().padding(.trailing, 6) }
                    Text(shown(line))
                        .font(line.kind == .heading ? .title2.bold() : line.kind == .subheading ? .title3.weight(.semibold) : .body)
                        .accessibilityAddTraits(heading ? .isHeader : [])
                }
                .padding(.leading, CGFloat(line.level) * 18)
                .padding(.top, heading ? 4 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shown(_ line: NoteLine) -> AttributedString {
        line.spans.reduce(into: AttributedString()) { out, s in
            var part = AttributedString(s.text)
            var intent: InlinePresentationIntent = []
            if s.style.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if s.style.contains(.italic) { intent.insert(.emphasized) }
            if !intent.isEmpty { part.inlinePresentationIntent = intent }
            if s.style.contains(.underline) || !s.link.isEmpty { part.underlineStyle = .single }
            if let url = URL(string: s.link), !s.link.isEmpty { part.link = url }
            out += part
        }
    }
}

// MARK: Writing

/// A note while it is edited. Edits are saved as they are made.
@MainActor @Observable
final class NoteEditing {
    private(set) var draft: NoteDraft
    /// How the next letters will look, if a button has been pressed while nothing was chosen
    private(set) var typing: NoteStyle?
    /// The field has the keyboard.
    fileprivate(set) var isActive = false
    /// The user enters the address of a link.
    var linking = false
    /// The note from which the draft has been made
    @ObservationIgnored private var start: String
    @ObservationIgnored private let save: (String, String) -> Void
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored fileprivate weak var field: NoteTextView?

    init(_ note: String, save: @escaping (String, String) -> Void) { (draft, start, self.save) = (NoteDraft(note), note, save) }

    /// How what is typed now will look
    var style: NoteStyle { typing ?? draft.style }

    fileprivate func type(_ text: String, _ range: NSRange) {
        guard text != draft.text else { return move(range) }
        draft.type(text, from: range.location, to: range.location + range.length, typing: typing)
        later()
    }

    fileprivate func move(_ range: NSRange) {
        guard range.location != draft.from || range.location + range.length != draft.to else { return }
        (draft.from, draft.to) = (range.location, range.location + range.length)
        typing = nil
    }

    func change(_ body: (inout NoteDraft) -> Void) {
        body(&draft)
        typing = nil
        later()
        show()
    }

    func toggle(_ style: NoteStyle) {
        if draft.from < draft.to { return change { $0.toggle(style) } }
        typing = self.style.symmetricDifference(style)
        show()
    }

    /// The field shows the draft at once: SwiftUI would do it a little later, and the cursor would jump.
    fileprivate func show() { field?.show(draft, typing: style) }

    private func later() {
        pause?.cancel()
        pause = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { commit() }
        }
    }

    func commit() {
        pause?.cancel()
        let new = draft.note(start), old = start
        guard new != old else { return }
        start = new
        save(new, old)
    }

    /// The note has changed, here or on another device. What has been typed since then is saved first, and then both are together.
    func follow(_ note: String) {
        guard note != start, draft.note(start) == start else { return }
        draft.follow(note)
        start = note
        show()
    }
}

private func attributes(_ ink: Ink) -> [NSAttributedString.Key: Any] {
    #if os(iOS)
    let base = UIFont.preferredFont(forTextStyle: ink.kind == .heading ? .title2 : ink.kind == .subheading ? .title3 : .body), text = UIColor.label, link = UIColor(Color.brand)
    var traits = base.fontDescriptor.symbolicTraits
    if ink.style.contains(.bold) || ink.kind != .text { traits.insert(.traitBold) }
    if ink.style.contains(.italic) { traits.insert(.traitItalic) }
    let font = base.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: 0) } ?? base
    #else
    let base = NSFont.preferredFont(forTextStyle: ink.kind == .heading ? .title2 : ink.kind == .subheading ? .title3 : .body), text = NSColor.labelColor, link = NSColor(Color.brand)
    var traits = base.fontDescriptor.symbolicTraits
    if ink.style.contains(.bold) || ink.kind != .text { traits.insert(.bold) }
    if ink.style.contains(.italic) { traits.insert(.italic) }
    let font = NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: 0) ?? base
    #endif
    var out: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink.link.isEmpty ? text : link]
    if ink.style.contains(.underline) || !ink.link.isEmpty { out[.underlineStyle] = NSUnderlineStyle.single.rawValue }
    return out
}

extension NoteDraft {
    /// The text with its formatting. No sign is added, so every place in it stays the same.
    fileprivate func paint(_ storage: NSTextStorage) {
        let text = text
        storage.beginEditing()
        if storage.string != text { storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text) }
        for s in stretches { storage.setAttributes(attributes(s.ink), range: NSRange(s.range)) }
        for a in addresses(text) { storage.addAttributes([.foregroundColor: attributes(Ink(link: "x"))[.foregroundColor]!, .underlineStyle: NSUnderlineStyle.single.rawValue], range: NSRange(a)) }
        // The second line of an item stands under the first one, not under the bullet.
        for item in items {
            let style = NSMutableParagraphStyle(), prefix = (text as NSString).substring(with: NSRange(location: item.line.lowerBound, length: item.prefix))
            style.headIndent = (prefix as NSString).size(withAttributes: attributes(Ink())).width
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(item.line))
        }
        storage.endEditing()
    }
}

#if os(iOS)
/// The field of the system, which shows the formatting while the user types
final class NoteTextView: UITextView, UITextViewDelegate {
    fileprivate var editing: NoteEditing?
    private var shown: NoteDraft?
    private var busy = false

    fileprivate func show(_ draft: NoteDraft, typing: NoteStyle) {
        guard markedTextRange == nil else { return }
        busy = true
        defer { busy = false }
        if shown != draft || text != draft.text {
            // The system could not undo what it has not seen.
            if text != draft.text { undoManager?.removeAllActions() }
            draft.paint(textStorage)
            shown = draft
        }
        let range = NSRange(draft.from..<draft.to)
        if selectedRange != range { selectedRange = range }
        typingAttributes = attributes(Ink(typing, kind: draft.kind))
    }

    func textViewDidChange(_ view: UITextView) {
        guard !busy, let editing else { return }
        editing.type(text, selectedRange)
        editing.show()
    }

    func textViewDidChangeSelection(_ view: UITextView) {
        // While something is typed, the selection changes before the text is known.
        guard !busy, let editing, text == editing.draft.text else { return }
        editing.move(selectedRange)
    }

    func textViewDidBeginEditing(_ view: UITextView) { editing?.isActive = true }
    func textViewDidEndEditing(_ view: UITextView) {
        editing?.isActive = false
        editing?.commit()
    }

    override var keyCommands: [UIKeyCommand]? {
        [("b", #selector(bold)), ("i", #selector(italic)), ("u", #selector(underline)), ("k", #selector(link))].map { key, action in
            let command = UIKeyCommand(input: key, modifierFlags: .command, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }
    @objc private func bold() { editing?.toggle(.bold) }
    @objc private func italic() { editing?.toggle(.italic) }
    @objc private func underline() { editing?.toggle(.underline) }
    @objc private func link() { editing?.linking = true }
}

struct NoteField: UIViewRepresentable {
    let editing: NoteEditing
    /// Read here so that the field follows it
    let draft: NoteDraft

    func makeUIView(context: Context) -> NoteTextView {
        let view = NoteTextView(usingTextLayoutManager: true)
        view.delegate = view
        view.editing = editing
        editing.field = view
        view.backgroundColor = .clear
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        view.keyboardDismissMode = .interactive
        view.accessibilityIdentifier = "note"
        view.accessibilityLabel = tr("Note")
        view.show(draft, typing: editing.style)
        DispatchQueue.main.async { view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ view: NoteTextView, context: Context) { view.show(draft, typing: editing.style) }
}
#else
final class NoteTextView: NSTextView, NSTextViewDelegate {
    fileprivate var editing: NoteEditing?
    private var shown: NoteDraft?
    private var busy = false

    fileprivate func show(_ draft: NoteDraft, typing: NoteStyle) {
        guard !hasMarkedText(), let textStorage else { return }
        busy = true
        defer { busy = false }
        if shown != draft || string != draft.text {
            // The system could not undo what it has not seen.
            if string != draft.text { undoManager?.removeAllActions(withTarget: textStorage) }
            draft.paint(textStorage)
            shown = draft
            invalidateIntrinsicContentSize()
        }
        let range = NSRange(draft.from..<draft.to)
        if selectedRange() != range { setSelectedRange(range) }
        typingAttributes = attributes(Ink(typing, kind: draft.kind))
    }

    func textDidChange(_ notification: Notification) {
        guard !busy, let editing else { return }
        editing.type(string, selectedRange())
        editing.show()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !busy, let editing, string == editing.draft.text else { return }
        editing.move(selectedRange())
    }

    override func becomeFirstResponder() -> Bool {
        let done = super.becomeFirstResponder()
        if done { editing?.isActive = true }
        return done
    }

    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        if done {
            editing?.isActive = false
            editing?.commit()
        }
        return done
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let editing else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "b": editing.toggle(.bold)
        case "i": editing.toggle(.italic)
        case "u": editing.toggle(.underline)
        case "k": editing.linking = true
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// A click with ⌘ opens a link, as in other programs where links can be edited.
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), let editing {
            var draft = editing.draft
            let at = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
            (draft.from, draft.to) = (at, at)
            if let url = URL(string: safeAddress(draft.link.hasPrefix("www.") ? "https://" + draft.link : draft.link)) { NSWorkspace.shared.open(url); return }
        }
        super.mouseDown(with: event)
    }
}

struct NoteField: NSViewRepresentable {
    let editing: NoteEditing
    let draft: NoteDraft

    func makeNSView(context: Context) -> NoteTextView {
        // It is as high as its text, so it needs no field that scrolls.
        let view = NoteTextView(usingTextLayoutManager: false)
        view.delegate = view
        view.editing = editing
        editing.field = view
        view.isRichText = false
        view.drawsBackground = false
        view.allowsUndo = true
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isVerticallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityIdentifier("task-note")
        view.setAccessibilityLabel(tr("Note"))
        view.show(draft, typing: editing.style)
        return view
    }

    func updateNSView(_ view: NoteTextView, context: Context) { view.show(draft, typing: editing.style) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NoteTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let layout = view.layoutManager, let container = view.textContainer else { return nil }
        // SwiftUI asks about widths that the field does not get in the end.
        defer { if view.bounds.width > 0 { container.size.width = view.bounds.width } }
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: max(88, ceil(layout.usedRect(for: container).height + layout.extraLineFragmentRect.height) + 4))
    }
}
#endif

/// The buttons for the formatting
struct NoteTools: View {
    @Bindable var editing: NoteEditing
    @State private var address = ""

    var body: some View {
        let draft = editing.draft, style = editing.style
        HStack(spacing: 2) {
            Menu {
                ForEach([(LineKind.heading, tr("Heading")), (.subheading, tr("Subheading")), (.text, tr("Body text"))], id: \.1) { kind, name in
                    Button { editing.change { $0.become(kind) } } label: { if draft.kind == kind { Label(name, systemImage: "checkmark") } else { Text(name) } }
                }
            } label: { sign("textformat.size", draft.kind != .text) }
                #if os(macOS)
                .menuStyle(.button).menuIndicator(.hidden)
                #endif
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Text style"))
                .help(tr("Text style"))
            tool("bold", tr("Bold"), style.contains(.bold)) { editing.toggle(.bold) }
            tool("italic", tr("Italic"), style.contains(.italic)) { editing.toggle(.italic) }
            tool("underline", tr("Underline"), style.contains(.underline)) { editing.toggle(.underline) }
            tool("list.bullet", tr("Bulleted list"), draft.list == .bullet) { editing.change { $0.toggleList(.bullet) } }
            tool("list.number", tr("Numbered list"), draft.list == .number) { editing.change { $0.toggleList(.number) } }
            tool("link", tr("Link"), !draft.link.isEmpty) { editing.linking = true }
        }
        .onChange(of: editing.linking) { if editing.linking { address = draft.link.isEmpty ? "https://" : draft.link } }
        .alert(tr("Address of the link"), isPresented: $editing.linking) {
            TextField(tr("Address of the link"), text: $address).plainText(address: true)
            Button(tr("Save")) { save() }
            Button(tr("Cancel"), role: .cancel) { back() }
        }
    }

    private func save() {
        let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = safeAddress(typed.range(of: "^[a-zA-Z]+:", options: .regularExpression) == nil ? "https://" + typed : typed)
        if typed.isEmpty || !safe.isEmpty { editing.change { $0.link(typed.isEmpty ? "" : safe) } }
        back()
    }

    private func back() {
        #if os(iOS)
        DispatchQueue.main.async { editing.field?.becomeFirstResponder() }
        #else
        DispatchQueue.main.async { if let field = editing.field { field.window?.makeFirstResponder(field) } }
        #endif
    }

    private func tool(_ icon: String, _ name: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { sign(icon, on) }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityAddTraits(on ? .isSelected : [])
            .help(name)
    }

    private func sign(_ icon: String, _ on: Bool) -> some View {
        Image(systemName: icon)
            #if os(iOS)
            .font(.system(size: 18, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            #else
            .frame(width: 24, height: 22)
            #endif
            .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .background(on ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
    }
}
