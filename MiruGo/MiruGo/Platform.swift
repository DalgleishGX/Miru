import SwiftUI
import UIKit

typealias PlatformImage = UIImage

extension Image {
    init(platformImage: PlatformImage) {
        self.init(uiImage: platformImage)
    }
}

enum Layout {
    static let tv = false
    static let controls: ControlSize = .regular
    static let sheetTitle: Font = .title2.bold()
    static let sheetHeading: Font = .headline
    static let inset: CGFloat = 16
    static let gutter: CGFloat = 12
    static let posterColumns = [GridItem(.adaptive(minimum: 112, maximum: 158), spacing: 12)]
    static let wideColumns = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 14)]
}

extension View {
    func miruActions() -> some View {
        self.buttonStyle(.bordered).tint(Color.primary)
    }

    func primaryAction() -> some View {
        self.buttonStyle(.borderedProminent).tint(Color.primary).foregroundStyle(Color(uiColor: .systemBackground))
    }

    func miruSheetFrame() -> some View {
        self.padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    func miruFocusSection() -> some View {
        self
    }
}

struct DoneButton: View {
    let action: () -> Void
    var body: some View {
        Button("Done", action: action)
            .fontWeight(.semibold)
            .tint(Color.primary)
    }
}

struct FavouriteButton: View {
    let item: Plex.Item
    var aniListID: Int? = nil
    @Environment(Favourites.self) private var favourites
    var body: some View {
        let saved = favourites.ids.contains(item.id)
        Button {
            favourites.toggle(item.id, aniListID: aniListID)
        } label: {
            Image(systemName: saved ? "heart.fill" : "heart")
                .frame(minHeight: 30)
                .foregroundStyle(.primary)
        }
        .buttonStyle(.bordered)
        .tint(Color.primary)
        .accessibilityLabel(saved ? "Remove from Favorites" : "Add to Favorites")
    }
}

struct Poster: View {
    let plex: Plex
    let item: Plex.Item
    @State private var image: PlatformImage?

    var body: some View {
        Color.primary.opacity(0.08)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .task(id: item.thumb ?? item.id) {
                guard let thumb = item.thumb else { image = nil; return }
                if let cached = plex.cachedPoster(thumb), let loaded = PlatformImage(data: cached) {
                    image = loaded
                    return
                }
                image = nil
                if let data = try? await plex.poster(thumb), !Task.isCancelled {
                    image = PlatformImage(data: data)
                }
            }
    }
}

struct Artwork: View {
    let url: URL?
    @State private var image: PlatformImage?

    var body: some View {
        Color.primary.opacity(0.08)
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .task(id: url) {
                guard let url else { image = nil; return }
                let key = "url:\(url.absoluteString)"
                if let cached = ImageCache.shared.data(for: key), let loaded = PlatformImage(data: cached) {
                    image = loaded
                    return
                }
                image = nil
                if let (data, _) = try? await URLSession.shared.data(from: url), !data.isEmpty, !Task.isCancelled {
                    ImageCache.shared.store(data, for: key)
                    image = PlatformImage(data: data)
                }
            }
    }
}

struct ClearLogoView: View {
    let plex: Plex
    let item: Plex.Item
    var maxHeight: CGFloat = 56
    @State private var logo: PlatformImage?

    var body: some View {
        Group {
            if let logo {
                Image(platformImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: maxHeight, alignment: .leading)
            } else {
                Text(item.title)
                    .font(.title.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .minimumScaleFactor(0.75)
            }
        }
        .task(id: "\(item.id)-\(item.clearLogo ?? "")") {
            let cachedMeta = ImageCache.shared.cachedLogoPath(for: item.id)
            let immediate = item.clearLogo ?? (cachedMeta.found ? cachedMeta.value : nil)
            if let path = immediate, let data = try? await plex.artworkPreview(path, wide: true), !Task.isCancelled {
                logo = PlatformImage(data: data)
                return
            }
            if cachedMeta.found && cachedMeta.value == nil && item.clearLogo == nil {
                logo = nil
                return
            }
            if let detailed = try? await plex.details(item), !Task.isCancelled {
                ImageCache.shared.storeLogoPath(detailed.clearLogo, for: item.id)
                if let path = detailed.clearLogo, let data = try? await plex.artworkPreview(path, wide: true), !Task.isCancelled {
                    logo = PlatformImage(data: data)
                } else {
                    logo = nil
                }
            }
        }
    }
}

struct GoSynopsis: View {
    let text: String
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: text)
                .lineLimit(expanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                .background {
                    Text(verbatim: text)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if expanded || fullHeight > shownHeight + 1 {
                Button(expanded ? "Show less" : "Read more") {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                }
                .font(.subheadline.weight(.semibold))
                .tint(Color.primary)
            }
        }
        .foregroundStyle(.primary.opacity(0.86))
    }
}

extension Color {
    static let miruSurface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.045, alpha: 1) : .white
    })
}
