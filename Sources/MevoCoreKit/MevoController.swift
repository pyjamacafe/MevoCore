import AVFoundation
import CoreAudio
import Foundation
import os

private let controllerLogger = Logger(subsystem: "com.mevocore.kit", category: "Controller")

/// Unified facade managing a connected Mevo Core camera across IOKit UVC/XU, CoreAudio,
/// AVFoundation formats/snapshots, and shared JSON presets.
public final class MevoController: @unchecked Sendable {
    public let uvc: UVCController
    public let audio: CoreAudioController
    public let presetStore: PresetStore
    public let deviceInfo: MevoDeviceInfo
    public private(set) var capabilities: CameraCapabilities

    private let audioCacheLock = NSLock()
    private var cachedAudioDeviceID: AudioDeviceID?

    public init(
        serialOrLocation: String? = nil,
        presetStore: PresetStore = PresetStore()
    ) throws {
        let uvc = try UVCController(serialOrLocation: serialOrLocation)
        let audio = CoreAudioController()
        let audioInfo = audio.discoverAudioDevice(matchingName: uvc.deviceInfo.productName)
        let avDevice = MevoCaptureSession.findVideoDevice(preferredName: uvc.deviceInfo.productName)
        let formats = avDevice.map { MevoCaptureSession.formats(for: $0) } ?? []
        let caps = uvc.readCapabilities(forceRefresh: true)

        self.uvc = uvc
        self.audio = audio
        self.presetStore = presetStore
        self.capabilities = caps
        self.cachedAudioDeviceID = audioInfo?.deviceID
        self.deviceInfo = MevoDeviceInfo(
            productName: uvc.deviceInfo.productName,
            manufacturer: uvc.deviceInfo.manufacturer,
            serialNumber: uvc.deviceInfo.serialNumber,
            vendorID: uvc.deviceInfo.vendorID,
            productID: uvc.deviceInfo.productID,
            locationID: uvc.deviceInfo.locationID,
            linkSpeedMbps: uvc.deviceInfo.linkSpeedMbps,
            firmwareVersion: caps.firmwareVersion,
            avCaptureUniqueID: avDevice?.uniqueID,
            audioDevice: audioInfo,
            videoFormats: formats
        )
        controllerLogger.info("Initialized MevoController for \(self.deviceInfo.productName, privacy: .public) (fw: \(caps.firmwareVersion ?? "legacy", privacy: .public))")
    }

    public static func discoverDevices() -> [MevoDeviceInfo] {
        let usbDevices = UVCController.discoverDevices()
        let audioController = CoreAudioController()
        let avDevices = MevoCaptureSession.discoverVideoDevices()

        return usbDevices.map { usb in
            let audioInfo = audioController.discoverAudioDevice(matchingName: usb.productName)
            let avMatch = avDevices.first { $0.localizedName.caseInsensitiveCompare(usb.productName) == .orderedSame }
                ?? avDevices.first
            let formats = avMatch.map { MevoCaptureSession.formats(for: $0) } ?? []
            let fw = (try? UVCController(serialOrLocation: usb.serialNumber))?.readFirmwareVersion()

            return MevoDeviceInfo(
                productName: usb.productName,
                manufacturer: usb.manufacturer,
                serialNumber: usb.serialNumber,
                vendorID: usb.vendorID,
                productID: usb.productID,
                locationID: usb.locationID,
                linkSpeedMbps: usb.linkSpeedMbps,
                firmwareVersion: fw,
                avCaptureUniqueID: avMatch?.uniqueID,
                audioDevice: audioInfo,
                videoFormats: formats
            )
        }
    }

    @discardableResult
    public func refreshCapabilities() -> CameraCapabilities {
        let refreshed = uvc.readCapabilities(forceRefresh: true)
        capabilities = refreshed
        return refreshed
    }

    @discardableResult
    public func refreshIrisCapabilities() -> CameraCapabilities {
        _ = uvc.refreshIrisRange()
        let updated = uvc.readCapabilities(forceRefresh: false)
        capabilities = updated
        return updated
    }

    // MARK: - Unified State Read / Write

    public func readState() throws -> CameraState {
        let volume: Double
        let muted: Bool
        if let audioID = currentAudioDeviceID() {
            volume = (try? audio.volumeScalar(deviceID: audioID)) ?? 1.0
            muted = (try? audio.isMuted(deviceID: audioID)) ?? false
        } else {
            volume = 1.0
            muted = false
        }
        return try uvc.readVideoState(audioVolume: volume, audioMuted: muted)
    }

    public func applyState(_ state: CameraState) throws {
        try uvc.applyVideoState(state)
        if let audioID = currentAudioDeviceID() {
            try audio.setVolumeScalar(state.audioVolume, deviceID: audioID)
            try audio.setMuted(state.audioMuted, deviceID: audioID)
        }
    }

    // MARK: - Focus & ROI Controls

    public func setAutoFocus(_ enabled: Bool) throws {
        try uvc.setAutoFocus(enabled)
    }

    public func setFocus(_ value: Int, disableAutoIfNeeded: Bool = true) throws {
        try uvc.setFocus(value, disableAutoIfNeeded: disableAutoIfNeeded)
    }

    public func setFocusROI(_ roi: FocusRegionOfInterest) throws {
        try uvc.setFocusROI(roi)
    }

    public func setFocusPoint(normalizedX: Double, normalizedY: Double) throws -> FocusRegionOfInterest {
        let current = (try? uvc.focusROI()) ?? FocusRegionOfInterest()
        let next = FocusRegionOfInterest.centered(
            normalizedX: normalizedX,
            normalizedY: normalizedY,
            width: current.width,
            height: current.height
        )
        try uvc.setFocusROI(next)
        return next
    }

    public func centerFocusROI() throws -> FocusRegionOfInterest {
        try setFocusPoint(normalizedX: 0.5, normalizedY: 0.5)
    }

    // MARK: - Exposure, Lens & Anti-Flicker Controls

    public func setAutoExposureMode(_ mode: AutoExposureMode) throws {
        try uvc.setAutoExposureMode(mode)
    }

    public func setExposureTime(_ units100us: Int, switchToManualIfNeeded: Bool = true) throws {
        try uvc.setExposureTime(units100us, switchToManualIfNeeded: switchToManualIfNeeded)
    }

    public func setIris(_ fStopTimes100: Int) throws {
        try uvc.setIris(fStopTimes100)
    }

    public func setGain(_ value: Int) throws {
        try uvc.setGain(value)
    }

    public func setPowerLineFrequency(_ frequency: PowerLineFrequency) throws {
        try uvc.setPowerLineFrequency(frequency)
    }

    public func setOpticalZoom(_ tenthsMM: Int) throws {
        try uvc.setOpticalZoom(tenthsMM)
    }

    public func setExposureCompensation(_ tenthsEV: Int) throws {
        try uvc.setExposureCompensation(tenthsEV)
    }

    public func setWhiteBalanceTint(_ value: Int) throws {
        try uvc.setWhiteBalanceTint(value)
    }

    // MARK: - PTZ Controls

    public func setZoom(_ value: Int) throws {
        try uvc.setZoom(value)
    }

    public func setPanTilt(pan: Int, tilt: Int) throws {
        try uvc.setPanTiltPercent(pan: pan, tilt: tilt)
    }

    public func setPan(_ pan: Int) throws {
        let current = try uvc.panTiltPercent()
        try uvc.setPanTiltPercent(pan: pan, tilt: current.tilt)
    }

    public func setTilt(_ tilt: Int) throws {
        let current = try uvc.panTiltPercent()
        try uvc.setPanTiltPercent(pan: current.pan, tilt: tilt)
    }

    public func centerPanTilt() throws {
        try uvc.setPanTiltPercent(pan: 50, tilt: 50)
    }

    // MARK: - Image & Color Controls

    public func setBrightness(_ value: Int) throws {
        try uvc.setBrightness(value)
    }

    public func setContrast(_ value: Int) throws {
        try uvc.setContrast(value)
    }

    public func setSaturation(_ value: Int) throws {
        try uvc.setSaturation(value)
    }

    public func setSharpness(_ value: Int) throws {
        try uvc.setSharpness(value)
    }

    public func setWhiteBalanceAuto(_ enabled: Bool) throws {
        try uvc.setWhiteBalanceAuto(enabled)
    }

    public func setWhiteBalanceTemperature(_ kelvin: Int, disableAutoIfNeeded: Bool = true) throws {
        try uvc.setWhiteBalanceTemperature(kelvin, disableAutoIfNeeded: disableAutoIfNeeded)
    }

    // MARK: - Audio Controls

    public func audioVolume() throws -> Double {
        guard let audioID = currentAudioDeviceID() else {
            throw MevoError.audioDeviceNotFound
        }
        return try audio.volumeScalar(deviceID: audioID)
    }

    public func setAudioVolume(_ volume: Double) throws {
        guard let audioID = currentAudioDeviceID() else {
            throw MevoError.audioDeviceNotFound
        }
        do {
            try audio.setVolumeScalar(volume, deviceID: audioID)
        } catch {
            guard let refreshedID = rediscoverAudioDeviceID() else { throw error }
            try audio.setVolumeScalar(volume, deviceID: refreshedID)
        }
    }

    public func isAudioMuted() throws -> Bool {
        guard let audioID = currentAudioDeviceID() else {
            throw MevoError.audioDeviceNotFound
        }
        return try audio.isMuted(deviceID: audioID)
    }

    public func setAudioMuted(_ muted: Bool) throws {
        guard let audioID = currentAudioDeviceID() else {
            throw MevoError.audioDeviceNotFound
        }
        do {
            try audio.setMuted(muted, deviceID: audioID)
        } catch {
            guard let refreshedID = rediscoverAudioDeviceID() else { throw error }
            try audio.setMuted(muted, deviceID: refreshedID)
        }
    }

    // MARK: - Resets

    public func resetPTZ() throws {
        try uvc.resetPTZ()
    }

    public func resetFocus() throws {
        try uvc.resetFocus()
    }

    public func resetExposure() throws {
        try uvc.resetExposure()
    }

    public func resetImage() throws {
        try uvc.resetImage()
    }

    public func resetAudio() throws {
        guard let audioID = currentAudioDeviceID() else {
            throw MevoError.audioDeviceNotFound
        }
        try audio.resetAudio(deviceID: audioID)
    }

    public func resetAll() throws {
        try uvc.resetPTZ()
        try uvc.resetFocus()
        try uvc.resetExposure()
        try uvc.resetImage()
        if let audioID = currentAudioDeviceID() {
            try audio.resetAudio(deviceID: audioID)
        }
    }

    // MARK: - Presets

    @discardableResult
    public func applyPreset(named name: String) throws -> CameraPreset {
        let preset = try presetStore.preset(named: name)
        try applyState(preset.state)
        return preset
    }

    @discardableResult
    public func saveCurrentAsPreset(name: String, notes: String = "", overwrite: Bool = true) throws -> CameraPreset {
        let state = try readState()
        return try presetStore.savePreset(name: name, notes: notes, state: state, overwrite: overwrite)
    }

    private func currentAudioDeviceID() -> AudioDeviceID? {
        audioCacheLock.lock()
        let cached = cachedAudioDeviceID
        audioCacheLock.unlock()
        if let cached { return cached }
        return rediscoverAudioDeviceID()
    }

    private func rediscoverAudioDeviceID() -> AudioDeviceID? {
        let discovered = audio.discoverAudioDevice(matchingName: deviceInfo.productName)?.deviceID ?? deviceInfo.audioDevice?.deviceID
        audioCacheLock.lock()
        cachedAudioDeviceID = discovered
        audioCacheLock.unlock()
        return discovered
    }
}
