import AppKit
import Combine

struct ShelfItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let name: String
    let icon: NSImage
    let isManagedCacheFile: Bool

    static func == (lhs: ShelfItem, rhs: ShelfItem) -> Bool {
        lhs.id == rhs.id && lhs.url == rhs.url
    }
}

final class ShelfManager: ObservableObject {
    static let shared = ShelfManager()

    @Published private(set) var items: [ShelfItem] = []

    private lazy var dropCacheDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("AirNotch/DroppedItems", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {
        purgeOrphanedCacheDirectory()
    }

    @discardableResult
    func addFiles(_ urls: [URL]) -> Int {
        pruneMissingFiles()
        var added = 0
        let cachePrefix = dropCacheDir.standardizedFileURL.path
        for rawURL in urls {
            let url = rawURL.standardizedFileURL
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { continue }
            if items.contains(where: { $0.url.standardizedFileURL == url }) {
                continue
            }
            let thumb = makeThumbnail(for: url)
            let isManaged = url.path.hasPrefix(cachePrefix)
            let item = ShelfItem(
                id: UUID(),
                url: url,
                name: url.lastPathComponent,
                icon: thumb,
                isManagedCacheFile: isManaged
            )
            items.insert(item, at: 0)
            added += 1
        }
        return added
    }

    @discardableResult
    func addPasteboard(_ pb: NSPasteboard) -> Bool {
        // 1. Native file URLs from Finder / Desktop / Apps
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return addFiles(urls) > 0
        }

        // 2. Dropped raw image data (e.g. dragged directly from Chrome web page)
        if let imgData = pb.data(forType: .png) ?? pb.data(forType: .tiff),
           let img = NSImage(data: imgData),
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let formatter = DateFormatter()
            formatter.dateFormat = "HHmmss"
            let shortID = UUID().uuidString.prefix(6)
            let filename = "Dropped-\(formatter.string(from: Date()))-\(shortID).png"
            let dest = dropCacheDir.appendingPathComponent(filename)
            if (try? png.write(to: dest)) != nil {
                return addFiles([dest]) > 0
            }
        }

        return false
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        cleanupManagedFileIfNeeded(item)
    }

    func clearAll() {
        let old = items
        items.removeAll()
        for item in old {
            cleanupManagedFileIfNeeded(item)
        }
        purgeOrphanedCacheDirectory()
    }

    /// Evicts any staged files that were deleted, renamed, or moved away in Finder so dead links never linger.
    @discardableResult
    func pruneMissingFiles() -> Int {
        let fm = FileManager.default
        let before = items.count
        if before == 0 { return 0 }
        let valid = items.filter { fm.fileExists(atPath: $0.url.path) }
        if valid.count != before {
            items = valid
        }
        return before - valid.count
    }

    private func cleanupManagedFileIfNeeded(_ item: ShelfItem) {
        guard item.isManagedCacheFile else { return }
        try? FileManager.default.removeItem(at: item.url)
    }

    private func purgeOrphanedCacheDirectory() {
        guard let list = try? FileManager.default.contentsOfDirectory(at: dropCacheDir, includingPropertiesForKeys: nil) else {
            return
        }
        let activePaths = Set(items.filter(\.isManagedCacheFile).map { $0.url.standardizedFileURL.path })
        for url in list where !activePaths.contains(url.standardizedFileURL.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func revealInFinder(_ item: ShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func airDropFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let service = NSSharingService(named: .sendViaAirDrop) {
            service.perform(withItems: urls)
        }
    }

    func airDropAll() {
        airDropFiles(items.map(\.url))
    }

    private func makeThumbnail(for url: URL) -> NSImage {
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(ext),
           let img = NSImage(contentsOf: url) {
            let target = NSSize(width: 64, height: 64)
            let small = NSImage(size: target)
            small.lockFocus()
            img.draw(in: NSRect(origin: .zero, size: target),
                     from: .zero,
                     operation: .copy,
                     fraction: 1.0)
            small.unlockFocus()
            return small
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 48, height: 48)
        return icon
    }
}
