import AppKit
import MevoCoreKit
import SwiftUI

/// Renders a crisp monochrome macOS template icon (`isTemplate = true`) shaped like the Mevo Core
/// camera body + centered cinema lens + subtle tally dot, adapting natively to Light/Dark menu bars.
enum MenuBarIconFactory {
    static func templateImage(isConnected: Bool, isMuted: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let strokeColor = NSColor.labelColor
            strokeColor.setStroke()
            strokeColor.setFill()

            // Outer rounded camera body
            let bodyRect = rect.insetBy(dx: 1.5, dy: 1.5)
            let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 4.0, yRadius: 4.0)
            bodyPath.lineWidth = 1.5
            bodyPath.stroke()

            // Centered M4/3 lens outer ring
            let center = NSPoint(x: rect.midX, y: rect.midY - 0.3)
            let outerR: CGFloat = 4.4
            let lensRing = NSBezierPath(
                ovalIn: NSRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2)
            )
            lensRing.lineWidth = 1.4
            lensRing.stroke()

            // Inner aperture dot (filled when connected, hollow ring when disconnected)
            let innerR: CGFloat = 1.65
            let innerDot = NSBezierPath(
                ovalIn: NSRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)
            )
            if isConnected {
                innerDot.fill()
            } else {
                innerDot.lineWidth = 1.0
                innerDot.stroke()
            }

            // Tiny top-right status tally dot
            let dotR: CGFloat = 1.15
            let dotCenter = NSPoint(x: bodyRect.maxX - 2.6, y: bodyRect.maxY - 2.6)
            let tally = NSBezierPath(
                ovalIn: NSRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2)
            )
            if isConnected {
                tally.fill()
            }

            // Diagonal slash accent when mic is muted
            if isMuted && isConnected {
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: bodyRect.minX + 1.2, y: bodyRect.minY + 1.2))
                slash.line(to: NSPoint(x: bodyRect.maxX - 1.2, y: bodyRect.maxY - 1.2))
                slash.lineWidth = 1.4
                slash.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct MenuBarPopoverView: View {
    @Bindable var viewModel: CameraViewModel
    let onOpenMainWindow: () -> Void

    private var zoomChips: [(label: String, value: Int)] {
        if viewModel.capabilities.isDigitalZoomMagnificationScale {
            return [("1.0×", 100), ("1.5×", 150), ("2.0×", 200), ("3.0×", 300)]
        }
        return [("0%", 0), ("25%", 25), ("50%", 50), ("100%", 100)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                Circle()
                    .fill(viewModel.isConnected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.deviceInfo?.productName ?? "Mevo Core")
                        .font(.subheadline.weight(.semibold))
                    Text(headerSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Window") {
                    onOpenMainWindow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            // Optional Update Banner
            if let release = viewModel.availableUpdateRelease {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.blue)
                    Text("Update \(release.tagName) available")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("Update") {
                        onOpenMainWindow()
                        viewModel.showUpdateSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Divider()

            if viewModel.isConnected {
                // Quick Toggles Row
                HStack(spacing: 8) {
                    if viewModel.capabilities.supportsAutoFocus {
                        Button {
                            viewModel.toggleAutoFocus()
                        } label: {
                            Label(
                                viewModel.state.autoFocus == true ? "Auto Focus" : "Manual Focus",
                                systemImage: viewModel.state.autoFocus == true ? "scope" : "slider.horizontal.3"
                            )
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(viewModel.state.autoFocus == true ? .accentColor : nil)
                        .controlSize(.regular)
                    }

                    Button {
                        viewModel.toggleAudioMute()
                    } label: {
                        Label(
                            viewModel.state.audioMuted ? "Mic Muted" : "Mic Live",
                            systemImage: viewModel.state.audioMuted ? "mic.slash.fill" : "mic.fill"
                        )
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(viewModel.state.audioMuted ? .red : nil)
                    .controlSize(.regular)
                }

                // Anti-Flicker Strip
                if viewModel.capabilities.supportsPowerLineFrequency {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Anti-Flicker")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Picker("Anti-Flicker", selection: Binding(
                            get: { viewModel.state.powerLineFrequency ?? .hz50 },
                            set: { viewModel.setPowerLineFrequency($0) }
                        )) {
                            ForEach(PowerLineFrequency.allCases) { freq in
                                Text(freq.displayName).tag(freq)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                    }
                }

                // Quick Digital Zoom Chips
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Digital Zoom")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(viewModel.capabilities.formatDigitalZoom(viewModel.state.zoom))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 5) {
                        ForEach(zoomChips, id: \.value) { chip in
                            Button(chip.label) {
                                viewModel.setZoom(chip.value)
                            }
                            .buttonStyle(.bordered)
                            .tint(viewModel.state.zoom == chip.value ? .accentColor : nil)
                            .controlSize(.small)
                            .font(.caption2.monospacedDigit())
                            .frame(maxWidth: .infinity)
                        }
                    }
                }

                // Quick Preset + Snapshot Row
                HStack(spacing: 8) {
                    Menu {
                        ForEach(viewModel.presets) { preset in
                            Button(preset.name) {
                                viewModel.applyPreset(preset)
                            }
                        }
                    } label: {
                        Label("Apply Preset", systemImage: "sparkles")
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)

                    Button {
                        viewModel.captureSnapshot()
                    } label: {
                        Label("Snapshot", systemImage: "camera.aperture")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "video.slash")
                        .foregroundStyle(.secondary)
                    Text("No Mevo Core detected over USB.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Scan") {
                        viewModel.refreshConnection(autoStartPreview: false)
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }

            Divider()

            // Menu Bar Visibility Toggle + Updates + Quit
            Toggle("Show Menu Bar Icon", isOn: Binding(
                get: { viewModel.showMenuBarIcon },
                set: { enabled in
                    if !enabled {
                        // Ensure the user always has the main window open before hiding the menu bar icon.
                        onOpenMainWindow()
                    }
                    viewModel.showMenuBarIcon = enabled
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.caption)

            HStack {
                Button {
                    Task {
                        await viewModel.checkForUpdates(userInitiated: true)
                        if viewModel.availableUpdateRelease != nil || viewModel.updateStatusMessage != nil {
                            onOpenMainWindow()
                            viewModel.showUpdateSheet = true
                        }
                    }
                } label: {
                    Label("Check for Updates…", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Spacer()

                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private var headerSubtitle: String {
        if let info = viewModel.deviceInfo {
            let fw = info.firmwareVersion.map { "FW \($0)" } ?? "USB Connected"
            return "\(fw) · \(viewModel.isMainWindowVisible ? "Window Open" : "Background")"
        }
        return "Disconnected"
    }
}
