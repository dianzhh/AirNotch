import AppKit
import Combine
import Darwin

struct DownloadedFileInfo: Equatable {
    let url: URL
    let name: String
    let formattedSize: String
    let icon: NSImage

    static func == (lhs: DownloadedFileInfo, rhs: DownloadedFileInfo) -> Bool {
        lhs.url == rhs.url && lhs.formattedSize == rhs.formattedSize
    }
}

/// Zero-polling kernel kqueue watcher on ~/Downloads.
/// Sleeps at 0.0% CPU until the OS kernel notifies directory writes/renames, ignores incomplete browser temp files,
/// and surfaces newly finished downloads directly in the notch for instant drag-out or staging!
final class DownloadsMonitor: ObservableObject {
    static let shared = DownloadsMonitor()

    @Published private(set) var latestDownload: DownloadedFileInfo?

    var onNewDownloadCompleted: ((DownloadedFileInfo) -> Void)?

    private let monitorQueue = DispatchQueue(label: "com.dianzh.airnotch.downloads")
    private var dirFD: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var knownFilenames = Set<String>()
    private var debounceWorkItem: DispatchWorkItem?

    private let ignoredExtensions: Set<String> = [
        "crdownload", "download", "part", "tmp", "opdownload", "partial"
    ]

    private init() {}

    func start() {
        guard source == nil else { return }
        guard let downloadsURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            return
        }

        // Snapshot existing files so startup never triggers false notifications
        if let existing = try? FileManager.default.contentsOfDirectory(atPath: downloadsURL.path) {
            knownFilenames = Set(existing)
        }

        let fd = open(downloadsURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        self.dirFD = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .extend],
            queue: monitorQueue
        )

        src.setEventHandler { [weak self] in
            self?.scheduleDirectoryScan(downloadsURL: downloadsURL)
        }

        src.setCancelHandler { [weak self] in
            if let fd = self?.dirFD, fd >= 0 {
                close(fd)
                self?.dirFD = -1
            }
        }

        src.resume()
        self.source = src
    }

    func stop() {
        debounceWorkItem?.cancel()
        source?.cancel()
        source = nil
    }

    private func scheduleDirectoryScan(downloadsURL: URL) {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.scanForNewlyFinishedFiles(in: downloadsURL)
        }
        debounceWorkItem = work
        // 0.35s debounce allows Chrome/Safari to finish renaming .crdownload -> final filename
        monitorQueue.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func scanForNewlyFinishedFiles(in dirURL: URL) {
        let fm = FileManager.default
        guard let currentList = try? fm.contentsOfDirectory(atPath: dirURL.path) else { return }
        let currentSet = Set(currentList)

        // Remove deleted/renamed-away files from known set so re-downloading same filename triggers cleanly
        knownFilenames.formIntersection(currentSet)

        let addedNames = currentSet.subtracting(knownFilenames)
        var newestCandidate: (url: URL, modDate: Date, size: Int64)?

        for name in addedNames {
            // Do NOT mark temp in-progress files as known yet, so when renamed or examined we don't miss anything
            if name.hasPrefix(".") {
                knownFilenames.insert(name)
                continue
            }
            let ext = (name as NSString).pathExtension.lowercased()
            if ignoredExtensions.contains(ext) {
                continue
            }

            let fileURL = dirURL.appendingPathComponent(name)
            knownFilenames.insert(name)

            guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path) else { continue }
            let fileType = attrs[.type] as? FileAttributeType
            // Accept regular files & .app/.zip/packages (skip empty 0-byte placeholders)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            if fileType == .typeRegular && size == 0 {
                continue
            }

            // Use macOS directory-addition timestamp rather than file mtime!
            // Many HTTP servers / archives stamp downloaded files with historical Last-Modified mtimes (days/months old).
            let addedDate = (try? fileURL.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
            if let added = addedDate, Date().timeIntervalSince(added) > 180 {
                continue
            }
            let rankDate = addedDate ?? (attrs[.modificationDate] as? Date) ?? Date()

            if newestCandidate == nil || rankDate > newestCandidate!.modDate {
                newestCandidate = (fileURL, rankDate, size)
            }
        }

        guard let winner = newestCandidate else { return }
        let sizeStr = ByteCountFormatter.string(fromByteCount: winner.size, countStyle: .file)

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let icon = NSWorkspace.shared.icon(forFile: winner.url.path)
            icon.size = NSSize(width: 40, height: 40)
            let info = DownloadedFileInfo(
                url: winner.url,
                name: winner.url.lastPathComponent,
                formattedSize: sizeStr,
                icon: icon
            )
            self.latestDownload = info
            if AppSettings.shared.enableDownloadPill {
                self.onNewDownloadCompleted?(info)
            }
        }
    }
}
