import SwiftUI
import AppKit

struct MediaAndToolsTabView: View {
    let onCollapseRequested: () -> Void

    @ObservedObject private var media = MediaManager.shared
    @ObservedObject private var controller = NotchPanelController.shared
    @ObservedObject private var audioOut = AudioDeviceManager.shared
    @ObservedObject private var caffeinate = CaffeinateManager.shared
    @ObservedObject private var timerMgr = QuickTimerManager.shared
    @ObservedObject private var power = PowerMonitor.shared
    @ObservedObject private var settings = AppSettings.shared

    @State private var showCustomTimerInput = false
    @State private var customMinutes: Double = 20

    private var ambientAccent: Color {
        media.hasActiveMedia ? Color(nsColor: media.accentColor) : Color.white
    }

    var body: some View {
        VStack(spacing: 10) {
            // Upper card: Option-Card Carousel Slot + Global Media Player with Album Keyline & Ambient Tint
            HStack(spacing: 12) {
                // Artwork button (click to jump to active player app)
                Button {
                    media.activateSourceApp()
                } label: {
                    ZStack {
                        if let art = media.artwork {
                            Image(nsImage: art)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            LinearGradient(
                                colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: media.isPlaying ? "waveform" : "music.note")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundColor(.white.opacity(0.6))
                        }
                    }
                    .frame(width: 68, height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.15), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
                .help(media.appName.isEmpty ? "当前无活跃播放器" : "点击切换到 \(media.appName)")

                // Track info, audio output router & interactive seek bar
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(media.title.isEmpty ? "暂无播放媒体" : media.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        // Persistent Volume Status Icon (click to unfold safe Volume Bar; scroll locked until unfolded!)
                        PersistentVolumeTogglePill(
                            audioManager: audioOut,
                            isExpanded: controller.isVolumeBarExpanded,
                            onToggleExpand: {
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                                    controller.isVolumeBarExpanded.toggle()
                                }
                            },
                            onQuickMuteToggle: {
                                audioOut.toggleMute(showTopRing: true)
                            }
                        )

                        // One-Click Audio Output Router (AirPlay / Headphones / Speakers — purely switches device, no accidental scroll!)
                        AudioOutputPopupButton(audioManager: audioOut)

                        if !media.appName.isEmpty {
                            Text(media.appName)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.white.opacity(0.75))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color.white.opacity(0.11))
                                .clipShape(Capsule())
                        }
                    }

                    Text(subtitleText)
                        .font(.system(size: 11.5))
                        .foregroundColor(.white.opacity(0.60))
                        .lineLimit(1)

                    // Row 3: Either Safe Unfolded Volume Bar (scroll-armed + 1-click mute) OR Playback Progress + Transport
                    if controller.isVolumeBarExpanded {
                        ArmedVolumeControlBar(
                            audioManager: audioOut,
                            onCollapseBar: {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                    controller.isVolumeBarExpanded = false
                                }
                            }
                        )
                        .frame(height: 24)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    } else {
                        HStack(spacing: 10) {
                            if media.duration > 1 {
                                Text(formatTime(media.displayedElapsed))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.54))

                                GeometryReader { geo in
                                    let ratio = min(1.0, max(0.0, media.displayedElapsed / max(1.0, media.duration)))
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.white.opacity(0.16))
                                            .frame(height: 4)
                                        Capsule()
                                            .fill(media.hasActiveMedia ? ambientAccent : Color.white.opacity(0.9))
                                            .frame(width: max(4, geo.size.width * ratio), height: 4)
                                    }
                                    .frame(maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onEnded { val in
                                                let pct = min(1.0, max(0.0, val.location.x / max(1.0, geo.size.width)))
                                                media.seek(to: pct * media.duration)
                                            }
                                    )
                                }
                                .frame(height: 14)

                                Text(formatTime(media.duration))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.54))
                            } else {
                                Spacer(minLength: 0)
                            }

                            HStack(spacing: 10) {
                                transportButton("backward.fill", size: 12) {
                                    controller.commitAnimatedTrackSwipe(isNext: false)
                                }
                                transportButton(media.isPlaying ? "pause.fill" : "play.fill", size: 14) {
                                    media.togglePlayPause()
                                }
                                transportButton("forward.fill", size: 12) {
                                    controller.commitAnimatedTrackSwipe(isNext: true)
                                }
                            }
                        }
                        .frame(height: 24)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
            }
            .padding(10)
                .background(
                    ZStack {
                        Color(white: 0.09)
                        if media.hasActiveMedia {
                            LinearGradient(
                                colors: [
                                    ambientAccent.opacity(0.24),
                                    ambientAccent.opacity(0.06),
                                    Color.clear
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        }
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(
                            media.hasActiveMedia ? ambientAccent.opacity(0.28) : Color.white.opacity(0.09),
                            lineWidth: 0.9
                        )
                )
                .scaleEffect(1.0 - min(0.03, abs(controller.cardSwipeOffset) / 2600.0))
                .offset(x: controller.cardSwipeOffset)
                .opacity(controller.cardSwipeOpacity)
            .background {
                // Exact-height recessed slot & directional track-switch cue strictly behind the solid card
                if controller.cardSwipeDirectionHint != 0 || abs(controller.cardSwipeOffset) > 2 {
                    let hintProgress = min(1.0, max(0.25, Double(abs(controller.cardSwipeOffset)) / 56.0))
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.035))
                        .overlay(
                            HStack {
                                if controller.cardSwipeDirectionHint > 0 {
                                    VStack(spacing: 3) {
                                        Image(systemName: "backward.end.fill")
                                            .font(.system(size: 12, weight: .bold))
                                        Text("上一首")
                                            .font(.system(size: 10, weight: .semibold))
                                    }
                                    .foregroundColor(ambientAccent)
                                    .opacity(hintProgress)
                                    .scaleEffect(0.86 + 0.14 * hintProgress)
                                    .frame(width: 58)

                                    Spacer(minLength: 0)
                                } else if controller.cardSwipeDirectionHint < 0 {
                                    Spacer(minLength: 0)

                                    VStack(spacing: 3) {
                                        Image(systemName: "forward.end.fill")
                                            .font(.system(size: 12, weight: .bold))
                                        Text("下一首")
                                            .font(.system(size: 10, weight: .semibold))
                                    }
                                    .foregroundColor(ambientAccent)
                                    .opacity(hintProgress)
                                    .scaleEffect(0.86 + 0.14 * hintProgress)
                                    .frame(width: 58)
                                }
                            }
                        )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Lower Quick Utilities Bar: Caffeinate + One-Click Screen Off + Countdown Timer + Battery
            HStack(spacing: 8) {
                Button {
                    caffeinate.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: caffeinate.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(caffeinate.isActive ? "防休眠中" : "防休眠")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundColor(caffeinate.isActive ? .black : .white.opacity(0.88))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(caffeinate.isActive ? Color.orange : Color.white.opacity(0.09))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("保持屏幕常亮与系统不休眠")

                DualClickArea(
                    onLeftClick: {
                        onCollapseRequested()
                        ScreenOffManager.shared.triggerPrimary()
                    },
                    onRightClick: {
                        onCollapseRequested()
                        ScreenOffManager.shared.triggerAlternate()
                    }
                ) {
                    HStack(spacing: 5) {
                        Image(systemName: "moon.stars.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.cyan)
                        Text(settings.screenOffUseSystemSleep ? "熄屏(锁屏)" : "一键熄屏")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.9))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.09))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .help("左键：\(settings.screenOffUseSystemSleep ? "系统熄屏(锁屏)" : "关背光免密秒亮(不休眠)")｜右键：切换另一种模式")

                timerSection

                Spacer(minLength: 0)

                let battColor = power.isChargingOrAC
                    ? BatteryTierColor.green
                    : BatteryTierColor.color(for: Double(power.percentage) / 100.0)
                let battIcon: String = {
                    if power.isChargingOrAC { return "bolt.fill" }
                    if power.percentage <= 15 { return "battery.25percent" }
                    if power.percentage <= 40 { return "battery.50percent" }
                    if power.percentage <= 80 { return "battery.75percent" }
                    return "battery.100percent"
                }()

                HStack(spacing: 4) {
                    Image(systemName: battIcon)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(battColor)
                    Text("\(power.percentage)%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(power.percentage <= 30 && !power.isChargingOrAC ? battColor : .white.opacity(0.75))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var timerSection: some View {
        if timerMgr.isAlerting {
            Button {
                timerMgr.dismissAlert()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text("时间到 · 点击关闭")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundColor(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
        } else if timerMgr.hasActiveCountdown {
            HStack(spacing: 6) {
                TimerCircularRingView(
                    progress: timerMgr.progressRatio,
                    isRunning: timerMgr.isRunning,
                    size: 12
                )
                Text(timerMgr.formattedRemaining)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                Button {
                    timerMgr.pauseOrResume()
                } label: {
                    Image(systemName: timerMgr.isRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.85))
                }
                .buttonStyle(.plain)

                Button {
                    timerMgr.cancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.20))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else if showCustomTimerInput {
            HStack(spacing: 5) {
                Button("-") { customMinutes = max(1, customMinutes - 5) }
                    .buttonStyle(.plain)
                    .foregroundColor(.white.opacity(0.8))
                Text("\(Int(customMinutes))分")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.orange)
                Button("+") { customMinutes = min(180, customMinutes + 5) }
                    .buttonStyle(.plain)
                    .foregroundColor(.white.opacity(0.8))
                Button("开始") {
                    timerMgr.start(minutes: Int(customMinutes))
                    showCustomTimerInput = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.cyan)
                Button {
                    showCustomTimerInput = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5))
                        .foregroundColor(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else {
            HStack(spacing: 4) {
                Image(systemName: "timer")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.65))
                ForEach([5, 15, 25], id: \.self) { mins in
                    Button("\(mins)m") {
                        timerMgr.start(minutes: mins)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                Button {
                    showCustomTimerInput = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.7))
                        .padding(4)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("自定义倒计时分钟数")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private var subtitleText: String {
        if !media.artist.isEmpty && !media.album.isEmpty {
            return "\(media.artist) · \(media.album)"
        } else if !media.artist.isEmpty {
            return media.artist
        } else if !media.appName.isEmpty {
            return "来自 \(media.appName)（双指左右滑可切集）"
        }
        return "在浏览器播放 B站 / YouTube 或打开音乐软件即可控制"
    }

    private func transportButton(_ icon: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(0.12))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Native AppKit NSMenu Audio Output Switcher (100% reliable inside Non-Activating NSPanel)

private struct AudioOutputPopupButton: View {
    @ObservedObject var audioManager: AudioDeviceManager

    var body: some View {
        let icon = audioManager.currentDevice?.iconName ?? "speaker.wave.2.fill"
        let name = audioManager.currentDevice?.name ?? "音频输出"
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 7.5, weight: .bold))
        }
        .foregroundColor(.cyan)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.cyan.opacity(0.14))
        .clipShape(Capsule())
        .overlay(AudioOutputMenuTriggerRepresentable(audioManager: audioManager))
        .help("当前输出设备：\(name)（点击切换耳机 / 扬声器）")
    }
}

// MARK: - Safe Persistent Volume Icon & Click-to-Expand Armed Volume Bar

private struct PersistentVolumeTogglePill: View {
    @ObservedObject var audioManager: AudioDeviceManager
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onQuickMuteToggle: () -> Void

    var body: some View {
        let muted = audioManager.isCurrentMuted || audioManager.currentVolume <= 0.005
        let pct = muted ? 0 : Int(round(audioManager.currentVolume * 100.0))
        let fgColor: Color = muted ? .orange : (isExpanded ? BatteryTierColor.green : .white.opacity(0.88))
        let bgColor: Color = muted
            ? Color.orange.opacity(isExpanded ? 0.26 : 0.16)
            : (isExpanded ? BatteryTierColor.green.opacity(0.20) : Color.white.opacity(0.11))

        DualClickArea(
            onLeftClick: onToggleExpand,
            onRightClick: onQuickMuteToggle
        ) {
            HStack(spacing: 3.5) {
                Image(systemName: audioManager.volumeSymbolName)
                    .font(.system(size: 10, weight: .semibold))
                Text(muted ? "静音" : "\(pct)%")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundColor(fgColor)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3)
            .background(
                ZStack {
                    Capsule(style: .circular)
                        .fill(bgColor)
                    if isExpanded {
                        Capsule(style: .circular)
                            .inset(by: 0.6)
                            .stroke(
                                muted ? Color.orange.opacity(0.60) : BatteryTierColor.green.opacity(0.60),
                                lineWidth: 0.9
                            )
                    }
                }
            )
        }
        .help("左键：展开/收起音量条（展开后支持滚轮调音）｜右键：一键静音/恢复")
    }
}

private struct ArmedVolumeControlBar: View {
    @ObservedObject var audioManager: AudioDeviceManager
    let onCollapseBar: () -> Void

    var body: some View {
        let muted = audioManager.isCurrentMuted || audioManager.currentVolume <= 0.005
        let effectiveRatio = muted ? 0.0 : min(1.0, max(0.0, audioManager.currentVolume))
        let pctText = muted ? "静音" : "\(Int(round(effectiveRatio * 100.0)))%"
        let barColor = muted ? Color.orange : BatteryTierColor.green

        HStack(spacing: 8) {
            // 1. One-Click Mute / Unmute Button
            Button {
                audioManager.toggleMute(showTopRing: true)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 10.5, weight: .bold))
                    Text(muted ? "取消静音" : "静音")
                        .font(.system(size: 10, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundColor(muted ? .black : .white.opacity(0.9))
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(muted ? Color.orange : Color.white.opacity(0.13))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("一键切换静音 / 恢复上次音量")

            // 2. Interactive Click / Drag / Scroll Volume Slider Track
            GeometryReader { geo in
                let w = max(12.0, geo.size.width)
                let fillW = max(6.0, w * effectiveRatio)
                let knobX = min(w - 5.5, max(5.5, w * effectiveRatio))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: 5)

                    if !muted && effectiveRatio > 0.005 {
                        Capsule()
                            .fill(barColor)
                            .frame(width: fillW, height: 5)
                    }

                    Circle()
                        .fill(muted ? Color.orange : Color.white)
                        .frame(width: 11, height: 11)
                        .shadow(color: Color.black.opacity(0.35), radius: 1.5, x: 0, y: 1)
                        .position(x: muted ? 5.5 : knobX, y: geo.size.height / 2.0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    ArmedVolumeSliderScrubberRepresentable(audioManager: audioManager)
                )
            }
            .frame(height: 18)

            // 3. Live Percentage Readout
            Text(pctText)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundColor(muted ? .orange : barColor)
                .frame(width: 34, alignment: .trailing)

            // 4. Disarm / Fold Back Button
            Button(action: onCollapseBar) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 20, height: 20)
                    .background(Color.white.opacity(0.13))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("收起音量条并重新锁定滚轮防误触")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.white.opacity(0.05))
        .clipShape(Capsule())
    }
}

private struct ArmedVolumeSliderScrubberRepresentable: NSViewRepresentable {
    let audioManager: AudioDeviceManager

    func makeNSView(context: Context) -> ArmedVolumeSliderNSView {
        let v = ArmedVolumeSliderNSView()
        v.audioManager = audioManager
        return v
    }

    func updateNSView(_ nsView: ArmedVolumeSliderNSView, context: Context) {
        nsView.audioManager = audioManager
    }
}

private final class ArmedVolumeSliderNSView: NSView {
    var audioManager: AudioDeviceManager?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        scrub(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        scrub(with: event)
    }

    private func scrub(with event: NSEvent) {
        guard bounds.width > 1 else { return }
        let loc = convert(event.locationInWindow, from: nil)
        let ratio = min(1.0, max(0.0, Double(loc.x / bounds.width)))
        audioManager?.setOutputVolume(ratio, showTopRing: true)
    }
}

private struct AudioOutputMenuTriggerRepresentable: NSViewRepresentable {
    let audioManager: AudioDeviceManager

    func makeNSView(context: Context) -> AudioMenuTriggerNSView {
        let v = AudioMenuTriggerNSView()
        v.audioManager = audioManager
        return v
    }

    func updateNSView(_ nsView: AudioMenuTriggerNSView, context: Context) {
        nsView.audioManager = audioManager
    }
}

private final class AudioMenuTriggerNSView: NSView {
    var audioManager: AudioDeviceManager?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard let mgr = audioManager else { return }
        mgr.refreshDevices(emitPillIfChanged: false)

        let menu = NSMenu(title: "音频输出设备")
        let header = NSMenuItem(title: "选择音频输出设备", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        for dev in mgr.outputDevices {
            let title = dev.batteryPercent != nil ? "\(dev.name) (\(dev.batteryPercent!)%)" : dev.name
            let item = NSMenuItem(title: title, action: #selector(selectDevice(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(dev.id)
            item.state = (dev.id == mgr.currentOutputID) ? .on : .off
            if let img = NSImage(systemSymbolName: dev.iconName, accessibilityDescription: dev.name) {
                img.isTemplate = true
                item.image = img
            }
            menu.addItem(item)
        }

        NotchPanelController.shared.isMenuPopupOpen = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
        NotchPanelController.shared.isMenuPopupOpen = false
    }

    @objc private func selectDevice(_ sender: NSMenuItem) {
        let id = UInt32(sender.tag)
        audioManager?.setDefaultOutputDevice(id)
    }
}
