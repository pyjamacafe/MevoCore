import AppKit
import AVFoundation
import Foundation
import MevoCoreKit
import os

private let appLogger = Logger(subsystem: "com.mevocore.app", category: "ViewModel")

enum GridOverlayMode: String, CaseIterable, Identifiable {
    case none = "Off"
    case thirds = "Thirds"
    case crosshair = "Crosshair"

    var id: String { rawValue }
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case lensExposure = "Lens & Exp"
    case colorPTZ = "Color & PTZ"
    case presets = "Presets"

    var id: String { rawValue }
}

struct SnapshotBanner: Equatable {
    let url: URL
    let resolution: String
}

/// Isolated observable audio meter state so 20–25 Hz VU updates ONLY redraw the tiny
/// meter canvas and never invalidate the viewfinder, toolbar, or inspector controls.
@Observable
final class AudioMeterModel {
    var level: AudioLevelReading = AudioLevelReading()
}

@Observable
final class CameraViewModel {
    private enum DefaultsKey {
        static let width = "MevoCore.preferredWidth"
        static let height = "MevoCore.preferredHeight"
        static let fps = "MevoCore.preferredFPS"
        static let showMenuBarIcon = "MevoCore.showMenuBarIcon"
        static let checkUpdatesOnLaunch = "MevoCore.checkUpdatesOnLaunch"
    }

    // App Preferences & Background Lifecycle
    var showMenuBarIcon: Bool {
        didSet {
            UserDefaults.standard.set(showMenuBarIcon, forKey: DefaultsKey.showMenuBarIcon)
            syncActivationPolicy()
        }
    }
    var checkUpdatesOnLaunch: Bool {
        didSet {
            UserDefaults.standard.set(checkUpdatesOnLaunch, forKey: DefaultsKey.checkUpdatesOnLaunch)
        }
    }
    var isMainWindowVisible: Bool = true
    private var userPausedPreview: Bool = false

    // GitHub Releases Auto-Updater
    var availableUpdateRelease: GitHubRelease?
    var isCheckingUpdates: Bool = false
    var isInstallingUpdate: Bool = false
    var showUpdateSheet: Bool = false
    var updateStatusMessage: String?
    var updateErrorMessage: String?
    private let releaseUpdater = ReleaseUpdater()
    private var hasStarted: Bool = false

    // Connection & Device Info
    var isConnected: Bool = false
    var isBusy: Bool = false
    var deviceInfo: MevoDeviceInfo?
    var capabilities: CameraCapabilities = CameraCapabilities()
    var state: CameraState = CameraState()
    var presets: [CameraPreset] = []

    // Isolated high-frequency audio meter
    let audioMeter = AudioMeterModel()

    // Capture & Preview
    let captureSession = MevoCaptureSession()
    var isPreviewActive: Bool = false
    var isPreviewLoading: Bool = false
    var cameraAuthStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    var activeWidth: Int
    var activeHeight: Int
    var activeFPS: Double
    var gridOverlay: GridOverlayMode = .none
    var showFocusBoxOverlay: Bool = true
    var focusPulseID: Int = 0

    // UI Feedback
    var selectedTab: InspectorTab = .lensExposure
    var errorMessage: String?
    var statusMessage: String?
    var shutterFlash: Bool = false
    var lastSnapshot: SnapshotBanner?

    private let hardware = HardwareWorker()
    private let presetStore = PresetStore()
    private var hotPlugMonitor: USBHotPlugMonitor?
    private var statusClearTask: Task<Void, Never>?
    private var irisRefreshTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?

    init() {
        let savedW = UserDefaults.standard.integer(forKey: DefaultsKey.width)
        let savedH = UserDefaults.standard.integer(forKey: DefaultsKey.height)
        let savedFPS = UserDefaults.standard.double(forKey: DefaultsKey.fps)
        self.activeWidth = savedW > 0 ? savedW : 1920
        self.activeHeight = savedH > 0 ? savedH : 1080
        self.activeFPS = savedFPS > 0 ? savedFPS : 25.0

        if UserDefaults.standard.object(forKey: DefaultsKey.showMenuBarIcon) != nil {
            self.showMenuBarIcon = UserDefaults.standard.bool(forKey: DefaultsKey.showMenuBarIcon)
        } else {
            self.showMenuBarIcon = true
        }
        if UserDefaults.standard.object(forKey: DefaultsKey.checkUpdatesOnLaunch) != nil {
            self.checkUpdatesOnLaunch = UserDefaults.standard.bool(forKey: DefaultsKey.checkUpdatesOnLaunch)
        } else {
            self.checkUpdatesOnLaunch = true
        }

        loadPresets()
        setupAudioMetering()
        setupHardwareErrorReporting()
        setupHotPlugMonitor()
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        refreshConnection(autoStartPreview: true)
        if checkUpdatesOnLaunch {
            Task {
                try? await Task.sleep(for: .seconds(2))
                await checkForUpdates(userInitiated: false)
            }
        }
    }

    // MARK: - Window / Background Dock Policy

    func handleMainWindowOpened() {
        isMainWindowVisible = true
        syncActivationPolicy()
        NSApp.activate(ignoringOtherApps: true)
        start()
        if isConnected && !isPreviewActive && !userPausedPreview {
            Task { await startPreview() }
        }
    }

    func handleMainWindowClosed() {
        isMainWindowVisible = false
        Task { await stopPreview() }
        syncActivationPolicy()
        if !showMenuBarIcon {
            NSApp.terminate(nil)
        }
    }

    func syncActivationPolicy() {
        let desired: NSApplication.ActivationPolicy = (isMainWindowVisible || !showMenuBarIcon) ? .regular : .accessory
        if NSApp.activationPolicy() != desired {
            NSApp.setActivationPolicy(desired)
        }
    }

    // MARK: - GitHub Releases Updater

    func checkForUpdates(userInitiated: Bool) async {
        guard !isCheckingUpdates else { return }
        isCheckingUpdates = true
        updateErrorMessage = nil
        if userInitiated {
            updateStatusMessage = "Checking GitHub Releases…"
        }
        defer { isCheckingUpdates = false }

        do {
            let result = try await releaseUpdater.checkForUpdates()
            switch result {
            case .updateAvailable(_, let latest, let release):
                availableUpdateRelease = release
                updateStatusMessage = "Version \(latest.description) is available."
                showStatus("Update \(release.tagName) available")
            case .upToDate(let current, _):
                availableUpdateRelease = nil
                updateStatusMessage = "Mevo Core Control v\(current.description) is up to date."
                if userInitiated {
                    showStatus("You're up to date (v\(current.description))")
                }
            case .noReleasesPublished:
                availableUpdateRelease = nil
                updateStatusMessage = "No GitHub Releases published yet on \(AppVersionInfo.repositoryOwner)/\(AppVersionInfo.repositoryName)."
            }
        } catch {
            if userInitiated {
                updateErrorMessage = error.localizedDescription
                updateStatusMessage = nil
            }
        }
    }

    func installUpdate(_ release: GitHubRelease) async {
        guard !isInstallingUpdate else { return }
        isInstallingUpdate = true
        updateErrorMessage = nil
        defer { isInstallingUpdate = false }

        do {
            let outcome = try await releaseUpdater.downloadAndInstallAppUpdate(release: release)
            switch outcome {
            case .relaunching:
                showStatus("Installing \(release.tagName) and relaunching…")
                try? await Task.sleep(for: .milliseconds(250))
                NSApp.terminate(nil)
            case .downloadedToStaging(let appURL):
                updateStatusMessage = "Verified update downloaded to \(appURL.path). Drag it into /Applications to finish updating."
                NSWorkspace.shared.activateFileViewerSelecting([appURL])
            }
        } catch {
            updateErrorMessage = error.localizedDescription
        }
    }

    func shutdown() {
        hotPlugMonitor?.stop()
        connectTask?.cancel()
        irisRefreshTask?.cancel()
        statusClearTask?.cancel()
        Task {
            await captureSession.stop()
            await hardware.disconnect()
        }
    }

    // MARK: - Device Connection & Sync (100% Off MainActor)

    func refreshConnection(autoStartPreview: Bool = false) {
        connectTask?.cancel()
        errorMessage = nil
        isBusy = true

        connectTask = Task {
            defer { isBusy = false }
            do {
                let snapshot = try await hardware.connect(presetStore: presetStore)
                guard !Task.isCancelled else { return }

                self.deviceInfo = snapshot.deviceInfo
                self.capabilities = snapshot.capabilities
                self.state = snapshot.state
                self.isConnected = true
                loadPresets()

                if autoStartPreview && !isPreviewActive {
                    await startPreview()
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.deviceInfo = nil
                self.isConnected = false
                self.isPreviewActive = false
                await captureSession.stop()
                if case MevoError.deviceNotFound = error {
                    self.errorMessage = nil
                } else {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func syncFromCamera() {
        guard isConnected else {
            refreshConnection(autoStartPreview: false)
            return
        }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let (caps, freshState) = try await hardware.run { ctrl -> (CameraCapabilities, CameraState) in
                    let c = ctrl.refreshCapabilities()
                    let s = try ctrl.readState()
                    return (c, s)
                }
                self.capabilities = caps
                self.state = freshState
                self.errorMessage = nil
                showStatus("Synced controls from \(deviceInfo?.productName ?? "Mevo Core")")
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Live Preview & Formats

    func startPreview() async {
        guard isConnected, let info = deviceInfo else { return }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        cameraAuthStatus = status

        if status == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            cameraAuthStatus = AVCaptureDevice.authorizationStatus(for: .video)
            guard granted else {
                errorMessage = "Camera permission is required for live video preview. Hardware USB controls still work."
                return
            }
        } else if status != .authorized {
            errorMessage = "Camera permission is disabled in System Settings → Privacy & Security → Camera. Hardware USB controls still work."
            return
        }

        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if micStatus == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        let allowAudioMeter = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

        isPreviewLoading = true
        defer { isPreviewLoading = false }

        do {
            let applied = try await captureSession.start(
                videoUniqueID: info.avCaptureUniqueID,
                preferredName: info.productName,
                width: activeWidth,
                height: activeHeight,
                frameRate: activeFPS,
                enableAudioMeter: allowAudioMeter
            )
            activeWidth = applied.width
            activeHeight = applied.height
            activeFPS = applied.frameRate
            isPreviewActive = true
            errorMessage = nil
        } catch {
            isPreviewActive = false
            errorMessage = error.localizedDescription
        }
    }

    func stopPreview() async {
        await captureSession.stop()
        isPreviewActive = false
        audioMeter.level = AudioLevelReading()
    }

    func togglePreview() {
        Task {
            if isPreviewActive {
                userPausedPreview = true
                await stopPreview()
                showStatus("Preview paused (USB controls remain live)")
            } else {
                userPausedPreview = false
                await startPreview()
            }
        }
    }

    func selectFormat(width: Int, height: Int, frameRate: Double?) {
        activeWidth = width
        activeHeight = height
        if let frameRate {
            activeFPS = frameRate
        }
        persistFormatPreference()

        guard isPreviewActive else { return }
        Task {
            do {
                let applied = try await captureSession.switchFormat(width: width, height: height, frameRate: frameRate)
                activeWidth = applied.width
                activeHeight = applied.height
                activeFPS = applied.frameRate
                persistFormatPreference()
                showStatus("Format: \(applied.width)×\(applied.height) @ \(formatFPS(applied.frameRate)) fps")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func persistFormatPreference() {
        UserDefaults.standard.set(activeWidth, forKey: DefaultsKey.width)
        UserDefaults.standard.set(activeHeight, forKey: DefaultsKey.height)
        UserDefaults.standard.set(activeFPS, forKey: DefaultsKey.fps)
    }

    var availableFormats: [VideoFormatInfo] {
        deviceInfo?.videoFormats ?? []
    }

    var currentFormat: VideoFormatInfo? {
        availableFormats.first { $0.width == activeWidth && $0.height == activeHeight } ?? availableFormats.first
    }

    var availableFrameRatesForCurrentResolution: [Double] {
        currentFormat?.frameRates ?? [25.0, 30.0]
    }

    // MARK: - Snapshot Capture

    func captureSnapshot() {
        guard isConnected else { return }
        triggerShutterFlash()

        let info = deviceInfo
        let width = activeWidth
        let height = activeHeight
        let fps = activeFPS
        let previewActive = isPreviewActive

        Task {
            let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
            let folder = pictures.appendingPathComponent("MevoCore", isDirectory: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let url = folder.appendingPathComponent("MevoCore_\(formatter.string(from: Date())).png")

            do {
                if previewActive {
                    let saved = try await captureSession.captureSnapshot(to: url, format: .png)
                    lastSnapshot = SnapshotBanner(url: saved, resolution: "\(width)×\(height)")
                    showStatus("Saved snapshot \(saved.lastPathComponent)")
                } else {
                    let result = try await MevoCaptureSession.captureOneShotSnapshot(
                        videoUniqueID: info?.avCaptureUniqueID,
                        preferredName: info?.productName,
                        width: width,
                        height: height,
                        frameRate: fps,
                        to: url,
                        format: .png
                    )
                    lastSnapshot = SnapshotBanner(url: result.url, resolution: "\(result.width)×\(result.height)")
                    showStatus("Saved snapshot \(result.url.lastPathComponent)")
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func revealLastSnapshotInFinder() {
        guard let url = lastSnapshot?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Focus & Click-to-Focus ROI (Instant UI + Background Coalesced USB)

    func setAutoFocus(_ enabled: Bool) {
        guard state.autoFocus != enabled else { return }
        state.autoFocus = enabled
        hardware.enqueueWrite(key: "focus-auto") { ctrl in
            try ctrl.setAutoFocus(enabled)
        }
        if !enabled {
            Task {
                if let liveFocus = try? await hardware.run({ try $0.uvc.focus() }) {
                    self.state.focus = liveFocus
                }
            }
        }
    }

    func toggleAutoFocus() {
        guard capabilities.supportsAutoFocus else { return }
        setAutoFocus(!(state.autoFocus ?? true))
    }

    func setFocus(_ value: Int) {
        guard let range = capabilities.focus else { return }
        let clamped = range.clamp(value)
        let wasAuto = (state.autoFocus == true)
        guard state.focus != clamped || wasAuto else { return }

        state.autoFocus = false
        state.focus = clamped
        hardware.enqueueWrite(key: "focus") { ctrl in
            if wasAuto {
                try ctrl.setAutoFocus(false)
            }
            try ctrl.setFocus(clamped, disableAutoIfNeeded: false)
        }
    }

    func tapToFocus(normalizedX: Double, normalizedY: Double) {
        guard isConnected, capabilities.supportsROI else { return }
        let current = state.roi ?? FocusRegionOfInterest()
        let next = FocusRegionOfInterest.centered(
            normalizedX: normalizedX,
            normalizedY: normalizedY,
            width: current.width,
            height: current.height
        )
        let shouldEnableAF = capabilities.supportsAutoFocus && (state.autoFocus != true)
        state.roi = next
        if shouldEnableAF {
            state.autoFocus = true
        }
        showFocusBoxOverlay = true
        focusPulseID += 1

        hardware.enqueueWrite(key: "roi") { ctrl in
            try ctrl.setFocusROI(next)
            if shouldEnableAF {
                try ctrl.setAutoFocus(true)
            }
        }
        showStatus("Focus target: \(Int((next.normalizedCenterX * 100).rounded()))%, \(Int((next.normalizedCenterY * 100).rounded()))%")
    }

    func centerFocusROI() {
        tapToFocus(normalizedX: 0.5, normalizedY: 0.5)
    }

    // MARK: - Optical Zoom, Exposure, Shutter, Aperture, Gain & Anti-Flicker

    func setOpticalZoom(_ tenthsMM: Int) {
        guard let range = capabilities.opticalZoom, range.max > range.min else { return }
        let clamped = range.clamp(tenthsMM)
        guard state.opticalZoom != clamped else { return }

        state.opticalZoom = clamped
        hardware.enqueueWrite(key: "optical-zoom") { ctrl in
            try ctrl.setOpticalZoom(clamped)
        }

        // Debounced lightweight iris-only range check (5 tiny USB reads, off MainActor) after zoom settles.
        irisRefreshTask?.cancel()
        irisRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            if let (updatedCaps, liveIris) = try? await hardware.run({ ctrl -> (CameraCapabilities, Int?) in
                let c = ctrl.refreshIrisCapabilities()
                let iris = try? ctrl.uvc.iris()
                return (c, iris)
            }) {
                self.capabilities = updatedCaps
                if let liveIris { self.state.iris = liveIris }
            }
        }
    }

    func setAutoExposureMode(_ mode: AutoExposureMode) {
        guard state.autoExposureMode != mode else { return }
        state.autoExposureMode = mode
        hardware.enqueueWrite(key: "ae-mode") { ctrl in
            try ctrl.setAutoExposureMode(mode)
        }
        Task {
            if let liveExp = try? await hardware.run({ try $0.uvc.exposureTime() }) {
                self.state.exposureTime = liveExp
            }
        }
    }

    func setExposureTime(_ units100us: Int) {
        guard let range = capabilities.exposureTime else { return }
        let clamped = range.clamp(units100us)
        let wasAuto = (state.autoExposureMode != .manual)
        guard state.exposureTime != clamped || wasAuto else { return }

        state.autoExposureMode = .manual
        state.exposureTime = clamped
        hardware.enqueueWrite(key: "exposure-time") { ctrl in
            if wasAuto {
                try ctrl.setAutoExposureMode(.manual)
            }
            try ctrl.setExposureTime(clamped, switchToManualIfNeeded: false)
        }
    }

    func setIris(_ fStopTimes100: Int) {
        guard let range = capabilities.iris else { return }
        let clamped = range.clamp(fStopTimes100)
        guard state.iris != clamped else { return }

        state.iris = clamped
        hardware.enqueueWrite(key: "iris") { ctrl in
            try ctrl.setIris(clamped)
        }
    }

    func setGain(_ value: Int) {
        guard let range = capabilities.gain else { return }
        let clamped = range.clamp(value)
        guard state.gain != clamped else { return }

        state.gain = clamped
        hardware.enqueueWrite(key: "gain") { ctrl in
            try ctrl.setGain(clamped)
        }
    }

    func setExposureCompensation(_ tenthsEV: Int) {
        guard let range = capabilities.exposureCompensation else { return }
        let clamped = range.clamp(tenthsEV)
        guard state.exposureCompensation != clamped else { return }

        state.exposureCompensation = clamped
        hardware.enqueueWrite(key: "ev") { ctrl in
            try ctrl.setExposureCompensation(clamped)
        }
    }

    func setPowerLineFrequency(_ frequency: PowerLineFrequency) {
        guard state.powerLineFrequency != frequency else { return }
        state.powerLineFrequency = frequency
        hardware.enqueueWrite(key: "power-line-freq") { ctrl in
            try ctrl.setPowerLineFrequency(frequency)
        }
        showStatus("Anti-Flicker: \(frequency.displayName)")
    }

    // MARK: - Digital PTZ, Image, White Balance & Audio

    func setZoom(_ value: Int) {
        let clamped = capabilities.zoom.clamp(value)
        guard state.zoom != clamped else { return }

        state.zoom = clamped
        hardware.enqueueWrite(key: "zoom") { ctrl in
            try ctrl.setZoom(clamped)
        }
    }

    func setPanTilt(pan: Int, tilt: Int) {
        let clampedPan = min(max(pan, 0), 100)
        let clampedTilt = min(max(tilt, 0), 100)
        guard state.pan != clampedPan || state.tilt != clampedTilt else { return }

        state.pan = clampedPan
        state.tilt = clampedTilt
        hardware.enqueueWrite(key: "pantilt") { ctrl in
            try ctrl.setPanTilt(pan: clampedPan, tilt: clampedTilt)
        }
    }

    func nudgePanTilt(dPan: Int, dTilt: Int) {
        setPanTilt(pan: state.pan + dPan, tilt: state.tilt + dTilt)
    }

    func centerPanTilt() {
        setPanTilt(pan: 50, tilt: 50)
    }

    func setBrightness(_ value: Int) {
        let clamped = capabilities.brightness.clamp(value)
        guard state.brightness != clamped else { return }

        state.brightness = clamped
        hardware.enqueueWrite(key: "brightness") { ctrl in
            try ctrl.setBrightness(clamped)
        }
    }

    func setContrast(_ value: Int) {
        let clamped = capabilities.contrast.clamp(value)
        guard state.contrast != clamped else { return }

        state.contrast = clamped
        hardware.enqueueWrite(key: "contrast") { ctrl in
            try ctrl.setContrast(clamped)
        }
    }

    func setSaturation(_ value: Int) {
        let clamped = capabilities.saturation.clamp(value)
        guard state.saturation != clamped else { return }

        state.saturation = clamped
        hardware.enqueueWrite(key: "saturation") { ctrl in
            try ctrl.setSaturation(clamped)
        }
    }

    func setSharpness(_ value: Int) {
        let clamped = capabilities.sharpness.clamp(value)
        guard state.sharpness != clamped else { return }

        state.sharpness = clamped
        hardware.enqueueWrite(key: "sharpness") { ctrl in
            try ctrl.setSharpness(clamped)
        }
    }

    func setWhiteBalanceAuto(_ enabled: Bool) {
        guard state.whiteBalanceAuto != enabled else { return }
        state.whiteBalanceAuto = enabled
        hardware.enqueueWrite(key: "wb-auto") { ctrl in
            try ctrl.setWhiteBalanceAuto(enabled)
        }
    }

    func setWhiteBalanceTemperature(_ kelvin: Int) {
        let clamped = capabilities.whiteBalanceTemperature.clamp(kelvin)
        let wasAuto = state.whiteBalanceAuto
        guard state.whiteBalanceTemperature != clamped || wasAuto else { return }

        state.whiteBalanceAuto = false
        state.whiteBalanceTemperature = clamped
        hardware.enqueueWrite(key: "wb-temp") { ctrl in
            if wasAuto {
                try ctrl.setWhiteBalanceAuto(false)
            }
            try ctrl.setWhiteBalanceTemperature(clamped, disableAutoIfNeeded: false)
        }
    }

    func setWhiteBalanceTint(_ value: Int) {
        guard let range = capabilities.whiteBalanceTint else { return }
        let clamped = range.clamp(value)
        guard state.whiteBalanceTint != clamped else { return }

        state.whiteBalanceTint = clamped
        hardware.enqueueWrite(key: "wb-tint") { ctrl in
            try ctrl.setWhiteBalanceTint(clamped)
        }
    }

    func setAudioVolume(_ volume: Double) {
        let clamped = min(max(volume, 0.0), 1.0)
        guard abs(state.audioVolume - clamped) >= 0.005 else { return }

        state.audioVolume = clamped
        hardware.enqueueWrite(key: "audio-vol") { ctrl in
            try ctrl.setAudioVolume(clamped)
        }
    }

    func setAudioMuted(_ muted: Bool) {
        guard state.audioMuted != muted else { return }
        state.audioMuted = muted
        if muted {
            audioMeter.level = AudioLevelReading()
        }
        hardware.enqueueWrite(key: "audio-mute") { ctrl in
            try ctrl.setAudioMuted(muted)
        }
    }

    func toggleAudioMute() {
        setAudioMuted(!state.audioMuted)
    }

    // MARK: - Resets (Background Executed, Instant Feedback)

    func resetFocus() {
        performBatchUpdate(statusText: "Focus & ROI reset") { ctrl in
            try ctrl.resetFocus()
            return try ctrl.readState()
        }
    }

    func resetExposure() {
        performBatchUpdate(statusText: "Exposure & Anti-Flicker reset") { ctrl in
            try ctrl.resetExposure()
            return try ctrl.readState()
        }
    }

    func resetPTZ() {
        performBatchUpdate(statusText: "Digital PTZ reset") { ctrl in
            try ctrl.resetPTZ()
            return try ctrl.readState()
        }
    }

    func resetImage() {
        performBatchUpdate(statusText: "Image & white balance reset") { ctrl in
            try ctrl.resetImage()
            return try ctrl.readState()
        }
    }

    func resetAll() {
        performBatchUpdate(statusText: "All controls reset to hardware defaults") { ctrl in
            try ctrl.resetAll()
            return try ctrl.readState()
        }
    }

    // MARK: - Presets

    func loadPresets() {
        do {
            presets = try presetStore.allPresets()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyPreset(_ preset: CameraPreset) {
        // Optimistic immediate UI update for snappy feel, then confirm against hardware off-thread.
        let targetState = preset.state
        state = targetState
        performBatchUpdate(statusText: "Applied preset '\(preset.name)'") { ctrl in
            try ctrl.applyState(targetState)
            return try ctrl.readState()
        }
    }

    func saveCurrentPreset(name: String, notes: String) {
        do {
            let saved = try presetStore.savePreset(name: name, notes: notes, state: state, overwrite: true)
            loadPresets()
            showStatus("Saved preset '\(saved.name)'")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func overwritePreset(_ preset: CameraPreset) {
        do {
            let updated = try presetStore.savePreset(name: preset.name, notes: preset.notes, state: state, overwrite: true)
            loadPresets()
            showStatus("Updated preset '\(updated.name)'")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deletePreset(_ preset: CameraPreset) {
        do {
            try presetStore.deletePreset(id: preset.id)
            loadPresets()
            showStatus("Deleted preset '\(preset.name)'")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revealPresetsFileInFinder() {
        let url = presetStore.fileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    // MARK: - Internal Helpers

    private func performBatchUpdate(
        statusText: String,
        operation: @escaping @Sendable (MevoController) throws -> CameraState
    ) {
        guard isConnected else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let updated = try await hardware.run(operation)
                self.state = updated
                self.errorMessage = nil
                showStatus(statusText)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func setupAudioMetering() {
        let meter = audioMeter
        captureSession.setAudioLevelHandler { [weak self] reading in
            Task { @MainActor [weak self] in
                guard let self else { return }
                meter.level = self.state.audioMuted ? AudioLevelReading() : reading
            }
        }
    }

    private func setupHardwareErrorReporting() {
        hardware.setErrorHandler { [weak self] message in
            Task { @MainActor [weak self] in
                self?.errorMessage = message
            }
        }
    }

    private func setupHotPlugMonitor() {
        let monitor = USBHotPlugMonitor { [weak self] in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                self?.refreshConnection(autoStartPreview: true)
            }
        }
        monitor.start()
        self.hotPlugMonitor = monitor
    }

    private func triggerShutterFlash() {
        shutterFlash = true
        Task {
            try? await Task.sleep(for: .milliseconds(130))
            shutterFlash = false
        }
    }

    private func showStatus(_ message: String) {
        statusMessage = message
        statusClearTask?.cancel()
        statusClearTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            statusMessage = nil
        }
    }

    func formatFPS(_ fps: Double) -> String {
        if abs(fps - fps.rounded()) < 0.01 {
            return "\(Int(fps.rounded()))"
        }
        return String(format: "%.2f", fps)
    }
}
