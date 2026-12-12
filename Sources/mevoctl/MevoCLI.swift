import Foundation
import MevoCoreKit

enum CLIError: Error, LocalizedError {
    case invalidUsage(String)
    case unknownCommand(String)
    case missingValue(String)
    case invalidValue(flag: String, value: String, expected: String)

    var errorDescription: String? {
        switch self {
        case .invalidUsage(let msg): msg
        case .unknownCommand(let cmd): "Unknown command '\(cmd)'. Run 'mevoctl --help' for usage."
        case .missingValue(let flag): "Missing value for '\(flag)'."
        case .invalidValue(let flag, let value, let expected): "Invalid value '\(value)' for '\(flag)' (expected \(expected))."
        }
    }
}

struct GlobalOptions {
    var serial: String?
    var json: Bool = false
    var presetsFile: URL?
}

@main
struct MevoCLI {
    static let version = AppVersionInfo.fallbackVersion

    static func main() async {
        do {
            try await run(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            fputs("Error: \(message)\n", stderr)
            exit(1)
        }
    }

    static func run(arguments rawArgs: [String]) async throws {
        var globals = GlobalOptions()
        var args: [String] = []

        var i = 0
        while i < rawArgs.count {
            let arg = rawArgs[i]
            switch arg {
            case "--json", "-j":
                globals.json = true
                i += 1
            case "--serial", "-s":
                guard i + 1 < rawArgs.count else { throw CLIError.missingValue(arg) }
                globals.serial = rawArgs[i + 1]
                i += 2
            case "--presets-file":
                guard i + 1 < rawArgs.count else { throw CLIError.missingValue(arg) }
                globals.presetsFile = URL(fileURLWithPath: (rawArgs[i + 1] as NSString).expandingTildeInPath)
                i += 2
            case "--version", "-v":
                print("mevoctl \(version)")
                return
            case "--help", "-h":
                if args.isEmpty {
                    printHelp()
                    return
                } else {
                    args.append(arg)
                    i += 1
                }
            default:
                args.append(arg)
                i += 1
            }
        }

        guard let command = args.first else {
            printHelp()
            return
        }
        let subArgs = Array(args.dropFirst())
        let presetStore = PresetStore(fileURL: globals.presetsFile ?? PresetStore.defaultFileURL)

        switch command.lowercased() {
        case "help":
            printHelp()
        case "list", "ls", "devices":
            try handleList(globals: globals)
        case "status", "info":
            try handleStatus(globals: globals, presetStore: presetStore)
        case "formats":
            try handleFormats(globals: globals)
        case "get":
            try handleGet(args: subArgs, globals: globals, presetStore: presetStore)
        case "set":
            try handleSet(args: subArgs, globals: globals, presetStore: presetStore)
        case "focus", "af":
            try handleFocus(args: subArgs, globals: globals, presetStore: presetStore)
        case "exposure", "exp":
            try handleExposure(args: subArgs, globals: globals, presetStore: presetStore)
        case "ptz":
            try handlePTZ(args: subArgs, globals: globals, presetStore: presetStore)
        case "audio":
            try handleAudio(args: subArgs, globals: globals, presetStore: presetStore)
        case "reset":
            try handleReset(args: subArgs, globals: globals, presetStore: presetStore)
        case "preset", "presets":
            try handlePreset(args: subArgs, globals: globals, presetStore: presetStore)
        case "snapshot", "snap":
            try await handleSnapshot(args: subArgs, globals: globals, presetStore: presetStore)
        case "watch":
            try await handleWatch(args: subArgs, globals: globals, presetStore: presetStore)
        case "update", "check-update":
            try await handleUpdate(globals: globals)
        default:
            throw CLIError.unknownCommand(command)
        }
    }

    // MARK: - Command Handlers

    private static func handleList(globals: GlobalOptions) throws {
        let devices = MevoController.discoverDevices()
        if globals.json {
            try printJSON(devices)
            return
        }
        if devices.isEmpty {
            print("No Mevo Core devices detected over USB.")
            return
        }
        print("Connected Mevo Core Devices (\(devices.count)):")
        for dev in devices {
            let speed = dev.linkSpeedMbps.map { "\($0) Mb/s" } ?? "Unknown speed"
            let fw = dev.firmwareVersion.map { "Firmware \($0)" } ?? "Legacy USB firmware"
            let audioStr = dev.audioDevice.map { "\($0.name) (ID \($0.deviceID), \(Int($0.sampleRate)) Hz, \($0.channelCount)ch)" } ?? "Not detected"
            let formatSummary = dev.videoFormats.map { "\($0.shortKey) (\($0.resolutionString))" }.joined(separator: ", ")
            print("  • \(dev.productName) [\(dev.usbIDString)] — \(fw)")
            print("      Serial:   \(dev.serialNumber)")
            print("      Location: \(dev.locationHex) (\(speed))")
            print("      Audio:    \(audioStr)")
            if !formatSummary.isEmpty {
                print("      Video:    \(formatSummary)")
            }
        }
    }

    private static func handleStatus(globals: GlobalOptions, presetStore: PresetStore) throws {
        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
        let state = try controller.readState()
        let caps = controller.capabilities

        if globals.json {
            struct StatusPayload: Codable {
                let device: MevoDeviceInfo
                let state: CameraState
                let capabilities: CameraCapabilities
            }
            try printJSON(StatusPayload(device: controller.deviceInfo, state: state, capabilities: caps))
            return
        }

        let dev = controller.deviceInfo
        let fwTag = dev.firmwareVersion.map { " · FW \($0)" } ?? ""
        print("\(dev.productName)  [\(dev.usbIDString) · Serial \(dev.serialNumber)\(fwTag) · \(dev.locationHex)]")
        print(String(repeating: "─", count: 72))

        if caps.supportsAutoFocus || caps.focus != nil || caps.isOpticalZoomAvailable {
            print("Lens & Focus")
            if let af = state.autoFocus {
                printRow("Auto Focus", af ? "On" : "Off", "default \(caps.autoFocusDefault ? "On" : "Off")")
            }
            if let foc = state.focus, let r = caps.focus {
                printRow("Manual Focus", "\(foc)", "range \(r.min)–\(r.max), default \(r.safeDefault)")
            }
            if let roi = state.roi {
                printRow("Focus ROI", "(\(roi.x), \(roi.y))", "\(roi.width)×\(roi.height) in \(roi.sensorWidth)×\(roi.sensorHeight)")
            }
            if let opt = state.opticalZoom, let r = caps.opticalZoom, r.max > r.min {
                printRow("Optical Zoom", CameraCapabilities.formatFocalLength(tenthsMM: opt), "range \(CameraCapabilities.formatFocalLength(tenthsMM: r.min))–\(CameraCapabilities.formatFocalLength(tenthsMM: r.max))")
            }
            print("")
        }

        if caps.supportsAutoExposure || caps.iris != nil || caps.gain != nil || caps.supportsPowerLineFrequency {
            print("Exposure & Anti-Flicker")
            if let ae = state.autoExposureMode {
                printRow("Exposure Mode", ae.displayName, "default \(caps.autoExposureDefault.displayName)")
            }
            if let exp = state.exposureTime, let r = caps.exposureTime {
                printRow("Shutter Speed", CameraCapabilities.formatShutterSpeed(units100us: exp), "raw \(exp), range \(CameraCapabilities.formatShutterSpeed(units100us: r.min))–\(CameraCapabilities.formatShutterSpeed(units100us: r.max))")
            }
            if let iris = state.iris, let r = caps.iris {
                printRow("Aperture (Iris)", CameraCapabilities.formatAperture(fStopTimes100: iris), "range \(CameraCapabilities.formatAperture(fStopTimes100: r.min))–\(CameraCapabilities.formatAperture(fStopTimes100: r.max))")
            }
            if let gain = state.gain, let r = caps.gain {
                printRow("Gain / ISO", "\(gain)", "range \(r.min)–\(r.max), default \(r.safeDefault)")
            }
            if let ev = state.exposureCompensation, let r = caps.exposureCompensation {
                printRow("Exposure Comp", CameraCapabilities.formatEV(ev), "range \(CameraCapabilities.formatEV(r.min))–\(CameraCapabilities.formatEV(r.max))")
            }
            if let plf = state.powerLineFrequency {
                printRow("Anti-Flicker", plf.displayName, "options: off, 50hz, 60hz, auto")
            }
            print("")
        }

        print("Framing (Digital PTZ)")
        printRow("Digital Zoom", caps.formatDigitalZoom(state.zoom), "raw \(state.zoom), range \(caps.formatDigitalZoom(caps.zoom.min))–\(caps.formatDigitalZoom(caps.zoom.max))")
        printRow("Pan", "\(state.pan)%", "range 0–100%, center \(caps.panTilt.panRawToPercent(caps.panTilt.panDefault))%")
        printRow("Tilt", "\(state.tilt)%", "range 0–100%, center \(caps.panTilt.tiltRawToPercent(caps.panTilt.tiltDefault))%")
        print("")

        print("Image & Color")
        printRow("Brightness", "\(state.brightness)", "range \(caps.brightness.min)–\(caps.brightness.max), default \(caps.brightness.safeDefault)")
        printRow("Contrast", "\(state.contrast)", "range \(caps.contrast.min)–\(caps.contrast.max), default \(caps.contrast.safeDefault)")
        printRow("Saturation", "\(state.saturation)", "range \(caps.saturation.min)–\(caps.saturation.max), default \(caps.saturation.safeDefault)")
        printRow("Sharpness", "\(state.sharpness)", "range \(caps.sharpness.min)–\(caps.sharpness.max), default \(caps.sharpness.safeDefault)")
        printRow("White Balance", state.whiteBalanceAuto ? "Auto" : "Manual", "default \(caps.whiteBalanceAutoDefault ? "Auto" : "Manual")")
        printRow("WB Temperature", "\(state.whiteBalanceTemperature) K", "range \(caps.whiteBalanceTemperature.min)–\(caps.whiteBalanceTemperature.max) K, default \(caps.whiteBalanceTemperature.safeDefault) K")
        if let tint = state.whiteBalanceTint, let r = caps.whiteBalanceTint {
            printRow("WB Tint", "\(tint)", "range \(r.min)–\(r.max), default \(r.safeDefault)")
        }
        print("")

        print("USB Audio")
        printRow("Input Volume", "\(state.audioVolumePercent)%", "range 0–100%")
        printRow("Muted", state.audioMuted ? "Yes" : "No", dev.audioDevice.map { "\(Int($0.sampleRate)) Hz · \($0.channelCount)ch" } ?? "unavailable")
    }

    private static func handleFormats(globals: GlobalOptions) throws {
        let controller = try MevoController(serialOrLocation: globals.serial)
        let formats = controller.deviceInfo.videoFormats
        if globals.json {
            try printJSON(formats)
            return
        }
        print("Supported Video Formats for \(controller.deviceInfo.productName):")
        for fmt in formats {
            let rates = fmt.frameRates.map { formatFPS($0) }.joined(separator: ", ")
            print("  • \(fmt.displayName) [\(fmt.codecFourCC)]  —  \(rates) fps")
        }
    }

    private static func handleGet(args: [String], globals: GlobalOptions, presetStore: PresetStore) throws {
        guard let key = args.first?.lowercased() else {
            throw CLIError.invalidUsage("Usage: mevoctl get <focus-auto|focus|roi|optical-zoom|ae-mode|shutter|iris|gain|ev|flicker|zoom|pan|tilt|ptz|brightness|contrast|saturation|sharpness|wb-auto|wb-temp|wb-tint|volume|mute>")
        }
        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
        let state = try controller.readState()

        if globals.json {
            switch key {
            case "focus-auto", "af": try printJSON(["autoFocus": state.autoFocus])
            case "focus": try printJSON(["focus": state.focus])
            case "roi": try printJSON(state.roi)
            case "optical-zoom", "focal": try printJSON(["opticalZoomTenthsMM": state.opticalZoom])
            case "ae-mode", "ae": try printJSON(["autoExposureMode": state.autoExposureMode?.shortKey])
            case "shutter", "exposure", "exposure-time": try printJSON(["exposureTime100us": state.exposureTime])
            case "iris", "aperture": try printJSON(["irisFStopTimes100": state.iris])
            case "gain", "iso": try printJSON(["gain": state.gain])
            case "ev", "exposure-comp": try printJSON(["exposureCompensationTenthsEV": state.exposureCompensation])
            case "flicker", "anti-flicker", "power-line": try printJSON(["powerLineFrequency": state.powerLineFrequency?.shortKey])
            case "zoom": try printJSON(["zoom": state.zoom])
            case "pan": try printJSON(["pan": state.pan])
            case "tilt": try printJSON(["tilt": state.tilt])
            case "ptz": try printJSON(["zoom": state.zoom, "pan": state.pan, "tilt": state.tilt])
            case "brightness": try printJSON(["brightness": state.brightness])
            case "contrast": try printJSON(["contrast": state.contrast])
            case "saturation": try printJSON(["saturation": state.saturation])
            case "sharpness": try printJSON(["sharpness": state.sharpness])
            case "wb-auto", "wb_auto": try printJSON(["whiteBalanceAuto": state.whiteBalanceAuto])
            case "wb-temp", "wb_temp", "wb": try printJSON(["whiteBalanceTemperature": state.whiteBalanceTemperature])
            case "wb-tint", "tint": try printJSON(["whiteBalanceTint": state.whiteBalanceTint])
            case "volume", "audio-volume": try printJSON(["audioVolumePercent": state.audioVolumePercent])
            case "mute", "audio-mute": try printJSON(["audioMuted": state.audioMuted])
            default:
                throw CLIError.invalidUsage("Unknown control '\(key)'.")
            }
            return
        }

        switch key {
        case "focus-auto", "af": print((state.autoFocus ?? false) ? "on" : "off")
        case "focus": print(state.focus.map(String.init) ?? "unsupported")
        case "roi":
            if let roi = state.roi {
                print("x=\(roi.x) y=\(roi.y) w=\(roi.width) h=\(roi.height)")
            } else {
                print("unsupported")
            }
        case "optical-zoom", "focal":
            print(state.opticalZoom.map { CameraCapabilities.formatFocalLength(tenthsMM: $0) } ?? "unsupported")
        case "ae-mode", "ae": print(state.autoExposureMode?.shortKey ?? "unsupported")
        case "shutter", "exposure", "exposure-time":
            print(state.exposureTime.map { "\(CameraCapabilities.formatShutterSpeed(units100us: $0)) (\($0))" } ?? "unsupported")
        case "iris", "aperture":
            print(state.iris.map { CameraCapabilities.formatAperture(fStopTimes100: $0) } ?? "unsupported")
        case "gain", "iso": print(state.gain.map(String.init) ?? "unsupported")
        case "ev", "exposure-comp":
            print(state.exposureCompensation.map { CameraCapabilities.formatEV($0) } ?? "unsupported")
        case "flicker", "anti-flicker", "power-line": print(state.powerLineFrequency?.shortKey ?? "unsupported")
        case "zoom": print(controller.capabilities.formatDigitalZoom(state.zoom))
        case "pan": print(state.pan)
        case "tilt": print(state.tilt)
        case "ptz": print("zoom=\(controller.capabilities.formatDigitalZoom(state.zoom)) pan=\(state.pan)% tilt=\(state.tilt)%")
        case "brightness": print(state.brightness)
        case "contrast": print(state.contrast)
        case "saturation": print(state.saturation)
        case "sharpness": print(state.sharpness)
        case "wb-auto", "wb_auto": print(state.whiteBalanceAuto ? "on" : "off")
        case "wb-temp", "wb_temp", "wb": print(state.whiteBalanceTemperature)
        case "wb-tint", "tint": print(state.whiteBalanceTint.map(String.init) ?? "unsupported")
        case "volume", "audio-volume": print(state.audioVolumePercent)
        case "mute", "audio-mute": print(state.audioMuted ? "on" : "off")
        default:
            throw CLIError.invalidUsage("Unknown control '\(key)'.")
        }
    }

    private static func handleSet(args: [String], globals: GlobalOptions, presetStore: PresetStore) throws {
        guard !args.isEmpty else {
            throw CLIError.invalidUsage("Usage: mevoctl set <control> <value>  OR  mevoctl set [--focus-auto on|off] [--focus 0..100] [--optical-zoom 14..42mm] [--ae-mode auto|manual] [--shutter 1/50] [--iris f/5.9] [--gain 0..7] [--ev 0.0] [--flicker 50hz|60hz|auto|off] [--zoom 1.0x..4.0x] [--pan 0..100] [--tilt 0..100] [--brightness -10..10] [--contrast 0..40] [--saturation 0..40] [--sharpness 0..20] [--wb-auto on|off] [--wb-temp 2500..7500] [--wb-tint -20..20] [--volume 0..100] [--mute on|off|toggle]")
        }
        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)

        if !args[0].hasPrefix("-") {
            guard args.count >= 2 else {
                throw CLIError.invalidUsage("Usage: mevoctl set <control> <value>")
            }
            try applySingleControl(controller: controller, key: args[0].lowercased(), rawValue: args[1])
        } else {
            var pendingPan: Int?
            var pendingTilt: Int?
            var idx = 0
            while idx < args.count {
                let flag = args[idx]
                guard idx + 1 < args.count else { throw CLIError.missingValue(flag) }
                let value = args[idx + 1]
                idx += 2
                switch flag {
                case "--pan":
                    pendingPan = try parseInt(flag: flag, value: value)
                case "--tilt":
                    pendingTilt = try parseInt(flag: flag, value: value)
                default:
                    let key = flag.trimmingCharacters(in: CharacterSet(charactersIn: "-")).lowercased()
                    try applySingleControl(controller: controller, key: key, rawValue: value)
                }
            }
            if pendingPan != nil || pendingTilt != nil {
                let current = try controller.uvc.panTiltPercent()
                try controller.setPanTilt(pan: pendingPan ?? current.pan, tilt: pendingTilt ?? current.tilt)
            }
        }

        let updated = try controller.readState()
        if globals.json {
            try printJSON(updated)
        } else {
            print("Updated Mevo Core controls.")
        }
    }

    private static func applySingleControl(controller: MevoController, key: String, rawValue: String) throws {
        switch key {
        case "focus-auto", "af":
            try controller.setAutoFocus(try parseBool(flag: key, value: rawValue))
        case "focus":
            try controller.setFocus(try parseInt(flag: key, value: rawValue), disableAutoIfNeeded: true)
        case "optical-zoom", "focal", "focal-length":
            try controller.setOpticalZoom(try parseFocalLengthTenthsMM(flag: key, value: rawValue))
        case "ae-mode", "ae":
            try controller.setAutoExposureMode(try parseAEMode(flag: key, value: rawValue))
        case "shutter", "exposure", "exposure-time":
            try controller.setExposureTime(try parseShutter100us(flag: key, value: rawValue), switchToManualIfNeeded: true)
        case "iris", "aperture":
            try controller.setIris(try parseIrisTimes100(flag: key, value: rawValue))
        case "gain", "iso":
            try controller.setGain(try parseInt(flag: key, value: rawValue))
        case "ev", "exposure-comp":
            try controller.setExposureCompensation(try parseEVTenths(flag: key, value: rawValue))
        case "flicker", "anti-flicker", "power-line":
            try controller.setPowerLineFrequency(try parsePowerLineFreq(flag: key, value: rawValue))
        case "zoom":
            try controller.setZoom(try parseDigitalZoom(flag: key, value: rawValue, capabilities: controller.capabilities))
        case "pan":
            try controller.setPan(try parseInt(flag: key, value: rawValue))
        case "tilt":
            try controller.setTilt(try parseInt(flag: key, value: rawValue))
        case "brightness":
            try controller.setBrightness(try parseInt(flag: key, value: rawValue))
        case "contrast":
            try controller.setContrast(try parseInt(flag: key, value: rawValue))
        case "saturation":
            try controller.setSaturation(try parseInt(flag: key, value: rawValue))
        case "sharpness":
            try controller.setSharpness(try parseInt(flag: key, value: rawValue))
        case "wb-auto", "wb_auto":
            try controller.setWhiteBalanceAuto(try parseBool(flag: key, value: rawValue))
        case "wb-temp", "wb_temp", "wb":
            try controller.setWhiteBalanceTemperature(try parseInt(flag: key, value: rawValue), disableAutoIfNeeded: true)
        case "wb-tint", "tint":
            try controller.setWhiteBalanceTint(try parseInt(flag: key, value: rawValue))
        case "volume", "audio-volume":
            let pct = try parseInt(flag: key, value: rawValue)
            guard (0...100).contains(pct) else {
                throw MevoError.valueOutOfRange(control: "volume", value: pct, min: 0, max: 100)
            }
            try controller.setAudioVolume(Double(pct) / 100.0)
        case "mute", "audio-mute":
            if rawValue.lowercased() == "toggle" {
                try controller.setAudioMuted(!(try controller.isAudioMuted()))
            } else {
                try controller.setAudioMuted(try parseBool(flag: key, value: rawValue))
            }
        default:
            throw CLIError.invalidUsage("Unknown control '\(key)'.")
        }
    }

    private static func handleFocus(args: [String], globals: GlobalOptions, presetStore: PresetStore) throws {
        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
        if args.isEmpty {
            let state = try controller.readState()
            if globals.json {
                struct FocusPayload: Encodable {
                    let autoFocus: Bool?
                    let focus: Int?
                    let roi: FocusRegionOfInterest?
                }
                try printJSON(FocusPayload(autoFocus: state.autoFocus, focus: state.focus, roi: state.roi))
            } else {
                let af = state.autoFocus.map { $0 ? "on" : "off" } ?? "unsupported"
                let foc = state.focus.map(String.init) ?? "n/a"
                let roi = state.roi.map { "(\($0.x),\($0.y)) \($0.width)×\($0.height)" } ?? "n/a"
                print("Focus: auto=\(af) manual=\(foc) roi=\(roi)")
            }
            return
        }

        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--auto", "-a":
                if idx + 1 < args.count && !args[idx + 1].hasPrefix("-") {
                    try controller.setAutoFocus(try parseBool(flag: "--auto", value: args[idx + 1]))
                    idx += 2
                } else {
                    try controller.setAutoFocus(true)
                    idx += 1
                }
            case "--manual", "-m":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                try controller.setFocus(try parseInt(flag: "--manual", value: args[idx + 1]), disableAutoIfNeeded: true)
                idx += 2
            case "--point", "-p":
                guard idx + 2 < args.count else {
                    throw CLIError.invalidUsage("Usage: mevoctl focus --point <x 0..100> <y 0..100>")
                }
                let xVal = try parseNormalizedCoord(flag: "--point x", value: args[idx + 1])
                let yVal = try parseNormalizedCoord(flag: "--point y", value: args[idx + 2])
                _ = try controller.setFocusPoint(normalizedX: xVal, normalizedY: yVal)
                idx += 3
            case "--center":
                _ = try controller.centerFocusROI()
                idx += 1
            case "--reset":
                try controller.resetFocus()
                idx += 1
            default:
                throw CLIError.invalidUsage("Unknown focus option '\(args[idx])'.")
            }
        }

        let state = try controller.readState()
        if globals.json {
            struct FocusPayload: Encodable {
                let autoFocus: Bool?
                let focus: Int?
                let roi: FocusRegionOfInterest?
            }
            try printJSON(FocusPayload(autoFocus: state.autoFocus, focus: state.focus, roi: state.roi))
        } else {
            let af = state.autoFocus.map { $0 ? "on" : "off" } ?? "n/a"
            let foc = state.focus.map(String.init) ?? "n/a"
            let roi = state.roi.map { "(\($0.x),\($0.y))" } ?? "n/a"
            print("Focus updated: auto=\(af) manual=\(foc) roi=\(roi)")
        }
    }

    private static func handleExposure(args: [String], globals: GlobalOptions, presetStore: PresetStore) throws {
        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--mode", "-m":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                try controller.setAutoExposureMode(try parseAEMode(flag: "--mode", value: args[idx + 1]))
                idx += 2
            case "--shutter", "-s":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                try controller.setExposureTime(try parseShutter100us(flag: "--shutter", value: args[idx + 1]), switchToManualIfNeeded: true)
                idx += 2
            case "--iris", "--aperture", "-i":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                try controller.setIris(try parseIrisTimes100(flag: args[idx], value: args[idx + 1]))
                idx += 2
            case "--gain", "--iso", "-g":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                try controller.setGain(try parseInt(flag: args[idx], value: args[idx + 1]))
                idx += 2
            case "--ev":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                try controller.setExposureCompensation(try parseEVTenths(flag: "--ev", value: args[idx + 1]))
                idx += 2
            case "--flicker", "--anti-flicker", "-f":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                try controller.setPowerLineFrequency(try parsePowerLineFreq(flag: args[idx], value: args[idx + 1]))
                idx += 2
            case "--reset":
                try controller.resetExposure()
                idx += 1
            default:
                throw CLIError.invalidUsage("Unknown exposure option '\(args[idx])'.")
            }
        }

        let state = try controller.readState()
        if globals.json {
            struct ExpPayload: Encodable {
                let mode: String?
                let shutter100us: Int?
                let irisFStopTimes100: Int?
                let gain: Int?
                let evTenths: Int?
                let antiFlicker: String?
            }
            try printJSON(ExpPayload(
                mode: state.autoExposureMode?.shortKey,
                shutter100us: state.exposureTime,
                irisFStopTimes100: state.iris,
                gain: state.gain,
                evTenths: state.exposureCompensation,
                antiFlicker: state.powerLineFrequency?.shortKey
            ))
        } else {
            let mode = state.autoExposureMode?.displayName ?? "n/a"
            let shutter = state.exposureTime.map { CameraCapabilities.formatShutterSpeed(units100us: $0) } ?? "n/a"
            let iris = state.iris.map { CameraCapabilities.formatAperture(fStopTimes100: $0) } ?? "n/a"
            let gain = state.gain.map(String.init) ?? "n/a"
            let ev = state.exposureCompensation.map { CameraCapabilities.formatEV($0) } ?? "n/a"
            let plf = state.powerLineFrequency?.displayName ?? "n/a"
            print("Exposure: mode=\(mode) shutter=\(shutter) iris=\(iris) gain=\(gain) ev=\(ev) anti-flicker=\(plf)")
        }
    }

    private static func handlePTZ(args: [String], globals: GlobalOptions, presetStore: PresetStore) throws {
        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
        if args.isEmpty {
            let state = try controller.readState()
            if globals.json {
                struct PTZPayload: Encodable {
                    let zoom: Int
                    let pan: Int
                    let tilt: Int
                    let opticalZoomTenthsMM: Int?
                }
                try printJSON(PTZPayload(zoom: state.zoom, pan: state.pan, tilt: state.tilt, opticalZoomTenthsMM: state.opticalZoom))
            } else {
                let opt = state.opticalZoom.map { " optical=\(CameraCapabilities.formatFocalLength(tenthsMM: $0))" } ?? ""
                print("PTZ: zoom=\(controller.capabilities.formatDigitalZoom(state.zoom)) pan=\(state.pan)% tilt=\(state.tilt)%\(opt)")
            }
            return
        }

        var zoomVal: Int?
        var opticalVal: Int?
        var panVal: Int?
        var tiltVal: Int?
        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--reset":
                try controller.resetPTZ()
                idx += 1
            case "--center":
                panVal = 50
                tiltVal = 50
                idx += 1
            case "--origin":
                panVal = 0
                tiltVal = 0
                idx += 1
            case "--zoom", "-z":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                zoomVal = try parseDigitalZoom(flag: args[idx], value: args[idx + 1], capabilities: controller.capabilities)
                idx += 2
            case "--optical", "--focal", "-o":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                opticalVal = try parseFocalLengthTenthsMM(flag: args[idx], value: args[idx + 1])
                idx += 2
            case "--pan", "-p":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                panVal = try parseInt(flag: args[idx], value: args[idx + 1])
                idx += 2
            case "--tilt", "-t":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                tiltVal = try parseInt(flag: args[idx], value: args[idx + 1])
                idx += 2
            default:
                throw CLIError.invalidUsage("Unknown ptz option '\(args[idx])'.")
            }
        }

        if let opt = opticalVal { try controller.setOpticalZoom(opt) }
        if let z = zoomVal { try controller.setZoom(z) }
        if panVal != nil || tiltVal != nil {
            let current = try controller.uvc.panTiltPercent()
            try controller.setPanTilt(pan: panVal ?? current.pan, tilt: tiltVal ?? current.tilt)
        }

        let state = try controller.readState()
        if globals.json {
            struct PTZPayload: Encodable {
                let zoom: Int
                let pan: Int
                let tilt: Int
                let opticalZoomTenthsMM: Int?
            }
            try printJSON(PTZPayload(zoom: state.zoom, pan: state.pan, tilt: state.tilt, opticalZoomTenthsMM: state.opticalZoom))
        } else {
            let opt = state.opticalZoom.map { " optical=\(CameraCapabilities.formatFocalLength(tenthsMM: $0))" } ?? ""
            print("PTZ set: zoom=\(controller.capabilities.formatDigitalZoom(state.zoom)) pan=\(state.pan)% tilt=\(state.tilt)%\(opt)")
        }
    }

    private static func handleAudio(args: [String], globals: GlobalOptions, presetStore: PresetStore) throws {
        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--volume", "-v":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                let pct = try parseInt(flag: args[idx], value: args[idx + 1])
                guard (0...100).contains(pct) else {
                    throw MevoError.valueOutOfRange(control: "volume", value: pct, min: 0, max: 100)
                }
                try controller.setAudioVolume(Double(pct) / 100.0)
                idx += 2
            case "--mute", "-m":
                if idx + 1 < args.count && !args[idx + 1].hasPrefix("-") {
                    let raw = args[idx + 1]
                    if raw.lowercased() == "toggle" {
                        try controller.setAudioMuted(!(try controller.isAudioMuted()))
                    } else {
                        try controller.setAudioMuted(try parseBool(flag: "--mute", value: raw))
                    }
                    idx += 2
                } else {
                    try controller.setAudioMuted(true)
                    idx += 1
                }
            case "--unmute":
                try controller.setAudioMuted(false)
                idx += 1
            case "--reset":
                try controller.resetAudio()
                idx += 1
            default:
                throw CLIError.invalidUsage("Unknown audio option '\(args[idx])'.")
            }
        }

        let vol = Int((try controller.audioVolume() * 100.0).rounded())
        let muted = try controller.isAudioMuted()
        if globals.json {
            struct AudioPayload: Encodable {
                let audioVolumePercent: Int
                let audioMuted: Bool
            }
            try printJSON(AudioPayload(audioVolumePercent: vol, audioMuted: muted))
        } else {
            print("Audio: volume=\(vol)% muted=\(muted ? "yes" : "no")")
        }
    }

    private static func handleReset(args: [String], globals: GlobalOptions, presetStore: PresetStore) throws {
        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
        let flags = Set(args.map { $0.lowercased() })
        if flags.isEmpty || flags.contains("--all") || flags.contains("all") {
            try controller.resetAll()
        } else {
            if flags.contains("--focus") || flags.contains("focus") { try controller.resetFocus() }
            if flags.contains("--exposure") || flags.contains("exposure") { try controller.resetExposure() }
            if flags.contains("--ptz") || flags.contains("ptz") { try controller.resetPTZ() }
            if flags.contains("--image") || flags.contains("image") { try controller.resetImage() }
            if flags.contains("--audio") || flags.contains("audio") { try controller.resetAudio() }
        }
        let state = try controller.readState()
        if globals.json {
            try printJSON(state)
        } else {
            print("Reset complete.")
        }
    }

    private static func handlePreset(args: [String], globals: GlobalOptions, presetStore: PresetStore) throws {
        guard let sub = args.first?.lowercased() else {
            throw CLIError.invalidUsage("Usage: mevoctl preset <list|show|save|apply|delete> [name]")
        }
        let rest = Array(args.dropFirst())

        switch sub {
        case "list", "ls":
            let presets = try presetStore.allPresets()
            if globals.json {
                try printJSON(presets)
                return
            }
            print("Camera Presets (\(presets.count)) — \(presetStore.fileURL.path):")
            for p in presets {
                let tag = p.isBuiltIn ? "[built-in]" : "[custom]  "
                let wb = p.state.whiteBalanceAuto ? "Auto WB" : "\(p.state.whiteBalanceTemperature)K"
                let af = p.state.autoFocus.map { $0 ? "AF" : "MF" } ?? "-"
                let plf = p.state.powerLineFrequency?.displayName ?? "-"
                let zoomLabel = p.state.zoom >= 100 ? String(format: "%.1f×", Double(p.state.zoom) / 100.0) : "\(p.state.zoom)%"
                print("  \(tag) \(p.name)")
                print("             Zoom \(zoomLabel) · P\(p.state.pan) T\(p.state.tilt) | \(af) | \(plf) | \(wb) | Mic \(p.state.audioVolumePercent)%\(p.state.audioMuted ? " (muted)" : "")")
            }

        case "show":
            guard let name = rest.first else { throw CLIError.invalidUsage("Usage: mevoctl preset show <name>") }
            let preset = try presetStore.preset(named: name)
            try printJSON(preset)

        case "save":
            guard let name = rest.first else { throw CLIError.invalidUsage("Usage: mevoctl preset save <name> [--notes \"...\"]") }
            var notes = ""
            var idx = 1
            while idx < rest.count {
                if rest[idx] == "--notes", idx + 1 < rest.count {
                    notes = rest[idx + 1]
                    idx += 2
                } else {
                    idx += 1
                }
            }
            let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
            let saved = try controller.saveCurrentAsPreset(name: name, notes: notes, overwrite: true)
            if globals.json {
                try printJSON(saved)
            } else {
                print("Saved preset '\(saved.name)' to \(presetStore.fileURL.path)")
            }

        case "apply", "load":
            guard let name = rest.first else { throw CLIError.invalidUsage("Usage: mevoctl preset apply <name>") }
            let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
            let applied = try controller.applyPreset(named: name)
            if globals.json {
                try printJSON(applied)
            } else {
                print("Applied preset '\(applied.name)' to \(controller.deviceInfo.productName).")
            }

        case "delete", "rm":
            guard let name = rest.first else { throw CLIError.invalidUsage("Usage: mevoctl preset delete <name>") }
            try presetStore.deletePreset(named: name)
            if globals.json {
                try printJSON(["deleted": name])
            } else {
                print("Deleted preset '\(name)'.")
            }

        default:
            throw CLIError.invalidUsage("Unknown preset subcommand '\(sub)'. Expected list, show, save, apply, or delete.")
        }
    }

    private static func handleSnapshot(args: [String], globals: GlobalOptions, presetStore: PresetStore) async throws {
        var outputPath: String?
        var width: Int?
        var height: Int?
        var fps: Double?
        var format: SnapshotFormat = .png

        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--output", "-o":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                outputPath = args[idx + 1]
                idx += 2
            case "--resolution", "-r":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                let parsed = try parseResolution(args[idx + 1])
                width = parsed.width
                height = parsed.height
                idx += 2
            case "--fps":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                guard let parsedFPS = Double(args[idx + 1]), parsedFPS > 0 else {
                    throw CLIError.invalidValue(flag: "--fps", value: args[idx + 1], expected: "positive number")
                }
                fps = parsedFPS
                idx += 2
            case "--format", "-f":
                guard idx + 1 < args.count else { throw CLIError.missingValue(args[idx]) }
                let raw = args[idx + 1].lowercased()
                if raw == "png" { format = .png }
                else if raw == "jpg" || raw == "jpeg" { format = .jpeg }
                else { throw CLIError.invalidValue(flag: "--format", value: raw, expected: "png or jpg") }
                idx += 2
            default:
                throw CLIError.invalidUsage("Unknown snapshot option '\(args[idx])'.")
            }
        }

        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
        let targetURL: URL
        if let outputPath {
            targetURL = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath)
        } else {
            let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
            let folder = pictures.appendingPathComponent("MevoCore", isDirectory: true)
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            targetURL = folder.appendingPathComponent("mevo-\(stamp).\(format.fileExtension)")
        }

        let result = try await MevoCaptureSession.captureOneShotSnapshot(
            videoUniqueID: controller.deviceInfo.avCaptureUniqueID,
            preferredName: controller.deviceInfo.productName,
            width: width ?? 3840,
            height: height ?? 2160,
            frameRate: fps,
            to: targetURL,
            format: format
        )

        if globals.json {
            struct SnapResult: Codable {
                let path: String
                let width: Int
                let height: Int
                let frameRate: Double
                let format: String
            }
            try printJSON(SnapResult(
                path: result.url.path,
                width: result.width,
                height: result.height,
                frameRate: result.frameRate,
                format: format.rawValue
            ))
        } else {
            print("Saved \(result.width)×\(result.height) snapshot to \(result.url.path)")
        }
    }

    private static func handleWatch(args: [String], globals: GlobalOptions, presetStore: PresetStore) async throws {
        var interval = 0.5
        if let idx = args.firstIndex(of: "--interval"), idx + 1 < args.count {
            guard let parsed = Double(args[idx + 1]), parsed >= 0.1 else {
                throw CLIError.invalidValue(flag: "--interval", value: args[idx + 1], expected: "seconds >= 0.1")
            }
            interval = parsed
        }
        let controller = try MevoController(serialOrLocation: globals.serial, presetStore: presetStore)
        while true {
            let state = try controller.readState()
            if globals.json {
                try printJSON(state)
            } else {
                let caps = controller.capabilities
                print("\u{001B}[2J\u{001B}[H", terminator: "")
                print("Mevo Core Live Watch (\(controller.deviceInfo.productName) · FW \(controller.deviceInfo.firmwareVersion ?? "?")) — Ctrl-C to stop")
                print(String(repeating: "─", count: 70))
                let afStr = state.autoFocus.map { $0 ? "Auto" : "Manual (\(state.focus ?? 0))" } ?? "n/a"
                let optStr = state.opticalZoom.map { CameraCapabilities.formatFocalLength(tenthsMM: $0) } ?? "n/a"
                let expStr = state.exposureTime.map { CameraCapabilities.formatShutterSpeed(units100us: $0) } ?? "n/a"
                let irisStr = state.iris.map { CameraCapabilities.formatAperture(fStopTimes100: $0) } ?? "n/a"
                let plfStr = state.powerLineFrequency?.displayName ?? "n/a"
                print("Lens:  Focus \(afStr)  |  Optical \(optStr)  |  Iris \(irisStr)")
                print("Exp:   \(state.autoExposureMode?.displayName ?? "n/a")  |  Shutter \(expStr)  |  Gain \(state.gain ?? 0)  |  Flicker \(plfStr)")
                print("PTZ:   Zoom \(caps.formatDigitalZoom(state.zoom))  |  Pan \(state.pan)%  |  Tilt \(state.tilt)%")
                print("Image: Bright \(state.brightness)  |  Contrast \(state.contrast)  |  Sat \(state.saturation)  |  Sharp \(state.sharpness)")
                print("WB:    \(state.whiteBalanceAuto ? "Auto" : "Manual") (\(state.whiteBalanceTemperature) K)  |  Tint \(state.whiteBalanceTint ?? 0)")
                print("Audio: Volume \(state.audioVolumePercent)%  |  Muted \(state.audioMuted ? "YES" : "NO")")
                fflush(stdout)
            }
            try await Task.sleep(for: .milliseconds(Int(interval * 1000)))
        }
    }

    private static func handleUpdate(globals: GlobalOptions) async throws {
        let updater = ReleaseUpdater()
        let current = SemanticVersion(parsing: version) ?? AppVersionInfo.currentVersion
        let result = try await updater.checkForUpdates(currentVersion: current)

        if globals.json {
            struct UpdateJSON: Encodable {
                let status: String
                let currentVersion: String
                let latestVersion: String?
                let releaseURL: String?
                let downloadURL: String?
            }
            switch result {
            case .upToDate(let cur, let lat):
                try printJSON(UpdateJSON(status: "up_to_date", currentVersion: cur.description, latestVersion: lat.description, releaseURL: AppVersionInfo.releasesPageURL.absoluteString, downloadURL: nil))
            case .updateAvailable(let cur, let lat, let rel):
                try printJSON(UpdateJSON(status: "update_available", currentVersion: cur.description, latestVersion: lat.description, releaseURL: rel.htmlURL.absoluteString, downloadURL: rel.cliArchiveAsset?.browserDownloadURL.absoluteString ?? rel.appDmgAsset?.browserDownloadURL.absoluteString ?? rel.appZipAsset?.browserDownloadURL.absoluteString))
            case .noReleasesPublished:
                try printJSON(UpdateJSON(status: "no_releases", currentVersion: current.description, latestVersion: nil, releaseURL: AppVersionInfo.releasesPageURL.absoluteString, downloadURL: nil))
            }
            return
        }

        switch result {
        case .upToDate(let cur, let lat):
            print("mevoctl \(cur) is up to date (latest release: v\(lat)).")
        case .updateAvailable(let cur, let lat, let rel):
            print("Update available: v\(lat) (current: v\(cur))")
            print("Release page: \(rel.htmlURL.absoluteString)")
            if let dmg = rel.appDmgAsset {
                print("macOS DMG:    \(dmg.browserDownloadURL.absoluteString)")
            }
            if let cli = rel.cliArchiveAsset {
                print("CLI archive:  \(cli.browserDownloadURL.absoluteString)")
            }
            if let app = rel.appZipAsset {
                print("macOS app:    \(app.browserDownloadURL.absoluteString)")
            }
        case .noReleasesPublished:
            print("No GitHub Releases published yet at \(AppVersionInfo.releasesPageURL.absoluteString).")
        }
    }

    // MARK: - Rich Value Parsers

    private static func parseInt(flag: String, value: String) throws -> Int {
        guard let v = Int(value) else {
            throw CLIError.invalidValue(flag: flag, value: value, expected: "integer")
        }
        return v
    }

    private static func parseBool(flag: String, value: String) throws -> Bool {
        switch value.lowercased() {
        case "1", "true", "on", "yes", "enable", "enabled": true
        case "0", "false", "off", "no", "disable", "disabled": false
        default:
            throw CLIError.invalidValue(flag: flag, value: value, expected: "on/off or true/false")
        }
    }

    private static func parseAEMode(flag: String, value: String) throws -> AutoExposureMode {
        switch value.lowercased() {
        case "manual", "m", "1": .manual
        case "auto", "a", "ap", "aperture", "8": .aperturePriority
        default:
            throw CLIError.invalidValue(flag: flag, value: value, expected: "auto or manual")
        }
    }

    private static func parsePowerLineFreq(flag: String, value: String) throws -> PowerLineFrequency {
        switch value.lowercased() {
        case "off", "disabled", "none", "0": .disabled
        case "50", "50hz", "pal", "1": .hz50
        case "60", "60hz", "ntsc", "2": .hz60
        case "auto", "3": .auto
        default:
            throw CLIError.invalidValue(flag: flag, value: value, expected: "off, 50hz, 60hz, or auto")
        }
    }

    /// Accepts fraction strings (`1/50`, `1/100`, `1/250s`) or raw `100 µs` integers (`200`).
    private static func parseShutter100us(flag: String, value: String) throws -> Int {
        let cleaned = value.lowercased().replacingOccurrences(of: "s", with: "").trimmingCharacters(in: .whitespaces)
        if cleaned.contains("/") {
            let parts = cleaned.split(separator: "/")
            if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), num > 0, den > 0 {
                return max(1, Int(((num / den) * 10_000.0).rounded()))
            }
            throw CLIError.invalidValue(flag: flag, value: value, expected: "fraction like 1/50 or raw 100us integer")
        }
        return try parseInt(flag: flag, value: cleaned)
    }

    /// Accepts f-stop strings (`f/5.9`, `5.9`, `8.0`) or raw `fStop × 100` integers (`590`, `800`).
    private static func parseIrisTimes100(flag: String, value: String) throws -> Int {
        var cleaned = value.lowercased().trimmingCharacters(in: .whitespaces)
        if cleaned.hasPrefix("f/") { cleaned = String(cleaned.dropFirst(2)) }
        else if cleaned.hasPrefix("f") { cleaned = String(cleaned.dropFirst(1)) }
        if let intVal = Int(cleaned), intVal >= 100 {
            return intVal
        }
        if let fStop = Double(cleaned), fStop > 0, fStop < 100 {
            return Int((fStop * 100.0).rounded())
        }
        throw CLIError.invalidValue(flag: flag, value: value, expected: "f-stop like f/5.9, 8.0, or raw 590")
    }

    /// Accepts focal lengths (`24mm`, `14.5`, `42`) or raw tenths-of-mm (`140`..`420`).
    private static func parseFocalLengthTenthsMM(flag: String, value: String) throws -> Int {
        let cleaned = value.lowercased().replacingOccurrences(of: "mm", with: "").trimmingCharacters(in: .whitespaces)
        if let intVal = Int(cleaned), intVal >= 100 {
            return intVal
        }
        if let mm = Double(cleaned), mm > 0 {
            return Int((mm * 10.0).rounded())
        }
        throw CLIError.invalidValue(flag: flag, value: value, expected: "focal length like 14mm, 24.5, or raw 245")
    }

    /// Accepts EV strings (`+1.0`, `-0.5`, `1.5ev`) or raw tenths-of-EV integer (`-30`..`+30`).
    private static func parseEVTenths(flag: String, value: String) throws -> Int {
        let cleaned = value.lowercased().replacingOccurrences(of: "ev", with: "").trimmingCharacters(in: .whitespaces)
        if cleaned.contains("."), let ev = Double(cleaned) {
            return Int((ev * 10.0).rounded())
        }
        if let intVal = Int(cleaned) {
            return abs(intVal) <= 3 ? intVal * 10 : intVal
        }
        throw CLIError.invalidValue(flag: flag, value: value, expected: "EV like -1.0, +0.5, or raw tenths (-30..30)")
    }

    /// Accepts magnification (`1.5x`, `2x`) or raw integer (`100`..`400`).
    private static func parseDigitalZoom(flag: String, value: String, capabilities: CameraCapabilities) throws -> Int {
        let cleaned = value.lowercased().trimmingCharacters(in: .whitespaces)
        if cleaned.hasSuffix("x") {
            let numStr = String(cleaned.dropLast())
            if let mult = Double(numStr) {
                return capabilities.isDigitalZoomMagnificationScale
                    ? Int((mult * 100.0).rounded())
                    : Int(((mult - 1.0) * 100.0).rounded())
            }
        }
        return try parseInt(flag: flag, value: cleaned)
    }

    /// Accepts `0.0...1.0` normalized or `0...100` percentage.
    private static func parseNormalizedCoord(flag: String, value: String) throws -> Double {
        let cleaned = value.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        guard let num = Double(cleaned) else {
            throw CLIError.invalidValue(flag: flag, value: value, expected: "0..100 or 0.0..1.0")
        }
        if num > 1.0 {
            return min(max(num / 100.0, 0.0), 1.0)
        }
        return min(max(num, 0.0), 1.0)
    }

    private static func parseResolution(_ raw: String) throws -> (width: Int, height: Int) {
        switch raw.lowercased() {
        case "4k", "2160p", "uhd", "3840x2160":
            return (3840, 2160)
        case "1080p", "fhd", "1920x1080":
            return (1920, 1080)
        case "720p", "hd", "1280x720":
            return (1280, 720)
        case "480p", "sd", "848x480":
            return (848, 480)
        default:
            let parts = raw.lowercased().split(separator: "x")
            if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) {
                return (w, h)
            }
            throw CLIError.invalidValue(flag: "--resolution", value: raw, expected: "4k, 1080p, 720p, 480p, or WxH")
        }
    }

    private static func printRow(_ label: String, _ value: String, _ meta: String) {
        let paddedLabel = label.padding(toLength: 18, withPad: " ", startingAt: 0)
        let paddedVal = value.padding(toLength: 16, withPad: " ", startingAt: 0)
        print("  \(paddedLabel) \(paddedVal) (\(meta))")
    }

    private static func formatFPS(_ fps: Double) -> String {
        if abs(fps - fps.rounded()) < 0.01 {
            return "\(Int(fps.rounded()))"
        }
        return String(format: "%.2f", fps)
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        if let string = String(data: data, encoding: .utf8) {
            print(string)
        }
    }

    private static func printHelp() {
        print("""
        mevoctl \(version) — Native macOS CLI for Logitech Mevo Core (Firmware 1.4+ UVC/XU & CoreAudio)

        USAGE:
          mevoctl [global options] <command> [arguments]

        GLOBAL OPTIONS:
          -s, --serial <id>          Select a specific camera by serial, product name, or USB location
          -j, --json                 Output machine-readable JSON
              --presets-file <path>  Override shared presets JSON file path
          -v, --version              Show version
          -h, --help                 Show this help message

        COMMANDS:
          list                       Discover connected Mevo Core cameras (with firmware version)
          status                     Show live Focus, Exposure, Lens, PTZ, Image, WB, and Audio status
          formats                    List supported video resolutions and frame rates
          focus                      M4/3 Lens Focus & ROI shortcut:
              [--auto on|off] [--manual 0..100] [--point <x%> <y%>] [--center] [--reset]
          exposure (exp)             Exposure, Aperture, Gain & Anti-Flicker shortcut:
              [--mode auto|manual] [--shutter 1/50] [--iris f/5.9] [--gain 0..7]
              [--ev -3.0..+3.0] [--flicker off|50hz|60hz|auto] [--reset]
          ptz                        Digital PTZ & Optical Power Zoom shortcut:
              [--optical 14..42mm] [--zoom 1.0x..4.0x] [--pan 0..100] [--tilt 0..100] [--center] [--reset]
          audio                      USB microphone control shortcut:
              [--volume 0..100] [--mute on|off|toggle] [--unmute] [--reset]
          get <control>              Read any single control
          set <control> <value>      Set one control or multiple flags in a single call
          reset [--focus|--exposure|--ptz|--image|--audio|--all]
                                     Restore hardware defaults
          preset <list|show|save|apply|delete> [name] [--notes "..."]
                                     Manage presets shared with MevoCoreControl.app
          snapshot [-o path] [-r 4k|1080p|720p|480p] [--fps 25] [-f png|jpg]
                                     Capture a live still image from the camera
          watch [--interval 0.5]     Live-updating terminal monitor
          update                     Check GitHub Releases (pyjamacafe/MevoCore) for updates

        EXAMPLES:
          mevoctl status
          mevoctl focus --auto on --point 50 40
          mevoctl exposure --flicker 50hz --shutter 1/50 --iris f/5.9
          mevoctl ptz --optical 24mm --zoom 1.5x --center
          mevoctl preset apply "Flicker-Free 50Hz Studio"
          mevoctl snapshot -r 4k --fps 25 -o ~/Desktop/mevo.png
        """)
    }
}
