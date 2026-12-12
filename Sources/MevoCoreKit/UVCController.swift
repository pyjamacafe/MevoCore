import Foundation
import IOKit
import IOKit.usb
import os

private let uvcLogger = Logger(subsystem: "com.mevocore.kit", category: "UVC")

private enum UVCRequestCode: UInt8 {
    case setCur = 0x01
    case getCur = 0x81
    case getMin = 0x82
    case getMax = 0x83
    case getRes = 0x84
    case getLen = 0x85
    case getInfo = 0x86
    case getDef = 0x87
}

public enum UVCControlSelector: Sendable {
    // Camera Terminal (Unit 1)
    case ctAutoExposureMode
    case ctExposureTimeAbsolute
    case ctFocusAbsolute
    case ctFocusAuto
    case ctIrisAbsolute
    case ctZoomAbsolute
    case ctPanTiltAbsolute
    case ctRegionOfInterest

    // Processing Unit (Unit 5)
    case puBrightness
    case puContrast
    case puGain
    case puPowerLineFrequency
    case puSaturation
    case puSharpness
    case puWhiteBalanceTemperature
    case puWhiteBalanceTemperatureAuto

    // Extension Unit (Unit 10 — Logitech/Mevo 1.4+)
    case xuOpticalZoom
    case xuFirmwareVersion
    case xuExposureCompensation
    case xuWhiteBalanceTint
    case xuROIOrigin
    case xuROISize

    public var selectorCode: UInt8 {
        switch self {
        case .ctAutoExposureMode: 0x02
        case .ctExposureTimeAbsolute: 0x04
        case .ctFocusAbsolute: 0x06
        case .ctFocusAuto: 0x08
        case .ctIrisAbsolute: 0x09
        case .ctZoomAbsolute: 0x0B
        case .ctPanTiltAbsolute: 0x0D
        case .ctRegionOfInterest: 0x14

        case .puBrightness: 0x02
        case .puContrast: 0x03
        case .puGain: 0x04
        case .puPowerLineFrequency: 0x05
        case .puSaturation: 0x07
        case .puSharpness: 0x08
        case .puWhiteBalanceTemperature: 0x0A
        case .puWhiteBalanceTemperatureAuto: 0x0B

        case .xuOpticalZoom: 0x02
        case .xuFirmwareVersion: 0x03
        case .xuExposureCompensation: 0x05
        case .xuWhiteBalanceTint: 0x0A
        case .xuROIOrigin: 0x0B
        case .xuROISize: 0x0C
        }
    }
}

public struct DiscoveredUSBDevice: Sendable, Equatable {
    public let productName: String
    public let manufacturer: String
    public let serialNumber: String
    public let vendorID: UInt16
    public let productID: UInt16
    public let locationID: UInt32
    public let linkSpeedMbps: Int?
}

/// Pure native macOS IOKit UVC + XU controller for Mevo Core (`0x046d:0xd11a`).
/// Sends control requests over USB Endpoint 0 without taking an exclusive interface lock,
/// allowing live camera and M4/3 lens control while OBS, Zoom, or AVFoundation are streaming.
public final class UVCController: @unchecked Sendable {
    private static var usbDeviceUserClientTypeID: CFUUID {
        CFUUIDGetConstantUUIDWithBytes(
            nil,
            0x9d, 0xc7, 0xb7, 0x80, 0x9e, 0xc0, 0x11, 0xD4,
            0xa5, 0x4f, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61
        )!
    }
    private static var cfPlugInInterfaceID: CFUUID {
        CFUUIDGetConstantUUIDWithBytes(
            nil,
            0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
            0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F
        )!
    }
    private static var usbDeviceInterfaceID182: CFUUID {
        CFUUIDGetConstantUUIDWithBytes(
            nil,
            0x15, 0x2f, 0xc4, 0x96, 0x48, 0x91, 0x11, 0xD5,
            0x9d, 0x52, 0x00, 0x0a, 0x27, 0x80, 0x1e, 0x86
        )!
    }

    public let deviceInfo: DiscoveredUSBDevice
    private let lock = NSLock()
    private var deviceInterface: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface182>>?
    private var cachedCapabilities: CameraCapabilities?

    public init(serialOrLocation: String? = nil) throws {
        guard let matched = try Self.findMatchingService(serialOrLocation: serialOrLocation) else {
            throw MevoError.deviceNotFound(query: serialOrLocation)
        }
        defer { IOObjectRelease(matched.service) }

        self.deviceInfo = matched.info
        self.deviceInterface = try Self.createDeviceInterface(for: matched.service)
        uvcLogger.info("Connected UVC controller to \(matched.info.productName, privacy: .public) (serial: \(matched.info.serialNumber, privacy: .public))")
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let iface = deviceInterface {
            _ = iface.pointee.pointee.Release(iface)
            deviceInterface = nil
        }
    }

    // MARK: - Discovery

    public static func discoverDevices() -> [DiscoveredUSBDevice] {
        var results: [DiscoveredUSBDevice] = []
        guard let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else {
            return results
        }
        matching[kUSBVendorID] = Int(MevoUSBConstants.vendorID)
        matching[kUSBProductID] = Int(MevoUSBConstants.productID)

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == kIOReturnSuccess else {
            return results
        }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let info = readDeviceInfo(from: service) {
                results.append(info)
            }
        }
        return results.sorted { $0.locationID < $1.locationID }
    }

    private static func findMatchingService(serialOrLocation: String?) throws -> (service: io_service_t, info: DiscoveredUSBDevice)? {
        guard let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else {
            return nil
        }
        matching[kUSBVendorID] = Int(MevoUSBConstants.vendorID)
        matching[kUSBProductID] = Int(MevoUSBConstants.productID)

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == kIOReturnSuccess else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        let normalizedQuery = serialOrLocation?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        while case let service = IOIteratorNext(iterator), service != 0 {
            guard let info = readDeviceInfo(from: service) else {
                IOObjectRelease(service)
                continue
            }
            if let q = normalizedQuery, !q.isEmpty {
                let matchesSerial = info.serialNumber.lowercased() == q
                let matchesName = info.productName.lowercased() == q
                let matchesLocation = String(format: "0x%08x", info.locationID).lowercased() == q
                    || String(info.locationID) == q
                if matchesSerial || matchesName || matchesLocation {
                    return (service, info)
                }
                IOObjectRelease(service)
            } else {
                return (service, info)
            }
        }
        return nil
    }

    private static func readDeviceInfo(from service: io_service_t) -> DiscoveredUSBDevice? {
        func stringProp(_ keys: [String]) -> String? {
            for key in keys {
                if let val = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                   !val.isEmpty {
                    return val
                }
            }
            return nil
        }

        func numberProp(_ keys: [String]) -> NSNumber? {
            for key in keys {
                if let val = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber {
                    return val
                }
            }
            return nil
        }

        let productName = stringProp(["USB Product Name", kUSBProductString]) ?? "Mevo Core"
        let manufacturer = stringProp(["USB Vendor Name", kUSBVendorString]) ?? "Mevo"
        let serialNumber = stringProp(["USB Serial Number", kUSBSerialNumberString]) ?? "Unknown"
        let vendorID = UInt16(truncatingIfNeeded: numberProp([kUSBVendorID])?.uint32Value ?? UInt32(MevoUSBConstants.vendorID))
        let productID = UInt16(truncatingIfNeeded: numberProp([kUSBProductID])?.uint32Value ?? UInt32(MevoUSBConstants.productID))
        let locationID = numberProp(["locationID", kUSBDevicePropertyLocationID])?.uint32Value ?? 0

        let linkSpeedMbps: Int?
        if let bps = numberProp(["UsbLinkSpeed"])?.int64Value, bps > 0 {
            linkSpeedMbps = max(1, Int(bps / 1_000_000))
        } else {
            let speedCode = numberProp(["Device Speed"])?.intValue
            linkSpeedMbps = switch speedCode {
            case 0: 1
            case 1: 12
            case 2: 480
            case 3: 5000
            case 4: 10000
            default: 480
            }
        }

        return DiscoveredUSBDevice(
            productName: productName,
            manufacturer: manufacturer,
            serialNumber: serialNumber,
            vendorID: vendorID,
            productID: productID,
            locationID: locationID,
            linkSpeedMbps: linkSpeedMbps
        )
    }

    private static func createDeviceInterface(
        for service: io_service_t
    ) throws -> UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface182>> {
        var plugInPtr: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let pkr = IOCreatePlugInInterfaceForService(
            service,
            usbDeviceUserClientTypeID,
            cfPlugInInterfaceID,
            &plugInPtr,
            &score
        )
        guard pkr == kIOReturnSuccess, let plugIn = plugInPtr else {
            throw MevoError.usbPlugInFailed(status: pkr)
        }
        defer { _ = plugIn.pointee?.pointee.Release(plugIn) }

        var rawDevice: LPVOID?
        let qres = withUnsafeMutablePointer(to: &rawDevice) { outPtr in
            plugIn.pointee!.pointee.QueryInterface(
                plugIn,
                CFUUIDGetUUIDBytes(usbDeviceInterfaceID182),
                outPtr
            )
        }
        guard qres == 0, let raw = rawDevice else {
            throw MevoError.usbPlugInFailed(status: qres)
        }
        return raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface182>.self)
    }

    // MARK: - Low-Level UVC Control Transfers

    private func sendUVCRequest(
        isGet: Bool,
        request: UVCRequestCode,
        unitID: UInt8,
        selector: UInt8,
        controlName: String,
        bytes: inout [UInt8]
    ) throws {
        lock.lock()
        defer { lock.unlock() }

        guard let iface = deviceInterface else {
            throw MevoError.deviceNotFound(query: deviceInfo.serialNumber)
        }

        let bmRequestType: UInt8 = isGet ? 0xA1 : 0x21
        let wValue = UInt16(selector) << 8
        let wIndex = (UInt16(unitID) << 8) | UInt16(MevoUSBConstants.videoControlInterface)
        var lenDone: UInt32 = 0

        let kr: IOReturn = bytes.withUnsafeMutableBytes { buf in
            var devReq = IOUSBDevRequest(
                bmRequestType: bmRequestType,
                bRequest: request.rawValue,
                wValue: wValue,
                wIndex: wIndex,
                wLength: UInt16(buf.count),
                pData: buf.baseAddress,
                wLenDone: 0
            )
            let res = iface.pointee.pointee.DeviceRequest(iface, &devReq)
            lenDone = devReq.wLenDone
            return res
        }

        guard kr == kIOReturnSuccess else {
            throw MevoError.usbTransferFailed(control: controlName, status: kr)
        }
        if isGet && Int(lenDone) != bytes.count {
            throw MevoError.invalidPayloadLength(control: controlName, expected: bytes.count, actual: Int(lenDone))
        }
    }

    private func getBytes(unitID: UInt8, selector: UVCControlSelector, request: UVCRequestCode, length: Int, name: String) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: length)
        try sendUVCRequest(isGet: true, request: request, unitID: unitID, selector: selector.selectorCode, controlName: name, bytes: &buffer)
        return buffer
    }

    private func setBytes(unitID: UInt8, selector: UVCControlSelector, name: String, data: [UInt8]) throws {
        var buffer = data
        try sendUVCRequest(isGet: false, request: .setCur, unitID: unitID, selector: selector.selectorCode, controlName: name, bytes: &buffer)
    }

    private func readInfo(unitID: UInt8, selector: UVCControlSelector, name: String) -> ControlInfoFlags? {
        guard let bytes = try? getBytes(unitID: unitID, selector: selector, request: .getInfo, length: 1, name: "\(name).info"),
              let byte = bytes.first else {
            return nil
        }
        return ControlInfoFlags(rawValue: byte)
    }

    private func readXULength(selector: UVCControlSelector, name: String) -> Int? {
        guard let bytes = try? getBytes(unitID: MevoUSBConstants.extensionUnitID, selector: selector, request: .getLen, length: 2, name: "\(name).len"),
              let val = try? UVCControlPayload.decodeUInt16(bytes, control: name) else {
            return nil
        }
        return Int(val)
    }

    private func readUInt16Range(unitID: UInt8, selector: UVCControlSelector, name: String) -> ControlRange? {
        guard
            let info = readInfo(unitID: unitID, selector: selector, name: name),
            let minBytes = try? getBytes(unitID: unitID, selector: selector, request: .getMin, length: 2, name: "\(name).min"),
            let maxBytes = try? getBytes(unitID: unitID, selector: selector, request: .getMax, length: 2, name: "\(name).max"),
            let stepBytes = try? getBytes(unitID: unitID, selector: selector, request: .getRes, length: 2, name: "\(name).res"),
            let defBytes = try? getBytes(unitID: unitID, selector: selector, request: .getDef, length: 2, name: "\(name).def"),
            let minVal = try? UVCControlPayload.decodeUInt16(minBytes, control: name),
            let maxVal = try? UVCControlPayload.decodeUInt16(maxBytes, control: name),
            let stepVal = try? UVCControlPayload.decodeUInt16(stepBytes, control: name),
            let defVal = try? UVCControlPayload.decodeUInt16(defBytes, control: name)
        else {
            return nil
        }
        return ControlRange(
            min: Int(minVal),
            max: Int(maxVal),
            step: Int(stepVal),
            defaultValue: Int(defVal),
            info: info
        )
    }

    private func readInt16Range(unitID: UInt8, selector: UVCControlSelector, name: String) -> ControlRange? {
        guard
            let info = readInfo(unitID: unitID, selector: selector, name: name),
            let minBytes = try? getBytes(unitID: unitID, selector: selector, request: .getMin, length: 2, name: "\(name).min"),
            let maxBytes = try? getBytes(unitID: unitID, selector: selector, request: .getMax, length: 2, name: "\(name).max"),
            let stepBytes = try? getBytes(unitID: unitID, selector: selector, request: .getRes, length: 2, name: "\(name).res"),
            let defBytes = try? getBytes(unitID: unitID, selector: selector, request: .getDef, length: 2, name: "\(name).def"),
            let minVal = try? UVCControlPayload.decodeInt16(minBytes, control: name),
            let maxVal = try? UVCControlPayload.decodeInt16(maxBytes, control: name),
            let stepVal = try? UVCControlPayload.decodeInt16(stepBytes, control: name),
            let defVal = try? UVCControlPayload.decodeInt16(defBytes, control: name)
        else {
            return nil
        }
        return ControlRange(
            min: Int(minVal),
            max: Int(maxVal),
            step: Int(stepVal),
            defaultValue: Int(defVal),
            info: info
        )
    }

    private func readUInt32Range(unitID: UInt8, selector: UVCControlSelector, name: String) -> ControlRange? {
        guard
            let info = readInfo(unitID: unitID, selector: selector, name: name),
            let minBytes = try? getBytes(unitID: unitID, selector: selector, request: .getMin, length: 4, name: "\(name).min"),
            let maxBytes = try? getBytes(unitID: unitID, selector: selector, request: .getMax, length: 4, name: "\(name).max"),
            let stepBytes = try? getBytes(unitID: unitID, selector: selector, request: .getRes, length: 4, name: "\(name).res"),
            let defBytes = try? getBytes(unitID: unitID, selector: selector, request: .getDef, length: 4, name: "\(name).def"),
            let minVal = try? UVCControlPayload.decodeUInt32(minBytes, control: name),
            let maxVal = try? UVCControlPayload.decodeUInt32(maxBytes, control: name),
            let stepVal = try? UVCControlPayload.decodeUInt32(stepBytes, control: name),
            let defVal = try? UVCControlPayload.decodeUInt32(defBytes, control: name)
        else {
            return nil
        }
        return ControlRange(
            min: Int(minVal),
            max: Int(maxVal),
            step: Int(stepVal),
            defaultValue: Int(defVal),
            info: info
        )
    }

    // MARK: - Capabilities & Firmware Probing

    public func readFirmwareVersion() -> String? {
        guard readXULength(selector: .xuFirmwareVersion, name: "fw") == 3,
              let bytes = try? getBytes(unitID: MevoUSBConstants.extensionUnitID, selector: .xuFirmwareVersion, request: .getCur, length: 3, name: "fw"),
              bytes.count == 3,
              bytes.contains(where: { $0 != 0 }) else {
            return nil
        }
        return "\(bytes[0]).\(bytes[1]).\(bytes[2])"
    }

    public func readCapabilities(forceRefresh: Bool = false) -> CameraCapabilities {
        if !forceRefresh, let cached = cachedCapabilities {
            return cached
        }
        let defaults = CameraCapabilities()
        let ct = MevoUSBConstants.cameraTerminalUnitID
        let pu = MevoUSBConstants.processingUnitID
        let xu = MevoUSBConstants.extensionUnitID

        let zoomRange = readUInt16Range(unitID: ct, selector: .ctZoomAbsolute, name: "zoom") ?? defaults.zoom
        let panTiltRange = readPanTiltRange(fallback: defaults.panTilt)

        // Focus
        let focusAutoInfo = readInfo(unitID: ct, selector: .ctFocusAuto, name: "focus-auto")
        let supportsAutoFocus = focusAutoInfo != nil
        let autoFocusDef: Bool = {
            guard supportsAutoFocus,
                  let b = try? getBytes(unitID: ct, selector: .ctFocusAuto, request: .getDef, length: 1, name: "focus-auto.def"),
                  let v = try? UVCControlPayload.decodeUInt8(b, control: "focus-auto") else { return true }
            return v != 0
        }()
        let focusRange = readUInt16Range(unitID: ct, selector: .ctFocusAbsolute, name: "focus")

        // Exposure / Iris / Gain / Anti-Flicker
        let aeInfo = readInfo(unitID: ct, selector: .ctAutoExposureMode, name: "ae-mode")
        let supportsAutoExposure = aeInfo != nil
        let aeDefault: AutoExposureMode = {
            guard supportsAutoExposure,
                  let b = try? getBytes(unitID: ct, selector: .ctAutoExposureMode, request: .getDef, length: 1, name: "ae-mode.def"),
                  let v = try? UVCControlPayload.decodeUInt8(b, control: "ae-mode"),
                  let mode = AutoExposureMode(rawValue: v) else { return .aperturePriority }
            return mode
        }()
        let expTimeRange = readUInt32Range(unitID: ct, selector: .ctExposureTimeAbsolute, name: "exposure-time")
        let irisRange = readUInt16Range(unitID: ct, selector: .ctIrisAbsolute, name: "iris")
        let gainRange = readUInt16Range(unitID: pu, selector: .puGain, name: "gain")

        let plfInfo = readInfo(unitID: pu, selector: .puPowerLineFrequency, name: "power-line-freq")
        let supportsPLF = plfInfo != nil
        let plfDefault: PowerLineFrequency = {
            guard supportsPLF,
                  let b = try? getBytes(unitID: pu, selector: .puPowerLineFrequency, request: .getDef, length: 1, name: "power-line-freq.def"),
                  let v = try? UVCControlPayload.decodeUInt8(b, control: "power-line-freq"),
                  let mode = PowerLineFrequency(rawValue: v) else { return .hz50 }
            return mode
        }()

        // Image & Color
        let brightnessRange = readInt16Range(unitID: pu, selector: .puBrightness, name: "brightness") ?? defaults.brightness
        let contrastRange = readUInt16Range(unitID: pu, selector: .puContrast, name: "contrast") ?? defaults.contrast
        let saturationRange = readUInt16Range(unitID: pu, selector: .puSaturation, name: "saturation") ?? defaults.saturation
        let sharpnessRange = readUInt16Range(unitID: pu, selector: .puSharpness, name: "sharpness") ?? defaults.sharpness
        let wbTempRange = readUInt16Range(unitID: pu, selector: .puWhiteBalanceTemperature, name: "wb-temp") ?? defaults.whiteBalanceTemperature
        let wbAutoDef: Bool = {
            guard let b = try? getBytes(unitID: pu, selector: .puWhiteBalanceTemperatureAuto, request: .getDef, length: 1, name: "wb-auto.def"),
                  let v = try? UVCControlPayload.decodeUInt8(b, control: "wb-auto") else { return true }
            return v != 0
        }()

        // Firmware 1.4+ Extension Unit controls (only probed when XU reports modern lengths instead of legacy 12-byte stubs)
        let fwVersion = readFirmwareVersion()
        let hasModernXU = fwVersion != nil

        let supportsROI: Bool = hasModernXU && readXULength(selector: .xuROIOrigin, name: "xu-roi-origin") == 4
        let opticalZoomRange: ControlRange? = (hasModernXU && readXULength(selector: .xuOpticalZoom, name: "optical-zoom") == 2)
            ? readUInt16Range(unitID: xu, selector: .xuOpticalZoom, name: "optical-zoom")
            : nil
        let evCompRange: ControlRange? = (hasModernXU && readXULength(selector: .xuExposureCompensation, name: "ev-comp") == 2)
            ? readInt16Range(unitID: xu, selector: .xuExposureCompensation, name: "ev-comp")
            : nil
        let wbTintRange: ControlRange? = (hasModernXU && readXULength(selector: .xuWhiteBalanceTint, name: "wb-tint") == 2)
            ? readInt16Range(unitID: xu, selector: .xuWhiteBalanceTint, name: "wb-tint")
            : nil

        let caps = CameraCapabilities(
            zoom: zoomRange,
            panTilt: panTiltRange,
            supportsAutoFocus: supportsAutoFocus,
            autoFocusDefault: autoFocusDef,
            focus: focusRange,
            supportsROI: supportsROI,
            supportsAutoExposure: supportsAutoExposure,
            autoExposureDefault: aeDefault,
            exposureTime: expTimeRange,
            iris: irisRange,
            gain: gainRange,
            supportsPowerLineFrequency: supportsPLF,
            powerLineFrequencyDefault: plfDefault,
            brightness: brightnessRange,
            contrast: contrastRange,
            saturation: saturationRange,
            sharpness: sharpnessRange,
            whiteBalanceTemperature: wbTempRange,
            whiteBalanceAutoDefault: wbAutoDef,
            firmwareVersion: fwVersion,
            opticalZoom: opticalZoomRange,
            exposureCompensation: evCompRange,
            whiteBalanceTint: wbTintRange
        )
        cachedCapabilities = caps
        return caps
    }

    /// Lightweight refresh of only the dynamic M4/3 lens Iris/Aperture range after optical zoom moves
    /// (5 tiny USB reads instead of a full ~80-transfer capability scan).
    @discardableResult
    public func refreshIrisRange() -> ControlRange? {
        guard let latestIris = readUInt16Range(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctIrisAbsolute, name: "iris") else {
            return cachedCapabilities?.iris
        }
        if let prev = cachedCapabilities {
            cachedCapabilities = CameraCapabilities(
                zoom: prev.zoom,
                panTilt: prev.panTilt,
                supportsAutoFocus: prev.supportsAutoFocus,
                autoFocusDefault: prev.autoFocusDefault,
                focus: prev.focus,
                supportsROI: prev.supportsROI,
                supportsAutoExposure: prev.supportsAutoExposure,
                autoExposureDefault: prev.autoExposureDefault,
                exposureTime: prev.exposureTime,
                iris: latestIris,
                gain: prev.gain,
                supportsPowerLineFrequency: prev.supportsPowerLineFrequency,
                powerLineFrequencyDefault: prev.powerLineFrequencyDefault,
                brightness: prev.brightness,
                contrast: prev.contrast,
                saturation: prev.saturation,
                sharpness: prev.sharpness,
                whiteBalanceTemperature: prev.whiteBalanceTemperature,
                whiteBalanceAutoDefault: prev.whiteBalanceAutoDefault,
                firmwareVersion: prev.firmwareVersion,
                opticalZoom: prev.opticalZoom,
                exposureCompensation: prev.exposureCompensation,
                whiteBalanceTint: prev.whiteBalanceTint
            )
        }
        return latestIris
    }

    private func readPanTiltRange(fallback: PanTiltRange) -> PanTiltRange {
        let ct = MevoUSBConstants.cameraTerminalUnitID
        let info = readInfo(unitID: ct, selector: .ctPanTiltAbsolute, name: "pantilt") ?? [.supportsGet, .supportsSet]
        guard
            let minBytes = try? getBytes(unitID: ct, selector: .ctPanTiltAbsolute, request: .getMin, length: 8, name: "pantilt.min"),
            let maxBytes = try? getBytes(unitID: ct, selector: .ctPanTiltAbsolute, request: .getMax, length: 8, name: "pantilt.max"),
            let resBytes = try? getBytes(unitID: ct, selector: .ctPanTiltAbsolute, request: .getRes, length: 8, name: "pantilt.res"),
            let defBytes = try? getBytes(unitID: ct, selector: .ctPanTiltAbsolute, request: .getDef, length: 8, name: "pantilt.def"),
            let minPT = try? UVCControlPayload.decodePanTilt(minBytes, control: "pantilt"),
            let maxPT = try? UVCControlPayload.decodePanTilt(maxBytes, control: "pantilt"),
            let resPT = try? UVCControlPayload.decodePanTilt(resBytes, control: "pantilt"),
            let defPT = try? UVCControlPayload.decodePanTilt(defBytes, control: "pantilt")
        else {
            return fallback
        }
        return PanTiltRange(
            panMin: minPT.pan, panMax: maxPT.pan, panStep: resPT.pan, panDefault: defPT.pan,
            tiltMin: minPT.tilt, tiltMax: maxPT.tilt, tiltStep: resPT.tilt, tiltDefault: defPT.tilt,
            info: info
        )
    }

    // MARK: - Focus & ROI Controls (Firmware 1.4+)

    public func autoFocus() throws -> Bool {
        guard readCapabilities().supportsAutoFocus else { throw MevoError.unsupportedControl("auto-focus") }
        let bytes = try getBytes(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctFocusAuto, request: .getCur, length: 1, name: "focus-auto")
        return try UVCControlPayload.decodeUInt8(bytes, control: "focus-auto") != 0
    }

    public func setAutoFocus(_ enabled: Bool) throws {
        guard readCapabilities().supportsAutoFocus else { throw MevoError.unsupportedControl("auto-focus") }
        try setBytes(
            unitID: MevoUSBConstants.cameraTerminalUnitID,
            selector: .ctFocusAuto,
            name: "focus-auto",
            data: UVCControlPayload.encodeUInt8(enabled ? 1 : 0)
        )
    }

    public func focus() throws -> Int {
        guard readCapabilities().focus != nil else { throw MevoError.unsupportedControl("focus") }
        let bytes = try getBytes(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctFocusAbsolute, request: .getCur, length: 2, name: "focus")
        return Int(try UVCControlPayload.decodeUInt16(bytes, control: "focus"))
    }

    public func setFocus(_ value: Int, disableAutoIfNeeded: Bool = true) throws {
        guard let range = readCapabilities().focus else { throw MevoError.unsupportedControl("focus") }
        guard range.contains(value) else {
            throw MevoError.valueOutOfRange(control: "focus", value: value, min: range.min, max: range.max)
        }
        if readCapabilities().supportsAutoFocus, (try? autoFocus()) == true {
            if disableAutoIfNeeded {
                try setAutoFocus(false)
            } else {
                throw MevoError.focusLockedToAuto
            }
        }
        try setBytes(
            unitID: MevoUSBConstants.cameraTerminalUnitID,
            selector: .ctFocusAbsolute,
            name: "focus",
            data: UVCControlPayload.encodeUInt16(UInt16(range.clamp(value)))
        )
    }

    public func focusROI() throws -> FocusRegionOfInterest {
        guard readCapabilities().supportsROI else { throw MevoError.unsupportedControl("roi") }
        let originBytes = try getBytes(unitID: MevoUSBConstants.extensionUnitID, selector: .xuROIOrigin, request: .getCur, length: 4, name: "roi-origin")
        let sizeBytes = try getBytes(unitID: MevoUSBConstants.extensionUnitID, selector: .xuROISize, request: .getCur, length: 4, name: "roi-size")
        let (x, y) = try UVCControlPayload.decodeUInt16Pair(originBytes, control: "roi-origin")
        let (w, h) = try UVCControlPayload.decodeUInt16Pair(sizeBytes, control: "roi-size")
        return FocusRegionOfInterest(x: Int(x), y: Int(y), width: Int(w), height: Int(h))
    }

    public func setFocusROI(_ roi: FocusRegionOfInterest) throws {
        guard readCapabilities().supportsROI else { throw MevoError.unsupportedControl("roi") }
        let clamped = FocusRegionOfInterest(x: roi.x, y: roi.y, width: roi.width, height: roi.height)
        try setBytes(
            unitID: MevoUSBConstants.extensionUnitID,
            selector: .xuROIOrigin,
            name: "roi-origin",
            data: UVCControlPayload.encodeUInt16Pair(UInt16(clamped.x), UInt16(clamped.y))
        )
    }

    // MARK: - Exposure, Shutter, Aperture, Gain & Anti-Flicker (Firmware 1.4+)

    public func autoExposureMode() throws -> AutoExposureMode {
        guard readCapabilities().supportsAutoExposure else { throw MevoError.unsupportedControl("ae-mode") }
        let bytes = try getBytes(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctAutoExposureMode, request: .getCur, length: 1, name: "ae-mode")
        let raw = try UVCControlPayload.decodeUInt8(bytes, control: "ae-mode")
        return AutoExposureMode(rawValue: raw) ?? .aperturePriority
    }

    public func setAutoExposureMode(_ mode: AutoExposureMode) throws {
        guard readCapabilities().supportsAutoExposure else { throw MevoError.unsupportedControl("ae-mode") }
        try setBytes(
            unitID: MevoUSBConstants.cameraTerminalUnitID,
            selector: .ctAutoExposureMode,
            name: "ae-mode",
            data: UVCControlPayload.encodeUInt8(mode.rawValue)
        )
    }

    public func exposureTime() throws -> Int {
        guard readCapabilities().exposureTime != nil else { throw MevoError.unsupportedControl("exposure-time") }
        let bytes = try getBytes(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctExposureTimeAbsolute, request: .getCur, length: 4, name: "exposure-time")
        return Int(try UVCControlPayload.decodeUInt32(bytes, control: "exposure-time"))
    }

    public func setExposureTime(_ units100us: Int, switchToManualIfNeeded: Bool = true) throws {
        guard let range = readCapabilities().exposureTime else { throw MevoError.unsupportedControl("exposure-time") }
        guard range.contains(units100us) else {
            throw MevoError.valueOutOfRange(control: "shutter", value: units100us, min: range.min, max: range.max)
        }
        if readCapabilities().supportsAutoExposure, (try? autoExposureMode()) != .manual {
            if switchToManualIfNeeded {
                try setAutoExposureMode(.manual)
            } else {
                throw MevoError.exposureLockedToAuto
            }
        }
        try setBytes(
            unitID: MevoUSBConstants.cameraTerminalUnitID,
            selector: .ctExposureTimeAbsolute,
            name: "exposure-time",
            data: UVCControlPayload.encodeUInt32(UInt32(range.clamp(units100us)))
        )
    }

    public func iris() throws -> Int {
        guard readCapabilities().iris != nil else { throw MevoError.unsupportedControl("iris") }
        let bytes = try getBytes(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctIrisAbsolute, request: .getCur, length: 2, name: "iris")
        return Int(try UVCControlPayload.decodeUInt16(bytes, control: "iris"))
    }

    public func setIris(_ fStopTimes100: Int) throws {
        guard let range = readCapabilities().iris else { throw MevoError.unsupportedControl("iris") }
        guard range.contains(fStopTimes100) else {
            throw MevoError.valueOutOfRange(control: "iris", value: fStopTimes100, min: range.min, max: range.max)
        }
        try setBytes(
            unitID: MevoUSBConstants.cameraTerminalUnitID,
            selector: .ctIrisAbsolute,
            name: "iris",
            data: UVCControlPayload.encodeUInt16(UInt16(range.clamp(fStopTimes100)))
        )
    }

    public func gain() throws -> Int {
        guard readCapabilities().gain != nil else { throw MevoError.unsupportedControl("gain") }
        let bytes = try getBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puGain, request: .getCur, length: 2, name: "gain")
        return Int(try UVCControlPayload.decodeUInt16(bytes, control: "gain"))
    }

    public func setGain(_ value: Int) throws {
        guard let range = readCapabilities().gain else { throw MevoError.unsupportedControl("gain") }
        guard range.contains(value) else {
            throw MevoError.valueOutOfRange(control: "gain", value: value, min: range.min, max: range.max)
        }
        try setBytes(
            unitID: MevoUSBConstants.processingUnitID,
            selector: .puGain,
            name: "gain",
            data: UVCControlPayload.encodeUInt16(UInt16(range.clamp(value)))
        )
    }

    public func powerLineFrequency() throws -> PowerLineFrequency {
        guard readCapabilities().supportsPowerLineFrequency else { throw MevoError.unsupportedControl("anti-flicker") }
        let bytes = try getBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puPowerLineFrequency, request: .getCur, length: 1, name: "power-line-freq")
        let raw = try UVCControlPayload.decodeUInt8(bytes, control: "power-line-freq")
        return PowerLineFrequency(rawValue: raw) ?? .hz50
    }

    public func setPowerLineFrequency(_ frequency: PowerLineFrequency) throws {
        guard readCapabilities().supportsPowerLineFrequency else { throw MevoError.unsupportedControl("anti-flicker") }
        try setBytes(
            unitID: MevoUSBConstants.processingUnitID,
            selector: .puPowerLineFrequency,
            name: "power-line-freq",
            data: UVCControlPayload.encodeUInt8(frequency.rawValue)
        )
    }

    // MARK: - Extension Unit Controls (Optical Power Zoom, EV Comp, WB Tint)

    public func opticalZoom() throws -> Int {
        guard readCapabilities().isOpticalZoomAvailable else { throw MevoError.unsupportedControl("optical-zoom") }
        let bytes = try getBytes(unitID: MevoUSBConstants.extensionUnitID, selector: .xuOpticalZoom, request: .getCur, length: 2, name: "optical-zoom")
        return Int(try UVCControlPayload.decodeUInt16(bytes, control: "optical-zoom"))
    }

    public func setOpticalZoom(_ tenthsMM: Int) throws {
        guard let range = readCapabilities().opticalZoom, range.max > range.min else {
            throw MevoError.unsupportedControl("optical-zoom")
        }
        guard range.contains(tenthsMM) else {
            throw MevoError.valueOutOfRange(control: "optical-zoom", value: tenthsMM, min: range.min, max: range.max)
        }
        try setBytes(
            unitID: MevoUSBConstants.extensionUnitID,
            selector: .xuOpticalZoom,
            name: "optical-zoom",
            data: UVCControlPayload.encodeUInt16(UInt16(range.clamp(tenthsMM)))
        )
    }

    public func exposureCompensation() throws -> Int {
        guard readCapabilities().exposureCompensation != nil else { throw MevoError.unsupportedControl("ev") }
        let bytes = try getBytes(unitID: MevoUSBConstants.extensionUnitID, selector: .xuExposureCompensation, request: .getCur, length: 2, name: "ev-comp")
        return Int(try UVCControlPayload.decodeInt16(bytes, control: "ev-comp"))
    }

    public func setExposureCompensation(_ tenthsEV: Int) throws {
        guard let range = readCapabilities().exposureCompensation else { throw MevoError.unsupportedControl("ev") }
        guard range.contains(tenthsEV) else {
            throw MevoError.valueOutOfRange(control: "ev", value: tenthsEV, min: range.min, max: range.max)
        }
        try setBytes(
            unitID: MevoUSBConstants.extensionUnitID,
            selector: .xuExposureCompensation,
            name: "ev-comp",
            data: UVCControlPayload.encodeInt16(Int16(range.clamp(tenthsEV)))
        )
    }

    public func whiteBalanceTint() throws -> Int {
        guard readCapabilities().whiteBalanceTint != nil else { throw MevoError.unsupportedControl("wb-tint") }
        let bytes = try getBytes(unitID: MevoUSBConstants.extensionUnitID, selector: .xuWhiteBalanceTint, request: .getCur, length: 2, name: "wb-tint")
        return Int(try UVCControlPayload.decodeInt16(bytes, control: "wb-tint"))
    }

    public func setWhiteBalanceTint(_ value: Int) throws {
        guard let range = readCapabilities().whiteBalanceTint else { throw MevoError.unsupportedControl("wb-tint") }
        guard range.contains(value) else {
            throw MevoError.valueOutOfRange(control: "wb-tint", value: value, min: range.min, max: range.max)
        }
        try setBytes(
            unitID: MevoUSBConstants.extensionUnitID,
            selector: .xuWhiteBalanceTint,
            name: "wb-tint",
            data: UVCControlPayload.encodeInt16(Int16(range.clamp(value)))
        )
    }

    // MARK: - Camera Terminal PTZ Controls

    public func zoom() throws -> Int {
        let bytes = try getBytes(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctZoomAbsolute, request: .getCur, length: 2, name: "zoom")
        return Int(try UVCControlPayload.decodeUInt16(bytes, control: "zoom"))
    }

    public func setZoom(_ value: Int) throws {
        let range = readCapabilities().zoom
        guard range.contains(value) else {
            throw MevoError.valueOutOfRange(control: "zoom", value: value, min: range.min, max: range.max)
        }
        let snapped = range.clamp(value)
        try setBytes(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctZoomAbsolute, name: "zoom", data: UVCControlPayload.encodeUInt16(UInt16(snapped)))
    }

    public func panTiltRaw() throws -> (pan: Int32, tilt: Int32) {
        let bytes = try getBytes(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctPanTiltAbsolute, request: .getCur, length: 8, name: "pantilt")
        return try UVCControlPayload.decodePanTilt(bytes, control: "pantilt")
    }

    public func panTiltPercent() throws -> (pan: Int, tilt: Int) {
        let raw = try panTiltRaw()
        let range = readCapabilities().panTilt
        return (range.panRawToPercent(raw.pan), range.tiltRawToPercent(raw.tilt))
    }

    public func setPanTiltPercent(pan: Int, tilt: Int) throws {
        guard (0...100).contains(pan) else {
            throw MevoError.valueOutOfRange(control: "pan", value: pan, min: 0, max: 100)
        }
        guard (0...100).contains(tilt) else {
            throw MevoError.valueOutOfRange(control: "tilt", value: tilt, min: 0, max: 100)
        }
        let range = readCapabilities().panTilt
        try setPanTiltRaw(pan: range.panPercentToRaw(pan), tilt: range.tiltPercentToRaw(tilt))
    }

    public func setPanTiltRaw(pan: Int32, tilt: Int32) throws {
        let data = UVCControlPayload.encodePanTilt(pan: pan, tilt: tilt)
        try setBytes(unitID: MevoUSBConstants.cameraTerminalUnitID, selector: .ctPanTiltAbsolute, name: "pantilt", data: data)
    }

    // MARK: - Processing Unit Controls (Image & Color)

    public func brightness() throws -> Int {
        let bytes = try getBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puBrightness, request: .getCur, length: 2, name: "brightness")
        return Int(try UVCControlPayload.decodeInt16(bytes, control: "brightness"))
    }

    public func setBrightness(_ value: Int) throws {
        let range = readCapabilities().brightness
        guard range.contains(value) else {
            throw MevoError.valueOutOfRange(control: "brightness", value: value, min: range.min, max: range.max)
        }
        try setBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puBrightness, name: "brightness", data: UVCControlPayload.encodeInt16(Int16(range.clamp(value))))
    }

    public func contrast() throws -> Int {
        let bytes = try getBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puContrast, request: .getCur, length: 2, name: "contrast")
        return Int(try UVCControlPayload.decodeUInt16(bytes, control: "contrast"))
    }

    public func setContrast(_ value: Int) throws {
        let range = readCapabilities().contrast
        guard range.contains(value) else {
            throw MevoError.valueOutOfRange(control: "contrast", value: value, min: range.min, max: range.max)
        }
        try setBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puContrast, name: "contrast", data: UVCControlPayload.encodeUInt16(UInt16(range.clamp(value))))
    }

    public func saturation() throws -> Int {
        let bytes = try getBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puSaturation, request: .getCur, length: 2, name: "saturation")
        return Int(try UVCControlPayload.decodeUInt16(bytes, control: "saturation"))
    }

    public func setSaturation(_ value: Int) throws {
        let range = readCapabilities().saturation
        guard range.contains(value) else {
            throw MevoError.valueOutOfRange(control: "saturation", value: value, min: range.min, max: range.max)
        }
        try setBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puSaturation, name: "saturation", data: UVCControlPayload.encodeUInt16(UInt16(range.clamp(value))))
    }

    public func sharpness() throws -> Int {
        let bytes = try getBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puSharpness, request: .getCur, length: 2, name: "sharpness")
        return Int(try UVCControlPayload.decodeUInt16(bytes, control: "sharpness"))
    }

    public func setSharpness(_ value: Int) throws {
        let range = readCapabilities().sharpness
        guard range.contains(value) else {
            throw MevoError.valueOutOfRange(control: "sharpness", value: value, min: range.min, max: range.max)
        }
        try setBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puSharpness, name: "sharpness", data: UVCControlPayload.encodeUInt16(UInt16(range.clamp(value))))
    }

    public func whiteBalanceAuto() throws -> Bool {
        let bytes = try getBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puWhiteBalanceTemperatureAuto, request: .getCur, length: 1, name: "wb-auto")
        return try UVCControlPayload.decodeUInt8(bytes, control: "wb-auto") != 0
    }

    public func setWhiteBalanceAuto(_ enabled: Bool) throws {
        try setBytes(
            unitID: MevoUSBConstants.processingUnitID,
            selector: .puWhiteBalanceTemperatureAuto,
            name: "wb-auto",
            data: UVCControlPayload.encodeUInt8(enabled ? 1 : 0)
        )
    }

    public func whiteBalanceTemperature() throws -> Int {
        let bytes = try getBytes(unitID: MevoUSBConstants.processingUnitID, selector: .puWhiteBalanceTemperature, request: .getCur, length: 2, name: "wb-temp")
        return Int(try UVCControlPayload.decodeUInt16(bytes, control: "wb-temp"))
    }

    public func setWhiteBalanceTemperature(_ kelvin: Int, disableAutoIfNeeded: Bool = true) throws {
        let range = readCapabilities().whiteBalanceTemperature
        guard range.contains(kelvin) else {
            throw MevoError.valueOutOfRange(control: "wb-temp", value: kelvin, min: range.min, max: range.max)
        }
        if try whiteBalanceAuto() {
            if disableAutoIfNeeded {
                try setWhiteBalanceAuto(false)
            } else {
                throw MevoError.whiteBalanceLockedToAuto
            }
        }
        try setBytes(
            unitID: MevoUSBConstants.processingUnitID,
            selector: .puWhiteBalanceTemperature,
            name: "wb-temp",
            data: UVCControlPayload.encodeUInt16(UInt16(range.clamp(kelvin)))
        )
    }

    // MARK: - Batch Read / Write / Reset

    public func readVideoState(audioVolume: Double = 1.0, audioMuted: Bool = false) throws -> CameraState {
        let caps = readCapabilities()
        let z = try zoom()
        let pt = try panTiltPercent()
        let b = try brightness()
        let c = try contrast()
        let s = try saturation()
        let sh = try sharpness()
        let wbAuto = try whiteBalanceAuto()
        let wbTemp = try whiteBalanceTemperature()

        let af = caps.supportsAutoFocus ? (try? autoFocus()) : nil
        let foc = caps.focus != nil ? (try? focus()) : nil
        let ae = caps.supportsAutoExposure ? (try? autoExposureMode()) : nil
        let exp = caps.exposureTime != nil ? (try? exposureTime()) : nil
        let ir = caps.iris != nil ? (try? iris()) : nil
        let gn = caps.gain != nil ? (try? gain()) : nil
        let plf = caps.supportsPowerLineFrequency ? (try? powerLineFrequency()) : nil
        let roiVal = caps.supportsROI ? (try? focusROI()) : nil
        let optZ = caps.isOpticalZoomAvailable ? (try? opticalZoom()) : nil
        let evVal = caps.exposureCompensation != nil ? (try? exposureCompensation()) : nil
        let tintVal = caps.whiteBalanceTint != nil ? (try? whiteBalanceTint()) : nil

        return CameraState(
            zoom: z,
            pan: pt.pan,
            tilt: pt.tilt,
            brightness: b,
            contrast: c,
            saturation: s,
            sharpness: sh,
            whiteBalanceAuto: wbAuto,
            whiteBalanceTemperature: wbTemp,
            audioVolume: audioVolume,
            audioMuted: audioMuted,
            autoFocus: af,
            focus: foc,
            autoExposureMode: ae,
            exposureTime: exp,
            iris: ir,
            gain: gn,
            powerLineFrequency: plf,
            roi: roiVal,
            opticalZoom: optZ,
            exposureCompensation: evVal,
            whiteBalanceTint: tintVal
        )
    }

    public func applyVideoState(_ state: CameraState) throws {
        let caps = readCapabilities()

        // Clamp values cleanly to connected firmware ranges so cross-firmware presets never fail.
        try setZoom(caps.zoom.clamp(state.zoom))
        try setPanTiltPercent(pan: min(max(state.pan, 0), 100), tilt: min(max(state.tilt, 0), 100))
        try setBrightness(caps.brightness.clamp(state.brightness))
        try setContrast(caps.contrast.clamp(state.contrast))
        try setSaturation(caps.saturation.clamp(state.saturation))
        try setSharpness(caps.sharpness.clamp(state.sharpness))

        try setWhiteBalanceAuto(false)
        try setWhiteBalanceTemperature(caps.whiteBalanceTemperature.clamp(state.whiteBalanceTemperature), disableAutoIfNeeded: false)
        if state.whiteBalanceAuto {
            try setWhiteBalanceAuto(true)
        }

        if let optZ = state.opticalZoom, let range = caps.opticalZoom, range.max > range.min {
            try? setOpticalZoom(range.clamp(optZ))
        }
        if let plf = state.powerLineFrequency, caps.supportsPowerLineFrequency {
            try setPowerLineFrequency(plf)
        }
        if let gn = state.gain, let range = caps.gain {
            try setGain(range.clamp(gn))
        }
        if let ir = state.iris, let range = caps.iris {
            try setIris(range.clamp(ir))
        }
        if let ev = state.exposureCompensation, let range = caps.exposureCompensation {
            try setExposureCompensation(range.clamp(ev))
        }
        if let tint = state.whiteBalanceTint, let range = caps.whiteBalanceTint {
            try setWhiteBalanceTint(range.clamp(tint))
        }
        if caps.supportsAutoExposure, let mode = state.autoExposureMode {
            if mode == .manual, let exp = state.exposureTime, let range = caps.exposureTime {
                try setAutoExposureMode(.manual)
                try setExposureTime(range.clamp(exp), switchToManualIfNeeded: false)
            } else {
                try setAutoExposureMode(mode)
            }
        }
        if let roi = state.roi, caps.supportsROI {
            try setFocusROI(roi)
        }
        if caps.supportsAutoFocus, let af = state.autoFocus {
            if af {
                try setAutoFocus(true)
            } else {
                try setAutoFocus(false)
                if let foc = state.focus, let range = caps.focus {
                    try setFocus(range.clamp(foc), disableAutoIfNeeded: false)
                }
            }
        }
    }

    public func resetPTZ() throws {
        let caps = readCapabilities()
        try setZoom(caps.zoom.safeDefault)
        try setPanTiltRaw(pan: caps.panTilt.panDefault, tilt: caps.panTilt.tiltDefault)
    }

    public func resetFocus() throws {
        let caps = readCapabilities()
        if caps.supportsROI {
            try setFocusROI(FocusRegionOfInterest())
        }
        if caps.supportsAutoFocus {
            try setAutoFocus(caps.autoFocusDefault)
        }
    }

    public func resetExposure() throws {
        let caps = readCapabilities()
        if caps.supportsAutoExposure {
            try setAutoExposureMode(caps.autoExposureDefault)
        }
        if let irisRange = caps.iris {
            try setIris(irisRange.safeDefault)
        }
        if let gainRange = caps.gain {
            try setGain(gainRange.safeDefault)
        }
        if let evRange = caps.exposureCompensation {
            try setExposureCompensation(evRange.safeDefault)
        }
        if caps.supportsPowerLineFrequency {
            try setPowerLineFrequency(.hz50)
        }
    }

    public func resetImage() throws {
        let caps = readCapabilities()
        try setBrightness(caps.brightness.safeDefault)
        try setContrast(caps.contrast.safeDefault)
        try setSaturation(caps.saturation.safeDefault)
        try setSharpness(caps.sharpness.safeDefault)
        try setWhiteBalanceAuto(false)
        try setWhiteBalanceTemperature(caps.whiteBalanceTemperature.safeDefault, disableAutoIfNeeded: false)
        try setWhiteBalanceAuto(caps.whiteBalanceAutoDefault)
        if let tintRange = caps.whiteBalanceTint {
            try setWhiteBalanceTint(tintRange.safeDefault)
        }
    }
}

// MARK: - USB Hot-Plug Monitor

/// Observes macOS IOKit USB attach/detach notifications for Mevo Core (`0x046d:0xd11a`).
public final class USBHotPlugMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.mevocore.kit.hotplug")
    private var notificationPort: IONotificationPortRef?
    private var matchedIterator: io_iterator_t = 0
    private var terminatedIterator: io_iterator_t = 0
    private let onChange: @Sendable () -> Void

    public init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    public func start() {
        guard notificationPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notificationPort = port
        IONotificationPortSetDispatchQueue(port, queue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()

        if let attachMatching = makeMatchingDict() {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOFirstMatchNotification,
                attachMatching,
                Self.callback,
                refcon,
                &matchedIterator
            )
            if kr == kIOReturnSuccess {
                Self.drain(iterator: matchedIterator)
            }
        }

        if let detachMatching = makeMatchingDict() {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOTerminatedNotification,
                detachMatching,
                Self.callback,
                refcon,
                &terminatedIterator
            )
            if kr == kIOReturnSuccess {
                Self.drain(iterator: terminatedIterator)
            }
        }
    }

    public func stop() {
        if matchedIterator != 0 {
            IOObjectRelease(matchedIterator)
            matchedIterator = 0
        }
        if terminatedIterator != 0 {
            IOObjectRelease(terminatedIterator)
            terminatedIterator = 0
        }
        if let port = notificationPort {
            IONotificationPortDestroy(port)
            notificationPort = nil
        }
    }

    private func makeMatchingDict() -> NSMutableDictionary? {
        guard let dict = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else {
            return nil
        }
        dict[kUSBVendorID] = Int(MevoUSBConstants.vendorID)
        dict[kUSBProductID] = Int(MevoUSBConstants.productID)
        return dict
    }

    private static func drain(iterator: io_iterator_t) {
        while case let obj = IOIteratorNext(iterator), obj != 0 {
            IOObjectRelease(obj)
        }
    }

    private static let callback: IOServiceMatchingCallback = { refcon, iterator in
        USBHotPlugMonitor.drain(iterator: iterator)
        guard let refcon else { return }
        let monitor = Unmanaged<USBHotPlugMonitor>.fromOpaque(refcon).takeUnretainedValue()
        monitor.onChange()
    }
}
