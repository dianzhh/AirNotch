import SwiftUI
import AppKit

struct FileShelfTabView: View {
    @ObservedObject private var shelf = ShelfManager.shared
    @State private var isTrayTargeted = false
    @State private var isAirDropTargeted = false

    var body: some View {
        HStack(spacing: 10) {
            // Left: File Staging Tray (~73% width)
            ZStack {
                NativeDropTargetRepresentable(
                    isTargeted: $isTrayTargeted,
                    onDropPasteboard: { pb in
                        ShelfManager.shared.addPasteboard(pb)
                    }
                )

                if shelf.items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundColor(isTrayTargeted ? .cyan : .white.opacity(0.45))
                        Text("拖入文件、文件夹或网页图片暂存")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.7))
                        Text("切桌面后可直接从此处拖出上传")
                            .font(.system(size: 10.5))
                            .foregroundColor(.white.opacity(0.42))
                    }
                    .allowsHitTesting(false)
                } else {
                    VStack(spacing: 6) {
                        HStack {
                            // Drag-All pill (native multi-file drag source!)
                            NativeMultiFileDragSource(
                                urls: shelf.items.map(\.url),
                                dragPreviewImage: shelf.items.first?.icon
                            ) {
                                HStack(spacing: 4) {
                                    Image(systemName: "hand.draw.fill")
                                        .font(.system(size: 10))
                                    Text("按住全部拖出 (\(shelf.items.count))")
                                        .font(.system(size: 10.5, weight: .semibold))
                                }
                                .foregroundColor(.cyan)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.cyan.opacity(0.16))
                                .clipShape(Capsule())
                            }

                            Spacer()

                            Button("清空") {
                                shelf.clearAll()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.58))
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 6)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(shelf.items) { item in
                                    shelfItemCard(item)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 6)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isTrayTargeted ? Color.cyan.opacity(0.16) : Color.white.opacity(0.065))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isTrayTargeted ? Color.cyan : Color.white.opacity(0.12),
                        style: StrokeStyle(lineWidth: isTrayTargeted ? 1.5 : 0.8, dash: shelf.items.isEmpty ? [5, 4] : [])
                    )
            )

            // Right: Direct AirDrop Slot (~27% width)
            ZStack {
                VStack(spacing: 7) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.cyan)
                    Text("AirDrop")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                    Text(shelf.items.isEmpty ? "拖文件到此直投" : "点击投送全部 (\(shelf.items.count))")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)

                NativeDropTargetRepresentable(
                    isTargeted: $isAirDropTargeted,
                    onClick: {
                        if !shelf.items.isEmpty {
                            shelf.airDropAll()
                        }
                    },
                    onDropPasteboard: { pb in
                        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                           !urls.isEmpty {
                            ShelfManager.shared.airDropFiles(urls)
                            return true
                        }
                        return false
                    }
                )
            }
            .frame(width: 124)
            .background(isAirDropTargeted ? Color.cyan.opacity(0.22) : Color.white.opacity(0.065))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isAirDropTargeted ? Color.cyan : Color.white.opacity(0.12), lineWidth: isAirDropTargeted ? 1.5 : 0.8)
            )
        }
    }

    private func shelfItemCard(_ item: ShelfItem) -> some View {
        ZStack(alignment: .topTrailing) {
            NativeMultiFileDragSource(
                urls: [item.url],
                dragPreviewImage: item.icon,
                onDoubleClick: {
                    shelf.revealInFinder(item)
                }
            ) {
                VStack(spacing: 4) {
                    Image(nsImage: item.icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 38, height: 38)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                    Text(item.name)
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 72)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 6)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Button {
                shelf.remove(item)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.75))
                    .background(Circle().fill(Color.black.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .offset(x: 3, y: -3)
        }
        .help("\(item.name)\n按住拖出文件｜双击在访达中显示")
    }
}

// MARK: - Native AppKit Drag Destination & Multi-File Drag Source

private struct NativeDropTargetRepresentable: NSViewRepresentable {
    @Binding var isTargeted: Bool
    var onClick: (() -> Void)? = nil
    let onDropPasteboard: (NSPasteboard) -> Bool

    func makeNSView(context: Context) -> DropTargetNSView {
        let v = DropTargetNSView()
        v.onTargetChanged = { targeted in
            DispatchQueue.main.async { self.isTargeted = targeted }
        }
        v.onClick = onClick
        v.onDropPasteboard = onDropPasteboard
        return v
    }

    func updateNSView(_ nsView: DropTargetNSView, context: Context) {
        nsView.onClick = onClick
        nsView.onDropPasteboard = onDropPasteboard
    }
}

private final class DropTargetNSView: NSView {
    var onTargetChanged: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onDropPasteboard: ((NSPasteboard) -> Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .URL, .png, .tiff])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        onClick != nil
    }

    override func mouseDown(with event: NSEvent) {
        guard onClick != nil else {
            super.mouseDown(with: event)
            return
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let onClick = onClick else {
            super.mouseUp(with: event)
            return
        }
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onClick()
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onTargetChanged?(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onTargetChanged?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onTargetChanged?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargetChanged?(false)
        return onDropPasteboard?(sender.draggingPasteboard) ?? false
    }
}

struct NativeMultiFileDragSource<Content: View>: View {
    let urls: [URL]
    let dragPreviewImage: NSImage?
    var onDoubleClick: (() -> Void)? = nil
    var onDragCompleted: ((Bool) -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .overlay(
                MultiFileDragSourceRepresentable(
                    urls: urls,
                    previewImage: dragPreviewImage,
                    onDoubleClick: onDoubleClick,
                    onDragCompleted: onDragCompleted
                )
            )
    }
}

private struct MultiFileDragSourceRepresentable: NSViewRepresentable {
    let urls: [URL]
    let previewImage: NSImage?
    let onDoubleClick: (() -> Void)?
    let onDragCompleted: ((Bool) -> Void)?

    func makeNSView(context: Context) -> MultiFileDragSourceNSView {
        let v = MultiFileDragSourceNSView()
        v.urls = urls
        v.previewImage = previewImage
        v.onDoubleClick = onDoubleClick
        v.onDragCompleted = onDragCompleted
        return v
    }

    func updateNSView(_ nsView: MultiFileDragSourceNSView, context: Context) {
        nsView.urls = urls
        nsView.previewImage = previewImage
        nsView.onDoubleClick = onDoubleClick
        nsView.onDragCompleted = onDragCompleted
    }
}

private final class MultiFileDragSourceNSView: NSView, NSDraggingSource {
    var urls: [URL] = []
    var previewImage: NSImage?
    var onDoubleClick: (() -> Void)?
    var onDragCompleted: ((Bool) -> Void)?
    private var mouseDownEvent: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .every
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        NotchPanelController.shared.beginOutgoingFileDrag()
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let delivered = (operation != [])
        onDragCompleted?(delivered)
        NotchPanelController.shared.endOutgoingFileDrag(delivered: delivered)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        self.mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        let validURLs = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        if validURLs.count != urls.count {
            ShelfManager.shared.pruneMissingFiles()
        }
        guard !validURLs.isEmpty, let startEvent = mouseDownEvent else { return }
        let items: [NSDraggingItem] = validURLs.enumerated().map { idx, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let img = previewImage ?? NSWorkspace.shared.icon(forFile: url.path)
            let size = NSSize(width: 36, height: 36)
            let offset = CGFloat(min(idx, 4)) * 4.0
            item.setDraggingFrame(NSRect(x: offset, y: -offset, width: size.width, height: size.height), contents: img)
            return item
        }
        beginDraggingSession(with: items, event: startEvent, source: self)
        self.mouseDownEvent = nil
    }
}
