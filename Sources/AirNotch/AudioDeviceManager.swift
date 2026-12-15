import AppKit
import CoreAudio
import AudioToolbox
import Combine
import IOKit
import IOKit.ps

struct AudioOutputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
    let transportType: UInt32
    let iconName: String
    let batteryPercent: Int?
}

struct AudioOutputPillInfo: Equatable {
    let deviceID: AudioDeviceID
    let icon: String
    let deviceName: String
    let batteryRatio: Double      // 0.0 .. 1.0 (device battery or 1.0 for mains-powered)
    var volumeRatio: Double       // 0.0 .. 1.0 (live system output volume)
    var isMutedOrZeroVolume: Bool // true when muted or volume <= 0.5%
}

final class AudioDeviceManager: ObservableObject {
    static let shared = AudioDeviceManager()

    @Published private(set) var outputDevices: [AudioOutputDevice] = []
    @Published private(set) var currentOutputID: AudioDeviceID = 0
    @Published private(set) var currentDevice: AudioOutputDevice?
    @Published private(set) var currentVolume: Double = 0.5
    @Published private(set) var isCurrentMuted: Bool = false

    var onOutputDeviceChangedPill: ((AudioOutputPillInfo) -> Void)?

    private let listenerQueue = DispatchQueue(label: "com.dianzh.airnotch.coreaudio")
    private var isStarted = false
    private var lastReportedDeviceID: AudioDeviceID?
    private var suppressNextPill = false
    private var lastAudibleVolume: Double = 0.45
    private var watchedVolumeDeviceID: AudioDeviceID = 0
    private var volumeListenerBlock: AudioObjectPropertyListenerBlock?
    private var muteListenerBlock: AudioObjectPropertyListenerBlock?

    var volumeSymbolName: String {
        if isCurrentMuted || currentVolume <= 0.005 {
            return "speaker.slash.fill"
        } else if currentVolume < 0.34 {
            return "speaker.wave.1.fill"
        } else if currentVolume < 0.67 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }

    private init() {}

    func start() {
        guard !isStarted else { return }
        isStarted = true
        refreshDevices(emitPillIfChanged: false)

        var defaultOutAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultOutAddr,
            listenerQueue
        ) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refreshDevices(emitPillIfChanged: true)
            }
        }

        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddr,
            listenerQueue
        ) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refreshDevices(emitPillIfChanged: true)
            }
        }
    }

    func setDefaultOutputDevice(_ deviceID: AudioDeviceID) {
        guard deviceID != 0, deviceID != currentOutputID else { return }
        var newID = deviceID
        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defAddr,
            0,
            nil,
            size,
            &newID
        )
        if status == noErr {
            refreshDevices(emitPillIfChanged: true)
        }
    }

    func refreshDevices(emitPillIfChanged: Bool) {
        let defID = queryDefaultOutputDeviceID()
        let batteries = queryAccessoryBatteries()

        var propAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propAddr,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propAddr,
            0,
            nil,
            &dataSize,
            &ids
        ) == noErr else {
            return
        }

        var list: [AudioOutputDevice] = []
        for id in ids {
            guard outputChannelCount(for: id) > 0 else { continue }
            let name = deviceName(for: id)
            guard !name.isEmpty else { continue }
            let transport = deviceTransportType(for: id)
            let icon = iconForDevice(name: name, transport: transport)
            let batt = matchBattery(for: name, in: batteries)
            list.append(AudioOutputDevice(
                id: id,
                name: name,
                transportType: transport,
                iconName: icon,
                batteryPercent: batt
            ))
        }

        self.outputDevices = list
        self.currentOutputID = defID
        let active = list.first(where: { $0.id == defID }) ?? list.first
        self.currentDevice = active
        installPerDeviceVolumeListeners(for: defID)
        syncCurrentVolumeState()

        if emitPillIfChanged,
           AppSettings.shared.enableAudioOutputPill,
           let prev = lastReportedDeviceID,
           prev != defID,
           let active = active {
            onOutputDeviceChangedPill?(buildBadgeInfo(for: active))
        }
        lastReportedDeviceID = defID
    }

    func buildBadgeInfo(for device: AudioOutputDevice) -> AudioOutputPillInfo {
        let battRatio: Double
        if let batt = device.batteryPercent {
            battRatio = min(1.0, max(0.0, Double(batt) / 100.0))
        } else if device.iconName == "laptopcomputer" {
            // Match macOS Battery Widget: built-in MacBook icon displays the Mac's own battery proportion
            battRatio = min(1.0, max(0.0, Double(PowerMonitor.shared.percentage) / 100.0))
        } else {
            battRatio = 1.0
        }

        let vol = queryVolumeState(for: device.id)
        return AudioOutputPillInfo(
            deviceID: device.id,
            icon: device.iconName,
            deviceName: device.name,
            batteryRatio: battRatio,
            volumeRatio: vol.volume,
            isMutedOrZeroVolume: vol.isMutedOrZero
        )
    }

    /// Queries real-time hardware/virtual master output volume (0.0..1.0) and mute flag via CoreAudio.
    func queryVolumeState(for deviceID: AudioDeviceID) -> (volume: Double, isMutedOrZero: Bool) {
        guard deviceID != 0 else { return (0.5, false) }

        var isMuted = false
        var muteVal: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr),
           AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &muteSize, &muteVal) == noErr {
            isMuted = (muteVal != 0)
        }

        var vol: Float32 = -1
        var volSize = UInt32(MemoryLayout<Float32>.size)
        var vmvAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &vmvAddr),
           AudioObjectGetPropertyData(deviceID, &vmvAddr, 0, nil, &volSize, &vol) == noErr,
           vol >= 0 {
            let clamped = min(1.0, max(0.0, Double(vol)))
            return (clamped, isMuted || clamped <= 0.005)
        }

        // Fallback: average channel 0 / 1+2 scalar volume if device doesn't expose VirtualMainVolume
        var sum: Double = 0
        var count = 0
        for ch: UInt32 in [0, 1, 2] {
            var chVol: Float32 = 0
            var chSize = UInt32(MemoryLayout<Float32>.size)
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: ch
            )
            if AudioObjectHasProperty(deviceID, &chAddr),
               AudioObjectGetPropertyData(deviceID, &chAddr, 0, nil, &chSize, &chVol) == noErr {
                sum += Double(chVol)
                count += 1
                if ch == 0 { break }
            }
        }

        if count > 0 {
            let avg = min(1.0, max(0.0, sum / Double(count)))
            return (avg, isMuted || avg <= 0.005)
        }
        // Fixed-volume digital output (e.g. HDMI without CEC software volume): treat as 100% unmuted unless muted
        return (isMuted ? 0.0 : 1.0, isMuted)
    }

    func syncCurrentVolumeState() {
        let devID = currentOutputID != 0 ? currentOutputID : queryDefaultOutputDeviceID()
        guard devID != 0 else { return }
        let st = queryVolumeState(for: devID)
        currentVolume = st.volume
        isCurrentMuted = st.isMutedOrZero
        if !st.isMutedOrZero && st.volume > 0.02 {
            lastAudibleVolume = st.volume
        }
    }

    private func installPerDeviceVolumeListeners(for deviceID: AudioDeviceID) {
        guard deviceID != 0, deviceID != watchedVolumeDeviceID else { return }

        if watchedVolumeDeviceID != 0 {
            if let vBlock = volumeListenerBlock {
                var vmvAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(watchedVolumeDeviceID, &vmvAddr, listenerQueue, vBlock)
            }
            if let mBlock = muteListenerBlock {
                var muteAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(watchedVolumeDeviceID, &muteAddr, listenerQueue, mBlock)
            }
        }

        watchedVolumeDeviceID = deviceID

        let onPropChange: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.syncCurrentVolumeState()
            }
        }
        volumeListenerBlock = onPropChange
        muteListenerBlock = onPropChange

        var vmvAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &vmvAddr) {
            AudioObjectAddPropertyListenerBlock(deviceID, &vmvAddr, listenerQueue, onPropChange)
        }

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            AudioObjectAddPropertyListenerBlock(deviceID, &muteAddr, listenerQueue, onPropChange)
        }
    }

    /// Sets exact output volume (0.0..1.0), automatically handling mute/unmute and live UI state.
    func setOutputVolume(_ rawTarget: Double, showTopRing: Bool = true) {
        let devID = currentOutputID != 0 ? currentOutputID : queryDefaultOutputDeviceID()
        guard devID != 0 else { return }

        let target = min(1.0, max(0.0, rawTarget))
        let shouldMute = (target <= 0.005)
        if !shouldMute && target > 0.02 {
            lastAudibleVolume = target
        }

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(devID, &muteAddr) {
            var muteVal: UInt32 = shouldMute ? 1 : 0
            let muteSize = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectSetPropertyData(devID, &muteAddr, 0, nil, muteSize, &muteVal)
        }

        var rawVol = Float32(target)
        let volSize = UInt32(MemoryLayout<Float32>.size)
        var vmvAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var didSet = false
        if AudioObjectHasProperty(devID, &vmvAddr) {
            didSet = (AudioObjectSetPropertyData(devID, &vmvAddr, 0, nil, volSize, &rawVol) == noErr)
        }
        if !didSet {
            for ch: UInt32 in [0, 1, 2] {
                var chAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: ch
                )
                if AudioObjectHasProperty(devID, &chAddr) {
                    if AudioObjectSetPropertyData(devID, &chAddr, 0, nil, volSize, &rawVol) == noErr {
                        didSet = true
                        if ch == 0 { break }
                    }
                }
            }
        }

        currentVolume = target
        isCurrentMuted = shouldMute

        if showTopRing {
            NotchPanelController.shared.showLiveVolumeRingFeedback(
                deviceID: devID,
                icon: currentDevice?.iconName ?? "speaker.wave.2.fill",
                deviceName: currentDevice?.name ?? "Audio",
                volumeRatio: target,
                isMutedOrZero: shouldMute
            )
        }
    }

    /// One-click mute / unmute toggle that remembers and restores the user's last audible volume level.
    func toggleMute(showTopRing: Bool = true) {
        syncCurrentVolumeState()
        if isCurrentMuted || currentVolume <= 0.005 {
            let restore = max(0.10, lastAudibleVolume)
            setOutputVolume(restore, showTopRing: showTopRing)
        } else {
            if currentVolume > 0.02 {
                lastAudibleVolume = currentVolume
            }
            let devID = currentOutputID != 0 ? currentOutputID : queryDefaultOutputDeviceID()
            guard devID != 0 else { return }

            var muteAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(devID, &muteAddr) {
                var muteVal: UInt32 = 1
                let muteSize = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectSetPropertyData(devID, &muteAddr, 0, nil, muteSize, &muteVal) == noErr {
                    isCurrentMuted = true
                    if showTopRing {
                        NotchPanelController.shared.showLiveVolumeRingFeedback(
                            deviceID: devID,
                            icon: currentDevice?.iconName ?? "speaker.wave.2.fill",
                            deviceName: currentDevice?.name ?? "Audio",
                            volumeRatio: 0.0,
                            isMutedOrZero: true
                        )
                    }
                    return
                }
            }
            // Fallback for devices without hardware mute flag: drop volume to 0 while keeping lastAudibleVolume
            setOutputVolume(0.0, showTopRing: showTopRing)
        }
    }

    /// Fine-tunes the current default output device's master volume by `delta` (-1.0 .. +1.0) via CoreAudio
    /// and updates the top-right volume ring indicator in real time.
    func stepOutputVolume(by delta: Double) {
        syncCurrentVolumeState()
        let baseVol = isCurrentMuted ? 0.0 : currentVolume
        setOutputVolume(baseVol + delta, showTopRing: true)
    }

    // MARK: - CoreAudio C Property Helpers

    private func queryDefaultOutputDeviceID() -> AudioDeviceID {
        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defAddr, 0, nil, &size, &defID)
        return defID
    }

    private func outputChannelCount(for id: AudioDeviceID) -> Int {
        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &streamAddr, 0, nil, &streamSize) == noErr,
              streamSize >= MemoryLayout<AudioBufferList>.size else {
            return 0
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(streamSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }
        guard AudioObjectGetPropertyData(id, &streamAddr, 0, nil, &streamSize, rawPtr) == noErr else {
            return 0
        }
        let abl = UnsafeMutableAudioBufferListPointer(rawPtr.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func deviceName(for id: AudioDeviceID) -> String {
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanagedName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanagedName) { ptr in
            AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfStr = unmanagedName?.takeUnretainedValue() else {
            return ""
        }
        return cfStr as String
    }

    private func deviceTransportType(for id: AudioDeviceID) -> UInt32 {
        var transAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &transAddr, 0, nil, &size, &transport)
        return transport
    }

    private func iconForDevice(name: String, transport: UInt32) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") || lower.contains("headphone") || lower.contains("耳机") || lower.contains("buds") {
            return "headphones"
        }
        if lower.contains("macbook") {
            return "laptopcomputer"
        }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "display"
        case kAudioDeviceTransportTypeUSB:
            return "hifispeaker.fill"
        default:
            return "hifispeaker.fill"
        }
    }

    /// Reads connected accessory battery levels via TCC-free IOKit power sources & HID registry
    private func queryAccessoryBatteries() -> [String: Int] {
        var result: [String: Int] = [:]

        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any],
                      let name = desc[kIOPSNameKey as String] as? String,
                      let cur = desc[kIOPSCurrentCapacityKey as String] as? Int else {
                    continue
                }
                let type = desc[kIOPSTypeKey as String] as? String ?? ""
                if type != (kIOPSInternalBatteryType as String) {
                    result[name.lowercased()] = cur
                }
            }
        }
        return result
    }

    private func matchBattery(for deviceName: String, in map: [String: Int]) -> Int? {
        let low = deviceName.lowercased()
        if let exact = map[low] { return exact }
        for (k, v) in map {
            if k.contains(low) || low.contains(k) {
                return v
            }
        }
        return nil
    }
}
