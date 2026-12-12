import Foundation
import MevoCoreKit
import Testing

@Suite("UVC & XU Payload Encoding & Decoding")
struct UVCPayloadTests {
    @Test func `UInt8 round-trip`() throws {
        for value: UInt8 in [0, 1, 8, 127, 255] {
            let encoded = UVCControlPayload.encodeUInt8(value)
            #expect(encoded.count == 1)
            #expect(try UVCControlPayload.decodeUInt8(encoded, control: "u8") == value)
        }
    }

    @Test(arguments: [0, 50, 590, 2380, 5500, 7500, 65535])
    func `UInt16 little-endian round-trip`(value: Int) throws {
        let u16 = UInt16(value)
        let bytes = UVCControlPayload.encodeUInt16(u16)
        #expect(bytes == [UInt8(u16 & 0xff), UInt8((u16 >> 8) & 0xff)])
        #expect(try UVCControlPayload.decodeUInt16(bytes, control: "u16") == u16)
    }

    @Test(arguments: [-30, -10, -1, 0, 10, 30])
    func `Int16 little-endian round-trip`(value: Int) throws {
        let i16 = Int16(value)
        let bytes = UVCControlPayload.encodeInt16(i16)
        #expect(try UVCControlPayload.decodeInt16(bytes, control: "i16") == i16)
    }

    @Test(arguments: [1, 100, 200, 300, 333, 100_000])
    func `UInt32 little-endian round-trip`(value: Int) throws {
        let u32 = UInt32(value)
        let bytes = UVCControlPayload.encodeUInt32(u32)
        #expect(bytes.count == 4)
        #expect(try UVCControlPayload.decodeUInt32(bytes, control: "u32") == u32)
    }

    @Test func `PanTilt 8-byte signed little-endian round-trip`() throws {
        let bytes = UVCControlPayload.encodePanTilt(pan: -180_000, tilt: 180_000)
        #expect(bytes.count == 8)
        let decoded = try UVCControlPayload.decodePanTilt(bytes, control: "pantilt")
        #expect(decoded.pan == -180_000)
        #expect(decoded.tilt == 180_000)
    }

    @Test func `UInt16Pair and CT ROI decoding match hardware layout`() throws {
        let pairBytes = UVCControlPayload.encodeUInt16Pair(1600, 810)
        let (x, y) = try UVCControlPayload.decodeUInt16Pair(pairBytes, control: "roi-origin")
        #expect(x == 1600)
        #expect(y == 810)

        // Exact hardware bytes captured from Mevo Core 1.4.26 CT CS=0x14
        let hwROI: [UInt8] = [0x2a, 0x03, 0x40, 0x06, 0x46, 0x05, 0xc0, 0x08, 0x00, 0x00]
        let roi = try UVCControlPayload.decodeCTROI(hwROI, control: "ct-roi")
        #expect(roi.x == 1600)
        #expect(roi.y == 810)
        #expect(roi.width == 640)
        #expect(roi.height == 540)
    }

    @Test func `Invalid payload lengths throw descriptive errors`() {
        #expect(throws: MevoError.invalidPayloadLength(control: "pantilt", expected: 8, actual: 4)) {
            _ = try UVCControlPayload.decodePanTilt([1, 2, 3, 4], control: "pantilt")
        }
    }
}

@Suite("Control Ranges, ROI & Formatters")
struct ControlRangeTests {
    @Test func `ControlRange safeDefault clamps out-of-range firmware defaults`() {
        // Firmware 1.4.26 Zoom reports min=100, max=400, def=0
        let zoomRange = ControlRange(min: 100, max: 400, step: 1, defaultValue: 0)
        #expect(zoomRange.safeDefault == 100)

        let wbRange = ControlRange(min: 2500, max: 7500, step: 50, defaultValue: 5500)
        #expect(wbRange.clamp(1000) == 2500)
        #expect(wbRange.clamp(9999) == 7500)
        #expect(wbRange.clamp(5525) == 5500)
    }

    @Test(arguments: zip([0, 25, 50, 75, 100], [Int32(-180_000), -90_000, 0, 90_000, 180_000]))
    func `Centered 1.4.26 PanTilt percent maps cleanly to signed arc-seconds`(percent: Int, expectedRaw: Int32) {
        let range = PanTiltRange(panMin: -180_000, panMax: 180_000, panStep: 3600, panDefault: 0,
                                 tiltMin: -180_000, tiltMax: 180_000, tiltStep: 3600, tiltDefault: 0)
        #expect(range.isCenteredRange)
        #expect(range.panPercentToRaw(percent) == expectedRaw)
        #expect(range.panRawToPercent(expectedRaw) == percent)
    }

    @Test(arguments: zip([0, 50, 100], [Int32(0), 180_000, 360_000]))
    func `Legacy 1.0.1 PanTilt range remains compatible`(percent: Int, expectedRaw: Int32) {
        let range = PanTiltRange(panMin: 0, panMax: 360_000, panStep: 3600, panDefault: 0,
                                 tiltMin: 0, tiltMax: 360_000, tiltStep: 3600, tiltDefault: 0)
        #expect(!range.isCenteredRange)
        #expect(range.panPercentToRaw(percent) == expectedRaw)
        #expect(range.panRawToPercent(expectedRaw) == percent)
    }

    @Test func `FocusRegionOfInterest centers and clamps cleanly within 4K sensor`() {
        let center = FocusRegionOfInterest.centered(normalizedX: 0.5, normalizedY: 0.5)
        #expect(center.x == 1600)
        #expect(center.y == 810)

        let topLeft = FocusRegionOfInterest.centered(normalizedX: 0.0, normalizedY: 0.0)
        #expect(topLeft.x == 0)
        #expect(topLeft.y == 0)

        let bottomRight = FocusRegionOfInterest.centered(normalizedX: 1.0, normalizedY: 1.0)
        #expect(bottomRight.x == 3840 - 640)
        #expect(bottomRight.y == 2160 - 540)
    }

    @Test func `Cinema unit formatters produce crisp strings`() {
        #expect(CameraCapabilities.formatShutterSpeed(units100us: 200) == "1/50 s")
        #expect(CameraCapabilities.formatShutterSpeed(units100us: 100) == "1/100 s")
        #expect(CameraCapabilities.formatShutterSpeed(units100us: 333) == "1/30 s")
        #expect(CameraCapabilities.formatAperture(fStopTimes100: 590) == "f/5.9")
        #expect(CameraCapabilities.formatFocalLength(tenthsMM: 420) == "42.0 mm")
        #expect(CameraCapabilities.formatEV(-15) == "-1.5 EV")
        #expect(CameraCapabilities.formatEV(10) == "+1.0 EV")
        #expect(AudioLevelReading.normalize(decibels: -30) == 0.5)
    }
}

@Suite("Preset Store Persistence")
struct PresetStoreTests {
    private func makeTempStore() -> (PresetStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mevocore-tests-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("presets.json")
        return (PresetStore(fileURL: url), dir)
    }

    @Test func `Save, load, rename, and delete custom presets with 1.4.26 fields`() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = CameraState(
            zoom: 150, pan: 50, tilt: 50,
            brightness: 2, contrast: 15, saturation: 12, sharpness: 14,
            whiteBalanceAuto: false, whiteBalanceTemperature: 5200,
            audioVolume: 0.8, audioMuted: false,
            autoFocus: true, focus: 30,
            autoExposureMode: .manual, exposureTime: 200,
            iris: 590, gain: 2, powerLineFrequency: .hz50,
            roi: FocusRegionOfInterest(x: 1200, y: 700),
            opticalZoom: 240, exposureCompensation: -5, whiteBalanceTint: 3
        )
        let saved = try store.savePreset(name: "Studio 50Hz", notes: "Key light", state: state)
        let reloaded = try store.preset(named: "studio 50hz")
        #expect(reloaded.state == state)

        let renamed = try store.renamePreset(id: saved.id, to: "Desk Close")
        #expect(renamed.name == "Desk Close")

        try store.deletePreset(named: "Desk Close")
        #expect(throws: MevoError.presetNotFound("Desk Close")) {
            _ = try store.preset(named: "Desk Close")
        }
    }

    @Test func `Built-in presets are immutable`() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(throws: MevoError.builtInPresetImmutable("Hardware Default")) {
            try store.deletePreset(named: "Hardware Default")
        }
        #expect(throws: MevoError.builtInPresetImmutable("Flicker-Free 50Hz Studio")) {
            _ = try store.savePreset(name: "Flicker-Free 50Hz Studio", state: CameraState())
        }
    }
}

@Suite("Live Mevo Core Hardware Smoke Test")
struct LiveHardwareTests {
    @Test(.enabled(if: !MevoController.discoverDevices().isEmpty))
    func `Reads live firmware 1.4+ capabilities and camera state cleanly`() throws {
        let controller = try MevoController()
        let state = try controller.readState()
        let caps = controller.capabilities

        #expect(controller.deviceInfo.vendorID == MevoUSBConstants.vendorID)
        #expect(controller.deviceInfo.productID == MevoUSBConstants.productID)
        #expect(caps.zoom.contains(state.zoom))
        #expect(caps.brightness.contains(state.brightness))
        #expect(caps.contrast.contains(state.contrast))
        #expect(caps.saturation.contains(state.saturation))
        #expect(caps.sharpness.contains(state.sharpness))
        #expect(caps.whiteBalanceTemperature.contains(state.whiteBalanceTemperature))
        #expect((0...100).contains(state.pan))
        #expect((0...100).contains(state.tilt))
        #expect((0.0...1.0).contains(state.audioVolume))

        if caps.supportsAutoFocus {
            #expect(state.autoFocus != nil)
        }
        if let irisRange = caps.iris, let iris = state.iris {
            #expect(irisRange.contains(iris))
        }
        if caps.supportsPowerLineFrequency {
            #expect(state.powerLineFrequency != nil)
        }
    }
}

@Suite("GitHub Releases Updater & Semantic Versioning")
struct ReleaseUpdaterTests {
    @Test func `SemanticVersion parses tags and compares accurately`() throws {
        let v140 = try #require(SemanticVersion(parsing: "v1.4.0"))
        let v141 = try #require(SemanticVersion(parsing: "1.4.1"))
        let v150Beta = try #require(SemanticVersion(parsing: "v1.5.0-beta.1"))
        let v150 = try #require(SemanticVersion(parsing: "v1.5.0"))
        let v200 = try #require(SemanticVersion(parsing: "v2.0"))

        #expect(v140 < v141)
        #expect(v141 < v150Beta)
        #expect(v150Beta < v150)
        #expect(v150 < v200)
        #expect(v140.description == "1.4.0")
        #expect(SemanticVersion(parsing: "not-a-version") == nil)
    }

    @Test func `GitHubRelease decodes JSON and locates macOS app and CLI assets`() throws {
        let json = """
        {
          "tag_name": "v1.5.0",
          "name": "Mevo Core Control v1.5.0",
          "body": "Added menu bar mode and updater.",
          "html_url": "https://github.com/pyjamacafe/MevoCore/releases/tag/v1.5.0",
          "published_at": "2026-12-12T04:00:00Z",
          "assets": [
            {
              "name": "MevoCoreControl-1.5.0-macos.dmg",
              "browser_download_url": "https://github.com/pyjamacafe/MevoCore/releases/download/v1.5.0/MevoCoreControl-1.5.0-macos.dmg",
              "size": 2100000
            },
            {
              "name": "MevoCoreControl-1.5.0-macos.zip",
              "browser_download_url": "https://github.com/pyjamacafe/MevoCore/releases/download/v1.5.0/MevoCoreControl-1.5.0-macos.zip",
              "size": 1234567
            },
            {
              "name": "mevoctl-1.5.0-macos.tar.gz",
              "browser_download_url": "https://github.com/pyjamacafe/MevoCore/releases/download/v1.5.0/mevoctl-1.5.0-macos.tar.gz",
              "size": 456789
            }
          ]
        }
        """
        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        #expect(release.semanticVersion == SemanticVersion(major: 1, minor: 5, patch: 0))
        #expect(release.appDmgAsset?.name == "MevoCoreControl-1.5.0-macos.dmg")
        #expect(release.appZipAsset?.name == "MevoCoreControl-1.5.0-macos.zip")
        #expect(release.cliArchiveAsset?.name == "mevoctl-1.5.0-macos.tar.gz")
    }
}
