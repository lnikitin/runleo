import AsterleoCore
import SwiftUI

/// Background of a list: a color or a picture up to the edges of the screen.
struct Backdrop: View {
    let theme: ListTheme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        theme.background(scheme)
            .overlay(alignment: .bottom) {
                if let image = theme.photoImage(2000) {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if theme.picture {
                    Image(theme.id).resizable().scaledToFill()
                }
            }
            .overlay {
                // The title stays readable on any picture; the dark mode dims all of it.
                if theme.kind == .picture {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(scheme == .dark ? 0.6 : theme.photo == nil ? 0.32 : 0.5), location: 0),
                        .init(color: .black.opacity(scheme == .dark ? 0.45 : theme.photo == nil ? 0 : 0.1), location: 0.32),
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// A small picture of the theme.
struct ThemeSample: View {
    let theme: ListTheme
    var icon: String?

    var body: some View {
        Color(hex: theme.light ?? theme.tint)
            .overlay {
                if let image = theme.photoImage(500) {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if theme.picture {
                    Image("\(theme.id)_small").resizable().scaledToFill()
                } else if let icon {
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(theme.light == nil ? .white : Color(hex: theme.tint))
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}
