import Foundation
import TVServices
import os

final class ContentProvider: TVTopShelfContentProvider {
    private let logger = Logger(subsystem: "com.dalgleishgx.miru.public.TopShelf", category: "TopShelf")

    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        let shared = TopShelfStore.isUsingSharedContainer()
        let manifest = TopShelfStore.load()
        let active = TopShelfStore.activeItems(from: manifest)

        logger.info("TopShelf load: shared=\(shared, privacy: .public) mode=\(manifest.mode.rawValue, privacy: .public) manifestItems=\(manifest.items.count) active=\(active.count)")

        guard !active.isEmpty else {
            let note = manifest.mode == .off ? "Mode is None" : "No saved backgrounds found"
            TopShelfStore.saveStatus(TopShelfStatus(
                lastLoadedAt: Date(),
                itemCount: 0,
                mode: manifest.mode,
                usedSharedContainer: shared,
                note: note
            ))
            completionHandler(nil)
            return
        }

        var localCount = 0
        var remoteCount = 0
        let items: [TVTopShelfCarouselItem] = active.compactMap { entry in
            let imageURL: URL
            if let fileURL = TopShelfStore.imageURL(for: entry),
               FileManager.default.fileExists(atPath: fileURL.path) {
                imageURL = fileURL
                localCount += 1
            } else if let remote = TopShelfStore.trustedSourceURL(from: entry.sourceURL),
                      let remoteURL = URL(string: remote) {
                imageURL = remoteURL
                remoteCount += 1
            } else {
                return nil
            }

            let item = TVTopShelfCarouselItem(identifier: entry.id)
            item.title = entry.showTitle
            item.contextTitle = entry.providerBadge
            item.setImageURL(imageURL, for: .screenScale1x)
            item.setImageURL(imageURL, for: .screenScale2x)
            if let link = TopShelfStore.deepLinkURL(for: entry) {
                let action = TVTopShelfAction(url: link)
                item.playAction = action
                item.displayAction = action
            }
            return item
        }

        TopShelfStore.saveStatus(TopShelfStatus(
            lastLoadedAt: Date(),
            itemCount: items.count,
            mode: manifest.mode,
            usedSharedContainer: shared,
            note: "Loaded \(items.count) (\(localCount) local, \(remoteCount) remote)"
        ))

        guard !items.isEmpty else {
            completionHandler(nil)
            return
        }
        completionHandler(TVTopShelfCarouselContent(style: .actions, items: items))
    }
}
