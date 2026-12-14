import AppKit
import Combine
import Darwin

private var gTermSignalSource: DispatchSourceSignal?
private var gIntSignalSource: DispatchSourceSignal?

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Prevent duplicate instances: if already running, ask it to show Settings or exit
        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            let others = running.filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if let existing = others.first {
                existing.activate()
                NSApp.terminate(nil)
                return
            }
        }

        NSApp.setActivationPolicy(.accessory)
        installSignalSafetyHandlers()

        PowerMonitor.shared.start()
        AudioDeviceManager.shared.start()
        DownloadsMonitor.shared.start()
        MediaManager.shared.start()
        NotchPanelController.shared.setup()
        installIPCCommandObserver()

        AppSettings.shared.$showMenuBarIcon
            .receive(on: DispatchQueue.main)
            .sink { [weak self] show in
                self?.updateStatusItem(visible: show)
            }
            .store(in: &cancellables)

        if CommandLine.arguments.contains("--open-settings") {
            SettingsWindowController.shared.show()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ScreenOffManager.shared.emergencyRestoreOnExit()
        CaffeinateManager.shared.disable()
        DownloadsMonitor.shared.stop()
        MediaManager.shared.stop()
    }

    // MARK: - Menu Bar Optional Icon

    private func updateStatusItem(visible: Bool) {
        if visible {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let btn = item.button {
                let img = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "AirNotch")
                img?.isTemplate = true
                btn.image = img
                btn.toolTip = "AirNotch"
            }
            let menu = NSMenu()
            menu.addItem(withTitle: "展开刘海面板", action: #selector(menuExpandNotch), keyEquivalent: "")
            menu.addItem(NSMenuItem.separator())
            menu.addItem(withTitle: "一键熄屏（免密秒亮）", action: #selector(menuScreenOffInstant), keyEquivalent: "")
            menu.addItem(withTitle: "系统熄屏（显示器休眠）", action: #selector(menuScreenOffHardware), keyEquivalent: "")
            menu.addItem(withTitle: "切换防休眠（咖啡因）", action: #selector(menuToggleCaffeinate), keyEquivalent: "")
            menu.addItem(NSMenuItem.separator())
            menu.addItem(withTitle: "偏好设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
            menu.addItem(NSMenuItem.separator())
            menu.addItem(withTitle: "退出 AirNotch", action: #selector(menuQuit), keyEquivalent: "q")
            for mi in menu.items {
                mi.target = self
            }
            item.menu = menu
            statusItem = item
        } else if let existing = statusItem {
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
        }
    }

    @objc private func menuExpandNotch() {
        NotchPanelController.shared.expandImmediately()
    }

    @objc private func menuScreenOffInstant() {
        NotchPanelController.shared.collapseImmediately()
        ScreenOffManager.shared.scheduleScreenOff(useHardwareSleep: false)
    }

    @objc private func menuScreenOffHardware() {
        NotchPanelController.shared.collapseImmediately()
        ScreenOffManager.shared.scheduleScreenOff(useHardwareSleep: true)
    }

    @objc private func menuToggleCaffeinate() {
        CaffeinateManager.shared.toggle()
    }

    @objc private func menuOpenSettings() {
        SettingsWindowController.shared.show()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    private func installIPCCommandObserver() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.dianzh.airnotch.command"),
            object: nil,
            queue: .main
        ) { note in
            guard let action = note.object as? String ?? (note.userInfo?["action"] as? String) else { return }
            switch action {
            case "expand":
                NotchPanelController.shared.expandImmediately()
            case "hover.on":
                NotchPanelController.shared.setSimulatedHover(true)
            case "hover.off":
                NotchPanelController.shared.setSimulatedHover(false)
            case "expand.shelf":
                NotchPanelController.shared.expandImmediately(tab: .shelf)
            case "collapse":
                NotchPanelController.shared.collapseImmediately()
            case "sneakpeek.track":
                NotchPanelController.shared.showSneakPeek(.trackChange, duration: 2.5)
            case "sneakpeek.power":
                NotchPanelController.shared.showSneakPeek(
                    .power(PowerPillInfo(icon: "bolt.fill", title: "已连接电源", percentage: PowerMonitor.shared.percentage, isWarning: false)),
                    duration: 2.5
                )
            case "timer.test2s":
                QuickTimerManager.shared.startSeconds(2)
            case "timer.start15m":
                QuickTimerManager.shared.start(minutes: 15)
            case "timer.cancel":
                QuickTimerManager.shared.cancel()
            case "timer.dismiss":
                QuickTimerManager.shared.dismissAlert()
            case "audio.testpill":
                if let dev = AudioDeviceManager.shared.currentDevice {
                    NotchPanelController.shared.showAudioConnectionBadge(
                        AudioDeviceManager.shared.buildBadgeInfo(for: dev)
                    )
                }
            case "audio.test.stage1":
                let icon = (note.userInfo?["icon"] as? String) ?? (AudioDeviceManager.shared.currentDevice?.iconName ?? "airpodspro")
                let batt = (note.userInfo?["battery"] as? Double) ?? 0.68
                let devID = AudioDeviceManager.shared.currentOutputID
                let vol = AudioDeviceManager.shared.queryVolumeState(for: devID)
                NotchPanelController.shared.showAudioConnectionBadge(
                    AudioOutputPillInfo(
                        deviceID: devID,
                        icon: icon,
                        deviceName: "Test",
                        batteryRatio: batt,
                        volumeRatio: vol.volume,
                        isMutedOrZeroVolume: vol.isMutedOrZero
                    ),
                    initialFlipAngle: 0.0,
                    autoFlipAndDismiss: false
                )
            case "audio.test.stage2":
                let volRatio = (note.userInfo?["volume"] as? Double) ?? 0.56
                let muted = (note.userInfo?["muted"] as? Bool) ?? false
                NotchPanelController.shared.showAudioConnectionBadge(
                    AudioOutputPillInfo(
                        deviceID: AudioDeviceManager.shared.currentOutputID,
                        icon: "airpodspro",
                        deviceName: "Test",
                        batteryRatio: 0.68,
                        volumeRatio: volRatio,
                        isMutedOrZeroVolume: muted
                    ),
                    initialFlipAngle: 180.0,
                    autoFlipAndDismiss: false
                )
            case "audio.test.clear":
                NotchPanelController.shared.clearAudioConnectionBadge()
            case "caffeinate.on":
                CaffeinateManager.shared.enable()
            case "caffeinate.off":
                CaffeinateManager.shared.disable()
            case "screenoff.instant":
                NotchPanelController.shared.collapseImmediately()
                ScreenOffManager.shared.activateBacklightZeroInstantWake()
            case "screenoff.wake":
                ScreenOffManager.shared.wakeFromBacklightZero()
            case "shelf.add":
                if let path = note.userInfo?["path"] as? String {
                    ShelfManager.shared.addFiles([URL(fileURLWithPath: path)])
                }
            case "shelf.clear":
                ShelfManager.shared.clearAll()
            case "settings":
                SettingsWindowController.shared.show()
            case "snapshot.notch":
                if let path = note.userInfo?["path"] as? String {
                    NotchPanelController.shared.saveSnapshot(to: path)
                }
            case "snapshot.settings":
                if let path = note.userInfo?["path"] as? String {
                    SettingsWindowController.shared.saveSnapshotAndClose(to: path)
                }
            case "notch.offset":
                if let w = note.userInfo?["w"] as? Double { AppSettings.shared.notchWidthOffset = w }
                if let h = note.userInfo?["h"] as? Double { AppSettings.shared.notchHeightOffset = h }
            case "notch.reset":
                AppSettings.shared.resetNotchSize()
            case "music.liveactivity":
                if let enabled = note.userInfo?["enabled"] as? Bool {
                    AppSettings.shared.enableMusicLiveActivity = enabled
                }
            case "bubble.left":
                if let onLeft = note.userInfo?["left"] as? Bool {
                    AppSettings.shared.detachedBubbleOnLeft = onLeft
                }
            case "wings.swap":
                if let swap = note.userInfo?["swap"] as? Bool {
                    AppSettings.shared.swapCompactWings = swap
                }
            case "swipe.drag":
                if let dx = note.userInfo?["dx"] as? Double {
                    NotchPanelController.shared.updateCardDragProgress(CGFloat(dx))
                }
            case "swipe.cancel":
                NotchPanelController.shared.cancelCardDrag()
            case "swipe.next":
                NotchPanelController.shared.commitAnimatedTrackSwipe(isNext: true)
            case "swipe.prev":
                NotchPanelController.shared.commitAnimatedTrackSwipe(isNext: false)
            case "media.toggle":
                MediaManager.shared.togglePlayPause()
            default:
                break
            }
        }
    }

    private func installSignalSafetyHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSrc.setEventHandler {
            ScreenOffManager.shared.emergencyRestoreOnExit()
            CaffeinateManager.shared.disable()
            MediaManager.shared.stop()
            exit(0)
        }
        termSrc.resume()
        gTermSignalSource = termSrc

        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intSrc.setEventHandler {
            ScreenOffManager.shared.emergencyRestoreOnExit()
            CaffeinateManager.shared.disable()
            MediaManager.shared.stop()
            exit(0)
        }
        intSrc.resume()
        gIntSignalSource = intSrc
    }
}

@main
enum AirNotchMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
