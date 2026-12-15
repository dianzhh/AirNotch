import AppKit
import Combine
import IOKit
import IOKit.pwr_mgt
import IOKit.ps
import UserNotifications

// MARK: - 1. Caffeinate (Prevent Idle Sleep)

final class CaffeinateManager: ObservableObject {
    static let shared = CaffeinateManager()

    @Published private(set) var isActive: Bool = false

    private var displayAssertionID: IOPMAssertionID = 0
    private var systemAssertionID: IOPMAssertionID = 0

    private init() {}

    func toggle() {
        if isActive {
            disable()
        } else {
            enable()
        }
    }

    func enable() {
        guard !isActive else { return }
        let reason = "AirNotch Keep Awake" as CFString
        let r1 = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &displayAssertionID
        )
        let r2 = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &systemAssertionID
        )
        if r1 == kIOReturnSuccess || r2 == kIOReturnSuccess {
            isActive = true
        }
    }

    func disable() {
        guard isActive else { return }
        if displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }
        if systemAssertionID != 0 {
            IOPMAssertionRelease(systemAssertionID)
            systemAssertionID = 0
        }
        isActive = false
    }

    /// Temporarily releases ONLY PreventUserIdleDisplaySleep when the user explicitly requests hardware display sleep,
    /// while keeping PreventUserIdleSystemSleep active so background tasks keep running.
    func suspendDisplayAssertionForManualSleep() {
        guard isActive, displayAssertionID != 0 else { return }
        IOPMAssertionRelease(displayAssertionID)
        displayAssertionID = 0
    }

    /// Automatically restores PreventUserIdleDisplaySleep when the screen wakes back up if Caffeinate is still active.
    func restoreDisplayAssertionAfterWakeIfNeeded() {
        guard isActive, displayAssertionID == 0 else { return }
        let reason = "AirNotch Keep Awake" as CFString
        _ = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &displayAssertionID
        )
    }
}

// MARK: - 2. One-Click Screen Off (Without System Sleep)

private final class BlackoutShieldWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class ScreenOffManager: ObservableObject {
    static let shared = ScreenOffManager()

    @Published private(set) var isScreenBlanked: Bool = false

    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private var fnGetBrightness: GetBrightnessFn?
    private var fnSetBrightness: SetBrightnessFn?

    private var savedBrightnessByDisplay: [CGDirectDisplayID: Float] = [:]
    private var shieldWindows: [NSWindow] = []
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var initialMouseLoc: NSPoint = .zero
    private var isMouseWakeArmed: Bool = false
    private var lastObservedMouseLoc: NSPoint = .zero
    private var lastMouseMoveUptime: TimeInterval = 0
    private var quiescenceTimer: Timer?
    private var blankTimestamp: TimeInterval = 0
    private var previousFrontApp: NSRunningApplication?
    private var systemAwakeAssertionID: IOPMAssertionID = 0
    private var pendingWorkItem: DispatchWorkItem?
    private let emergencyKey = "AirNotch.emergencyRestoreBrightness"

    private init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) {
            if let symGet = dlsym(handle, "DisplayServicesGetBrightness") {
                fnGetBrightness = unsafeBitCast(symGet, to: GetBrightnessFn.self)
            }
            if let symSet = dlsym(handle, "DisplayServicesSetBrightness") {
                fnSetBrightness = unsafeBitCast(symSet, to: SetBrightnessFn.self)
            }
        }

        // Crash recovery: if previous session got SIGKILL'd while dimmed at 0, restore brightness
        recoverBrightnessIfStuckAtZero()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.releaseSystemAwakeAssertion()
            CaffeinateManager.shared.restoreDisplayAssertionAfterWakeIfNeeded()
        }
    }

    /// Primary click action (uses user's preferred default mode)
    func triggerPrimary() {
        if AppSettings.shared.screenOffUseSystemSleep {
            scheduleScreenOff(useHardwareSleep: true)
        } else {
            scheduleScreenOff(useHardwareSleep: false)
        }
    }

    /// Secondary / right-click action (uses the alternate mode)
    func triggerAlternate() {
        if AppSettings.shared.screenOffUseSystemSleep {
            scheduleScreenOff(useHardwareSleep: false)
        } else {
            scheduleScreenOff(useHardwareSleep: true)
        }
    }

    /// Schedules screen-off with intelligent mouse-quiescence stabilization so trailing hand-release motion
    /// or high-DPI wireless mouse settle jitter never immediately re-wakes the display!
    func scheduleScreenOff(useHardwareSleep: Bool) {
        pendingWorkItem?.cancel()
        quiescenceTimer?.invalidate()
        quiescenceTimer = nil

        if useHardwareSleep {
            // Mode B (Hardware Display Sleep): WindowServer wakes on any raw HID mouse packet,
            // so wait until the user's hand has actually finished releasing the mouse (380ms stillness after 0.65s, max 2.5s)
            // BEFORE firing `pmset displaysleepnow`!
            let startUptime = ProcessInfo.processInfo.systemUptime
            var lastLoc = NSEvent.mouseLocation
            var lastMovedAt = startUptime

            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] t in
                guard let self = self else {
                    t.invalidate()
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                let cur = NSEvent.mouseLocation
                if hypot(cur.x - lastLoc.x, cur.y - lastLoc.y) > 2.0 {
                    lastLoc = cur
                    lastMovedAt = now
                }
                let elapsed = now - startUptime
                let quietDuration = now - lastMovedAt
                if (elapsed >= 0.65 && quietDuration >= 0.38) || elapsed >= 2.50 {
                    t.invalidate()
                    self.quiescenceTimer = nil
                    self.activateHardwareDisplaySleep()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            quiescenceTimer = timer
        } else {
            // Mode A (Backlight 0.0 Instant Wake): Turn off backlight promptly (0.25s after click release),
            // and absorb trailing hand-release motion until mouse comes to a complete rest!
            let work = DispatchWorkItem { [weak self] in
                self?.activateBacklightZeroInstantWake()
            }
            pendingWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
    }

    /// Mode A: Backlight 0.0 + pitch-black shield -> 0 nit power off, NO macOS lock screen, instant wake on mouse/key!
    func activateBacklightZeroInstantWake() {
        guard !isScreenBlanked else { return }
        acquireSystemAwakeAssertion()

        savedBrightnessByDisplay.removeAll()
        for displayID in activeDisplayIDs() {
            var current: Float = 0.65
            if let getFn = fnGetBrightness, getFn(displayID, &current) == 0 {
                let safeVal = current < 0.08 ? 0.55 : current
                savedBrightnessByDisplay[displayID] = safeVal
                if displayID == CGMainDisplayID() {
                    UserDefaults.standard.set(safeVal, forKey: emergencyKey)
                }
            }
        }

        isScreenBlanked = true
        let now = ProcessInfo.processInfo.systemUptime
        let startLoc = NSEvent.mouseLocation
        initialMouseLoc = startLoc
        isMouseWakeArmed = false
        lastObservedMouseLoc = startLoc
        lastMouseMoveUptime = now
        blankTimestamp = now
        startMouseQuiescenceArmingTimer()
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFrontApp = front
        }

        // Put pitch-black shield window across every screen & hide cursor
        shieldWindows = NSScreen.screens.map { screen in
            let win = BlackoutShieldWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.backgroundColor = .black
            win.isOpaque = true
            win.hasShadow = false
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            win.ignoresMouseEvents = false
            win.acceptsMouseMovedEvents = true
            win.makeKeyAndOrderFront(nil)
            return win
        }

        NSApp.activate(ignoringOtherApps: true)
        NSCursor.hide()

        // Turn physical LED backlight completely OFF (0.0)
        if let setFn = fnSetBrightness {
            for displayID in activeDisplayIDs() {
                _ = setFn(displayID, 0.0)
            }
        }

        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .scrollWheel, .keyDown, .flagsChanged
        ]

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if self?.shouldWake(for: event) == true {
                self?.wakeFromBacklightZero()
                return nil
            }
            return event
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel
        ]) { [weak self] event in
            if self?.shouldWake(for: event) == true {
                DispatchQueue.main.async {
                    self?.wakeFromBacklightZero()
                }
            }
        }
    }

    func wakeFromBacklightZero() {
        guard isScreenBlanked else { return }
        isScreenBlanked = false
        isMouseWakeArmed = false
        quiescenceTimer?.invalidate()
        quiescenceTimer = nil

        if let local = localMonitor {
            NSEvent.removeMonitor(local)
            localMonitor = nil
        }
        if let global = globalMonitor {
            NSEvent.removeMonitor(global)
            globalMonitor = nil
        }

        restoreSavedBrightness()
        NSCursor.unhide()

        for win in shieldWindows {
            win.orderOut(nil)
        }
        shieldWindows.removeAll()

        if let prev = previousFrontApp, !prev.isTerminated {
            prev.activate()
        }
        previousFrontApp = nil
        NotchPanelController.shared.ensureVisible()

        releaseSystemAwakeAssertion()
    }

    /// Mode B: Hardware display power-off while keeping system awake (works on Apple Silicon via /usr/bin/pmset displaysleepnow,
    /// which holds com.apple.private.SkyLight.displaycontrol for SLSDisplayManagerRequestDisplaysIdle).
    func activateHardwareDisplaySleep() {
        acquireSystemAwakeAssertion()
        CaffeinateManager.shared.suspendDisplayAssertionForManualSleep()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["displaysleepnow"]
        do {
            try proc.run()
        } catch {
            // Fallback for legacy Intel systems if pmset ever fails to spawn
            let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/IOResources/IODisplayWrangler")
            if entry != IO_OBJECT_NULL {
                IORegistryEntrySetCFProperty(entry, "IORequestIdle" as CFString, kCFBooleanTrue)
                IOObjectRelease(entry)
            }
        }

        // Safety cleanup: if display did not enter/remain asleep (e.g. user moved mouse right away), don't leak assertions
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            if CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
                self?.releaseSystemAwakeAssertion()
                CaffeinateManager.shared.restoreDisplayAssertionAfterWakeIfNeeded()
            }
        }
    }

    func emergencyRestoreOnExit() {
        pendingWorkItem?.cancel()
        quiescenceTimer?.invalidate()
        quiescenceTimer = nil
        if isScreenBlanked {
            restoreSavedBrightness()
            NSCursor.unhide()
        }
        releaseSystemAwakeAssertion()
    }

    /// Short-lived post-blanking detector that absorbs trailing hand/mouse-release motion and arms mouse-move wake
    /// ONLY once the mouse has genuinely settled stationary for 450ms (after an initial 1.1s grace window), then stops itself (0% CPU).
    private func startMouseQuiescenceArmingTimer() {
        quiescenceTimer?.invalidate()
        let timer = Timer(timeInterval: 0.10, repeats: true) { [weak self] t in
            guard let self = self, self.isScreenBlanked else {
                t.invalidate()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let cur = NSEvent.mouseLocation
            if hypot(cur.x - self.lastObservedMouseLoc.x, cur.y - self.lastObservedMouseLoc.y) > 1.8 {
                self.lastObservedMouseLoc = cur
                self.lastMouseMoveUptime = now
            }
            let totalBlanked = now - self.blankTimestamp
            let quietFor = now - self.lastMouseMoveUptime
            if (totalBlanked >= 1.10 && quietFor >= 0.45) || totalBlanked >= 4.0 {
                self.initialMouseLoc = cur
                self.isMouseWakeArmed = true
                t.invalidate()
                self.quiescenceTimer = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        quiescenceTimer = timer
    }

    private func shouldWake(for event: NSEvent) -> Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - blankTimestamp
        if event.type == .mouseMoved || event.type == .leftMouseDragged {
            // Ignore trailing mouse glide until mouse has settled stationary, then require >= 38pt intentional sweep!
            guard isMouseWakeArmed else { return false }
            let cur = NSEvent.mouseLocation
            let dist = hypot(cur.x - initialMouseLoc.x, cur.y - initialMouseLoc.y)
            return dist >= 38.0
        }
        // Intentional keypress or mouse button click wakes immediately after 0.55s click-release guard
        return elapsed > 0.55
    }

    private func restoreSavedBrightness() {
        if let setFn = fnSetBrightness {
            for (displayID, val) in savedBrightnessByDisplay {
                _ = setFn(displayID, val)
            }
            if savedBrightnessByDisplay.isEmpty {
                _ = setFn(CGMainDisplayID(), 0.6)
            }
        }
        savedBrightnessByDisplay.removeAll()
        UserDefaults.standard.removeObject(forKey: emergencyKey)
    }

    private func recoverBrightnessIfStuckAtZero() {
        let backup = UserDefaults.standard.float(forKey: emergencyKey)
        guard backup > 0.05, let getFn = fnGetBrightness, let setFn = fnSetBrightness else { return }
        var cur: Float = 0.5
        if getFn(CGMainDisplayID(), &cur) == 0 && cur < 0.02 {
            _ = setFn(CGMainDisplayID(), backup)
        }
        UserDefaults.standard.removeObject(forKey: emergencyKey)
    }

    private func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 0 else { return [CGMainDisplayID()] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    private func acquireSystemAwakeAssertion() {
        guard systemAwakeAssertionID == 0 else { return }
        _ = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "AirNotch ScreenOff Keep System Awake" as CFString,
            &systemAwakeAssertionID
        )
    }

    private func releaseSystemAwakeAssertion() {
        if systemAwakeAssertionID != 0 {
            IOPMAssertionRelease(systemAwakeAssertionID)
            systemAwakeAssertionID = 0
        }
    }
}

// MARK: - 3. Zero-Polling Power / Battery Monitor

struct PowerPillInfo: Equatable {
    let icon: String
    let title: String
    let percentage: Int
    let isWarning: Bool
}

final class PowerMonitor: ObservableObject {
    static let shared = PowerMonitor()

    @Published private(set) var percentage: Int = 100
    @Published private(set) var isChargingOrAC: Bool = true

    var onPowerPillTriggered: ((PowerPillInfo) -> Void)?

    private var runLoopSource: CFRunLoopSource?
    private var lastACState: Bool?
    private var warned20 = false
    private var warned10 = false

    private init() {}

    func start() {
        guard runLoopSource == nil else { return }
        readCurrentPowerState(emitPill: false)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ context in
            guard let context = context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async {
                monitor.readCurrentPowerState(emitPill: true)
            }
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            runLoopSource = src
        }
    }

    private func readCurrentPowerState(emitPill: Bool) {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let cur = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 100
            let maxCap = max(1, desc[kIOPSMaxCapacityKey as String] as? Int ?? 100)
            let pct = Int(round(Double(cur) * 100.0 / Double(maxCap)))
            let powerState = desc[kIOPSPowerSourceStateKey as String] as? String ?? ""
            let onAC = (powerState == (kIOPSACPowerValue as String))

            self.percentage = pct
            self.isChargingOrAC = onAC

            if onAC {
                warned20 = false
                warned10 = false
            }

            if emitPill && AppSettings.shared.enablePowerPill {
                if let prevAC = lastACState, prevAC != onAC {
                    let info = PowerPillInfo(
                        icon: onAC ? "bolt.fill" : "battery.75percent",
                        title: onAC ? "已连接电源" : "使用电池供电",
                        percentage: pct,
                        isWarning: false
                    )
                    onPowerPillTriggered?(info)
                } else if !onAC && pct <= 10 && !warned10 {
                    warned10 = true
                    warned20 = true
                    onPowerPillTriggered?(PowerPillInfo(
                        icon: "battery.0percent",
                        title: "电量极低",
                        percentage: pct,
                        isWarning: true
                    ))
                } else if !onAC && pct <= 20 && !warned20 {
                    warned20 = true
                    onPowerPillTriggered?(PowerPillInfo(
                        icon: "battery.25percent",
                        title: "电量低于 20%",
                        percentage: pct,
                        isWarning: true
                    ))
                }
            }
            lastACState = onAC
            break
        }
    }
}

// MARK: - 4. Event-Driven Countdown Timer + Interactive Alert Mode (0% CPU when idle)

final class QuickTimerManager: ObservableObject {
    static let shared = QuickTimerManager()

    @Published private(set) var remainingSeconds: Int = 0
    @Published private(set) var totalSeconds: Int = 0
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var isAlerting: Bool = false
    @Published private(set) var overtimeSeconds: Int = 0
    @Published private(set) var lastConfiguredSeconds: Int = 15 * 60

    var onTimerAlertStarted: (() -> Void)?
    var onTimerAlertDismissed: (() -> Void)?

    private var endDate: Date?
    private var alertStartDate: Date?
    private var tickTimer: Timer?
    private var chimeCount: Int = 0
    private var didRequestNotifAuth = false

    private init() {}

    /// True whenever a countdown is running or paused (before completion)
    var hasActiveCountdown: Bool {
        totalSeconds > 0 && !isAlerting
    }

    var progressRatio: Double {
        guard totalSeconds > 0 else { return 0 }
        return min(1.0, max(0.0, Double(remainingSeconds) / Double(totalSeconds)))
    }

    var lastDurationLabel: String {
        if lastConfiguredSeconds >= 60 && lastConfiguredSeconds % 60 == 0 {
            return "\(lastConfiguredSeconds / 60)m"
        }
        return "\(lastConfiguredSeconds)s"
    }

    func start(minutes: Int) {
        let secs = max(1, minutes) * 60
        startSeconds(secs)
    }

    func startSeconds(_ secs: Int) {
        requestNotificationPermissionIfNeeded()
        isAlerting = false
        overtimeSeconds = 0
        alertStartDate = nil
        chimeCount = 0

        totalSeconds = max(1, secs)
        lastConfiguredSeconds = totalSeconds
        remainingSeconds = totalSeconds
        endDate = Date().addingTimeInterval(TimeInterval(totalSeconds))
        isRunning = true
        scheduleTick()
    }

    func repeatLastTimer() {
        let target = max(1, lastConfiguredSeconds)
        onTimerAlertDismissed?()
        startSeconds(target)
    }

    func dismissAlert() {
        guard isAlerting else { return }
        stopTick()
        isAlerting = false
        overtimeSeconds = 0
        totalSeconds = 0
        remainingSeconds = 0
        alertStartDate = nil
        onTimerAlertDismissed?()
    }

    func pauseOrResume() {
        if isAlerting {
            dismissAlert()
            return
        }
        guard totalSeconds > 0 else { return }
        if isRunning {
            if let end = endDate {
                remainingSeconds = max(0, Int(round(end.timeIntervalSinceNow)))
            }
            isRunning = false
            stopTick()
        } else if remainingSeconds > 0 {
            endDate = Date().addingTimeInterval(TimeInterval(remainingSeconds))
            isRunning = true
            scheduleTick()
        }
    }

    func cancel() {
        let wasAlerting = isAlerting
        stopTick()
        isRunning = false
        isAlerting = false
        overtimeSeconds = 0
        remainingSeconds = 0
        totalSeconds = 0
        endDate = nil
        alertStartDate = nil
        if wasAlerting {
            onTimerAlertDismissed?()
        }
    }

    var formattedRemaining: String {
        let m = remainingSeconds / 60
        let s = remainingSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    var formattedOvertime: String {
        let m = overtimeSeconds / 60
        let s = overtimeSeconds % 60
        return String(format: "+%02d:%02d", m, s)
    }

    private func scheduleTick() {
        stopTick()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.handleTick()
        }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        tickTimer = t
    }

    private func stopTick() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func handleTick() {
        if isAlerting {
            guard let start = alertStartDate else {
                dismissAlert()
                return
            }
            let elapsed = max(0, Int(round(Date().timeIntervalSince(start))))
            overtimeSeconds = elapsed

            // Ring every 2 seconds up to 5 chimes so headphone music never drowns out a single ding
            if elapsed > 0 && elapsed % 2 == 0 && chimeCount < 5 {
                chimeCount += 1
                playAlertChime()
            }

            // Auto-silence & collapse after 14s if user stepped away (system notification banner remains)
            if elapsed >= 14 {
                dismissAlert()
            }
            return
        }

        guard isRunning, let end = endDate else {
            stopTick()
            return
        }
        let left = Int(round(end.timeIntervalSinceNow))
        if left <= 0 {
            isRunning = false
            remainingSeconds = 0
            endDate = nil
            isAlerting = true
            overtimeSeconds = 0
            alertStartDate = Date()
            chimeCount = 1
            playAlertChime()
            postSystemNotificationFallback()
            onTimerAlertStarted?()
        } else {
            remainingSeconds = left
        }
    }

    private func playAlertChime() {
        if let hero = NSSound(named: NSSound.Name("Hero")) {
            hero.play()
        } else {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
    }

    private func requestNotificationPermissionIfNeeded() {
        guard !didRequestNotifAuth, Bundle.main.bundleIdentifier != nil else { return }
        didRequestNotifAuth = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func postSystemNotificationFallback() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "AirNotch 倒计时结束"
        content.body = "设定的 \(lastDurationLabel) 倒计时已到点。"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "airnotch.timer.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
