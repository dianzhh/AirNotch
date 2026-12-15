import SwiftUI
import AppKit

struct NotchRootView: View {
    @ObservedObject var controller: NotchPanelController
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var media = MediaManager.shared
    @ObservedObject private var shelf = ShelfManager.shared
    @ObservedObject private var caffeinate = CaffeinateManager.shared
    @ObservedObject private var timerMgr = QuickTimerManager.shared

    private var earRadius: CGFloat {
        switch controller.state {
        case .expanded, .interactiveCard:
            return controller.expandedTopEarRadius
        case .collapsed, .sneakPeek:
            return controller.closedTopEarRadius
        }
    }

    private var bottomRadius: CGFloat {
        switch controller.state {
        case .collapsed:
            return controller.isHovering ? 13 : 11
        case .sneakPeek:
            return 13
        case .interactiveCard:
            return 20
        case .expanded:
            return 22
        }
    }

    /// Exact animated dimensions of the CENTERED main liquid-black NotchShape shell
    private var currentMainShellSize: CGSize {
        let bounceW: CGFloat = (controller.state == .collapsed && controller.isHovering) ? 16 : 0
        let bounceH: CGFloat = (controller.state == .collapsed && controller.isHovering) ? 4.5 : 0

        switch controller.state {
        case .collapsed:
            let base = controller.restingMainShellSize
            return CGSize(width: base.width + bounceW, height: base.height + bounceH)
        case .sneakPeek:
            let base = controller.sneakPeekShellSize
            return CGSize(width: base.width, height: base.height)
        case .interactiveCard:
            return CGSize(width: controller.interactiveCardSize.width, height: controller.interactiveCardSize.height)
        case .expanded:
            return CGSize(width: controller.expandedSize.width, height: controller.expandedSize.height)
        }
    }

    private var showDetachedBubbleNow: Bool {
        controller.state == .collapsed && controller.hasDetachedTimerBubble
    }

    var body: some View {
        let shell = currentMainShellSize
        let currentShape = NotchShape(topEarRadius: earRadius, bottomCornerRadius: bottomRadius)

        ZStack(alignment: .top) {
            Color.clear

            // 1. Centered Main Liquid-Black Island (always dead-center over physical camera!)
            ZStack(alignment: .top) {
                // Ambient tint for Timer Alert / Download Card
                if case .interactiveCard(let kind) = controller.state {
                    RadialGradient(
                        colors: [
                            (kind == .timerAlert ? Color.orange : Color.cyan).opacity(0.20),
                            Color.clear
                        ],
                        center: .bottomLeading,
                        startRadius: 10,
                        endRadius: 260
                    )
                }

                // A. Compact / Live Activity / Sneak-Peek Layer
                compactTopStripView(shellWidth: shell.width, shellHeight: shell.height)
                    .opacity((controller.state == .collapsed || isSneakPeek) ? 1.0 : 0.0)
                    .allowsHitTesting(controller.state == .collapsed || isSneakPeek)

                // B. Interactive Alert / Download Card Layer
                if case .interactiveCard(let cardKind) = controller.state, controller.showCardInnerContent {
                    interactiveCardContentView(cardKind)
                        .padding(.horizontal, earRadius)
                        .frame(width: controller.interactiveCardSize.width, height: controller.interactiveCardSize.height, alignment: .top)
                        .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .top)))
                }

                // C. Expanded Full Dashboard Layer
                if controller.showExpandedInnerContent {
                    expandedDashboardView
                        .padding(.horizontal, earRadius)
                        .frame(width: controller.expandedSize.width, height: controller.expandedSize.height, alignment: .top)
                        .transition(.opacity.combined(with: .scale(scale: 0.84, anchor: .top)))
                }
            }
            .frame(width: shell.width, height: shell.height, alignment: .top)
            .background(Color.black)
            .clipShape(currentShape)
            // Seamless 1.5pt pure-black top edge seal so Y=0 fuses into screen bezel
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Color.black)
                    .frame(width: max(0, shell.width - earRadius * 2), height: 1.5)
            }
            .overlay {
                if settings.isCalibratingNotch {
                    currentShape.stroke(Color.cyan.opacity(0.95), lineWidth: 2.0)
                } else if case .interactiveCard(let kind) = controller.state {
                    currentShape.stroke(
                        (kind == .timerAlert ? Color.orange : Color.cyan).opacity(0.45),
                        lineWidth: 1.1
                    )
                }
            }
            .shadow(
                color: (controller.state == .expanded || controller.isShowingInteractiveCard || controller.isHovering)
                    ? Color.black.opacity(0.58)
                    : Color.clear,
                radius: (controller.state == .expanded || controller.isShowingInteractiveCard) ? 12 : 5,
                x: 0,
                y: 4
            )

            // 2. Apple-HIG Detached Water-Drop Bubble (left or right of Main Island per user preference!)
            if showDetachedBubbleNow {
                let splitAnchor: UnitPoint = settings.detachedBubbleOnLeft ? .trailing : .leading
                detachedTimerBubbleView(mainShellWidth: shell.width)
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.35, anchor: splitAnchor).combined(with: .opacity),
                            removal: .scale(scale: 0.25, anchor: splitAnchor).combined(with: .opacity)
                        )
                    )
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.80), value: showDetachedBubbleNow)
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: settings.detachedBubbleOnLeft)
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: settings.swapCompactWings)
        .padding(.top, NotchGeometry.topOverhang)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.all)
        .environment(\.colorScheme, .dark)
    }

    private var isSneakPeek: Bool {
        if case .sneakPeek = controller.state { return true }
        return false
    }

    // MARK: - Detached Water-Drop Timer Bubble (Concurrent Music + Timer)

    private func detachedTimerBubbleView(mainShellWidth: CGFloat) -> some View {
        let bubbleW = controller.detachedBubbleWidth
        let bubbleH = max(26, controller.currentNotchSize.height - 5)
        let absOffset = (mainShellWidth / 2.0) + controller.detachedBubbleGap + (bubbleW / 2.0) - 3
        let xOffset = settings.detachedBubbleOnLeft ? -absOffset : absOffset

        return DualClickArea(
            onLeftClick: {
                timerMgr.pauseOrResume()
            },
            onRightClick: {
                timerMgr.cancel()
            }
        ) {
            ZStack {
                Capsule(style: .circular)
                    .fill(Color.black)
                Capsule(style: .circular)
                    .inset(by: 1.0)
                    .stroke(Color.orange.opacity(timerMgr.isRunning ? 0.42 : 0.20), lineWidth: 0.9)

                HStack(spacing: 5) {
                    TimerCircularRingView(
                        progress: timerMgr.progressRatio,
                        isRunning: timerMgr.isRunning,
                        size: 13.5
                    )
                    Text(timerMgr.formattedRemaining)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(timerMgr.isRunning ? .orange : .white.opacity(0.65))
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
            }
            .frame(width: bubbleW, height: bubbleH)
        }
        .help("左键：暂停/继续倒计时｜右键：取消倒计时")
        .padding(.top, 2.5)
        .offset(x: xOffset)
    }

    // MARK: - Compact Single-Activity & Sneak-Peek Strip

    @ViewBuilder
    private func compactTopStripView(shellWidth: CGFloat, shellHeight: CGFloat) -> some View {
        let cameraGap = controller.currentNotchSize.width
        let hoverScale: CGFloat = controller.isHovering ? 1.08 : 1.0

        switch controller.state {
        case .collapsed:
            let compactSwipeDX = controller.cardSwipeOffset * 0.16
            let compactOpacity = controller.cardSwipeOpacity
            if controller.isShowingMusicLiveActivity {
                // Main Island shows Music: [Album Cover | Camera | Audio Wave / Audio Flip Ring] (or swapped!)
                let artSize = min(21, max(16, shellHeight - 11))
                HStack(spacing: 0) {
                    HStack(spacing: 0) {
                        if settings.swapCompactWings {
                            waveOrAudioBadgeSlot(hoverScale: hoverScale, swipeDX: compactSwipeDX, swipeOpacity: compactOpacity)
                        } else {
                            albumArtThumbnail(size: artSize, cornerRadius: 5)
                                .scaleEffect(hoverScale)
                                .offset(x: compactSwipeDX)
                                .opacity(compactOpacity)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, earRadius + 7)
                    .frame(maxWidth: .infinity)

                    Spacer().frame(width: cameraGap)

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if settings.swapCompactWings {
                            albumArtThumbnail(size: artSize, cornerRadius: 5)
                                .scaleEffect(hoverScale)
                                .offset(x: compactSwipeDX)
                                .opacity(compactOpacity)
                        } else {
                            waveOrAudioBadgeSlot(hoverScale: hoverScale, swipeDX: compactSwipeDX, swipeOpacity: compactOpacity)
                        }
                    }
                    .padding(.trailing, earRadius + 7)
                    .frame(maxWidth: .infinity)
                }
                .frame(width: shellWidth, height: shellHeight, alignment: .center)

            } else if controller.isShowingTimerLiveActivity {
                // Single Activity (Timer Only): [Orange Progress Ring | Camera | 14:52] (if audio switches, wave side briefly shows audio ring)
                HStack(spacing: 0) {
                    HStack(spacing: 0) {
                        if settings.swapCompactWings, let audioBadge = controller.activeAudioBadge {
                            AudioFlipRingBadgeView(info: audioBadge, flipAngle: controller.audioBadgeFlipAngle, size: 21.5)
                                .scaleEffect(hoverScale)
                        } else if settings.swapCompactWings {
                            Text(timerMgr.formattedRemaining)
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundColor(timerMgr.isRunning ? .orange : .white.opacity(0.65))
                                .lineLimit(1)
                                .scaleEffect(hoverScale)
                        } else {
                            TimerCircularRingView(
                                progress: timerMgr.progressRatio,
                                isRunning: timerMgr.isRunning,
                                size: 16
                            )
                            .scaleEffect(hoverScale)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, earRadius + (settings.swapCompactWings ? 8 : 9))
                    .frame(maxWidth: .infinity)

                    Spacer().frame(width: cameraGap)

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if !settings.swapCompactWings, let audioBadge = controller.activeAudioBadge {
                            AudioFlipRingBadgeView(info: audioBadge, flipAngle: controller.audioBadgeFlipAngle, size: 21.5)
                                .scaleEffect(hoverScale)
                        } else if settings.swapCompactWings {
                            TimerCircularRingView(
                                progress: timerMgr.progressRatio,
                                isRunning: timerMgr.isRunning,
                                size: 16
                            )
                            .scaleEffect(hoverScale)
                        } else {
                            Text(timerMgr.formattedRemaining)
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundColor(timerMgr.isRunning ? .orange : .white.opacity(0.65))
                                .lineLimit(1)
                                .scaleEffect(hoverScale)
                        }
                    }
                    .padding(.trailing, earRadius + (settings.swapCompactWings ? 9 : 8))
                    .frame(maxWidth: .infinity)
                }
                .frame(width: shellWidth, height: shellHeight, alignment: .center)

            } else if let audioBadge = controller.activeAudioBadge {
                // Idle notch (no music, no timer): briefly peeks compact wing with 3D flipping audio ring badge
                HStack(spacing: 0) {
                    HStack(spacing: 0) {
                        if settings.swapCompactWings {
                            AudioFlipRingBadgeView(info: audioBadge, flipAngle: controller.audioBadgeFlipAngle, size: 21.5)
                                .scaleEffect(hoverScale)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, earRadius + 7)
                    .frame(maxWidth: .infinity)

                    Spacer().frame(width: cameraGap)

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if !settings.swapCompactWings {
                            AudioFlipRingBadgeView(info: audioBadge, flipAngle: controller.audioBadgeFlipAngle, size: 21.5)
                                .scaleEffect(hoverScale)
                        }
                    }
                    .padding(.trailing, earRadius + 7)
                    .frame(maxWidth: .infinity)
                }
                .frame(width: shellWidth, height: shellHeight, alignment: .center)

            } else {
                EmptyView()
            }

        case .sneakPeek(let kind):
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    switch kind {
                    case .trackChange:
                        albumArtThumbnail(size: 20, cornerRadius: 5)
                        Text(media.title.isEmpty ? media.appName : media.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                    case .power(let info):
                        let pColor = BatteryTierColor.color(for: Double(info.percentage) / 100.0)
                        Image(systemName: info.icon)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(pColor)
                        Text(info.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.9))
                            .lineLimit(1)

                    case .audioOutput(let info):
                        Image(systemName: info.icon)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.cyan)
                        Text("音频输出")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.90))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, earRadius + 8)
                .frame(maxWidth: .infinity)

                Spacer().frame(width: cameraGap + 4)

                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    switch kind {
                    case .trackChange:
                        Text(media.artist)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.68))
                            .lineLimit(1)
                        AudioWaveBarsView(isPlaying: media.isPlaying, tintColor: media.accentColor)
                            .frame(width: 17, height: 14)

                    case .power(let info):
                        Text("\(info.percentage)%")
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundColor(BatteryTierColor.color(for: Double(info.percentage) / 100.0))

                    case .audioOutput(let info):
                        Text(info.deviceName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }
                }
                .padding(.trailing, earRadius + 8)
                .frame(maxWidth: .infinity)
            }
            .frame(width: shellWidth, height: shellHeight, alignment: .center)

        case .interactiveCard, .expanded:
            EmptyView()
        }
    }

    // MARK: - Interactive High-Priority Cards (Timer Alert & Finished Download Direct-Drag)

    @ViewBuilder
    private func interactiveCardContentView(_ kind: InteractiveCardKind) -> some View {
        let cameraGap = min(200, max(160, controller.currentNotchSize.width + 6))
        VStack(spacing: 6) {
            // Top 30pt wing row flanking physical camera
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    switch kind {
                    case .timerAlert:
                        Image(systemName: "bell.and.waves.left.and.right.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.orange)
                        Text("计时提醒")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.orange)
                    case .downloadComplete:
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.cyan)
                        Text("下载完成")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.cyan)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 8)
                .frame(maxWidth: .infinity)

                Spacer().frame(width: cameraGap)

                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    switch kind {
                    case .timerAlert:
                        Text(timerMgr.formattedOvertime)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                    case .downloadComplete(let file):
                        Text(file.formattedSize)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.65))
                    }
                }
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity)
            }
            .frame(height: 28)
            .padding(.top, 2)

            // Lower full-width interactive body below physical camera
            switch kind {
            case .timerAlert:
                HStack(spacing: 10) {
                    Image(systemName: "alarm.waves.left.and.right.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.orange)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("倒计时时间到")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                        Text("原定时长 \(timerMgr.lastDurationLabel)")
                            .font(.system(size: 10.5))
                            .foregroundColor(.white.opacity(0.6))
                    }

                    Spacer()

                    Button {
                        timerMgr.repeatLastTimer()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .bold))
                            Text("再来一轮")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.14))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        timerMgr.dismissAlert()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("关闭")
                                .font(.system(size: 11.5, weight: .bold))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(Color.orange)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

            case .downloadComplete(let file):
                HStack(spacing: 10) {
                    // Draggable file chip: user can drag the new download straight out of the notch!
                    NativeMultiFileDragSource(
                        urls: [file.url],
                        dragPreviewImage: file.icon,
                        onDoubleClick: {
                            NSWorkspace.shared.activateFileViewerSelecting([file.url])
                        }
                    ) {
                        HStack(spacing: 8) {
                            Image(nsImage: file.icon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 28, height: 28)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(file.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("按住可直接拖出上传")
                                    .font(.system(size: 10))
                                    .foregroundColor(.cyan.opacity(0.85))
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }

                    Spacer(minLength: 4)

                    Button {
                        ShelfManager.shared.addFiles([file.url])
                        controller.expandImmediately(tab: .shelf)
                    } label: {
                        Text("+ 暂存")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.cyan)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.cyan.opacity(0.16))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([file.url])
                        controller.collapseImmediately()
                    } label: {
                        Text("访达")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.11))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        controller.collapseImmediately()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white.opacity(0.6))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.09))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
    }

    @ViewBuilder
    private func albumArtThumbnail(size: CGFloat, cornerRadius: CGFloat) -> some View {
        ZStack {
            if let art = media.artwork {
                Image(nsImage: art)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(0.16))
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }

    // MARK: - Expanded Full Dashboard

    private var expandedDashboardView: some View {
        let cameraGap = min(210, max(160, controller.currentNotchSize.width + 6))
        return VStack(spacing: 8) {
            HStack(spacing: 0) {
                HStack(spacing: 4) {
                    tabButton(.media, icon: "play.circle.fill", badge: timerMgr.hasActiveCountdown ? timerMgr.formattedRemaining : nil)
                    tabButton(.shelf, icon: "tray.and.arrow.down.fill", badge: shelf.items.isEmpty ? nil : "\(shelf.items.count)")
                    Spacer(minLength: 0)
                }
                .padding(.leading, 8)
                .frame(maxWidth: .infinity)

                Spacer().frame(width: cameraGap)

                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    if let audioBadge = controller.activeAudioBadge {
                        AudioFlipRingBadgeView(info: audioBadge, flipAngle: controller.audioBadgeFlipAngle, size: 21)
                    } else if media.hasActiveMedia {
                        AudioWaveBarsView(isPlaying: media.isPlaying, tintColor: media.accentColor)
                            .frame(width: 17, height: 13)
                    }
                    if caffeinate.isActive {
                        Image(systemName: "cup.and.saucer.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.orange)
                            .help("防休眠已开启")
                    }
                    Button {
                        controller.collapseImmediately()
                        SettingsWindowController.shared.show()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 11, weight: .semibold))
                            Text("设置")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.11))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity)
            }
            .frame(height: 32)
            .padding(.top, 2)

            Group {
                switch controller.activeTab {
                case .media:
                    MediaAndToolsTabView(onCollapseRequested: {
                        controller.collapseImmediately()
                    })
                case .shelf:
                    FileShelfTabView()
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func tabButton(_ tab: NotchTab, icon: String, badge: String?) -> some View {
        let selected = (controller.activeTab == tab)
        return Button {
            if tab == .shelf {
                ShelfManager.shared.pruneMissingFiles()
            }
            withAnimation(.easeInOut(duration: 0.15)) {
                controller.activeTab = tab
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(tab == .media ? "媒体" : "暂存")
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                if let badge = badge {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(selected ? Color.orange.opacity(0.35) : Color.white.opacity(0.18))
                        .clipShape(Capsule())
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundColor(selected ? .white : .white.opacity(0.58))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(selected ? Color.white.opacity(0.15) : Color.clear)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func waveOrAudioBadgeSlot(hoverScale: CGFloat, swipeDX: CGFloat, swipeOpacity: Double) -> some View {
        ZStack {
            if let audioBadge = controller.activeAudioBadge {
                AudioFlipRingBadgeView(info: audioBadge, flipAngle: controller.audioBadgeFlipAngle, size: 21.5)
                    .scaleEffect(hoverScale)
                    .transition(.scale(scale: 0.55).combined(with: .opacity))
            } else {
                AudioWaveBarsView(isPlaying: media.isPlaying, tintColor: media.accentColor)
                    .frame(width: 17, height: 14)
                    .scaleEffect(hoverScale)
                    .offset(x: swipeDX)
                    .opacity(swipeOpacity)
                    .transition(.scale(scale: 0.65).combined(with: .opacity))
            }
        }
    }
}

enum BatteryTierColor {
    static let green = Color(red: 0.20, green: 0.86, blue: 0.40)  // > 30%
    static let yellow = Color(red: 1.00, green: 0.84, blue: 0.04) // 16% ~ 30%
    static let red = Color(red: 1.00, green: 0.27, blue: 0.23)    // <= 15%

    static func color(for ratio: Double) -> Color {
        if ratio <= 0.15 {
            return red
        } else if ratio <= 0.30 {
            return yellow
        } else {
            return green
        }
    }
}

/// 3D Y-axis Coin-Flip Audio Connection Ring Badge:
/// Front (0°): Red/Yellow/Green Battery Ring (device battery ratio) + Device Silhouette (MacBook / AirPods / Headphones / Display)
/// Back (180°): Green Volume Ring (live output volume ratio) + Green Checkmark (or Orange Zero-Dot + Muted Slash Icon at 0 volume!)
struct AudioFlipRingBadgeView: View {
    let info: AudioOutputPillInfo
    let flipAngle: Double
    let size: CGFloat

    private let ringGreen = BatteryTierColor.green

    private var batteryRingColor: Color {
        BatteryTierColor.color(for: info.batteryRatio)
    }

    private var deviceSymbolFontSize: CGFloat {
        // Wide aspect symbols like laptopcomputer / display look cleaner slightly smaller inside the ring
        if info.icon == "laptopcomputer" || info.icon == "display" {
            return size * 0.41
        }
        return size * 0.46
    }

    var body: some View {
        let battColor = batteryRingColor
        AudioCoinFlipContainer(
            angle: flipAngle,
            front: ZStack {
                Circle()
                    .stroke(battColor.opacity(0.24), lineWidth: 2.2)

                Circle()
                    .trim(from: 0, to: max(0.06, info.batteryRatio))
                    .stroke(
                        battColor,
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                Image(systemName: info.icon)
                    .font(.system(size: deviceSymbolFontSize, weight: .semibold))
                    .foregroundColor(.white)
            },
            back: ZStack {
                if info.isMutedOrZeroVolume {
                    // 0-Volume / Muted clear distinction: dim amber ring + 12-o'clock 0-mark dot + muted speaker slash
                    Circle()
                        .stroke(Color.orange.opacity(0.28), lineWidth: 2.2)

                    Circle()
                        .trim(from: 0, to: 0.015)
                        .stroke(
                            Color.orange,
                            style: StrokeStyle(lineWidth: 2.4, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))

                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: size * 0.43, weight: .bold))
                        .foregroundColor(.orange)
                } else {
                    // Audible Volume: green arc proportional to current system volume + crisp green checkmark
                    Circle()
                        .stroke(ringGreen.opacity(0.24), lineWidth: 2.2)

                    Circle()
                        .trim(from: 0, to: max(0.06, info.volumeRatio))
                        .stroke(
                            ringGreen,
                            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))

                    Image(systemName: "checkmark")
                        .font(.system(size: size * 0.44, weight: .black))
                        .foregroundColor(ringGreen)
                }
            }
        )
        .frame(width: size, height: size)
    }
}

private struct AudioCoinFlipContainer<Front: View, Back: View>: View, Animatable {
    var angle: Double
    let front: Front
    let back: Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let clamped = min(180.0, max(0.0, angle))
        let rad = clamped * .pi / 180.0
        let showingBack = clamped >= 90.0
        let scaleX = max(0.001, CGFloat(abs(cos(rad))))
        let scaleY = 1.0 + 0.05 * CGFloat(sin(rad))

        ZStack {
            if showingBack {
                back
            } else {
                front
            }
        }
        .scaleEffect(x: scaleX, y: scaleY, anchor: .center)
    }
}

/// Apple-HIG style mini circular countdown progress ring
struct TimerCircularRingView: View {
    let progress: Double
    let isRunning: Bool
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.orange.opacity(0.24), lineWidth: 2.0)

            if isRunning {
                Circle()
                    .trim(from: 0, to: max(0.05, progress))
                    .stroke(
                        Color.orange,
                        style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            } else {
                Image(systemName: "pause.fill")
                    .font(.system(size: size * 0.48, weight: .bold))
                    .foregroundColor(.orange)
            }
        }
        .frame(width: size, height: size)
    }
}
