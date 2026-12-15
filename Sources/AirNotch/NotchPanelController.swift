import AppKit
import SwiftUI
import Combine

enum NotchTab: String, CaseIterable {
    case media = "媒体与工具"
    case shelf = "暂存与投送"
}

enum SneakPeekKind: Equatable {
    case trackChange
    case power(PowerPillInfo)
    case audioOutput(AudioOutputPillInfo)
}

enum InteractiveCardKind: Equatable {
    case timerAlert
    case downloadComplete(DownloadedFileInfo)
}

enum NotchDisplayState: Equatable {
    case collapsed
    case sneakPeek(SneakPeekKind)
    case interactiveCard(InteractiveCardKind)
    case expanded
}

private final class NonActivatingNotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        return frameRect
    }
}

private final class ZeroSafeAreaHostingView<Content: View>: NSHostingView<Content> {
    override var safeAreaInsets: NSEdgeInsets {
        NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    }
}

/// Root container NSView that tracks mouseEntered/mouseExited on the centered main notch,
/// handles local two-finger trackpad swipes (skip track / swipe-up close) with 0 global event taps,
/// and accepts direct file drops anywhere on the notch.
private final class NotchTrackingHostView: NSView {
    var onMouseEnter: (() -> Void)?
    var onMouseExit: (() -> Void)?
    var onTapCollapsedMainNotch: (() -> Void)?
    var onRightClickCollapsedMainNotch: (() -> Void)?
    var onHorizontalDragProgress: ((CGFloat) -> Void)?
    var onHorizontalDragCancel: (() -> Void)?
    var onHorizontalSwipe: ((Bool) -> Void)? // true = next, false = prev
    var onUpwardSwipe: (() -> Void)?
    var onFilesDropped: ((NSPasteboard) -> Bool)?
    var onDragEntered: (() -> Void)?
    var isCollapsedProvider: (() -> Bool)?
    var shouldAssumeInsideProvider: (() -> Bool)?
    var activeMainShellSizeProvider: (() -> NSSize)?
    var canHorizontalSwipeProvider: (() -> Bool)?
    var isVolumeBarArmedProvider: (() -> Bool)?
    var onArmedVolumeScroll: ((Double) -> Void)?

    private var trackingAreaRef: NSTrackingArea?
    private var scrollAccX: CGFloat = 0
    private var scrollAccUpY: CGFloat = 0
    private var gestureTriggered = false
    private var scrollResetWorkItem: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .URL, .png, .tiff])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func mainShellRect() -> NSRect {
        if let shell = activeMainShellSizeProvider?() {
            let w = min(bounds.width, shell.width + 6)
            let h = min(bounds.height, shell.height + 4 + NotchGeometry.topOverhang)
            return NSRect(
                x: (bounds.width - w) / 2.0,
                y: bounds.height - h,
                width: w,
                height: h
            )
        }
        return bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef {
            removeTrackingArea(old)
        }
        let rect = mainShellRect()
        var opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        if shouldAssumeInsideProvider?() == true, let win = window {
            let loc = convert(win.mouseLocationOutsideOfEventStream, from: nil)
            if rect.contains(loc) {
                opts.insert(.assumeInside)
            }
        }
        let area = NSTrackingArea(
            rect: rect,
            options: opts,
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onMouseEnter?()
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExit?()
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        let r = mainShellRect().insetBy(dx: -1, dy: -2)
        if isCollapsedProvider?() == true && r.contains(loc) {
            if event.modifierFlags.contains(.control) {
                onRightClickCollapsedMainNotch?()
            } else {
                onTapCollapsedMainNotch?()
            }
        } else {
            super.mouseDown(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        let r = mainShellRect().insetBy(dx: -1, dy: -2)
        if isCollapsedProvider?() == true && r.contains(loc) {
            onRightClickCollapsedMainNotch?()
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if isVolumeBarArmedProvider?() == true {
            if event.momentumPhase != [] { return }
            let rawY = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
            let stepScale: CGFloat = event.hasPreciseScrollingDeltas ? 0.0045 : 0.04
            let delta = Double(rawY * stepScale)
            if abs(delta) > 0.001 {
                onArmedVolumeScroll?(delta)
            }
            return
        }

        guard AppSettings.shared.enableTrackpadGestures else {
            super.scrollWheel(with: event)
            return
        }

        // Ignore momentum phase so a single flick only triggers once
        if event.momentumPhase != [] {
            return
        }

        if event.phase == .began {
            scrollResetWorkItem?.cancel()
            scrollAccX = 0
            scrollAccUpY = 0
            gestureTriggered = false
        }

        if event.phase == .ended || event.phase == .cancelled {
            scrollResetWorkItem?.cancel()
            if !gestureTriggered && abs(scrollAccX) > 0.5 {
                onHorizontalDragCancel?()
            }
            scrollAccX = 0
            scrollAccUpY = 0
            gestureTriggered = false
            return
        }

        guard !gestureTriggered else { return }

        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 8.0
        let dx = event.scrollingDeltaX * scale
        // Physical upward finger movement toward top bezel:
        // When Natural Scrolling is ON (isDirectionInvertedFromDevice == true), pushing fingers UP produces negative deltaY.
        let upDY = (event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY) * scale

        scrollAccX += dx
        scrollAccUpY += upDY

        let canSwipeTrack = (canHorizontalSwipeProvider?() == true)

        if canSwipeTrack && abs(scrollAccX) >= 44 && abs(scrollAccX) > abs(scrollAccUpY) * 1.4 {
            gestureTriggered = true
            scrollResetWorkItem?.cancel()
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            // Natural swipe left (dx < 0) -> Next track; swipe right (dx > 0) -> Previous track
            onHorizontalSwipe?(scrollAccX < 0)
        } else if scrollAccUpY >= 30 && scrollAccUpY > abs(scrollAccX) * 1.5 {
            gestureTriggered = true
            scrollResetWorkItem?.cancel()
            onHorizontalDragCancel?()
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            onUpwardSwipe?()
        } else if canSwipeTrack && abs(scrollAccX) > abs(scrollAccUpY) * 1.15 {
            onHorizontalDragProgress?(scrollAccX)
        }

        // Fallback reset for non-trackpad scroll wheels without explicit .ended phase
        if event.phase == [] {
            scrollResetWorkItem?.cancel()
            let reset = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                if !self.gestureTriggered && abs(self.scrollAccX) > 0.5 {
                    self.onHorizontalDragCancel?()
                }
                self.scrollAccX = 0
                self.scrollAccUpY = 0
                self.gestureTriggered = false
            }
            scrollResetWorkItem = reset
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: reset)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDragEntered?()
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        return onFilesDropped?(sender.draggingPasteboard) ?? false
    }
}

final class NotchPanelController: ObservableObject {
    static let shared = NotchPanelController()

    @Published var state: NotchDisplayState = .collapsed
    @Published var isHovering: Bool = false
    @Published var showExpandedInnerContent: Bool = false
    @Published var showCardInnerContent: Bool = false
    @Published var activeTab: NotchTab = .media
    @Published private(set) var currentNotchSize: NSSize = NSSize(width: 179, height: 32)
    @Published var cardSwipeOffset: CGFloat = 0
    @Published var cardSwipeOpacity: Double = 1.0
    /// -1 = swiping left (Next Track), +1 = swiping right (Previous Track), 0 = idle
    @Published var cardSwipeDirectionHint: Int = 0
    /// In-place 3D flipping circular audio device badge replacing the audio wave slot
    @Published var activeAudioBadge: AudioOutputPillInfo? = nil
    @Published var audioBadgeFlipAngle: Double = 0.0
    /// Safe click-to-arm inline volume bar state (always resets to false on collapse to prevent accidental volume blasts)
    @Published var isVolumeBarExpanded: Bool = false
    var isMenuPopupOpen: Bool = false
    var isOutgoingFileDragActive: Bool = false

    private var audioBadgeFlipWorkItem: DispatchWorkItem?
    private var audioBadgeDismissWorkItem: DispatchWorkItem?

    private var swipeExitWorkItem: DispatchWorkItem?
    private var swipeEntranceFallbackWorkItem: DispatchWorkItem?
    private var swipeRevisionCancellable: AnyCancellable?
    private var pendingSkipDispatchAction: (() -> Void)?

    let expandedSize = NSSize(width: 536, height: 218)
    let interactiveCardSize = NSSize(width: 472, height: 92)

    let canvasHorizontalPad: CGFloat = 28
    let canvasBottomPad: CGFloat = 20

    let liveActivitySideWingWidth: CGFloat = 34
    let timerWingWidth: CGFloat = 44
    let detachedBubbleGap: CGFloat = 7
    let detachedBubbleWidth: CGFloat = 76
    let closedTopEarRadius: CGFloat = 6
    let expandedTopEarRadius: CGFloat = 14

    var isShowingMusicLiveActivity: Bool {
        AppSettings.shared.enableMusicLiveActivity && MediaManager.shared.hasActiveMedia
    }

    var isShowingTimerLiveActivity: Bool {
        QuickTimerManager.shared.hasActiveCountdown
    }

    /// True when BOTH music and countdown timer are active -> Apple HIG Detached Bubble mode!
    var hasDetachedTimerBubble: Bool {
        isShowingMusicLiveActivity && isShowingTimerLiveActivity
    }

    /// Exact resting black shell size of the CENTERED main notch when collapsed
    var restingMainShellSize: NSSize {
        if isShowingMusicLiveActivity || activeAudioBadge != nil {
            let w = currentNotchSize.width + (liveActivitySideWingWidth * 2) + (closedTopEarRadius * 2)
            return NSSize(width: w, height: currentNotchSize.height)
        } else if isShowingTimerLiveActivity {
            let w = currentNotchSize.width + (timerWingWidth * 2) + (closedTopEarRadius * 2)
            return NSSize(width: w, height: currentNotchSize.height)
        } else {
            return NSSize(width: currentNotchSize.width + (closedTopEarRadius * 2), height: currentNotchSize.height)
        }
    }

    /// Physical NSPanel resting width when collapsed (symmetric around midX so main notch NEVER shifts off camera!)
    var restingCollapsedWindowSize: NSSize {
        let main = restingMainShellSize
        if hasDetachedTimerBubble {
            let sideAllowance = detachedBubbleGap + detachedBubbleWidth + 4
            return NSSize(width: main.width + sideAllowance * 2, height: main.height)
        }
        return main
    }

    var sneakPeekShellSize: NSSize {
        NSSize(width: currentNotchSize.width + 252, height: max(32, currentNotchSize.height))
    }

    private var panel: NonActivatingNotchPanel?
    private var hostContainer: NotchTrackingHostView?
    private var cancellables = Set<AnyCancellable>()

    private var hoverExpandWorkItem: DispatchWorkItem?
    private var exitCollapseWorkItem: DispatchWorkItem?
    private var innerRevealWorkItem: DispatchWorkItem?
    private var cardRevealWorkItem: DispatchWorkItem?
    private var frameShrinkWorkItem: DispatchWorkItem?
    private var sneakPeekDismissWorkItem: DispatchWorkItem?
    private var cardAutoDismissWorkItem: DispatchWorkItem?

    private var mouseDownMonitor: Any?
    private var mouseUpMonitor: Any?
    private var activeDragMoveMonitor: Any?
    private var baselineDragChangeCount: Int = 0
    private var isFileDragSessionVerified = false
    private var isPointerTrackedInside = false

    private init() {}

    func setup() {
        guard panel == nil else { return }
        guard let metrics = NotchGeometry.currentMetrics() else { return }

        let settings = AppSettings.shared
        let collapsed = metrics.collapsedSize(
            widthOffset: settings.notchWidthOffset,
            heightOffset: settings.notchHeightOffset
        )
        self.currentNotchSize = collapsed
        let initialRect = metrics.topCenteredRect(size: restingCollapsedWindowSize)

        let p = NonActivatingNotchPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.isOpaque = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let container = NotchTrackingHostView(frame: NSRect(origin: .zero, size: initialRect.size))
        container.autoresizingMask = [.width, .height]

        let swiftUIHost = ZeroSafeAreaHostingView(rootView: NotchRootView(controller: self))
        if #available(macOS 13.0, *) {
            swiftUIHost.sizingOptions = []
        }
        swiftUIHost.frame = container.bounds
        swiftUIHost.autoresizingMask = [.width, .height]
        container.addSubview(swiftUIHost)

        container.isCollapsedProvider = { [weak self] in
            guard let self = self else { return true }
            switch self.state {
            case .collapsed, .sneakPeek: return true
            case .interactiveCard, .expanded: return false
            }
        }
        container.shouldAssumeInsideProvider = { [weak self] in
            guard let self = self else { return false }
            return self.isPointerTrackedInside || self.isHovering || self.state != .collapsed
        }
        container.activeMainShellSizeProvider = { [weak self] in
            guard let self = self else { return NSSize(width: 179, height: 32) }
            switch self.state {
            case .expanded:
                // Match isCursorInsideActiveHitArea (+16pt side, +18pt bottom cushion) 1:1 so NSTrackingArea never desyncs
                return NSSize(width: self.expandedSize.width + 26, height: self.expandedSize.height + 14)
            case .interactiveCard:
                return self.interactiveCardSize
            case .sneakPeek:
                return self.sneakPeekShellSize
            case .collapsed:
                let base = self.restingMainShellSize
                return self.isHovering
                    ? NSSize(width: base.width + 16, height: base.height + 5)
                    : base
            }
        }
        container.canHorizontalSwipeProvider = { [weak self] in
            guard let self = self else { return false }
            if self.state == .expanded && (self.activeTab == .shelf || self.isVolumeBarExpanded) {
                return false
            }
            return MediaManager.shared.hasActiveMedia
        }
        container.isVolumeBarArmedProvider = { [weak self] in
            guard let self = self else { return false }
            return self.state == .expanded && self.activeTab == .media && self.isVolumeBarExpanded
        }
        container.onArmedVolumeScroll = { delta in
            AudioDeviceManager.shared.stepOutputVolume(by: delta)
        }
        container.onHorizontalDragProgress = { [weak self] rawDX in
            self?.updateCardDragProgress(rawDX)
        }
        container.onHorizontalDragCancel = { [weak self] in
            self?.cancelCardDrag()
        }
        container.onHorizontalSwipe = { [weak self] isNext in
            self?.commitAnimatedTrackSwipe(isNext: isNext)
        }
        container.onUpwardSwipe = { [weak self] in
            guard let self = self else { return }
            if self.state == .expanded || self.isShowingInteractiveCard {
                self.collapseImmediately()
            }
        }
        container.onTapCollapsedMainNotch = { [weak self] in
            self?.expandImmediately()
        }
        container.onRightClickCollapsedMainNotch = { [weak self] in
            guard let self = self else { return }
            if MediaManager.shared.hasActiveMedia {
                // Blind quick play/pause without expanding the full dashboard!
                self.hoverExpandWorkItem?.cancel()
                self.hoverExpandWorkItem = nil
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                MediaManager.shared.togglePlayPause()
            } else {
                self.expandImmediately()
            }
        }
        container.onMouseEnter = { [weak self] in
            self?.handleMouseEntered()
        }
        container.onMouseExit = { [weak self] in
            self?.handleMouseExited()
        }
        container.onDragEntered = { [weak self] in
            guard let self = self else { return }
            self.activeTab = .shelf
            self.expandImmediately()
        }
        container.onFilesDropped = { [weak self] pb in
            let ok = ShelfManager.shared.addPasteboard(pb)
            if ok {
                self?.activeTab = .shelf
                self?.expandImmediately()
            }
            return ok
        }

        p.contentView = container
        p.orderFrontRegardless()

        self.panel = p
        self.hostContainer = container

        bindObservers()
        installLightweightDragApproachDetector()
    }

    var isShowingInteractiveCard: Bool {
        if case .interactiveCard = state { return true }
        return false
    }

    // MARK: - State Transitions

    func expandImmediately(tab: NotchTab? = nil) {
        hoverExpandWorkItem?.cancel()
        hoverExpandWorkItem = nil
        exitCollapseWorkItem?.cancel()
        exitCollapseWorkItem = nil
        frameShrinkWorkItem?.cancel()
        sneakPeekDismissWorkItem?.cancel()
        cardAutoDismissWorkItem?.cancel()
        innerRevealWorkItem?.cancel()
        cardRevealWorkItem?.cancel()
        showCardInnerContent = false

        if let tab = tab {
            activeTab = tab
        }
        ShelfManager.shared.pruneMissingFiles()
        AudioDeviceManager.shared.syncCurrentVolumeState()

        guard let metrics = NotchGeometry.currentMetrics(), panel != nil else { return }
        let canvasSize = NSSize(
            width: expandedSize.width + canvasHorizontalPad * 2,
            height: expandedSize.height + canvasBottomPad
        )
        let targetRect = metrics.topCenteredRect(size: canvasSize)
        resizePanelCanvasWithoutAnimation(to: targetRect)

        withAnimation(.spring(response: 0.36, dampingFraction: 0.82, blendDuration: 0)) {
            state = .expanded
        }
        hostContainer?.updateTrackingAreas()

        let reveal = DispatchWorkItem { [weak self] in
            guard let self = self, self.state == .expanded else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.86, blendDuration: 0)) {
                self.showExpandedInnerContent = true
            }
        }
        innerRevealWorkItem = reveal
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055, execute: reveal)

        MediaManager.shared.setPanelExpanded(true)
    }

    func collapseImmediately() {
        hoverExpandWorkItem?.cancel()
        hoverExpandWorkItem = nil
        exitCollapseWorkItem?.cancel()
        exitCollapseWorkItem = nil
        sneakPeekDismissWorkItem?.cancel()
        cardAutoDismissWorkItem?.cancel()
        innerRevealWorkItem?.cancel()
        cardRevealWorkItem?.cancel()

        MediaManager.shared.setPanelExpanded(false)

        isPointerTrackedInside = false
        withAnimation(.easeOut(duration: 0.11)) {
            showExpandedInnerContent = false
            showCardInnerContent = false
            isVolumeBarExpanded = false
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.90, blendDuration: 0)) {
            isHovering = false
            state = .collapsed
        }
        hostContainer?.updateTrackingAreas()

        schedulePhysicalWindowShrink(after: 0.38)
    }

    func showInteractiveCard(_ kind: InteractiveCardKind, autoDismissAfter: TimeInterval? = nil) {
        hoverExpandWorkItem?.cancel()
        exitCollapseWorkItem?.cancel()
        frameShrinkWorkItem?.cancel()
        sneakPeekDismissWorkItem?.cancel()
        cardAutoDismissWorkItem?.cancel()
        innerRevealWorkItem?.cancel()
        cardRevealWorkItem?.cancel()

        MediaManager.shared.setPanelExpanded(false)
        showExpandedInnerContent = false
        showCardInnerContent = false

        guard let metrics = NotchGeometry.currentMetrics(), panel != nil else { return }
        let canvasSize = NSSize(
            width: max(interactiveCardSize.width + canvasHorizontalPad * 2, restingCollapsedWindowSize.width),
            height: interactiveCardSize.height + canvasBottomPad
        )
        resizePanelCanvasWithoutAnimation(to: metrics.topCenteredRect(size: canvasSize))

        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            state = .interactiveCard(kind)
        }
        hostContainer?.updateTrackingAreas()

        let reveal = DispatchWorkItem { [weak self] in
            guard let self = self, case .interactiveCard = self.state else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                self.showCardInnerContent = true
            }
        }
        cardRevealWorkItem = reveal
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: reveal)

        if let timeout = autoDismissAfter {
            scheduleCardAutoDismiss(after: timeout)
        }
    }

    private func scheduleCardAutoDismiss(after delay: TimeInterval) {
        cardAutoDismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, case .interactiveCard(let kind) = self.state else { return }
            // Never auto-dismiss timer alert while ringing, and pause download auto-dismiss while cursor hovers on card!
            if kind == .timerAlert { return }
            if self.isOutgoingFileDragActive || self.isCursorInsideActiveHitArea() {
                self.scheduleCardAutoDismiss(after: 2.0)
                return
            }
            self.collapseImmediately()
        }
        cardAutoDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func showSneakPeek(_ kind: SneakPeekKind, duration: TimeInterval = 2.5) {
        guard state == .collapsed || isSneakPeekState else { return }
        if AppSettings.shared.suppressInFullscreen && NotchGeometry.isTargetScreenInFullscreen() {
            return
        }
        frameShrinkWorkItem?.cancel()
        sneakPeekDismissWorkItem?.cancel()

        guard let metrics = NotchGeometry.currentMetrics(), panel != nil else { return }
        let canvasSize = NSSize(
            width: max(sneakPeekShellSize.width + canvasHorizontalPad * 2, restingCollapsedWindowSize.width),
            height: sneakPeekShellSize.height + 16
        )
        resizePanelCanvasWithoutAnimation(to: metrics.topCenteredRect(size: canvasSize))

        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            state = .sneakPeek(kind)
        }
        hostContainer?.updateTrackingAreas()

        let dismiss = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if case .sneakPeek = self.state {
                self.collapseImmediately()
            }
        }
        sneakPeekDismissWorkItem = dismiss
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: dismiss)
    }

    private var isSneakPeekState: Bool {
        if case .sneakPeek = state { return true }
        return false
    }

    func ensureVisible() {
        panel?.orderFrontRegardless()
    }

    func saveSnapshot(to path: String) {
        guard let view = hostContainer else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    func setSimulatedHover(_ hovering: Bool) {
        if hovering {
            prepareCanvasForHoverBounce()
            withAnimation(.spring(response: 0.24, dampingFraction: 0.56)) {
                isHovering = true
            }
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                isHovering = false
            }
            if state == .collapsed {
                schedulePhysicalWindowShrink(after: 0.32)
            }
        }
    }

    // MARK: - Two-Stage Hover: Instant Micro-Bounce (0 ms) -> Dwell Full Expand

    /// Synchronously resizes NSPanel and flushes NSHostingView's layout tree with animations disabled
    /// BEFORE any SwiftUI spring starts, eliminating transient leftward drift when window origin X shifts -ΔW/2.
    private func resizePanelCanvasWithoutAnimation(to targetRect: NSRect) {
        guard let panel = panel, panel.frame != targetRect else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.setFrame(targetRect, display: true)
            hostContainer?.layoutSubtreeIfNeeded()
            CATransaction.commit()
        }
        hostContainer?.updateTrackingAreas()
    }

    private func prepareCanvasForHoverBounce() {
        guard state == .collapsed || isSneakPeekState,
              let metrics = NotchGeometry.currentMetrics(),
              let panel = panel else { return }
        frameShrinkWorkItem?.cancel()
        let baseW = max(restingCollapsedWindowSize.width, (isSneakPeekState ? sneakPeekShellSize.width : restingMainShellSize.width) + 48)
        let baseH = (isSneakPeekState ? sneakPeekShellSize.height : restingMainShellSize.height) + 22
        let target = metrics.topCenteredRect(size: NSSize(width: baseW, height: baseH))
        if panel.frame.width < target.width || panel.frame.height < target.height {
            resizePanelCanvasWithoutAnimation(to: target)
        }
    }

    private func handleMouseEntered() {
        isPointerTrackedInside = true
        exitCollapseWorkItem?.cancel()
        exitCollapseWorkItem = nil
        // Do not auto-override an interactive timer alert or download card on hover
        guard state == .collapsed || isSneakPeekState else { return }
        if AppSettings.shared.suppressInFullscreen && NotchGeometry.isTargetScreenInFullscreen() {
            return
        }

        let wasHovering = isHovering
        // MUST resize & flush hosting layout BEFORE opening SwiftUI's spring animation transaction!
        prepareCanvasForHoverBounce()
        if !isHovering {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.56)) {
                isHovering = true
            }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }

        // Do not restart an already-counting dwell timer on duplicate mouseEntered from trackingArea updates
        if wasHovering && hoverExpandWorkItem != nil {
            return
        }

        hoverExpandWorkItem?.cancel()
        let delay = AppSettings.shared.hoverDelaySeconds
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.hoverExpandWorkItem = nil
            if self.isCursorInsideActiveHitArea() {
                self.expandImmediately()
            } else {
                self.handleMouseExited()
            }
        }
        hoverExpandWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func handleMouseExited() {
        // Ignore spurious mouseExited during window resize / tracking-area rebuild if cursor is still inside the notch
        if isCursorInsideActiveHitArea() {
            scheduleExitWatchdog(after: 0.20)
            return
        }

        hoverExpandWorkItem?.cancel()
        hoverExpandWorkItem = nil

        let exitDelay = (state == .expanded) ? AppSettings.shared.exitCollapseDelaySeconds : 0.12
        scheduleExitWatchdog(after: exitDelay)
    }

    private func scheduleExitWatchdog(after delay: TimeInterval) {
        exitCollapseWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.exitCollapseWorkItem = nil
            if self.isMenuPopupOpen || self.isOutgoingFileDragActive {
                self.scheduleExitWatchdog(after: 0.25)
                return
            }
            if self.isCursorInsideActiveHitArea() {
                return
            }

            if self.state == .expanded {
                self.collapseImmediately()
            } else if self.isHovering {
                self.isPointerTrackedInside = false
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    self.isHovering = false
                }
                if self.state == .collapsed {
                    self.schedulePhysicalWindowShrink(after: 0.32)
                }
            }
        }
        exitCollapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func isCursorInsideActiveHitArea() -> Bool {
        guard let metrics = NotchGeometry.currentMetrics() else { return false }
        let shellSize: NSSize
        switch state {
        case .expanded:
            // Generous 18pt bottom & 16pt side cushion so clicking edge buttons (like One-Click Screen Off) never hair-triggers
            shellSize = NSSize(width: expandedSize.width + 32, height: expandedSize.height + 18)
        case .interactiveCard:
            shellSize = NSSize(width: interactiveCardSize.width + 8, height: interactiveCardSize.height + 6)
        case .sneakPeek:
            shellSize = NSSize(width: sneakPeekShellSize.width + 16, height: sneakPeekShellSize.height + 8)
        case .collapsed:
            let base = restingMainShellSize
            let extraW: CGFloat = isHovering ? 20 : 4
            let extraH: CGFloat = isHovering ? 8 : 2
            shellSize = NSSize(width: base.width + extraW, height: base.height + extraH)
        }
        var hitRect = metrics.topCenteredRect(size: shellSize)
        // CoreGraphics CGRect.contains is half-open (< maxY); extend maxY upward +10pt so mouse.y == screen.maxY (top bezel stop) is ALWAYS inside!
        hitRect.size.height += 10.0
        return hitRect.contains(NSEvent.mouseLocation)
    }

    // MARK: - Zero-Idle-CPU File Drag Approach Detector

    private func installLightweightDragApproachDetector() {
        let dragPB = NSPasteboard(name: .drag)
        baselineDragChangeCount = dragPB.changeCount

        mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            guard let self = self else { return }
            self.baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
            self.isFileDragSessionVerified = false
            self.removeActiveDragMoveMonitor()

            self.activeDragMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] _ in
                self?.checkActiveDragNearNotch()
            }
        }

        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            guard let self = self else { return }
            self.removeActiveDragMoveMonitor()
            self.isFileDragSessionVerified = false
            if self.state == .expanded && !self.isCursorInsideActiveHitArea() {
                let exitDelay = max(0.30, AppSettings.shared.exitCollapseDelaySeconds)
                DispatchQueue.main.asyncAfter(deadline: .now() + exitDelay) { [weak self] in
                    guard let self = self else { return }
                    if self.state == .expanded && !self.isCursorInsideActiveHitArea() {
                        self.collapseImmediately()
                    }
                }
            }
        }
    }

    private func checkActiveDragNearNotch() {
        guard state != .expanded else { return }
        let dragPB = NSPasteboard(name: .drag)
        guard dragPB.changeCount != baselineDragChangeCount else { return }

        if !isFileDragSessionVerified {
            let types = dragPB.types ?? []
            let supported: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .png, .tiff]
            guard types.contains(where: { supported.contains($0) }) else { return }
            isFileDragSessionVerified = true
        }

        guard let metrics = NotchGeometry.currentMetrics() else { return }
        let approachZone = metrics.fileDragApproachZone(collapsedSize: restingMainShellSize)
        if approachZone.contains(NSEvent.mouseLocation) {
            DispatchQueue.main.async { [weak self] in
                self?.expandImmediately(tab: .shelf)
            }
        }
    }

    private func removeActiveDragMoveMonitor() {
        if let m = activeDragMoveMonitor {
            NSEvent.removeMonitor(m)
            activeDragMoveMonitor = nil
        }
    }

    // MARK: - Geometry Sync & Event Bindings

    private func bindObservers() {
        let settings = AppSettings.shared
        Publishers.CombineLatest(settings.$notchWidthOffset, settings.$notchHeightOffset)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] wOff, hOff in
                guard let self = self, let metrics = NotchGeometry.currentMetrics() else { return }
                self.currentNotchSize = metrics.collapsedSize(widthOffset: wOff, heightOffset: hOff)
                if self.state == .expanded && settings.isCalibratingNotch {
                    self.showExpandedInnerContent = false
                    self.state = .collapsed
                    MediaManager.shared.setPanelExpanded(false)
                    self.syncPhysicalWindowToCollapsedNotch()
                } else if self.state == .collapsed && !self.isHovering {
                    self.syncPhysicalWindowToCollapsedNotch()
                }
            }
            .store(in: &cancellables)

        // Update collapsed window geometry whenever music or timer live activities start/stop
        Publishers.CombineLatest4(
            MediaManager.shared.$title,
            MediaManager.shared.$appName,
            settings.$enableMusicLiveActivity,
            QuickTimerManager.shared.$totalSeconds
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _, _ in
            guard let self = self else { return }
            if self.state == .collapsed && !self.isHovering {
                self.syncPhysicalWindowToCollapsedNotch()
            }
        }
        .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.recalculateForScreenChange()
            }
            .store(in: &cancellables)

        MediaManager.shared.onTrackChangedSneakPeek = { [weak self] in
            self?.showSneakPeek(.trackChange, duration: 2.4)
        }

        PowerMonitor.shared.onPowerPillTriggered = { [weak self] info in
            self?.showSneakPeek(.power(info), duration: 2.5)
        }

        AudioDeviceManager.shared.onOutputDeviceChangedPill = { [weak self] info in
            self?.showAudioConnectionBadge(info)
        }

        QuickTimerManager.shared.onTimerAlertStarted = { [weak self] in
            self?.showInteractiveCard(.timerAlert, autoDismissAfter: nil)
        }

        QuickTimerManager.shared.onTimerAlertDismissed = { [weak self] in
            guard let self = self else { return }
            if case .interactiveCard(.timerAlert) = self.state {
                self.collapseImmediately()
            }
        }

        DownloadsMonitor.shared.onNewDownloadCompleted = { [weak self] fileInfo in
            if AppSettings.shared.suppressInFullscreen && NotchGeometry.isTargetScreenInFullscreen() {
                return
            }
            self?.showInteractiveCard(.downloadComplete(fileInfo), autoDismissAfter: 6.0)
        }
    }

    private func recalculateForScreenChange() {
        guard let metrics = NotchGeometry.currentMetrics() else { return }
        let s = AppSettings.shared
        currentNotchSize = metrics.collapsedSize(widthOffset: s.notchWidthOffset, heightOffset: s.notchHeightOffset)
        if state == .collapsed && !isHovering {
            syncPhysicalWindowToCollapsedNotch()
        } else if state == .expanded {
            let canvasSize = NSSize(
                width: expandedSize.width + canvasHorizontalPad * 2,
                height: expandedSize.height + canvasBottomPad
            )
            panel?.setFrame(metrics.topCenteredRect(size: canvasSize), display: true)
        }
    }

    private func schedulePhysicalWindowShrink(after delay: TimeInterval) {
        frameShrinkWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.state == .collapsed, !self.isHovering else { return }
            self.syncPhysicalWindowToCollapsedNotch()
        }
        frameShrinkWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func syncPhysicalWindowToCollapsedNotch() {
        guard let metrics = NotchGeometry.currentMetrics() else { return }
        let rect = metrics.topCenteredRect(size: restingCollapsedWindowSize)
        resizePanelCanvasWithoutAnimation(to: rect)
    }

    // MARK: - In-Place 3D Flipping Audio Connection Ring Badge (Battery -> Volume + Checkmark / Mute)

    func showAudioConnectionBadge(
        _ info: AudioOutputPillInfo,
        initialFlipAngle: Double = 0.0,
        autoFlipAndDismiss: Bool = true
    ) {
        if autoFlipAndDismiss && state == .collapsed && AppSettings.shared.suppressInFullscreen && NotchGeometry.isTargetScreenInFullscreen() {
            return
        }
        audioBadgeFlipWorkItem?.cancel()
        audioBadgeDismissWorkItem?.cancel()
        frameShrinkWorkItem?.cancel()

        // Ensure collapsed physical window is wide enough (259x32) if no music/timer was active
        if state == .collapsed, !isHovering, let metrics = NotchGeometry.currentMetrics() {
            let neededW = max(
                restingCollapsedWindowSize.width,
                currentNotchSize.width + (liveActivitySideWingWidth * 2) + (closedTopEarRadius * 2)
            )
            let neededRect = metrics.topCenteredRect(size: NSSize(width: neededW, height: currentNotchSize.height))
            resizePanelCanvasWithoutAnimation(to: neededRect)
        }

        audioBadgeFlipAngle = initialFlipAngle
        withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
            activeAudioBadge = info
        }

        guard autoFlipAndDismiss else { return }

        // Stage 1 -> Stage 2 (1.25s): Re-sample device volume & 3D Y-axis coin-flip 180° to Volume + Checkmark/Mute
        let flipWork = DispatchWorkItem { [weak self] in
            guard let self = self, var current = self.activeAudioBadge else { return }
            if current.deviceID != 0 {
                let refreshed = AudioDeviceManager.shared.queryVolumeState(for: current.deviceID)
                current.volumeRatio = refreshed.volume
                current.isMutedOrZeroVolume = refreshed.isMutedOrZero
                self.activeAudioBadge = current
            }
            withAnimation(.spring(response: 0.50, dampingFraction: 0.78)) {
                self.audioBadgeFlipAngle = 180.0
            }
        }
        audioBadgeFlipWorkItem = flipWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: flipWork)

        // Dismiss (2.85s): Smoothly restore audio wave (or shrink idle notch back to 179x32)
        let dismissWork = DispatchWorkItem { [weak self] in
            self?.clearAudioConnectionBadge()
        }
        audioBadgeDismissWorkItem = dismissWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.85, execute: dismissWork)
    }

    func clearAudioConnectionBadge() {
        audioBadgeFlipWorkItem?.cancel()
        audioBadgeDismissWorkItem?.cancel()
        audioBadgeFlipWorkItem = nil
        audioBadgeDismissWorkItem = nil

        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
            activeAudioBadge = nil
            audioBadgeFlipAngle = 0.0
        }
        if state == .collapsed && !isHovering {
            schedulePhysicalWindowShrink(after: 0.34)
        }
    }

    /// Shows the Stage-2 Volume Ring (180° face) immediately during scroll-wheel volume adjustment on `[🔊 ⌄]`.
    func showLiveVolumeRingFeedback(
        deviceID: UInt32,
        icon: String,
        deviceName: String,
        volumeRatio: Double,
        isMutedOrZero: Bool
    ) {
        audioBadgeFlipWorkItem?.cancel()
        audioBadgeDismissWorkItem?.cancel()

        audioBadgeFlipAngle = 180.0
        activeAudioBadge = AudioOutputPillInfo(
            deviceID: deviceID,
            icon: icon,
            deviceName: deviceName,
            batteryRatio: 1.0,
            volumeRatio: volumeRatio,
            isMutedOrZeroVolume: isMutedOrZero
        )

        let dismissWork = DispatchWorkItem { [weak self] in
            self?.clearAudioConnectionBadge()
        }
        audioBadgeDismissWorkItem = dismissWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: dismissWork)
    }

    // MARK: - Outgoing File Drag Session Lock (Hold Steady Mid-Drag, Auto-Collapse On Drop)

    func beginOutgoingFileDrag() {
        isOutgoingFileDragActive = true
        exitCollapseWorkItem?.cancel()
        exitCollapseWorkItem = nil
        cardAutoDismissWorkItem?.cancel()
        cardAutoDismissWorkItem = nil
    }

    func endOutgoingFileDrag(delivered: Bool) {
        isOutgoingFileDragActive = false
        if case .interactiveCard(.downloadComplete) = state {
            if delivered || !isCursorInsideActiveHitArea() {
                collapseImmediately()
            } else {
                scheduleCardAutoDismiss(after: 3.0)
            }
            return
        }
        if state == .expanded && !isCursorInsideActiveHitArea() {
            scheduleExitWatchdog(after: 0.18)
        }
    }

    // MARK: - Interactive Card-Carousel Track Swipe Physics

    func updateCardDragProgress(_ rawDX: CGFloat) {
        guard swipeExitWorkItem == nil else { return }
        let damped = max(-92, min(92, rawDX * 0.88))
        withAnimation(.interactiveSpring(response: 0.10, dampingFraction: 0.86)) {
            cardSwipeOffset = damped
            cardSwipeOpacity = 1.0
            cardSwipeDirectionHint = rawDX < -6 ? -1 : (rawDX > 6 ? 1 : 0)
        }
    }

    func cancelCardDrag() {
        guard swipeExitWorkItem == nil else { return }
        withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
            cardSwipeOffset = 0
            cardSwipeOpacity = 1.0
            cardSwipeDirectionHint = 0
        }
    }

    /// Slides the current track card out first, dispatches the track skip command upon card exit,
    /// then springs the incoming track card in from the opposite edge as new metadata arrives.
    func commitAnimatedTrackSwipe(isNext: Bool) {
        // Flush any unexecuted skip from a rapid consecutive flick so no skip is ever dropped
        if let pending = pendingSkipDispatchAction {
            pendingSkipDispatchAction = nil
            pending()
        }
        swipeExitWorkItem?.cancel()
        swipeEntranceFallbackWorkItem?.cancel()
        swipeRevisionCancellable?.cancel()

        cardSwipeDirectionHint = isNext ? -1 : 1

        // 1. Slide current card completely off-stage in the swipe direction
        withAnimation(.easeIn(duration: 0.155)) {
            cardSwipeOffset = isNext ? -155 : 155
            cardSwipeOpacity = 0.0
        }

        let dispatchAction: () -> Void = {
            if isNext {
                MediaManager.shared.nextTrack()
            } else {
                MediaManager.shared.previousTrack()
            }
        }
        pendingSkipDispatchAction = dispatchAction

        // 2. Once old card has slid out, fire track change command & park incoming card on opposite edge
        let exitWork = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.swipeExitWorkItem = nil

            let revBefore = MediaManager.shared.trackRevision
            if let action = self.pendingSkipDispatchAction {
                self.pendingSkipDispatchAction = nil
                action()
            }

            // Park incoming card on the opposite side without animation
            self.cardSwipeOffset = isNext ? 128 : -128
            self.cardSwipeOpacity = 0.0

            var didSlideIn = false
            let slideInIncomingCard: () -> Void = { [weak self] in
                guard let self = self, !didSlideIn else { return }
                didSlideIn = true
                self.swipeEntranceFallbackWorkItem?.cancel()
                self.swipeEntranceFallbackWorkItem = nil
                self.swipeRevisionCancellable?.cancel()
                self.swipeRevisionCancellable = nil

                withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                    self.cardSwipeOffset = 0
                    self.cardSwipeOpacity = 1.0
                    self.cardSwipeDirectionHint = 0
                }
            }

            // 3A. Slide in immediately when MediaBridge delivers the new track's NowPlayingInfo
            self.swipeRevisionCancellable = MediaManager.shared.$trackRevision
                .dropFirst()
                .filter { $0 != revBefore }
                .receive(on: DispatchQueue.main)
                .sink { _ in
                    slideInIncomingCard()
                }

            // 3B. Fallback after 170ms (e.g. single-track repeat or player with static title)
            let fallback = DispatchWorkItem {
                slideInIncomingCard()
            }
            self.swipeEntranceFallbackWorkItem = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.17, execute: fallback)
        }

        swipeExitWorkItem = exitWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.155, execute: exitWork)
    }
}
