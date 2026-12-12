import CoreAudio
import Foundation
import os

private let audioLogger = Logger(subsystem: "com.mevocore.kit", category: "CoreAudio")

/// Pure native macOS CoreAudio controller for Mevo Core USB audio input (Mute & Volume).
public struct CoreAudioController: Sendable {
    public init() {}

    public func discoverAudioDevice(matchingName preferredName: String? = nil) -> AudioDeviceInfo? {
        let allDevices = allAudioDeviceIDs()
        var candidates: [AudioDeviceInfo] = []

        for deviceID in allDevices {
            guard let name = stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName) else {
                continue
            }
            let inputChannels = inputChannelCount(deviceID: deviceID)
            guard inputChannels > 0 else { continue }

            let matchesPreferred = preferredName.map { name.localizedCaseInsensitiveContains($0) } ?? false
            let matchesMevo = name.localizedCaseInsensitiveContains("mevo")
            guard matchesPreferred || matchesMevo else { continue }

            let uid = stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID) ?? "\(deviceID)"
            let sampleRate = nominalSampleRate(deviceID: deviceID) ?? 48_000
            let hasMute = muteElement(for: deviceID) != nil
            let hasVolume = volumeElement(for: deviceID) != nil

            candidates.append(
                AudioDeviceInfo(
                    deviceID: deviceID,
                    name: name,
                    uid: uid,
                    sampleRate: sampleRate,
                    channelCount: inputChannels,
                    supportsMute: hasMute,
                    supportsVolume: hasVolume
                )
            )
        }

        if let preferredName,
           let exact = candidates.first(where: { $0.name.caseInsensitiveCompare(preferredName) == .orderedSame }) {
            return exact
        }
        return candidates.first
    }

    public func isMuted(deviceID: AudioDeviceID) throws -> Bool {
        guard let element = muteElement(for: deviceID) else {
            throw MevoError.audioPropertyFailed(property: "mute", status: kAudioHardwareUnknownPropertyError)
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr else {
            throw MevoError.audioPropertyFailed(property: "mute", status: status)
        }
        return value != 0
    }

    public func setMuted(_ muted: Bool, deviceID: AudioDeviceID) throws {
        guard let element = muteElement(for: deviceID) else {
            throw MevoError.audioPropertyFailed(property: "mute", status: kAudioHardwareUnknownPropertyError)
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element
        )
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value)
        guard status == noErr else {
            audioLogger.error("Failed to set mute on audio device \(deviceID): \(status)")
            throw MevoError.audioPropertyFailed(property: "mute", status: status)
        }
    }

    public func volumeScalar(deviceID: AudioDeviceID) throws -> Double {
        guard let element = volumeElement(for: deviceID) else {
            throw MevoError.audioPropertyFailed(property: "volume", status: kAudioHardwareUnknownPropertyError)
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element
        )
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr else {
            throw MevoError.audioPropertyFailed(property: "volume", status: status)
        }
        return min(max(Double(value), 0.0), 1.0)
    }

    public func setVolumeScalar(_ volume: Double, deviceID: AudioDeviceID) throws {
        guard let element = volumeElement(for: deviceID) else {
            throw MevoError.audioPropertyFailed(property: "volume", status: kAudioHardwareUnknownPropertyError)
        }
        let clamped = min(max(volume, 0.0), 1.0)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element
        )
        var value = Float32(clamped)
        let size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value)
        guard status == noErr else {
            audioLogger.error("Failed to set volume on audio device \(deviceID): \(status)")
            throw MevoError.audioPropertyFailed(property: "volume", status: status)
        }
    }

    public func resetAudio(deviceID: AudioDeviceID) throws {
        try setMuted(false, deviceID: deviceID)
        try setVolumeScalar(1.0, deviceID: deviceID)
    }

    // MARK: - Private CoreAudio Helpers

    private func allAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else {
            return []
        }
        return devices
    }

    private func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfValue: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfValue) == noErr,
              let retained = cfValue?.takeRetainedValue() else {
            return nil
        }
        return retained as String
    }

    private func nominalSampleRate(deviceID: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr else {
            return nil
        }
        return rate
    }

    private func inputChannelCount(deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let rawBuffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawBuffer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, rawBuffer) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawBuffer.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func muteElement(for deviceID: AudioDeviceID) -> AudioObjectPropertyElement? {
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &address) {
                return element
            }
        }
        return nil
    }

    private func volumeElement(for deviceID: AudioDeviceID) -> AudioObjectPropertyElement? {
        for element: AudioObjectPropertyElement in [1, kAudioObjectPropertyElementMain] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &address) {
                return element
            }
        }
        return nil
    }
}
