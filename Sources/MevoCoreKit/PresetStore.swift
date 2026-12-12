import Foundation
import os

private let presetLogger = Logger(subsystem: "com.mevocore.kit", category: "Presets")

/// Shared JSON preset store used by both the `MevoCoreControl` macOS app and `mevoctl` CLI.
public final class PresetStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("MevoCoreControl", isDirectory: true)
            .appendingPathComponent("presets.json", isDirectory: false)
    }

    public static let builtInPresets: [CameraPreset] = [
        CameraPreset(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
            name: "Hardware Default",
            notes: "Wide 1.0× framing, Auto Focus, Auto Exposure, 50 Hz anti-flicker, neutral color.",
            state: CameraState(
                zoom: 100, pan: 50, tilt: 50,
                brightness: 0, contrast: 10, saturation: 10, sharpness: 10,
                whiteBalanceAuto: true, whiteBalanceTemperature: 5500,
                audioVolume: 1.0, audioMuted: false,
                autoFocus: true,
                autoExposureMode: .aperturePriority,
                powerLineFrequency: .hz50,
                roi: FocusRegionOfInterest(),
                exposureCompensation: 0,
                whiteBalanceTint: 0
            ),
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ),
        CameraPreset(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!,
            name: "Flicker-Free 50Hz Studio",
            notes: "Locked 1/50s shutter + 50 Hz anti-flicker, 5600K daylight, Auto Focus ON.",
            state: CameraState(
                zoom: 100, pan: 50, tilt: 50,
                brightness: 1, contrast: 14, saturation: 12, sharpness: 14,
                whiteBalanceAuto: false, whiteBalanceTemperature: 5600,
                audioVolume: 0.9, audioMuted: false,
                autoFocus: true,
                autoExposureMode: .manual,
                exposureTime: 200, // 1/50s
                powerLineFrequency: .hz50,
                roi: FocusRegionOfInterest(),
                exposureCompensation: 0,
                whiteBalanceTint: 0
            ),
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ),
        CameraPreset(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!,
            name: "Warm Desk Call",
            notes: "Warm 4300K indoor lighting, Auto Focus ON, 50 Hz anti-flicker, 1.5× punch-in.",
            state: CameraState(
                zoom: 150, pan: 50, tilt: 50,
                brightness: 1, contrast: 13, saturation: 12, sharpness: 12,
                whiteBalanceAuto: false, whiteBalanceTemperature: 4300,
                audioVolume: 0.9, audioMuted: false,
                autoFocus: true,
                autoExposureMode: .aperturePriority,
                powerLineFrequency: .hz50,
                roi: FocusRegionOfInterest(),
                exposureCompensation: 0,
                whiteBalanceTint: 0
            ),
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ),
        CameraPreset(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!,
            name: "Tight Framing 2×",
            notes: "2.0× digital punch-in centered with Auto Focus and 50 Hz anti-flicker.",
            state: CameraState(
                zoom: 200, pan: 50, tilt: 50,
                brightness: 0, contrast: 12, saturation: 11, sharpness: 14,
                whiteBalanceAuto: true, whiteBalanceTemperature: 5500,
                audioVolume: 0.9, audioMuted: false,
                autoFocus: true,
                autoExposureMode: .aperturePriority,
                powerLineFrequency: .hz50,
                roi: FocusRegionOfInterest(),
                exposureCompensation: 0,
                whiteBalanceTint: 0
            ),
            isBuiltIn: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ),
    ]

    public init(fileURL: URL = PresetStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    public func allPresets() throws -> [CameraPreset] {
        lock.lock()
        defer { lock.unlock() }
        let userPresets = try loadUserPresetsUnlocked()
        return userPresets + Self.builtInPresets
    }

    public func userPresets() throws -> [CameraPreset] {
        lock.lock()
        defer { lock.unlock() }
        return try loadUserPresetsUnlocked()
    }

    public func preset(named name: String) throws -> CameraPreset {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = try allPresets()
        if let found = all.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return found
        }
        throw MevoError.presetNotFound(name)
    }

    @discardableResult
    public func savePreset(
        name: String,
        notes: String = "",
        state: CameraState,
        overwrite: Bool = true
    ) throws -> CameraPreset {
        lock.lock()
        defer { lock.unlock() }

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            throw MevoError.presetStorageError("Preset name cannot be empty.")
        }

        if Self.builtInPresets.contains(where: { $0.name.caseInsensitiveCompare(cleanName) == .orderedSame }) {
            throw MevoError.builtInPresetImmutable(cleanName)
        }

        var userPresets = try loadUserPresetsUnlocked()
        let now = Date()

        if let existingIndex = userPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(cleanName) == .orderedSame }) {
            guard overwrite else {
                throw MevoError.presetAlreadyExists(cleanName)
            }
            var updated = userPresets[existingIndex]
            updated.name = cleanName
            updated.notes = notes
            updated.state = state
            updated.updatedAt = now
            userPresets[existingIndex] = updated
            try persistUserPresetsUnlocked(userPresets)
            return updated
        }

        let created = CameraPreset(
            name: cleanName,
            notes: notes,
            state: state,
            isBuiltIn: false,
            createdAt: now,
            updatedAt: now
        )
        userPresets.insert(created, at: 0)
        try persistUserPresetsUnlocked(userPresets)
        return created
    }

    public func deletePreset(named name: String) throws {
        lock.lock()
        defer { lock.unlock() }

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.builtInPresets.contains(where: { $0.name.caseInsensitiveCompare(cleanName) == .orderedSame }) {
            throw MevoError.builtInPresetImmutable(cleanName)
        }

        var userPresets = try loadUserPresetsUnlocked()
        let before = userPresets.count
        userPresets.removeAll { $0.name.caseInsensitiveCompare(cleanName) == .orderedSame }
        guard userPresets.count < before else {
            throw MevoError.presetNotFound(cleanName)
        }
        try persistUserPresetsUnlocked(userPresets)
    }

    public func deletePreset(id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }

        if let builtIn = Self.builtInPresets.first(where: { $0.id == id }) {
            throw MevoError.builtInPresetImmutable(builtIn.name)
        }

        var userPresets = try loadUserPresetsUnlocked()
        let before = userPresets.count
        userPresets.removeAll { $0.id == id }
        guard userPresets.count < before else {
            throw MevoError.presetNotFound(id.uuidString)
        }
        try persistUserPresetsUnlocked(userPresets)
    }

    public func renamePreset(id: UUID, to newName: String) throws -> CameraPreset {
        lock.lock()
        defer { lock.unlock() }

        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            throw MevoError.presetStorageError("Preset name cannot be empty.")
        }
        if Self.builtInPresets.contains(where: { $0.id == id || $0.name.caseInsensitiveCompare(cleanName) == .orderedSame }) {
            throw MevoError.builtInPresetImmutable(cleanName)
        }

        var userPresets = try loadUserPresetsUnlocked()
        guard let idx = userPresets.firstIndex(where: { $0.id == id }) else {
            throw MevoError.presetNotFound(id.uuidString)
        }
        if userPresets.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(cleanName) == .orderedSame }) {
            throw MevoError.presetAlreadyExists(cleanName)
        }

        userPresets[idx].name = cleanName
        userPresets[idx].updatedAt = Date()
        let updated = userPresets[idx]
        try persistUserPresetsUnlocked(userPresets)
        return updated
    }

    // MARK: - Private File IO

    private func loadUserPresetsUnlocked() throws -> [CameraPreset] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([CameraPreset].self, from: data)
        } catch {
            presetLogger.error("Failed to read presets file \(self.fileURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw MevoError.presetStorageError(error.localizedDescription)
        }
    }

    private func persistUserPresetsUnlocked(_ presets: [CameraPreset]) throws {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(presets)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            presetLogger.error("Failed to write presets file \(self.fileURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw MevoError.presetStorageError(error.localizedDescription)
        }
    }
}
