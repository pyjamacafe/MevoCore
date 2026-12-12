import MevoCoreKit
import SwiftUI

struct PresetsView: View {
    @Bindable var viewModel: CameraViewModel
    @State private var newPresetName = ""
    @State private var newPresetNotes = ""

    private var customPresets: [CameraPreset] {
        viewModel.presets.filter { !$0.isBuiltIn }
    }

    private var builtInPresets: [CameraPreset] {
        viewModel.presets.filter { $0.isBuiltIn }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Save Current Settings")
                        .font(.subheadline.weight(.semibold))

                    TextField("Preset name (e.g. Desk 50Hz)", text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                    TextField("Notes (optional)", text: $newPresetNotes)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                    HStack {
                        Text("Shared with `mevoctl` CLI")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Save Preset") {
                            let name = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else { return }
                            viewModel.saveCurrentPreset(
                                name: name,
                                notes: newPresetNotes.trimmingCharacters(in: .whitespacesAndNewlines)
                            )
                            newPresetName = ""
                            newPresetNotes = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!viewModel.isConnected || newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(12)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                if !customPresets.isEmpty {
                    presetSection(title: "Saved Presets", items: customPresets, isBuiltIn: false)
                }

                presetSection(title: "Factory Presets", items: builtInPresets, isBuiltIn: true)

                HStack {
                    Button {
                        viewModel.revealPresetsFileInFinder()
                    } label: {
                        Label("Show presets.json in Finder", systemImage: "folder")
                            .font(.caption)
                    }
                    .buttonStyle(.link)
                    Spacer()
                }
                .padding(.top, 4)
            }
            .padding(14)
        }
    }

    private func presetSection(title: String, items: [CameraPreset], isBuiltIn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            ForEach(items) { preset in
                PresetCard(
                    preset: preset,
                    capabilities: viewModel.capabilities,
                    isConnected: viewModel.isConnected,
                    isActiveMatch: preset.state == viewModel.state,
                    onApply: { viewModel.applyPreset(preset) },
                    onOverwrite: isBuiltIn ? nil : { viewModel.overwritePreset(preset) },
                    onDelete: isBuiltIn ? nil : { viewModel.deletePreset(preset) }
                )
            }
        }
    }
}

private struct PresetCard: View {
    let preset: CameraPreset
    let capabilities: CameraCapabilities
    let isConnected: Bool
    let isActiveMatch: Bool
    let onApply: () -> Void
    let onOverwrite: (() -> Void)?
    let onDelete: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(preset.name)
                    .font(.subheadline.weight(.semibold))
                if isActiveMatch {
                    Text("ACTIVE")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.accentColor.opacity(0.2), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                Button("Apply") { onApply() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!isConnected)
            }

            if !preset.notes.isEmpty {
                Text(preset.notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            FlowBadgeRow(items: badgeItems)

            if onOverwrite != nil || onDelete != nil {
                HStack(spacing: 10) {
                    Spacer()
                    if let onOverwrite {
                        Button("Update with Current") { onOverwrite() }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .disabled(!isConnected)
                    }
                    if let onDelete {
                        Button("Delete", role: .destructive) { onDelete() }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(.red.opacity(0.85))
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isActiveMatch ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var badgeItems: [String] {
        var items: [String] = []
        if let af = preset.state.autoFocus {
            items.append(af ? "AF" : "MF \(preset.state.focus ?? 0)")
        }
        if let mode = preset.state.autoExposureMode {
            if mode == .manual, let exp = preset.state.exposureTime {
                items.append(CameraCapabilities.formatShutterSpeed(units100us: exp))
            } else {
                items.append("Auto Exp")
            }
        }
        if let plf = preset.state.powerLineFrequency {
            items.append(plf.displayName)
        }
        if let opt = preset.state.opticalZoom {
            items.append(CameraCapabilities.formatFocalLength(tenthsMM: opt))
        }
        items.append(capabilities.formatDigitalZoom(preset.state.zoom))
        items.append(preset.state.whiteBalanceAuto ? "AWB" : "\(preset.state.whiteBalanceTemperature)K")
        return items
    }
}

private struct FlowBadgeRow: View {
    let items: [String]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(items.prefix(5), id: \.self) { text in
                Text(text)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
    }
}
