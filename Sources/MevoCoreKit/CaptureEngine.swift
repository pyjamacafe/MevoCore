import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

private let captureLogger = Logger(subsystem: "com.mevocore.kit", category: "Capture")

/// Pure AVFoundation helper for enumerating Mevo Core formats, streaming live video preview,
/// reading live audio input levels (dBFS), and capturing full-resolution still snapshots.
public final class MevoCaptureSession: NSObject, @unchecked Sendable {
    public let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.mevocore.capture.session")
    private let videoOutputQueue = DispatchQueue(label: "com.mevocore.capture.video")
    private let audioOutputQueue = DispatchQueue(label: "com.mevocore.capture.audio")

    private let stateLock = NSLock()
    private var videoDevice: AVCaptureDevice?
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var pendingSnapshot: (url: URL, format: SnapshotFormat, continuation: CheckedContinuation<URL, any Error>)?
    private var audioLevelHandler: (@Sendable (AudioLevelReading) -> Void)?
    private var lastAudioEmitTime: CFAbsoluteTime = 0
    private var lastEmittedAvgDB: Float = -160
    private var lastEmittedPeakDB: Float = -160

    public override init() {
        super.init()
    }

    // MARK: - Device & Format Discovery

    public static func discoverVideoDevices() -> [AVCaptureDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices.filter { device in
            device.localizedName.localizedCaseInsensitiveContains("mevo")
                || device.modelID.contains("VendorID_1133 ProductID_53530")
        }
    }

    public static func discoverAudioDevices() -> [AVCaptureDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .microphone],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices.filter { device in
            device.localizedName.localizedCaseInsensitiveContains("mevo")
        }
    }

    public static func findVideoDevice(uniqueID: String? = nil, preferredName: String? = nil) -> AVCaptureDevice? {
        let devices = discoverVideoDevices()
        if let uniqueID, let match = devices.first(where: { $0.uniqueID == uniqueID }) {
            return match
        }
        if let preferredName, let match = devices.first(where: { $0.localizedName.caseInsensitiveCompare(preferredName) == .orderedSame }) {
            return match
        }
        return devices.first
    }

    public static func formats(for device: AVCaptureDevice) -> [VideoFormatInfo] {
        var grouped: [String: (width: Int, height: Int, fourCC: String, rates: Set<Double>)] = [:]
        for format in device.formats {
            let desc = format.formatDescription
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            let subType = CMFormatDescriptionGetMediaSubType(desc)
            let fourCC = fourCCString(subType)
            let key = "\(fourCC)-\(dims.width)x\(dims.height)"
            var entry = grouped[key] ?? (Int(dims.width), Int(dims.height), fourCC, Set<Double>())
            for range in format.videoSupportedFrameRateRanges {
                let roundedMax = (range.maxFrameRate * 100.0).rounded() / 100.0
                entry.rates.insert(roundedMax)
            }
            grouped[key] = entry
        }

        return grouped.values
            .map { VideoFormatInfo(width: $0.width, height: $0.height, codecFourCC: $0.fourCC, frameRates: Array($0.rates)) }
            .sorted { lhs, rhs in
                if lhs.width != rhs.width { return lhs.width > rhs.width }
                return lhs.height > rhs.height
            }
    }

    public static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xff),
            UInt8((code >> 16) & 0xff),
            UInt8((code >> 8) & 0xff),
            UInt8(code & 0xff),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    // MARK: - Live Preview & Audio Meter Lifecycle

    public func setAudioLevelHandler(_ handler: (@Sendable (AudioLevelReading) -> Void)?) {
        stateLock.lock()
        audioLevelHandler = handler
        stateLock.unlock()
    }

    public func start(
        videoUniqueID: String? = nil,
        preferredName: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        frameRate: Double? = nil,
        enableAudioMeter: Bool = true
    ) async throws -> (width: Int, height: Int, frameRate: Double) {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do {
                    let configured = try self.configureAndStartOnQueue(
                        videoUniqueID: videoUniqueID,
                        preferredName: preferredName,
                        width: width,
                        height: height,
                        frameRate: frameRate,
                        enableAudioMeter: enableAudioMeter
                    )
                    continuation.resume(returning: configured)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func stop() async {
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                if self.session.isRunning {
                    self.session.stopRunning()
                }
                self.session.beginConfiguration()
                if let videoInput = self.videoInput {
                    self.session.removeInput(videoInput)
                    self.videoInput = nil
                }
                if let audioInput = self.audioInput {
                    self.session.removeInput(audioInput)
                    self.audioInput = nil
                }
                self.session.commitConfiguration()
                self.videoDevice = nil
                continuation.resume()
            }
        }
    }

    public func switchFormat(width: Int, height: Int, frameRate: Double?) async throws -> (width: Int, height: Int, frameRate: Double) {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do {
                    guard let device = self.videoDevice else {
                        throw MevoError.captureDeviceNotFound
                    }
                    let applied = try self.applyFormat(on: device, width: width, height: height, frameRate: frameRate)
                    continuation.resume(returning: applied)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func captureSnapshot(to url: URL, format: SnapshotFormat = .png) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            stateLock.lock()
            if pendingSnapshot != nil {
                stateLock.unlock()
                continuation.resume(throwing: MevoError.captureError("Another snapshot is already in progress."))
                return
            }
            pendingSnapshot = (url, format, continuation)
            stateLock.unlock()
        }
    }

    // MARK: - One-Shot Snapshot (CLI)

    public static func captureOneShotSnapshot(
        videoUniqueID: String? = nil,
        preferredName: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        frameRate: Double? = nil,
        to url: URL,
        format: SnapshotFormat = .png
    ) async throws -> (url: URL, width: Int, height: Int, frameRate: Double) {
        let capture = MevoCaptureSession()
        let active = try await capture.start(
            videoUniqueID: videoUniqueID,
            preferredName: preferredName,
            width: width,
            height: height,
            frameRate: frameRate,
            enableAudioMeter: false
        )
        // Brief warmup so auto-exposure/first MJPEG frames settle cleanly.
        try? await Task.sleep(for: .milliseconds(350))
        defer {
            Task { await capture.stop() }
        }
        let saved = try await capture.captureSnapshot(to: url, format: format)
        await capture.stop()
        return (saved, active.width, active.height, active.frameRate)
    }

    // MARK: - Private Session Configuration

    private func configureAndStartOnQueue(
        videoUniqueID: String?,
        preferredName: String?,
        width: Int?,
        height: Int?,
        frameRate: Double?,
        enableAudioMeter: Bool
    ) throws -> (width: Int, height: Int, frameRate: Double) {
        guard let device = Self.findVideoDevice(uniqueID: videoUniqueID, preferredName: preferredName) else {
            throw MevoError.captureDeviceNotFound
        }

        session.beginConfiguration()

        for existingInput in session.inputs {
            session.removeInput(existingInput)
        }
        for existingOutput in session.outputs {
            session.removeOutput(existingOutput)
        }

        let vInput = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(vInput) else {
            session.commitConfiguration()
            throw MevoError.captureError("Unable to attach Mevo Core video input to capture session.")
        }
        session.addInput(vInput)
        self.videoInput = vInput
        self.videoDevice = device

        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        // Keep native zero-copy pixel format (420v) — avoids expensive per-frame BGRA conversion during preview.
        videoDataOutput.videoSettings = nil
        videoDataOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
        if session.canAddOutput(videoDataOutput) {
            session.addOutput(videoDataOutput)
        }

        if enableAudioMeter, let audioDev = Self.discoverAudioDevices().first {
            if let aInput = try? AVCaptureDeviceInput(device: audioDev), session.canAddInput(aInput) {
                session.addInput(aInput)
                self.audioInput = aInput
                audioDataOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)
                if session.canAddOutput(audioDataOutput) {
                    session.addOutput(audioDataOutput)
                }
            }
        }

        session.commitConfiguration()

        let applied = try applyFormat(
            on: device,
            width: width ?? 1920,
            height: height ?? 1080,
            frameRate: frameRate ?? 30.0
        )

        if !session.isRunning {
            session.startRunning()
        }
        captureLogger.info("Capture session running at \(applied.width)x\(applied.height) @ \(applied.frameRate) fps")
        return applied
    }

    private func applyFormat(
        on device: AVCaptureDevice,
        width: Int,
        height: Int,
        frameRate: Double?
    ) throws -> (width: Int, height: Int, frameRate: Double) {
        let matchingFormats = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(dims.width) == width && Int(dims.height) == height
        }
        guard let targetFormat = matchingFormats.first ?? device.formats.first else {
            throw MevoError.unsupportedFormat("\(width)x\(height)")
        }

        let targetDims = CMVideoFormatDescriptionGetDimensions(targetFormat.formatDescription)
        let ranges = targetFormat.videoSupportedFrameRateRanges
        let chosenRange: AVFrameRateRange?
        if let requestedFPS = frameRate {
            chosenRange = ranges.min { abs($0.maxFrameRate - requestedFPS) < abs($1.maxFrameRate - requestedFPS) }
        } else {
            chosenRange = ranges.max { $0.maxFrameRate < $1.maxFrameRate }
        }

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        device.activeFormat = targetFormat
        if let chosenRange {
            device.activeVideoMinFrameDuration = chosenRange.minFrameDuration
            device.activeVideoMaxFrameDuration = chosenRange.minFrameDuration
        }

        let finalFPS = ((chosenRange?.maxFrameRate ?? 30.0) * 100.0).rounded() / 100.0
        return (Int(targetDims.width), Int(targetDims.height), finalFPS)
    }

    private func writeSnapshot(sampleBuffer: CMSampleBuffer, to url: URL, format: SnapshotFormat) throws -> URL {
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            throw MevoError.captureError("Captured frame contained no image buffer.")
        }
        let ciImage = CIImage(cvPixelBuffer: imageBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            throw MevoError.captureError("Failed to render CGImage from video frame.")
        }

        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let utType: CFString = switch format {
        case .png: UTType.png.identifier as CFString
        case .jpeg: UTType.jpeg.identifier as CFString
        }

        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, utType, 1, nil) else {
            throw MevoError.captureError("Could not create image destination at \(url.path).")
        }
        var properties: [CFString: Any] = [:]
        if format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = 0.94
        }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw MevoError.captureError("Failed to write snapshot image to \(url.path).")
        }
        return url
    }
}

extension MevoCaptureSession: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoDataOutput {
            stateLock.lock()
            let request = pendingSnapshot
            pendingSnapshot = nil
            stateLock.unlock()

            if let request {
                do {
                    let savedURL = try writeSnapshot(sampleBuffer: sampleBuffer, to: request.url, format: request.format)
                    request.continuation.resume(returning: savedURL)
                } catch {
                    request.continuation.resume(throwing: error)
                }
            }
            return
        }

        if output === audioDataOutput {
            let now = CFAbsoluteTimeGetCurrent()
            guard let channel = connection.audioChannels.first else { return }
            let avg = channel.averagePowerLevel
            let peak = channel.peakHoldLevel

            stateLock.lock()
            let handler = audioLevelHandler
            let elapsed = now - lastAudioEmitTime
            let changed = abs(avg - lastEmittedAvgDB) >= 0.4 || abs(peak - lastEmittedPeakDB) >= 0.4
            let shouldEmit = handler != nil && elapsed >= 0.04 && (changed || elapsed >= 0.25)
            if shouldEmit {
                lastAudioEmitTime = now
                lastEmittedAvgDB = avg
                lastEmittedPeakDB = peak
            }
            stateLock.unlock()

            guard shouldEmit, let handler else { return }
            handler(AudioLevelReading(averageDecibels: avg, peakDecibels: peak))
        }
    }
}
