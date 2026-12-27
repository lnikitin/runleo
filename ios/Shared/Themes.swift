import ImageIO
import AsterleoCore
import SwiftUI

/// What a list looks like: a solid color, a light shade, a picture or the user's photo.
struct ListTheme: Identifiable, Equatable {
    enum Kind { case color, light, picture }

    let id: String
    let name: String
    /// Color of check marks and stars. It is readable on white.
    let tint: UInt32
    var light: UInt32?
    var picture = false
    var photo: URL?

    var kind: Kind { picture || photo != nil ? .picture : light != nil ? .light : .color }
    var title: String { tr(name) }

    func accent(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(hex: tint).mix(with: .white, by: 0.45) : Color(hex: tint) }

    func background(_ scheme: ColorScheme) -> Color {
        switch kind {
        case .light: scheme == .dark ? .ground : Color(hex: light!)
        default: scheme == .dark ? Color(hex: tint).mix(with: .black, by: 0.62) : Color(hex: tint)
        }
    }

    /// Titles that stand right on the background.
    func foreground(_ scheme: ColorScheme) -> Color {
        kind != .light ? .white : scheme == .dark ? Color(hex: tint).mix(with: .white, by: 0.6) : Color(hex: tint)
    }

    /// The bars above a color or a picture always need light texts.
    func bars(_ scheme: ColorScheme) -> ColorScheme { kind == .light ? scheme : .dark }

    /// Color of the cards with tasks.
    func card(_ scheme: ColorScheme) -> Color {
        let base = Color.plate
        return kind == .picture ? base.opacity(scheme == .dark ? 0.86 : 0.92) : base
    }

    /// The photo with a longer edge of at most `side` pixels.
    func photoImage(_ side: Int) -> CGImage? {
        guard let photo else { return nil }
        let key = "\(photo.lastPathComponent) \(side)" as NSString
        if let known = Self.photos.object(forKey: key) { return known }
        guard let source = CGImageSourceCreateWithURL(photo as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side,
              ] as CFDictionary) else { return nil }
        Self.photos.setObject(image, forKey: key)
        return image
    }

    private nonisolated(unsafe) static let photos = NSCache<NSString, CGImage>()

    // Keys and colors are the same as in rust/windows/src/themes.rs.
    static let all: [ListTheme] = [
        .init(id: "philippines", name: "Philippines", tint: 0xB4452F, picture: true),
        .init(id: "uzbekistan", name: "Uzbekistan", tint: 0x0F7280, picture: true),
        .init(id: "russia", name: "Russia", tint: 0x335F99, picture: true),
        .init(id: "mountains", name: "Mountains", tint: 0x2A6A8C, picture: true),
        .init(id: "forest", name: "Forest", tint: 0x26694F, picture: true),
        .init(id: "autumn", name: "Autumn", tint: 0xA9501C, picture: true),
        .init(id: "ocean", name: "Ocean", tint: 0x0D658F, picture: true),
        .init(id: "space", name: "Space", tint: 0x6A3FA3, picture: true),
        .init(id: "desert", name: "Desert", tint: 0xB03A48, picture: true),
        .init(id: "city", name: "Night city", tint: 0x434C9C, picture: true),
        .init(id: "teal", name: "Teal", tint: 0x0F766E),
        .init(id: "blue", name: "Blue", tint: 0x4A6FB5),
        .init(id: "purple", name: "Purple", tint: 0x7A5DA8),
        .init(id: "pink", name: "Pink", tint: 0xB34D78),
        .init(id: "red", name: "Red", tint: 0xB4483C),
        .init(id: "orange", name: "Orange", tint: 0xAF5F21),
        .init(id: "green", name: "Green", tint: 0x3F7D46),
        .init(id: "grey", name: "Grey", tint: 0x5B6673),
        .init(id: "light_teal", name: "Light teal", tint: 0x0B5F58, light: 0xD3EDE9),
        .init(id: "light_blue", name: "Light blue", tint: 0x35568F, light: 0xDCE7F8),
        .init(id: "light_purple", name: "Light purple", tint: 0x61458D, light: 0xE9E0F6),
        .init(id: "light_pink", name: "Light pink", tint: 0x93355E, light: 0xF9DFE9),
        .init(id: "light_red", name: "Light red", tint: 0x96352A, light: 0xFADFDA),
        .init(id: "light_orange", name: "Light orange", tint: 0x874512, light: 0xFBE5D0),
        .init(id: "light_green", name: "Light green", tint: 0x2D6334, light: 0xDDF0DD),
        .init(id: "light_grey", name: "Light grey", tint: 0x46505B, light: 0xE4E8EC),
    ]

    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static let teal = byID["teal"]!

    static func standard(for view: ViewRef) -> ListTheme {
        let tint: UInt32 = switch view {
        case .myDay: 0x3E6A8A
        case .important: 0xB34D78
        case .assigned: 0x3F7D46
        case .all: 0xAF5F21
        case .completed: 0x5B6673
        case .planned, .list: 0x0F766E
        }
        return ListTheme(id: "", name: "Default", tint: tint)
    }
}

extension Database {
    /// Setting that holds the name of the user's photo. The photo stays on this device.
    static func photoKey(_ view: ViewRef) -> String { "photo_\(view.listID ?? view.kind)" }

    func listTheme(_ view: ViewRef) -> ListTheme {
        // A theme from a newer version of the app looks like the default one here.
        var t = theme(of: view).flatMap { ListTheme.byID[$0] } ?? .standard(for: view)
        if let file = settings[Self.photoKey(view)]?.string {
            let url = Shared.directory.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) { t.photo = url }
        }
        return t
    }
}

extension Color {
    static let brand = Color("AccentColor")
    #if os(iOS)
    /// Behind cards, the cards themselves, fields and thin lines
    static let ground = Color(.systemGroupedBackground), plate = Color(.secondarySystemGroupedBackground), field = Color(.systemBackground), line = Color(.separator)
    #else
    static let ground = Color(.windowBackgroundColor), plate = Color(.controlBackgroundColor), field = Color(.textBackgroundColor), line = Color(.separatorColor)
    #endif

    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

struct TintStyle: ShapeStyle {
    let theme: ListTheme
    func resolve(in environment: EnvironmentValues) -> Color { theme.accent(environment.colorScheme) }
}
