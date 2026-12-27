import AsterleoCore
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
#endif

/// Files of the task, those that are still on their way, and the ways to add some
struct FilesSection: View {
    let task: TaskItem
    @Environment(AppModel.self) private var model

    var body: some View {
        let waiting = model.db.uploads(of: task.id), adds = model.db.allowsFiles
        if !task.files.isEmpty || !waiting.isEmpty || adds {
            Section {
                ForEach(task.files) { f in
                    FileRow(file: f, about: percent(f).map { tr("Loading: {0}%", $0) } ?? sizeLabel(f.size)) { model.open(f) } remove: { model.edit { $0.removeFile(f.id, from: task.id) } }
                }
                ForEach(waiting, id: \.file.id) { u in
                    let about = u.problem.map { "\($0.short). \(tr("Try again"))" } ?? percent(u.file).map { tr("Sending: {0}%", $0) } ?? tr("Waiting to be sent")
                    FileRow(file: u.file, about: about, isLate: u.problem != nil, asks: false) {
                        if u.problem != nil { model.edit { $0.retryFile(u.file.id) } }
                    } remove: { model.edit { $0.removeFile(u.file.id, from: task.id) } }
                }
                if adds { AddFile(task: task.id) }
            }
        }
    }

    private func percent(_ f: Attachment) -> Int? { model.progress[f.id].map { Int(($0 * 100).rounded()) } }
}

private struct FileRow: View {
    let file: Attachment
    let about: String
    var isLate = false
    /// Removing one that is only on its way is nothing to be sorry for.
    var asks = true
    let open: () -> Void
    let remove: () -> Void
    @Environment(AppModel.self) private var model
    @State private var deleting = false

    private var kind: String {
        let kind = (file.name as NSString).pathExtension
        return (1...4).contains(kind.count) && kind.allSatisfy { $0.isLetter || $0.isNumber } ? kind.uppercased() : ""
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Group {
                        if kind.isEmpty { Image(systemName: "doc") } else { Text(kind).font(.system(size: 10, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7) }
                    }
                    .foregroundStyle(.tint)
                    .frame(width: 34, height: 34)
                    .background(.tint.opacity(0.14), in: .rect(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name).lineLimit(1).truncationMode(.middle)
                        Text(about).font(.footnote).foregroundStyle(isLate ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        if let part = model.progress[file.id] { ProgressView(value: part).accessibilityHidden(true) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("file")
            Button { if asks { deleting = true } else { remove() } } label: {
                Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).frame(width: DoneButton.room, height: DoneButton.room).contentShape(.rect)
            }
            .accessibilityLabel("\(tr("Delete file")): \(file.name)")
            .help(tr("Delete file"))
        }
        .buttonStyle(.plain)
        .alert(tr("Delete file?"), isPresented: $deleting) {
            Button(tr("Delete"), role: .destructive) { withAnimation { remove() } }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("“{0}” will be deleted permanently.", file.name)) }
    }
}

private struct AddFile: View {
    let task: String
    @Environment(AppModel.self) private var model
    @State private var choosing = false
    #if os(iOS)
    @State private var picking = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var shooting = false
    #endif

    var body: some View {
        button
            .accessibilityIdentifier("add-file")
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let files) = result { model.addFiles(files, to: task) }
            }
    }

    #if os(iOS)
    private var button: some View {
        Menu {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button(tr("Take a photo"), systemImage: "camera") { shooting = true }
            }
            Button(tr("Choose photos"), systemImage: "photo.on.rectangle") { picking = true }
            Button(tr("Choose files"), systemImage: "folder") { choosing = true }
        } label: {
            Label(tr("Add file"), systemImage: "paperclip").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        // Other systems cannot open the photos of an iPhone as they are.
        .photosPicker(isPresented: $picking, selection: $picked, matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
        .onChange(of: picked) {
            let items = picked
            picked = []
            guard !items.isEmpty else { return }
            Task {
                var files: [URL] = []
                for item in items { if let copy = try? await item.loadTransferable(type: PickedFile.self) { files.append(copy.url) } }
                model.addFiles(files, to: task, deletes: true)
            }
        }
        .fullScreenCover(isPresented: $shooting) {
            CameraView { photo in
                shooting = false
                guard let photo else { return }
                let name = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).jpg")
                if (try? photo.write(to: url)) != nil { model.addFiles([url], to: task, deletes: true) }
            }
            .ignoresSafeArea()
        }
    }
    #else
    private var button: some View { Button { choosing = true } label: { Label(tr("Add file"), systemImage: "paperclip") }.buttonStyle(.borderless) }
    #endif
}

#if os(iOS)
/// A photo or a video from the library, as a copy that belongs to the app
private struct PickedFile: Transferable {
    let url: URL

    private static func copy(_ received: ReceivedTransferredFile) throws -> PickedFile {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(received.file.lastPathComponent)
        try FileManager.default.copyItem(at: received.file, to: url)
        return PickedFile(url: url)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
    }
}

/// The camera of iOS. It gives a photo as a JPEG, or nothing.
private struct CameraView: UIViewControllerRepresentable {
    let done: (Data?) -> Void

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (Data?) -> Void
        init(done: @escaping (Data?) -> Void) { self.done = done }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.88))
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }
    func updateUIViewController(_ camera: UIImagePickerController, context: Context) {}
}
#endif

/// Says what has not worked with a file.
struct SaidAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.alert(model.said ?? "", isPresented: Binding { model.said != nil } set: { if !$0 { model.said = nil } }) { Button("OK") {} }
    }
}

// MARK: Words

func sizeLabel(_ bytes: Int64) -> String {
    let (number, isMB) = sizeText(bytes), own = appLanguage == "en" ? number : number.replacingOccurrences(of: ".", with: ",")
    return isMB ? tr("{0} MB", own) : tr("{0} KB", own)
}

extension Room {
    var label: String { tr("{0} of {1} are taken", sizeLabel(used), sizeLabel(limit)) }
}

extension NoRoom {
    /// Why the file [name] cannot be added to a task
    func text(_ name: String, _ room: Room) -> String {
        switch self {
        case .large: tr("“{0}” is too large. A file can take up to {1}.", name, sizeLabel(room.file))
        case .task: tr("The files of one task can take up to {0} together.", sizeLabel(room.task))
        case .full: tr("There is no more room for files: {0} of {1} are taken. Delete files you no longer need.", sizeLabel(room.used), sizeLabel(room.limit))
        case .unreadable: tr("“{0}” cannot be read.", name)
        }
    }

    /// The same in short, for a file that is on its way
    var short: String {
        switch self {
        case .large: tr("The file is too large")
        case .task, .full: tr("No room for this file")
        case .unreadable: tr("The file cannot be read")
        }
    }
}

extension APIError {
    var fileText: String { self == .server(404) ? tr("The file is not on the server any more") : text }
}
