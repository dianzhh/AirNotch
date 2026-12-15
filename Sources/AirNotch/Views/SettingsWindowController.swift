import AppKit
import SwiftUI

final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private override init() {
        super.init()
    }

    func show() {
        if let win = window {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 486, height: 860),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "AirNotch 偏好设置"
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = NSHostingView(rootView: SettingsFormView())

        self.window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        AppSettings.shared.isCalibratingNotch = false
    }

    func saveSnapshotAndClose(to path: String) {
        show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let win = self?.window, let view = win.contentView else { return }
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
            }
            win.close()
            win.orderOut(nil)
            AppSettings.shared.isCalibratingNotch = false
        }
    }
}

private struct SettingsFormView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var controller = NotchPanelController.shared

    private var baseSizeText: String {
        if let m = NotchGeometry.currentMetrics() {
            return "\(Int(m.baseWidth)) × \(Int(m.baseHeight)) pt"
        }
        return "179 × 32 pt"
    }

    private var effectiveSizeText: String {
        "\(Int(controller.currentNotchSize.width)) × \(Int(controller.currentNotchSize.height)) pt"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. Notch Black Frame Size Fine-Tune
                GroupBox(label: Label("刘海黑框大小校准（拖动滑块时顶部显示青色校准框）", systemImage: "viewfinder")) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("系统检测基准：\(baseSizeText)")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("当前生效：\(effectiveSizeText)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            Button("重置默认") {
                                settings.resetNotchSize()
                            }
                            .controlSize(.small)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("宽度微调")
                                Spacer()
                                Button("-1") { settings.notchWidthOffset = max(-40, settings.notchWidthOffset - 1) }
                                    .controlSize(.mini)
                                Text(String(format: "%+.0f pt", settings.notchWidthOffset))
                                    .font(.system(.body, design: .monospaced))
                                    .frame(width: 56, alignment: .trailing)
                                Button("+1") { settings.notchWidthOffset = min(100, settings.notchWidthOffset + 1) }
                                    .controlSize(.mini)
                            }
                            Slider(value: $settings.notchWidthOffset, in: -40...100, step: 1)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("高度微调")
                                Spacer()
                                Button("-1") { settings.notchHeightOffset = max(-10, settings.notchHeightOffset - 1) }
                                    .controlSize(.mini)
                                Text(String(format: "%+.0f pt", settings.notchHeightOffset))
                                    .font(.system(.body, design: .monospaced))
                                    .frame(width: 56, alignment: .trailing)
                                Button("+1") { settings.notchHeightOffset = min(16, settings.notchHeightOffset + 1) }
                                    .controlSize(.mini)
                            }
                            Slider(value: $settings.notchHeightOffset, in: -10...16, step: 1)
                        }

                        if settings.notchHeightOffset > 4 {
                            Text("提示：高度向下增加超过 +4 pt 时可能碰到最大化浏览器的标签页上边缘。")
                                .font(.system(size: 11))
                                .foregroundColor(.orange)
                        }
                    }
                    .padding(8)
                }

                // 2. Hover Delay & Capsule Notifications
                GroupBox(label: Label("悬停展开与灵动胶囊", systemImage: "cursorarrow.motionlines")) {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("移入刘海黑块停顿展开时间")
                                Spacer()
                                Text("\(Int(round(settings.hoverDelaySeconds * 1000))) ms")
                                    .font(.system(.body, design: .monospaced))
                            }
                            Slider(value: $settings.hoverDelaySeconds, in: 0.05...1.00, step: 0.05)
                            Text("鼠标划过顶栏未停满该时长不会误触展开；拖文件靠近刘海会立即展开暂存架。")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("移出展开面板延迟收起时间")
                                Spacer()
                                Text("\(Int(round(settings.exitCollapseDelaySeconds * 1000))) ms")
                                    .font(.system(.body, design: .monospaced))
                            }
                            Slider(value: $settings.exitCollapseDelaySeconds, in: 0.10...1.50, step: 0.05)
                            Text("点击底部/边缘按钮（如一键熄屏）手滑移出边界时不会立刻缩回，移回面板内即自动取消收起。")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }

                        Divider()

                        Toggle("有活跃媒体时常驻显示紧凑小岛（左封面 + 右音频波纹）", isOn: $settings.enableMusicLiveActivity)
                        Toggle("切歌 / 切换视频时短暂展开歌名胶囊", isOn: $settings.enableTrackChangePill)
                        Toggle("耳机 / 音频输出切换时在波纹处翻转显示电量与音量圆环", isOn: $settings.enableAudioOutputPill)
                        Toggle("下载目录（~/Downloads）新文件完成时弹出直拖卡片", isOn: $settings.enableDownloadPill)
                        Toggle("插拔电源或电量低于 20% 时弹出状态胶囊", isOn: $settings.enablePowerPill)
                        Toggle("启用刘海触控板双指手势（卡片滑动切歌、上推收起）", isOn: $settings.enableTrackpadGestures)
                        Toggle("全屏应用 / 全屏看视频时免打扰（暂停弹窗与边缘展开）", isOn: $settings.suppressInFullscreen)

                        Divider()

                        HStack {
                            Text("分体倒计时胶囊位置")
                            Spacer()
                            Picker("", selection: $settings.detachedBubbleOnLeft) {
                                Text("主岛左侧").tag(true)
                                Text("主岛右侧").tag(false)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 170)
                        }

                        HStack {
                            Text("紧凑小岛左右翼布局")
                            Spacer()
                            Picker("", selection: $settings.swapCompactWings) {
                                Text("左封面·右波纹").tag(false)
                                Text("左右互换").tag(true)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 190)
                        }
                    }
                    .padding(8)
                }

                // 3. One-Click Screen Off Mode
                GroupBox(label: Label("一键熄屏行为（不休眠不断网）", systemImage: "moon.stars")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("左键点击「一键熄屏」时：", selection: $settings.screenOffUseSystemSleep) {
                            Text("关背光免密秒亮（动鼠标/键盘直接回桌面，不进锁屏）").tag(false)
                            Text("系统级显示器下电（遵循系统设置锁屏，外接屏同黑）").tag(true)
                        }
                        .pickerStyle(.radioGroup)

                        Text("技巧：面板上的「一键熄屏」按钮支持右键点击，右键会直接触发上面另一种模式。")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                }

                // 4. System Integration
                GroupBox(label: Label("系统与启动", systemImage: "gearshape")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("在系统菜单栏显示快捷图标", isOn: $settings.showMenuBarIcon)
                        Toggle("登录 macOS 时自动启动 AirNotch", isOn: $settings.launchAtLogin)

                        Divider()

                        HStack {
                            Button("立即展开刘海面板预览") {
                                NotchPanelController.shared.expandImmediately()
                            }
                            Spacer()
                            Button(role: .destructive) {
                                NSApp.terminate(nil)
                            } label: {
                                Text("退出 AirNotch")
                            }
                        }
                    }
                    .padding(8)
                }
            }
            .padding(18)
        }
        .frame(width: 486, height: 860)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
