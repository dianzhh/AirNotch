import Foundation
import Combine
import ServiceManagement

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard
    private var calibrationResetWorkItem: DispatchWorkItem?

    @Published var notchWidthOffset: Double {
        didSet {
            defaults.set(notchWidthOffset, forKey: "notchWidthOffset")
            triggerCalibrationPreview()
        }
    }

    @Published var notchHeightOffset: Double {
        didSet {
            defaults.set(notchHeightOffset, forKey: "notchHeightOffset")
            triggerCalibrationPreview()
        }
    }

    @Published var hoverDelaySeconds: Double {
        didSet {
            defaults.set(hoverDelaySeconds, forKey: "hoverDelaySeconds")
        }
    }

    @Published var exitCollapseDelaySeconds: Double {
        didSet {
            defaults.set(exitCollapseDelaySeconds, forKey: "exitCollapseDelaySeconds")
        }
    }

    @Published var enableTrackChangePill: Bool {
        didSet {
            defaults.set(enableTrackChangePill, forKey: "enableTrackChangePill")
        }
    }

    @Published var enableMusicLiveActivity: Bool {
        didSet {
            defaults.set(enableMusicLiveActivity, forKey: "enableMusicLiveActivity")
        }
    }

    @Published var enablePowerPill: Bool {
        didSet {
            defaults.set(enablePowerPill, forKey: "enablePowerPill")
        }
    }

    @Published var enableAudioOutputPill: Bool {
        didSet {
            defaults.set(enableAudioOutputPill, forKey: "enableAudioOutputPill")
        }
    }

    @Published var enableDownloadPill: Bool {
        didSet {
            defaults.set(enableDownloadPill, forKey: "enableDownloadPill")
        }
    }

    @Published var enableTrackpadGestures: Bool {
        didSet {
            defaults.set(enableTrackpadGestures, forKey: "enableTrackpadGestures")
        }
    }

    /// false = right of main notch (default), true = left of main notch
    @Published var detachedBubbleOnLeft: Bool {
        didSet {
            defaults.set(detachedBubbleOnLeft, forKey: "detachedBubbleOnLeft")
        }
    }

    /// false = [Cover | Camera | Wave] (default), true = [Wave | Camera | Cover]
    @Published var swapCompactWings: Bool {
        didSet {
            defaults.set(swapCompactWings, forKey: "swapCompactWings")
        }
    }

    @Published var suppressInFullscreen: Bool {
        didSet {
            defaults.set(suppressInFullscreen, forKey: "suppressInFullscreen")
        }
    }

    /// false = Mode A (backlight 0.0, instant wake without triggering immediate lock screen)
    /// true  = Mode B (hardware display sleep via IODisplayWrangler, follows system lock policy)
    @Published var screenOffUseSystemSleep: Bool {
        didSet {
            defaults.set(screenOffUseSystemSleep, forKey: "screenOffUseSystemSleep")
        }
    }

    @Published var showMenuBarIcon: Bool {
        didSet {
            defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon")
        }
    }

    @Published var launchAtLogin: Bool {
        didSet {
            updateLaunchAtLogin(launchAtLogin)
        }
    }

    /// Transient visual outline shown briefly when user adjusts black frame sliders
    @Published var isCalibratingNotch: Bool = false

    private init() {
        defaults.register(defaults: [
            "notchWidthOffset": 0.0,
            "notchHeightOffset": 0.0,
            "hoverDelaySeconds": 0.28,
            "exitCollapseDelaySeconds": 0.40,
            "enableMusicLiveActivity": true,
            "enableTrackChangePill": true,
            "enablePowerPill": true,
            "enableAudioOutputPill": true,
            "enableDownloadPill": true,
            "enableTrackpadGestures": true,
            "detachedBubbleOnLeft": false,
            "swapCompactWings": false,
            "suppressInFullscreen": false,
            "screenOffUseSystemSleep": false,
            "showMenuBarIcon": true
        ])

        self.notchWidthOffset = defaults.double(forKey: "notchWidthOffset")
        self.notchHeightOffset = defaults.double(forKey: "notchHeightOffset")
        self.hoverDelaySeconds = max(0.05, min(1.2, defaults.double(forKey: "hoverDelaySeconds")))
        let rawExit = defaults.object(forKey: "exitCollapseDelaySeconds") != nil
            ? defaults.double(forKey: "exitCollapseDelaySeconds")
            : 0.40
        self.exitCollapseDelaySeconds = max(0.10, min(1.50, rawExit))
        self.enableMusicLiveActivity = defaults.bool(forKey: "enableMusicLiveActivity")
        self.enableTrackChangePill = defaults.bool(forKey: "enableTrackChangePill")
        self.enablePowerPill = defaults.bool(forKey: "enablePowerPill")
        self.enableAudioOutputPill = defaults.bool(forKey: "enableAudioOutputPill")
        self.enableDownloadPill = defaults.bool(forKey: "enableDownloadPill")
        self.enableTrackpadGestures = defaults.bool(forKey: "enableTrackpadGestures")
        self.detachedBubbleOnLeft = defaults.bool(forKey: "detachedBubbleOnLeft")
        self.swapCompactWings = defaults.bool(forKey: "swapCompactWings")
        self.suppressInFullscreen = defaults.bool(forKey: "suppressInFullscreen")
        self.screenOffUseSystemSleep = defaults.bool(forKey: "screenOffUseSystemSleep")
        self.showMenuBarIcon = defaults.bool(forKey: "showMenuBarIcon")
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func resetNotchSize() {
        notchWidthOffset = 0.0
        notchHeightOffset = 0.0
    }

    func triggerCalibrationPreview() {
        isCalibratingNotch = true
        calibrationResetWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.isCalibratingNotch = false
        }
        calibrationResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            // Ignore when running unbundled from command line
        }
    }
}
