import AppKit
import Combine

struct MediaBridgePayload: Decodable {
    let type: String?
    let pid: Int32?
    let bundleId: String?
    let appName: String?
    let isPlaying: Bool?
    let title: String?
    let artist: String?
    let album: String?
    let duration: Double?
    let elapsedTime: Double?
    let playbackRate: Double?
    let timestamp: Double?
    let artworkBase64: String?
    let artworkSame: Bool?
    let artworkClear: Bool?
}

final class MediaManager: ObservableObject {
    static let shared = MediaManager()

    @Published private(set) var title: String = ""
    @Published private(set) var artist: String = ""
    @Published private(set) var album: String = ""
    @Published private(set) var appName: String = ""
    @Published private(set) var bundleId: String = ""
    @Published private(set) var pid: Int32 = 0
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var duration: Double = 0
    @Published private(set) var displayedElapsed: Double = 0
    @Published private(set) var artwork: NSImage? = nil
    @Published private(set) var accentColor: NSColor = NSColor(calibratedWhite: 0.92, alpha: 1.0)
    @Published private(set) var trackRevision: Int = 0

    var hasActiveMedia: Bool {
        !title.isEmpty || !appName.isEmpty
    }

    var onTrackChangedSneakPeek: (() -> Void)?

    private var baseElapsed: Double = 0
    private var baseTimestamp: Double = Date().timeIntervalSince1970
    private var playbackRate: Double = 0
    private var lastTrackKey: String = ""
    private var hasReceivedInitialSnapshot = false
    private var isPanelExpanded = false

    private var bridgeProcess: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var readBuffer = Data()
    private var progressTimer: Timer?
    private var isShuttingDown = false

    private init() {}

    func start() {
        guard bridgeProcess == nil else { return }
        guard let paths = locateBridgeResources() else {
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = [paths.scriptPath, paths.dylibPath, "loop"]

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        // Discard stderr to /dev/null so 64KB kernel pipe buffer never fills up and deadlocks MediaBridge
        proc.standardError = FileHandle.nullDevice

        stdinHandle = inPipe.fileHandleForWriting
        stdoutHandle = outPipe.fileHandleForReading

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.consumeStdoutChunk(chunk)
        }

        proc.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self, !self.isShuttingDown else { return }
                self.stdoutHandle?.readabilityHandler = nil
                self.bridgeProcess = nil
                self.stdinHandle = nil
                self.stdoutHandle = nil
                // Auto-recover after 3s if bridge unexpectedly died
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    guard let self = self, !self.isShuttingDown else { return }
                    self.start()
                }
            }
        }

        do {
            try proc.run()
            bridgeProcess = proc
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
        }
    }

    func stop() {
        isShuttingDown = true
        stopProgressTimer()
        stdoutHandle?.readabilityHandler = nil
        sendRawCommand("quit")
        try? stdinHandle?.close()
        if let proc = bridgeProcess, proc.isRunning {
            proc.terminate()
        }
        bridgeProcess = nil
    }

    /// Strict 0% idle CPU policy: progress timer ONLY runs while the expanded notch panel is visible AND playing.
    func setPanelExpanded(_ expanded: Bool) {
        isPanelExpanded = expanded
        if expanded {
            displayedElapsed = computeLiveElapsed()
            updateProgressTimerState()
        } else {
            stopProgressTimer()
        }
    }

    func togglePlayPause() {
        sendRawCommand("toggle")
    }

    func nextTrack() {
        sendRawCommand("next")
    }

    func previousTrack() {
        sendRawCommand("prev")
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(duration > 0 ? duration : seconds, seconds))
        baseElapsed = clamped
        baseTimestamp = Date().timeIntervalSince1970
        displayedElapsed = clamped
        sendRawCommand(String(format: "seek %.2f", clamped))
    }

    func activateSourceApp() {
        if pid > 0, let app = NSRunningApplication(processIdentifier: pid) {
            app.activate()
            return
        }
        if !bundleId.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func sendRawCommand(_ cmd: String) {
        guard let handle = stdinHandle, let data = (cmd + "\n").data(using: .utf8) else { return }
        try? handle.write(contentsOf: data)
    }

    private func consumeStdoutChunk(_ chunk: Data) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.readBuffer.append(chunk)
            while let nlIndex = self.readBuffer.firstIndex(of: 0x0A) {
                let lineData = self.readBuffer.subdata(in: 0..<nlIndex)
                self.readBuffer.removeSubrange(0...nlIndex)
                if !lineData.isEmpty {
                    self.handleJSONLine(lineData)
                }
            }
        }
    }

    private func handleJSONLine(_ data: Data) {
        guard let payload = try? JSONDecoder().decode(MediaBridgePayload.self, from: data) else {
            return
        }

        let newTitle = payload.title ?? ""
        let newArtist = payload.artist ?? ""
        let newPlaying = payload.isPlaying ?? false

        self.pid = payload.pid ?? 0
        self.bundleId = payload.bundleId ?? ""
        self.appName = payload.appName ?? ""
        self.title = newTitle
        self.artist = newArtist
        self.album = payload.album ?? ""
        self.isPlaying = newPlaying
        self.duration = max(0, payload.duration ?? 0)
        self.baseElapsed = max(0, payload.elapsedTime ?? 0)
        self.playbackRate = payload.playbackRate ?? (newPlaying ? 1.0 : 0.0)
        self.baseTimestamp = payload.timestamp ?? Date().timeIntervalSince1970

        if payload.artworkClear == true {
            self.artwork = nil
            self.accentColor = NSColor(calibratedWhite: 0.92, alpha: 1.0)
        } else if let b64 = payload.artworkBase64,
                  let imgData = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  let img = NSImage(data: imgData) {
            self.artwork = img
            self.accentColor = img.dominantVibrantColor()
        }

        if isPanelExpanded {
            self.displayedElapsed = computeLiveElapsed()
        } else {
            self.displayedElapsed = self.baseElapsed
        }

        updateProgressTimerState()

        let trackKey = "\(newTitle)|\(newArtist)"
        if hasReceivedInitialSnapshot {
            if !newTitle.isEmpty && trackKey != lastTrackKey {
                lastTrackKey = trackKey
                trackRevision &+= 1
                if newPlaying && AppSettings.shared.enableTrackChangePill && !isPanelExpanded {
                    onTrackChangedSneakPeek?()
                }
            }
        } else {
            hasReceivedInitialSnapshot = true
            lastTrackKey = trackKey
        }
    }

    private func computeLiveElapsed() -> Double {
        guard isPlaying && playbackRate > 0 else {
            return min(duration > 0 ? duration : baseElapsed, baseElapsed)
        }
        let delta = max(0, Date().timeIntervalSince1970 - baseTimestamp) * playbackRate
        let val = baseElapsed + delta
        return duration > 0 ? min(duration, val) : val
    }

    private func updateProgressTimerState() {
        if isPanelExpanded && isPlaying && duration > 0 {
            guard progressTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.displayedElapsed = self.computeLiveElapsed()
            }
            timer.tolerance = 0.15
            RunLoop.main.add(timer, forMode: .common)
            progressTimer = timer
        } else {
            stopProgressTimer()
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func locateBridgeResources() -> (scriptPath: String, dylibPath: String)? {
        let fm = FileManager.default
        if let resURL = Bundle.main.resourceURL {
            let s = resURL.appendingPathComponent("mediabridge.pl").path
            let d = resURL.appendingPathComponent("MediaBridge.dylib").path
            if fm.fileExists(atPath: s) && fm.fileExists(atPath: d) {
                return (s, d)
            }
        }
        // Fallback when launched directly from Swift build directory
        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let candidates = [
            execDir,
            URL(fileURLWithPath: fm.currentDirectoryPath),
            URL(fileURLWithPath: "/Users/dianzh/mycode/tools/AirNotch")
        ]
        for base in candidates {
            let s1 = base.appendingPathComponent("MediaBridge/mediabridge.pl").path
            let d1 = base.appendingPathComponent("build/MediaBridge.dylib").path
            if fm.fileExists(atPath: s1) && fm.fileExists(atPath: d1) {
                return (s1, d1)
            }
        }
        return nil
    }
}
