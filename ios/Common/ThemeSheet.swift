import ImageIO
import PhotosUI
import AsterleoCore
import SwiftUI
import UniformTypeIdentifiers

/// Choice of a theme. The list above the sheet changes at once.
struct ThemeSheet: View {
    let view: ViewRef
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?

    var body: some View {
        let key = model.db.theme(of: view).flatMap { ListTheme.byID[$0]?.id } ?? ""
        let current = model.db.listTheme(view), hasPhoto = current.photo != nil
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 4), spacing: 10) {
                        ForEach(ListTheme.all.filter(\.picture)) { t in
                            Button { set(t.id) } label: { tile(t.title, selected: !hasPhoto && t.id == key) { ThemeSample(theme: t) } }
                        }
                        PhotosPicker(selection: $photo, matching: .images) {
                            tile(tr("Your photo"), selected: hasPhoto) {
                                if hasPhoto { ThemeSample(theme: current) } else { symbol("photo") }
                            }
                        }
                        Button { set(nil) } label: { tile(tr("No picture"), selected: !hasPhoto && key.isEmpty) { symbol("circle.slash") } }
                    }
                    swatches(.color, hasPhoto ? "" : key)
                    swatches(.light, hasPhoto ? "" : key)
                    if hasPhoto { Text(tr("The photo stays on this device. Other devices show the theme chosen before it.")).font(.footnote).foregroundStyle(.secondary) }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 18)
                .padding(.bottom, 20)
            }
            .sheetTitle(tr("Theme"), width: 420, height: 500)
            #if os(iOS)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            #endif
        }
        .presentationDetents([.height(500), .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .height(500)))
        .task(id: photo) { await use(photo) }
    }

    private func symbol(_ name: String) -> some View {
        Rectangle().fill(.quaternary).overlay { Image(systemName: name).font(.title2).foregroundStyle(.secondary) }
    }

    private func tile(_ name: String, selected: Bool, @ViewBuilder picture: () -> some View) -> some View {
        VStack(spacing: 4) {
            picture()
                .frame(height: 58)
                .clipShape(.rect(cornerRadius: 14))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 16).inset(by: -3).stroke(.tint, lineWidth: 2.5)
                        Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.white).frame(width: 28, height: 28).background(.tint, in: .circle)
                    }
                }
            Text(name).font(.caption).fontWeight(selected ? .semibold : .regular).lineLimit(1).minimumScaleFactor(0.8)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func swatches(_ kind: ListTheme.Kind, _ key: String) -> some View {
        HStack(spacing: 0) {
            ForEach(ListTheme.all.filter { $0.kind == kind }) { t in
                let selected = t.id == key
                Button { set(t.id) } label: {
                    Circle().fill(Color(hex: t.light ?? t.tint))
                        .overlay { Circle().strokeBorder(.black.opacity(0.18), lineWidth: 0.5) }
                        .overlay { if selected { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(t.light == nil ? .white : Color(hex: t.tint)) } }
                        .padding(3)
                        .overlay { if selected { Circle().strokeBorder(.tint, lineWidth: 2) } }
                        .frame(maxWidth: 42)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel(t.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func set(_ key: String?) {
        withAnimation {
            model.edit { db in
                if let old = db.settings[Database.photoKey(view)]?.string {
                    try? FileManager.default.removeItem(at: Shared.directory.appendingPathComponent(old))
                    db.set(Database.photoKey(view), nil)
                }
                if db.theme(of: view) != key { db.setTheme(of: view, key) }
            }
        }
    }

    private func use(_ item: PhotosPickerItem?) async {
        guard let data = try? await item?.loadTransferable(type: Data.self), let small = Self.shrink(data) else { return }
        let file = "photo-\(UUID().uuidString).jpg"
        guard (try? small.write(to: Shared.directory.appendingPathComponent(file))) != nil else { return }
        withAnimation {
            model.edit { db in
                if let old = db.settings[Database.photoKey(view)]?.string {
                    try? FileManager.default.removeItem(at: Shared.directory.appendingPathComponent(old))
                }
                db.set(Database.photoKey(view), .string(file))
            }
        }
    }

    /// A copy of the photo that is large enough for the screen, without its location and other details.
    private static func shrink(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2000,
              ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}
