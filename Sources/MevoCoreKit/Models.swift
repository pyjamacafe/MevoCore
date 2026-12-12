import Foundation

public enum MevoUSBConstants {
    public static let vendorID: UInt16 = 0x046d
    public static let productID: UInt16 = 0xd11a

    public static let videoControlInterface: UInt8 = 0
    public static let audioControlInterface: UInt8 = 2

    public static let cameraTerminalUnitID: UInt8 = 1
    public static let processingUnitID: UInt8 = 5
    public static let extensionUnitID: UInt8 = 10
    public static let audioFeatureUnitID: UInt8 = 9

    public static let extensionUnitGUIDv14 = "9ef881de-0261-4980-a5e4-4a6f8ae993ce"
    public static let extensionUnitGUIDLegacy = "e307e649-4618-a3ff-82fc-2d8b5f216773"

    public static let defaultPanTiltStep: Int32 = 3600
    public static let defaultPanTiltMin: Int32 = -180_000
    public static let defaultPanTiltMax: Int32 = 180_000

    public static let sensorWidth: Int = 3840
    public static let sensorHeight: Int = 2160
}

public enum AutoExposureMode: UInt8, Sendable, Codable, CaseIterable, Identifiable {
    case manual = 1
    case aperturePriority = 8

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .manual: "Manual"
        case .aperturePriority: "Auto"
        }
    }

    public var shortKey: String {
        switch self {
        case .manual: "manual"
        case .aperturePriority: "auto"
        }
    }
}

public enum PowerLineFrequency: UInt8, Sendable, Codable, CaseIterable, Identifiable {
    case disabled = 0
    case hz50 = 1
    case hz60 = 2
    case auto = 3

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .disabled: "Off"
        case .hz50: "50 Hz"
        case .hz60: "60 Hz"
        case .auto: "Auto"
        }
    }

    public var shortKey: String {
        switch self {
        case .disabled: "off"
        case .hz50: "50hz"
        case .hz60: "60hz"
        case .auto: "auto"
        }
    }
}

public struct FocusRegionOfInterest: Sendable, Codable, Equatable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var sensorWidth: Int
    public var sensorHeight: Int

    public init(
        x: Int = 1600,
        y: Int = 810,
        width: Int = 640,
        height: Int = 540,
        sensorWidth: Int = MevoUSBConstants.sensorWidth,
        sensorHeight: Int = MevoUSBConstants.sensorHeight
    ) {
        self.sensorWidth = max(1, sensorWidth)
        self.sensorHeight = max(1, sensorHeight)
        self.width = min(max(width, 64), self.sensorWidth)
        self.height = min(max(height, 64), self.sensorHeight)
        self.x = min(max(x, 0), self.sensorWidth - self.width)
        self.y = min(max(y, 0), self.sensorHeight - self.height)
    }

    public static func centered(
        normalizedX: Double,
        normalizedY: Double,
        width: Int = 640,
        height: Int = 540,
        sensorWidth: Int = MevoUSBConstants.sensorWidth,
        sensorHeight: Int = MevoUSBConstants.sensorHeight
    ) -> FocusRegionOfInterest {
        let cx = min(max(normalizedX, 0.0), 1.0) * Double(sensorWidth)
        let cy = min(max(normalizedY, 0.0), 1.0) * Double(sensorHeight)
        let originX = Int((cx - Double(width) / 2.0).rounded())
        let originY = Int((cy - Double(height) / 2.0).rounded())
        return FocusRegionOfInterest(
            x: originX,
            y: originY,
            width: width,
            height: height,
            sensorWidth: sensorWidth,
            sensorHeight: sensorHeight
        )
    }

    public var normalizedCenterX: Double {
        (Double(x) + Double(width) / 2.0) / Double(sensorWidth)
    }

    public var normalizedCenterY: Double {
        (Double(y) + Double(height) / 2.0) / Double(sensorHeight)
    }

    public var normalizedRect: (x: Double, y: Double, width: Double, height: Double) {
        (
            Double(x) / Double(sensorWidth),
            Double(y) / Double(sensorHeight),
            Double(width) / Double(sensorWidth),
            Double(height) / Double(sensorHeight)
        )
    }
}

public enum MevoError: Error, LocalizedError, Sendable, Equatable {
    case deviceNotFound(query: String?)
    case usbPlugInFailed(status: Int32)
    case usbTransferFailed(control: String, status: Int32)
    case invalidPayloadLength(control: String, expected: Int, actual: Int)
    case valueOutOfRange(control: String, value: Int, min: Int, max: Int)
    case unsupportedControl(String)
    case whiteBalanceLockedToAuto
    case exposureLockedToAuto
    case focusLockedToAuto
    case audioDeviceNotFound
    case audioPropertyFailed(property: String, status: Int32)
    case captureDeviceNotFound
    case captureError(String)
    case unsupportedFormat(String)
    case presetNotFound(String)
    case presetAlreadyExists(String)
    case builtInPresetImmutable(String)
    case presetStorageError(String)

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound(let query):
            if let query {
                return "Mevo Core camera matching '\(query)' was not found over USB."
            }
            return "No Mevo Core camera (0x046d:0xd11a) was found over USB."
        case .usbPlugInFailed(let status):
            return "Failed to create IOKit USB plugin interface (IOReturn 0x\(String(UInt32(bitPattern: status), radix: 16)))."
        case .usbTransferFailed(let control, let status):
            return "USB control transfer failed for \(control) (IOReturn 0x\(String(UInt32(bitPattern: status), radix: 16)))."
        case .invalidPayloadLength(let control, let expected, let actual):
            return "Unexpected USB payload length for \(control): expected \(expected) bytes, received \(actual)."
        case .valueOutOfRange(let control, let value, let min, let max):
            return "Value \(value) for \(control) is out of supported range \(min)...\(max)."
        case .unsupportedControl(let name):
            return "Control '\(name)' is not supported by the connected camera firmware or attached lens."
        case .whiteBalanceLockedToAuto:
            return "White balance temperature cannot be set while Auto White Balance is enabled."
        case .exposureLockedToAuto:
            return "Shutter speed cannot be set while Auto Exposure is enabled."
        case .focusLockedToAuto:
            return "Manual focus cannot be set while Auto Focus is enabled."
        case .audioDeviceNotFound:
            return "Mevo Core USB audio input device was not found in CoreAudio."
        case .audioPropertyFailed(let property, let status):
            return "CoreAudio failed to access \(property) (OSStatus \(status))."
        case .captureDeviceNotFound:
            return "Mevo Core camera was not found in AVFoundation."
        case .captureError(let message):
            return "Capture error: \(message)"
        case .unsupportedFormat(let message):
            return "Unsupported video format: \(message)"
        case .presetNotFound(let name):
            return "Preset '\(name)' was not found."
        case .presetAlreadyExists(let name):
            return "A preset named '\(name)' already exists."
        case .builtInPresetImmutable(let name):
            return "Built-in preset '\(name)' cannot be modified or deleted."
        case .presetStorageError(let message):
            return "Preset storage error: \(message)"
        }
    }
}

public struct ControlInfoFlags: OptionSet, Sendable, Codable, Equatable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let supportsGet = ControlInfoFlags(rawValue: 1 << 0)
    public static let supportsSet = ControlInfoFlags(rawValue: 1 << 1)
    public static let disabledByAutoMode = ControlInfoFlags(rawValue: 1 << 2)
    public static let autoupdateControl = ControlInfoFlags(rawValue: 1 << 3)
    public static let asynchronousControl = ControlInfoFlags(rawValue: 1 << 4)
}

public struct ControlRange: Sendable, Codable, Equatable {
    public let min: Int
    public let max: Int
    public let step: Int
    public let defaultValue: Int
    public let info: ControlInfoFlags

    public init(
        min: Int,
        max: Int,
        step: Int,
        defaultValue: Int,
        info: ControlInfoFlags = [.supportsGet, .supportsSet]
    ) {
        self.min = min
        self.max = max
        self.step = Swift.max(1, step)
        self.defaultValue = defaultValue
        self.info = info
    }

    /// Hardware default clamped into `min...max` (protects against firmware quirks like Zoom reporting `def=0` with `min=100`).
    public var safeDefault: Int {
        clamp(defaultValue)
    }

    public func clamp(_ value: Int) -> Int {
        let clamped = Swift.min(Swift.max(value, min), max)
        guard step > 1 else { return clamped }
        let offset = clamped - min
        let snapped = (offset / step) * step + min
        return Swift.min(Swift.max(snapped, min), max)
    }

    public func contains(_ value: Int) -> Bool {
        value >= min && value <= max
    }
}

public struct PanTiltRange: Sendable, Codable, Equatable {
    public let panMin: Int32
    public let panMax: Int32
    public let panStep: Int32
    public let panDefault: Int32
    public let tiltMin: Int32
    public let tiltMax: Int32
    public let tiltStep: Int32
    public let tiltDefault: Int32
    public let info: ControlInfoFlags

    public init(
        panMin: Int32 = MevoUSBConstants.defaultPanTiltMin,
        panMax: Int32 = MevoUSBConstants.defaultPanTiltMax,
        panStep: Int32 = MevoUSBConstants.defaultPanTiltStep,
        panDefault: Int32 = 0,
        tiltMin: Int32 = MevoUSBConstants.defaultPanTiltMin,
        tiltMax: Int32 = MevoUSBConstants.defaultPanTiltMax,
        tiltStep: Int32 = MevoUSBConstants.defaultPanTiltStep,
        tiltDefault: Int32 = 0,
        info: ControlInfoFlags = [.supportsGet, .supportsSet]
    ) {
        self.panMin = panMin
        self.panMax = panMax
        self.panStep = Swift.max(1, panStep)
        self.panDefault = panDefault
        self.tiltMin = tiltMin
        self.tiltMax = tiltMax
        self.tiltStep = Swift.max(1, tiltStep)
        self.tiltDefault = tiltDefault
        self.info = info
    }

    public var isCenteredRange: Bool {
        panMin < 0 && panMax > 0
    }

    public func panPercentToRaw(_ percent: Int) -> Int32 {
        Self.percentToRaw(percent, min: panMin, max: panMax, step: panStep)
    }

    public func tiltPercentToRaw(_ percent: Int) -> Int32 {
        Self.percentToRaw(percent, min: tiltMin, max: tiltMax, step: tiltStep)
    }

    public func panRawToPercent(_ raw: Int32) -> Int {
        Self.rawToPercent(raw, min: panMin, max: panMax)
    }

    public func tiltRawToPercent(_ raw: Int32) -> Int {
        Self.rawToPercent(raw, min: tiltMin, max: tiltMax)
    }

    private static func percentToRaw(_ percent: Int, min: Int32, max: Int32, step: Int32) -> Int32 {
        let clamped = Swift.min(Swift.max(percent, 0), 100)
        let span = Double(max) - Double(min)
        guard span > 0 else { return min }
        let rawFloat = Double(min) + (Double(clamped) / 100.0) * span
        let stepDouble = Double(Swift.max(1, step))
        let snapped = (rawFloat / stepDouble).rounded() * stepDouble
        let result = Int32(snapped.rounded())
        return Swift.min(Swift.max(result, min), max)
    }

    private static func rawToPercent(_ raw: Int32, min: Int32, max: Int32) -> Int {
        let span = Double(max) - Double(min)
        guard span > 0 else { return 50 }
        let clamped = Double(Swift.min(Swift.max(raw, min), max))
        let pct = ((clamped - Double(min)) / span) * 100.0
        return Swift.min(Swift.max(Int(pct.rounded()), 0), 100)
    }
}

public struct VideoFormatInfo: Sendable, Codable, Hashable, Identifiable {
    public let width: Int
    public let height: Int
    public let codecFourCC: String
    public let frameRates: [Double]

    public var id: String { "\(codecFourCC)-\(width)x\(height)" }

    public init(width: Int, height: Int, codecFourCC: String, frameRates: [Double]) {
        self.width = width
        self.height = height
        self.codecFourCC = codecFourCC
        self.frameRates = frameRates.sorted(by: >)
    }

    public var resolutionString: String { "\(width)×\(height)" }

    public var shortKey: String {
        switch height {
        case 2160: "4k"
        case 1080: "1080p"
        case 720: "720p"
        case 480: "480p"
        default: "\(height)p"
        }
    }

    public var displayName: String {
        switch height {
        case 2160: "4K UHD (\(width)×\(height))"
        case 1080: "1080p HD (\(width)×\(height))"
        case 720: "720p HD (\(width)×\(height))"
        case 480: "480p SD (\(width)×\(height))"
        default: "\(width)×\(height)"
        }
    }
}

public struct AudioDeviceInfo: Sendable, Codable, Equatable {
    public let deviceID: UInt32
    public let name: String
    public let uid: String
    public let sampleRate: Double
    public let channelCount: Int
    public let supportsMute: Bool
    public let supportsVolume: Bool

    public init(
        deviceID: UInt32,
        name: String,
        uid: String,
        sampleRate: Double,
        channelCount: Int,
        supportsMute: Bool,
        supportsVolume: Bool
    ) {
        self.deviceID = deviceID
        self.name = name
        self.uid = uid
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.supportsMute = supportsMute
        self.supportsVolume = supportsVolume
    }
}

public struct MevoDeviceInfo: Sendable, Codable, Equatable, Identifiable {
    public let productName: String
    public let manufacturer: String
    public let serialNumber: String
    public let vendorID: UInt16
    public let productID: UInt16
    public let locationID: UInt32
    public let linkSpeedMbps: Int?
    public let firmwareVersion: String?
    public let avCaptureUniqueID: String?
    public let audioDevice: AudioDeviceInfo?
    public let videoFormats: [VideoFormatInfo]

    public var id: UInt32 { locationID }

    public init(
        productName: String,
        manufacturer: String,
        serialNumber: String,
        vendorID: UInt16,
        productID: UInt16,
        locationID: UInt32,
        linkSpeedMbps: Int? = nil,
        firmwareVersion: String? = nil,
        avCaptureUniqueID: String? = nil,
        audioDevice: AudioDeviceInfo? = nil,
        videoFormats: [VideoFormatInfo] = []
    ) {
        self.productName = productName
        self.manufacturer = manufacturer
        self.serialNumber = serialNumber
        self.vendorID = vendorID
        self.productID = productID
        self.locationID = locationID
        self.linkSpeedMbps = linkSpeedMbps
        self.firmwareVersion = firmwareVersion
        self.avCaptureUniqueID = avCaptureUniqueID
        self.audioDevice = audioDevice
        self.videoFormats = videoFormats
    }

    public var locationHex: String {
        String(format: "0x%08x", locationID)
    }

    public var usbIDString: String {
        String(format: "0x%04x:0x%04x", vendorID, productID)
    }
}

public struct CameraCapabilities: Sendable, Codable, Equatable {
    // Standard PTZ
    public let zoom: ControlRange
    public let panTilt: PanTiltRange

    // Focus (Firmware 1.4+)
    public let supportsAutoFocus: Bool
    public let autoFocusDefault: Bool
    public let focus: ControlRange?
    public let supportsROI: Bool

    // Exposure & Lens (Firmware 1.4+)
    public let supportsAutoExposure: Bool
    public let autoExposureDefault: AutoExposureMode
    public let exposureTime: ControlRange?
    public let iris: ControlRange?
    public let gain: ControlRange?
    public let supportsPowerLineFrequency: Bool
    public let powerLineFrequencyDefault: PowerLineFrequency

    // Image & Color
    public let brightness: ControlRange
    public let contrast: ControlRange
    public let saturation: ControlRange
    public let sharpness: ControlRange
    public let whiteBalanceTemperature: ControlRange
    public let whiteBalanceAutoDefault: Bool

    // Extension Unit (Firmware 1.4+)
    public let firmwareVersion: String?
    public let opticalZoom: ControlRange?
    public let exposureCompensation: ControlRange?
    public let whiteBalanceTint: ControlRange?

    public init(
        zoom: ControlRange = ControlRange(min: 100, max: 400, step: 1, defaultValue: 100),
        panTilt: PanTiltRange = PanTiltRange(),
        supportsAutoFocus: Bool = true,
        autoFocusDefault: Bool = true,
        focus: ControlRange? = ControlRange(min: 0, max: 100, step: 1, defaultValue: 0),
        supportsROI: Bool = true,
        supportsAutoExposure: Bool = true,
        autoExposureDefault: AutoExposureMode = .aperturePriority,
        exposureTime: ControlRange? = ControlRange(min: 1, max: 333, step: 1, defaultValue: 200),
        iris: ControlRange? = ControlRange(min: 590, max: 2380, step: 10, defaultValue: 590),
        gain: ControlRange? = ControlRange(min: 0, max: 7, step: 1, defaultValue: 0),
        supportsPowerLineFrequency: Bool = true,
        powerLineFrequencyDefault: PowerLineFrequency = .hz50,
        brightness: ControlRange = ControlRange(min: -10, max: 10, step: 1, defaultValue: 0),
        contrast: ControlRange = ControlRange(min: 0, max: 40, step: 1, defaultValue: 10),
        saturation: ControlRange = ControlRange(min: 0, max: 40, step: 1, defaultValue: 10),
        sharpness: ControlRange = ControlRange(min: 0, max: 20, step: 1, defaultValue: 10),
        whiteBalanceTemperature: ControlRange = ControlRange(min: 2500, max: 7500, step: 1, defaultValue: 5500),
        whiteBalanceAutoDefault: Bool = true,
        firmwareVersion: String? = nil,
        opticalZoom: ControlRange? = nil,
        exposureCompensation: ControlRange? = nil,
        whiteBalanceTint: ControlRange? = nil
    ) {
        self.zoom = zoom
        self.panTilt = panTilt
        self.supportsAutoFocus = supportsAutoFocus
        self.autoFocusDefault = autoFocusDefault
        self.focus = focus
        self.supportsROI = supportsROI
        self.supportsAutoExposure = supportsAutoExposure
        self.autoExposureDefault = autoExposureDefault
        self.exposureTime = exposureTime
        self.iris = iris
        self.gain = gain
        self.supportsPowerLineFrequency = supportsPowerLineFrequency
        self.powerLineFrequencyDefault = powerLineFrequencyDefault
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.sharpness = sharpness
        self.whiteBalanceTemperature = whiteBalanceTemperature
        self.whiteBalanceAutoDefault = whiteBalanceAutoDefault
        self.firmwareVersion = firmwareVersion
        self.opticalZoom = opticalZoom
        self.exposureCompensation = exposureCompensation
        self.whiteBalanceTint = whiteBalanceTint
    }

    public var isOpticalZoomAvailable: Bool {
        guard let opt = opticalZoom else { return false }
        return opt.max > opt.min
    }

    public var isDigitalZoomMagnificationScale: Bool {
        zoom.min >= 100 && zoom.max >= 200
    }

    public var hardwareDefaultState: CameraState {
        CameraState(
            zoom: zoom.safeDefault,
            pan: panTilt.panRawToPercent(panTilt.panDefault),
            tilt: panTilt.tiltRawToPercent(panTilt.tiltDefault),
            brightness: brightness.safeDefault,
            contrast: contrast.safeDefault,
            saturation: saturation.safeDefault,
            sharpness: sharpness.safeDefault,
            whiteBalanceAuto: whiteBalanceAutoDefault,
            whiteBalanceTemperature: whiteBalanceTemperature.safeDefault,
            audioVolume: 1.0,
            audioMuted: false,
            autoFocus: supportsAutoFocus ? autoFocusDefault : nil,
            focus: focus?.safeDefault,
            autoExposureMode: supportsAutoExposure ? autoExposureDefault : nil,
            exposureTime: exposureTime?.safeDefault,
            iris: iris?.safeDefault,
            gain: gain?.safeDefault,
            powerLineFrequency: supportsPowerLineFrequency ? powerLineFrequencyDefault : nil,
            roi: supportsROI ? FocusRegionOfInterest() : nil,
            opticalZoom: isOpticalZoomAvailable ? opticalZoom?.min : nil,
            exposureCompensation: exposureCompensation?.safeDefault,
            whiteBalanceTint: whiteBalanceTint?.safeDefault
        )
    }

    public func formatDigitalZoom(_ value: Int) -> String {
        if isDigitalZoomMagnificationScale {
            return String(format: "%.2f×", Double(value) / 100.0)
        }
        return "\(value)%"
    }

    public static func formatShutterSpeed(units100us: Int) -> String {
        guard units100us > 0 else { return "Auto" }
        let seconds = Double(units100us) / 10_000.0
        if seconds >= 0.5 {
            return String(format: "%.2f s", seconds)
        }
        let denom = Int((1.0 / seconds).rounded())
        return "1/\(max(1, denom)) s"
    }

    public static func formatAperture(fStopTimes100: Int) -> String {
        String(format: "f/%.1f", Double(fStopTimes100) / 100.0)
    }

    public static func formatFocalLength(tenthsMM: Int) -> String {
        String(format: "%.1f mm", Double(tenthsMM) / 10.0)
    }

    public static func formatEV(_ tenthsEV: Int) -> String {
        let ev = Double(tenthsEV) / 10.0
        if tenthsEV > 0 { return String(format: "+%.1f EV", ev) }
        return String(format: "%.1f EV", ev)
    }
}

public struct CameraState: Sendable, Codable, Equatable {
    // Core UVC + Audio
    public var zoom: Int
    public var pan: Int
    public var tilt: Int
    public var brightness: Int
    public var contrast: Int
    public var saturation: Int
    public var sharpness: Int
    public var whiteBalanceAuto: Bool
    public var whiteBalanceTemperature: Int
    public var audioVolume: Double
    public var audioMuted: Bool

    // Firmware 1.4+ Controls (optional for backward compatibility with older presets/firmware)
    public var autoFocus: Bool?
    public var focus: Int?
    public var autoExposureMode: AutoExposureMode?
    public var exposureTime: Int?
    public var iris: Int?
    public var gain: Int?
    public var powerLineFrequency: PowerLineFrequency?
    public var roi: FocusRegionOfInterest?
    public var opticalZoom: Int?
    public var exposureCompensation: Int?
    public var whiteBalanceTint: Int?

    public init(
        zoom: Int = 100,
        pan: Int = 50,
        tilt: Int = 50,
        brightness: Int = 0,
        contrast: Int = 10,
        saturation: Int = 10,
        sharpness: Int = 10,
        whiteBalanceAuto: Bool = true,
        whiteBalanceTemperature: Int = 5500,
        audioVolume: Double = 1.0,
        audioMuted: Bool = false,
        autoFocus: Bool? = nil,
        focus: Int? = nil,
        autoExposureMode: AutoExposureMode? = nil,
        exposureTime: Int? = nil,
        iris: Int? = nil,
        gain: Int? = nil,
        powerLineFrequency: PowerLineFrequency? = nil,
        roi: FocusRegionOfInterest? = nil,
        opticalZoom: Int? = nil,
        exposureCompensation: Int? = nil,
        whiteBalanceTint: Int? = nil
    ) {
        self.zoom = zoom
        self.pan = pan
        self.tilt = tilt
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.sharpness = sharpness
        self.whiteBalanceAuto = whiteBalanceAuto
        self.whiteBalanceTemperature = whiteBalanceTemperature
        self.audioVolume = audioVolume
        self.audioMuted = audioMuted
        self.autoFocus = autoFocus
        self.focus = focus
        self.autoExposureMode = autoExposureMode
        self.exposureTime = exposureTime
        self.iris = iris
        self.gain = gain
        self.powerLineFrequency = powerLineFrequency
        self.roi = roi
        self.opticalZoom = opticalZoom
        self.exposureCompensation = exposureCompensation
        self.whiteBalanceTint = whiteBalanceTint
    }

    public var audioVolumePercent: Int {
        Int((min(max(audioVolume, 0.0), 1.0) * 100.0).rounded())
    }
}

public struct CameraPreset: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var notes: String
    public var state: CameraState
    public let isBuiltIn: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        notes: String = "",
        state: CameraState,
        isBuiltIn: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.notes = notes
        self.state = state
        self.isBuiltIn = isBuiltIn
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum SnapshotFormat: String, Sendable, Codable, CaseIterable {
    case png
    case jpeg = "jpg"

    public var fileExtension: String { rawValue }
}

public struct AudioLevelReading: Sendable, Equatable {
    public let averageDecibels: Float
    public let peakDecibels: Float

    public init(averageDecibels: Float = -160, peakDecibels: Float = -160) {
        self.averageDecibels = averageDecibels
        self.peakDecibels = peakDecibels
    }

    public var normalizedLevel: Double {
        Self.normalize(decibels: averageDecibels)
    }

    public var normalizedPeak: Double {
        Self.normalize(decibels: peakDecibels)
    }

    public static func normalize(decibels: Float) -> Double {
        let clamped = min(max(Double(decibels), -60.0), 0.0)
        return (clamped + 60.0) / 60.0
    }
}

/// Pure little-endian payload encoding/decoding for UVC and XU control transfers.
public enum UVCControlPayload {
    public static func encodeUInt8(_ value: UInt8) -> [UInt8] {
        [value]
    }

    public static func decodeUInt8(_ bytes: [UInt8], control: String) throws -> UInt8 {
        guard bytes.count == 1 else {
            throw MevoError.invalidPayloadLength(control: control, expected: 1, actual: bytes.count)
        }
        return bytes[0]
    }

    public static func encodeUInt16(_ value: UInt16) -> [UInt8] {
        let le = value.littleEndian
        return [UInt8(le & 0xff), UInt8((le >> 8) & 0xff)]
    }

    public static func decodeUInt16(_ bytes: [UInt8], control: String) throws -> UInt16 {
        guard bytes.count == 2 else {
            throw MevoError.invalidPayloadLength(control: control, expected: 2, actual: bytes.count)
        }
        return UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
    }

    public static func encodeInt16(_ value: Int16) -> [UInt8] {
        encodeUInt16(UInt16(bitPattern: value))
    }

    public static func decodeInt16(_ bytes: [UInt8], control: String) throws -> Int16 {
        Int16(bitPattern: try decodeUInt16(bytes, control: control))
    }

    public static func encodeUInt32(_ value: UInt32) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 4)
        withUnsafeBytes(of: value.littleEndian) { out.replaceSubrange(0..<4, with: $0) }
        return out
    }

    public static func decodeUInt32(_ bytes: [UInt8], control: String) throws -> UInt32 {
        guard bytes.count == 4 else {
            throw MevoError.invalidPayloadLength(control: control, expected: 4, actual: bytes.count)
        }
        return bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self)) }
    }

    public static func encodePanTilt(pan: Int32, tilt: Int32) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 8)
        withUnsafeBytes(of: pan.littleEndian) { out.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: tilt.littleEndian) { out.replaceSubrange(4..<8, with: $0) }
        return out
    }

    public static func decodePanTilt(_ bytes: [UInt8], control: String) throws -> (pan: Int32, tilt: Int32) {
        guard bytes.count == 8 else {
            throw MevoError.invalidPayloadLength(control: control, expected: 8, actual: bytes.count)
        }
        let pan = bytes.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0, as: Int32.self)) }
        let tilt = bytes.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: Int32.self)) }
        return (pan, tilt)
    }

    public static func encodeUInt16Pair(_ first: UInt16, _ second: UInt16) -> [UInt8] {
        encodeUInt16(first) + encodeUInt16(second)
    }

    public static func decodeUInt16Pair(_ bytes: [UInt8], control: String) throws -> (UInt16, UInt16) {
        guard bytes.count == 4 else {
            throw MevoError.invalidPayloadLength(control: control, expected: 4, actual: bytes.count)
        }
        let first = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        let second = UInt16(bytes[2]) | (UInt16(bytes[3]) << 8)
        return (first, second)
    }

    public static func decodeCTROI(_ bytes: [UInt8], control: String) throws -> FocusRegionOfInterest {
        guard bytes.count == 10 else {
            throw MevoError.invalidPayloadLength(control: control, expected: 10, actual: bytes.count)
        }
        let top = Int(UInt16(bytes[0]) | (UInt16(bytes[1]) << 8))
        let left = Int(UInt16(bytes[2]) | (UInt16(bytes[3]) << 8))
        let bottom = Int(UInt16(bytes[4]) | (UInt16(bytes[5]) << 8))
        let right = Int(UInt16(bytes[6]) | (UInt16(bytes[7]) << 8))
        let width = max(64, right - left)
        let height = max(64, bottom - top)
        return FocusRegionOfInterest(x: left, y: top, width: width, height: height)
    }
}
