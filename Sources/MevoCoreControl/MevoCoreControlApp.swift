import AppKit
import MevoCoreKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onReopenRequested: (() -> Void)?
    var onWillTerminate: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        if UserDefaults.standard.object(forKey: "MevoCore.showMenuBarIcon") != nil {
            return !UserDefaults.standard.bool(forKey: "MevoCore.showMenuBarIcon")
        }
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onReopenRequested?()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }
}

@main
struct MevoCoreControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var viewModel = CameraViewModel()

    private func bringMainWindowToFront() {
        viewModel.isMainWindowVisible = true
        viewModel.syncActivationPolicy()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        Window("Mevo Core Control", id: "main") {
            MainContentView(viewModel: viewModel)
                .frame(minWidth: 1000, minHeight: 650)
                .sheet(isPresented: $viewModel.showUpdateSheet) {
                    UpdateSheetView(viewModel: viewModel)
                }
                .onAppear {
                    appDelegate.onReopenRequested = { [self] in
                        bringMainWindowToFront()
                    }
                    appDelegate.onWillTerminate = { [viewModel] in
                        viewModel.shutdown()
                    }
                    viewModel.handleMainWindowOpened()
                }
                .onDisappear {
                    viewModel.handleMainWindowClosed()
                }
        }
        .defaultSize(width: 1180, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task {
                        await viewModel.checkForUpdates(userInitiated: true)
                        viewModel.showUpdateSheet = true
                    }
                }
                Toggle("Show Menu Bar Icon", isOn: $viewModel.showMenuBarIcon)
            }

            CommandMenu("Camera") {
                Button("Capture Snapshot") {
                    viewModel.captureSnapshot()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!viewModel.isConnected)

                Button(viewModel.isPreviewActive ? "Pause Live Preview" : "Resume Live Preview") {
                    viewModel.togglePreview()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!viewModel.isConnected)

                Divider()

                Button(viewModel.state.autoFocus == true ? "Switch to Manual Focus" : "Enable Auto Focus") {
                    viewModel.toggleAutoFocus()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!viewModel.isConnected || !viewModel.capabilities.supportsAutoFocus)

                Button("Center Focus Target") {
                    viewModel.centerFocusROI()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!viewModel.isConnected || !viewModel.capabilities.supportsROI)

                Divider()

                Button(viewModel.state.audioMuted ? "Unmute Microphone" : "Mute Microphone") {
                    viewModel.toggleAudioMute()
                }
                .keyboardShortcut("m", modifiers: .command)
                .disabled(!viewModel.isConnected)

                Divider()

                Button("Sync Controls from Camera") {
                    viewModel.syncFromCamera()
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Reset All to Hardware Defaults") {
                    viewModel.resetAll()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!viewModel.isConnected)
            }
        }

        MenuBarExtra(isInserted: $viewModel.showMenuBarIcon) {
            MenuBarPopoverView(viewModel: viewModel) {
                bringMainWindowToFront()
            }
        } label: {
            Image(nsImage: MenuBarIconFactory.templateImage(
                isConnected: viewModel.isConnected,
                isMuted: viewModel.state.audioMuted
            ))
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(viewModel: viewModel)
        }
    }
}

struct MainContentView: View {
    @Bindable var viewModel: CameraViewModel

    var body: some View {
        HSplitView {
            ViewfinderStageView(viewModel: viewModel)
                .frame(minWidth: 580, maxWidth: .infinity, maxHeight: .infinity)

            InspectorSidebarView(viewModel: viewModel)
                .frame(minWidth: 340, idealWidth: 370, maxWidth: 420, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ConnectionStatusPill(viewModel: viewModel)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if viewModel.isConnected {
                    formatPickerMenu
                    fpsPickerMenu

                    if viewModel.capabilities.supportsROI {
                        Toggle(isOn: $viewModel.showFocusBoxOverlay) {
                            Label("Focus Box", systemImage: "viewfinder")
                        }
                        .help("Show click-to-focus ROI box on live viewfinder")
                    }

                    Picker("Grid", selection: $viewModel.gridOverlay) {
                        ForEach(GridOverlayMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .help("Viewfinder framing overlay")

                    Button {
                        viewModel.togglePreview()
                    } label: {
                        Label(
                            viewModel.isPreviewActive ? "Pause" : "Preview",
                            systemImage: viewModel.isPreviewActive ? "pause.circle" : "play.circle"
                        )
                    }
                    .help("Pause or resume live video preview (USB controls remain live while paused)")

                    Button {
                        viewModel.captureSnapshot()
                    } label: {
                        Label("Snapshot", systemImage: "camera.aperture")
                    }
                    .help("Save still frame to ~/Pictures/MevoCore (⌘S)")
                }

                if let release = viewModel.availableUpdateRelease {
                    Button {
                        viewModel.showUpdateSheet = true
                    } label: {
                        Label("Update \(release.tagName)", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.medium))
                    }
                    .tint(.accentColor)
                    .help("Download and install Mevo Core Control \(release.tagName)")
                }

                Button {
                    viewModel.refreshConnection(autoStartPreview: false)
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Re-scan USB and sync from camera (⌘R)")

                Menu {
                    Toggle("Show Menu Bar Icon", isOn: $viewModel.showMenuBarIcon)
                    Toggle("Check Updates on Launch", isOn: $viewModel.checkUpdatesOnLaunch)
                    Divider()
                    Button("Check for Updates…") {
                        Task {
                            await viewModel.checkForUpdates(userInitiated: true)
                            viewModel.showUpdateSheet = true
                        }
                    }
                    SettingsLink {
                        Text("Settings…")
                    }
                } label: {
                    Label("Preferences", systemImage: "gearshape")
                }
                .help("Menu bar visibility, updates, and preferences")
            }
        }
    }

    private var formatPickerMenu: some View {
        Menu {
            ForEach(viewModel.availableFormats) { format in
                Button {
                    let bestFPS = format.frameRates.contains(viewModel.activeFPS)
                        ? viewModel.activeFPS
                        : format.frameRates.first
                    viewModel.selectFormat(width: format.width, height: format.height, frameRate: bestFPS)
                } label: {
                    HStack {
                        Text(format.displayName)
                        if format.width == viewModel.activeWidth && format.height == viewModel.activeHeight {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Text(viewModel.currentFormat?.shortKey.uppercased() ?? "\(viewModel.activeHeight)P")
                .font(.caption.weight(.semibold).monospacedDigit())
        }
        .help("Select live preview & snapshot resolution")
    }

    private var fpsPickerMenu: some View {
        Menu {
            ForEach(viewModel.availableFrameRatesForCurrentResolution, id: \.self) { fps in
                Button {
                    viewModel.selectFormat(width: viewModel.activeWidth, height: viewModel.activeHeight, frameRate: fps)
                } label: {
                    HStack {
                        Text("\(viewModel.formatFPS(fps)) fps")
                        if abs(fps - viewModel.activeFPS) < 0.05 {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Text("\(viewModel.formatFPS(viewModel.activeFPS)) fps")
                .font(.caption.monospacedDigit())
        }
        .help("Select frame rate (use 25 or 50 fps for 50 Hz regions)")
    }
}

// MARK: - Scoped Connection Pill

private struct ConnectionStatusPill: View {
    let viewModel: CameraViewModel

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(viewModel.isConnected ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            if let info = viewModel.deviceInfo {
                Text(info.productName)
                    .font(.subheadline.weight(.semibold))
                if let fw = info.firmwareVersion {
                    Text("v\(fw)")
                        .font(.caption2.monospaced())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(.quaternary.opacity(0.6), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(viewModel.isBusy ? "Connecting to Mevo Core…" : "Mevo Core Disconnected")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            if viewModel.isBusy {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

// MARK: - Scoped Left Stage (Viewfinder + Audio Console)

private struct ViewfinderStageView: View {
    let viewModel: CameraViewModel

    private var videoAspect: CGFloat {
        guard viewModel.activeHeight > 0 else { return 16.0 / 9.0 }
        return CGFloat(viewModel.activeWidth) / CGFloat(viewModel.activeHeight)
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black)

                if viewModel.isConnected && viewModel.isPreviewActive {
                    CameraPreviewView(session: viewModel.captureSession.session)
                        .equatable()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    ViewfinderGridOverlay(mode: viewModel.gridOverlay, videoAspect: videoAspect)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if viewModel.capabilities.supportsROI {
                        LiveFocusLayerView(viewModel: viewModel, videoAspect: videoAspect)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                } else {
                    emptyPreviewPlaceholder
                }

                if viewModel.shutterFlash {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.white.opacity(0.65))
                        .transition(.opacity)
                }

                if viewModel.isConnected {
                    ViewfinderHUDOverlay(viewModel: viewModel)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.primary.opacity(0.14), lineWidth: 1)
            )
            .animation(.easeOut(duration: 0.13), value: viewModel.shutterFlash)

            LiveAudioConsoleWrapper(viewModel: viewModel)
        }
        .padding(14)
    }

    private var emptyPreviewPlaceholder: some View {
        VStack(spacing: 12) {
            if !viewModel.isConnected {
                if viewModel.isBusy {
                    ProgressView()
                    Text("Connecting to Mevo Core…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "video.slash.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(.secondary)
                    Text("No Mevo Core Detected")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Connect your Logitech Mevo Core via USB-C to control autofocus, lens aperture, shutter speed, anti-flicker, optical zoom, color, audio, and presets.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                    Button("Scan USB Devices") {
                        viewModel.refreshConnection(autoStartPreview: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if viewModel.isPreviewLoading {
                ProgressView()
                Text("Starting live preview…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "pause.circle")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
                Text("Live Preview Paused")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("All USB UVC/XU lens, exposure, focus, and CoreAudio controls remain active for OBS, Zoom, and other apps.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                Button("Resume Live Preview") {
                    Task { await viewModel.startPreview() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
    }
}

private struct LiveFocusLayerView: View {
    let viewModel: CameraViewModel
    let videoAspect: CGFloat

    var body: some View {
        FocusROIOverlayView(
            roi: viewModel.state.roi,
            isAutoFocus: viewModel.state.autoFocus ?? true,
            showReticle: viewModel.showFocusBoxOverlay,
            pulseID: viewModel.focusPulseID,
            videoAspect: videoAspect
        ) { nx, ny in
            viewModel.tapToFocus(normalizedX: nx, normalizedY: ny)
        }
    }
}

private struct LiveAudioConsoleWrapper: View {
    let viewModel: CameraViewModel

    var body: some View {
        AudioConsoleBar(
            volume: viewModel.state.audioVolume,
            isMuted: viewModel.state.audioMuted,
            meter: viewModel.audioMeter,
            audioDevice: viewModel.deviceInfo?.audioDevice,
            isDisabled: !viewModel.isConnected,
            onToggleMute: { viewModel.toggleAudioMute() },
            onChangeVolume: { viewModel.setAudioVolume($0) }
        )
    }
}

private struct ViewfinderHUDOverlay: View {
    let viewModel: CameraViewModel

    var body: some View {
        VStack {
            HStack(spacing: 6) {
                hudChip(
                    icon: viewModel.isPreviewActive ? "video.fill" : "video.slash",
                    text: "\(viewModel.activeWidth)×\(viewModel.activeHeight) · \(viewModel.formatFPS(viewModel.activeFPS))p",
                    accent: viewModel.isPreviewActive ? .green : .secondary
                )

                if let af = viewModel.state.autoFocus {
                    hudChip(
                        icon: af ? "scope" : "slider.horizontal.3",
                        text: af ? "AF" : "MF \(viewModel.state.focus ?? 0)",
                        accent: af ? .yellow : .cyan
                    )
                }

                if let exp = viewModel.state.exposureTime, let iris = viewModel.state.iris {
                    let modeTag = viewModel.state.autoExposureMode == .manual ? "M" : "A"
                    let gainTag = viewModel.state.gain.map { " · G\($0)" } ?? ""
                    hudChip(
                        icon: "camera.aperture",
                        text: "\(modeTag) \(CameraCapabilities.formatShutterSpeed(units100us: exp)) · \(CameraCapabilities.formatAperture(fStopTimes100: iris))\(gainTag)",
                        accent: .white
                    )
                }

                if let opt = viewModel.state.opticalZoom, viewModel.capabilities.isOpticalZoomAvailable {
                    hudChip(
                        icon: "arrow.up.left.and.arrow.down.right",
                        text: CameraCapabilities.formatFocalLength(tenthsMM: opt),
                        accent: .mint
                    )
                }

                Spacer()

                if let plf = viewModel.state.powerLineFrequency {
                    hudChip(
                        icon: "bolt.horizontal.fill",
                        text: plf.displayName,
                        accent: plf == .disabled ? .secondary : .green
                    )
                }

                hudChip(
                    icon: "sun.max",
                    text: viewModel.state.whiteBalanceAuto ? "AWB" : "\(viewModel.state.whiteBalanceTemperature)K",
                    accent: .orange
                )
            }
            .padding(12)
            .allowsHitTesting(false)

            Spacer()

            VStack(spacing: 6) {
                if let error = viewModel.errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                        Text(error)
                            .font(.caption)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            viewModel.errorMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if let snap = viewModel.lastSnapshot {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("Saved \(snap.resolution) still: \(snap.url.lastPathComponent)")
                            .font(.caption)
                            .lineLimit(1)
                        Button("Show in Finder") {
                            viewModel.revealLastSnapshotInFinder()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        Button {
                            viewModel.lastSnapshot = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                } else if let status = viewModel.statusMessage {
                    Text(status)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .allowsHitTesting(false)
                }
            }
            .padding(12)
        }
    }

    private func hudChip(icon: String, text: String, accent: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(accent)
            Text(text)
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.60), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
    }
}

// MARK: - Scoped Right Inspector

private struct InspectorSidebarView: View {
    @Bindable var viewModel: CameraViewModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $viewModel.selectedTab) {
                ForEach(InspectorTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            switch viewModel.selectedTab {
            case .lensExposure:
                LensExposureInspectorView(viewModel: viewModel)
            case .colorPTZ:
                ColorPTZInspectorView(viewModel: viewModel)
            case .presets:
                PresetsView(viewModel: viewModel)
            }

            Divider()

            HStack {
                Button {
                    viewModel.syncFromCamera()
                } label: {
                    Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                }
                .controlSize(.small)
                .disabled(!viewModel.isConnected)

                Spacer()

                Button(role: .destructive) {
                    viewModel.resetAll()
                } label: {
                    Label("Reset All", systemImage: "arrow.counterclockwise")
                        .font(.caption)
                }
                .controlSize(.small)
                .disabled(!viewModel.isConnected)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(.background)
    }
}

private struct LensExposureInspectorView: View {
    let viewModel: CameraViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if viewModel.capabilities.supportsAutoFocus || viewModel.capabilities.focus != nil {
                    InspectorCard(title: "Focus & Target", isConnected: viewModel.isConnected, resetAction: { viewModel.resetFocus() }) {
                        VStack(alignment: .leading, spacing: 10) {
                            if viewModel.capabilities.supportsAutoFocus {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("Auto Focus")
                                            .font(.subheadline.weight(.medium))
                                        Text(viewModel.state.autoFocus == true ? "Continuous M4/3 lens AF active" : "Manual focus locked")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Toggle("Auto Focus", isOn: Binding(
                                        get: { viewModel.state.autoFocus ?? true },
                                        set: { viewModel.setAutoFocus($0) }
                                    ))
                                    .toggleStyle(.switch)
                                    .labelsHidden()
                                    .controlSize(.small)
                                    .disabled(!viewModel.isConnected)
                                }
                            }

                            if let focusRange = viewModel.capabilities.focus {
                                ControlSliderRow(
                                    title: "Manual Focus",
                                    value: viewModel.state.focus ?? focusRange.safeDefault,
                                    range: focusRange,
                                    isDimmed: viewModel.state.autoFocus == true,
                                    isDisabled: !viewModel.isConnected
                                ) { viewModel.setFocus($0) }
                            }

                            if viewModel.capabilities.supportsROI {
                                Divider()
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("Click-to-Focus ROI")
                                            .font(.caption.weight(.medium))
                                        if let roi = viewModel.state.roi {
                                            Text("Target \(Int((roi.normalizedCenterX * 100).rounded()))%, \(Int((roi.normalizedCenterY * 100).rounded()))% · Click preview to move")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Button("Center") {
                                        viewModel.centerFocusROI()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(!viewModel.isConnected)
                                }
                            }
                        }
                    }
                }

                if let optRange = viewModel.capabilities.opticalZoom, viewModel.capabilities.isOpticalZoomAvailable {
                    InspectorCard(title: "Optical Power Zoom", isConnected: viewModel.isConnected, resetAction: { viewModel.setOpticalZoom(optRange.min) }) {
                        VStack(alignment: .leading, spacing: 10) {
                            ControlSliderRow(
                                title: "Focal Length",
                                value: viewModel.state.opticalZoom ?? optRange.min,
                                range: optRange,
                                formattedValue: CameraCapabilities.formatFocalLength(tenthsMM: viewModel.state.opticalZoom ?? optRange.min),
                                isDisabled: !viewModel.isConnected
                            ) { viewModel.setOpticalZoom($0) }

                            HStack(spacing: 5) {
                                ForEach(opticalFocalStops(for: optRange), id: \.self) { tenthsMM in
                                    let mm = Int((Double(tenthsMM) / 10.0).rounded())
                                    let isSelected = abs((viewModel.state.opticalZoom ?? 0) - tenthsMM) <= 10
                                    Button("\(mm)mm") {
                                        viewModel.setOpticalZoom(tenthsMM)
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(isSelected ? .accentColor : nil)
                                    .controlSize(.small)
                                    .font(.caption2.monospacedDigit())
                                    .frame(maxWidth: .infinity)
                                    .disabled(!viewModel.isConnected)
                                }
                            }
                        }
                    }
                }

                if viewModel.capabilities.supportsAutoExposure || viewModel.capabilities.supportsPowerLineFrequency || viewModel.capabilities.iris != nil {
                    InspectorCard(title: "Exposure & Anti-Flicker", isConnected: viewModel.isConnected, resetAction: { viewModel.resetExposure() }) {
                        VStack(alignment: .leading, spacing: 11) {
                            if viewModel.capabilities.supportsPowerLineFrequency {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text("Anti-Flicker")
                                            .font(.subheadline.weight(.medium))
                                        Spacer()
                                        Text("Hardware")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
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
                                    .disabled(!viewModel.isConnected)
                                }
                            }

                            if viewModel.capabilities.supportsAutoExposure {
                                Divider()
                                HStack {
                                    Text("Exposure Mode")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Picker("Mode", selection: Binding(
                                        get: { viewModel.state.autoExposureMode ?? .aperturePriority },
                                        set: { viewModel.setAutoExposureMode($0) }
                                    )) {
                                        ForEach(AutoExposureMode.allCases) { mode in
                                            Text(mode.displayName).tag(mode)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()
                                    .frame(width: 148)
                                    .controlSize(.small)
                                    .disabled(!viewModel.isConnected)
                                }
                            }

                            if let expRange = viewModel.capabilities.exposureTime {
                                let curExp = viewModel.state.exposureTime ?? expRange.safeDefault
                                let isAutoExp = viewModel.state.autoExposureMode != .manual
                                VStack(alignment: .leading, spacing: 6) {
                                    ControlSliderRow(
                                        title: "Shutter Speed",
                                        value: curExp,
                                        range: expRange,
                                        formattedValue: CameraCapabilities.formatShutterSpeed(units100us: curExp),
                                        isDimmed: isAutoExp,
                                        isDisabled: !viewModel.isConnected
                                    ) { viewModel.setExposureTime($0) }

                                    HStack(spacing: 5) {
                                        ForEach([("1/50", 200), ("1/100", 100), ("1/60", 167), ("1/125", 80)], id: \.1) { label, val in
                                            let isSelected = !isAutoExp && abs(curExp - val) <= 3
                                            Button(label) {
                                                viewModel.setExposureTime(val)
                                            }
                                            .buttonStyle(.bordered)
                                            .tint(isSelected ? .accentColor : nil)
                                            .controlSize(.small)
                                            .font(.caption2.monospacedDigit())
                                            .frame(maxWidth: .infinity)
                                            .disabled(!viewModel.isConnected)
                                        }
                                    }
                                }
                            }

                            if let irisRange = viewModel.capabilities.iris {
                                let curIris = viewModel.state.iris ?? irisRange.safeDefault
                                ControlSliderRow(
                                    title: "Aperture (Iris)",
                                    value: curIris,
                                    range: irisRange,
                                    formattedValue: CameraCapabilities.formatAperture(fStopTimes100: curIris),
                                    isDisabled: !viewModel.isConnected
                                ) { viewModel.setIris($0) }
                            }

                            if let gainRange = viewModel.capabilities.gain {
                                ControlSliderRow(
                                    title: "Gain / ISO Step",
                                    value: viewModel.state.gain ?? gainRange.safeDefault,
                                    range: gainRange,
                                    isDisabled: !viewModel.isConnected
                                ) { viewModel.setGain($0) }
                            }

                            if let evRange = viewModel.capabilities.exposureCompensation {
                                let curEV = viewModel.state.exposureCompensation ?? evRange.safeDefault
                                ControlSliderRow(
                                    title: "Exposure Comp",
                                    value: curEV,
                                    range: evRange,
                                    formattedValue: CameraCapabilities.formatEV(curEV),
                                    isDisabled: !viewModel.isConnected
                                ) { viewModel.setExposureCompensation($0) }
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private func opticalFocalStops(for range: ControlRange) -> [Int] {
        let span = range.max - range.min
        guard span > 0 else { return [range.min] }
        return [0.0, 0.25, 0.5, 0.75, 1.0].map { frac in
            range.clamp(range.min + Int((Double(span) * frac).rounded()))
        }
    }
}

private struct ColorPTZInspectorView: View {
    let viewModel: CameraViewModel

    private var digitalZoomDetents: [(label: String, value: Int)] {
        if viewModel.capabilities.isDigitalZoomMagnificationScale {
            return [("1.0×", 100), ("1.5×", 150), ("2.0×", 200), ("3.0×", 300), ("4.0×", 400)]
        }
        return [("0%", 0), ("25%", 25), ("50%", 50), ("75%", 75), ("100%", 100)]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                InspectorCard(title: "Digital Framing (PTZ)", isConnected: viewModel.isConnected, resetAction: { viewModel.resetPTZ() }) {
                    VStack(alignment: .leading, spacing: 12) {
                        ControlSliderRow(
                            title: "Digital Zoom",
                            value: viewModel.state.zoom,
                            range: viewModel.capabilities.zoom,
                            formattedValue: viewModel.capabilities.formatDigitalZoom(viewModel.state.zoom),
                            isDisabled: !viewModel.isConnected
                        ) { viewModel.setZoom($0) }

                        HStack(spacing: 5) {
                            ForEach(digitalZoomDetents, id: \.value) { chip in
                                Button(chip.label) {
                                    viewModel.setZoom(chip.value)
                                }
                                .buttonStyle(.bordered)
                                .tint(viewModel.state.zoom == chip.value ? .accentColor : nil)
                                .controlSize(.small)
                                .font(.caption2.monospacedDigit())
                                .frame(maxWidth: .infinity)
                                .disabled(!viewModel.isConnected)
                            }
                        }

                        Divider()

                        PanTiltPadView(
                            pan: viewModel.state.pan,
                            tilt: viewModel.state.tilt,
                            zoom: viewModel.state.zoom,
                            zoomMin: viewModel.capabilities.zoom.min,
                            isCentered: viewModel.capabilities.panTilt.isCenteredRange,
                            isDisabled: !viewModel.isConnected,
                            onChange: { p, t in viewModel.setPanTilt(pan: p, tilt: t) },
                            onCenter: { viewModel.centerPanTilt() },
                            onNudge: { dp, dt in viewModel.nudgePanTilt(dPan: dp, dTilt: dt) }
                        )
                    }
                }

                InspectorCard(title: "Image & Color", isConnected: viewModel.isConnected, resetAction: { viewModel.resetImage() }) {
                    VStack(alignment: .leading, spacing: 11) {
                        ControlSliderRow(
                            title: "Brightness",
                            value: viewModel.state.brightness,
                            range: viewModel.capabilities.brightness,
                            isDisabled: !viewModel.isConnected
                        ) { viewModel.setBrightness($0) }

                        ControlSliderRow(
                            title: "Contrast",
                            value: viewModel.state.contrast,
                            range: viewModel.capabilities.contrast,
                            isDisabled: !viewModel.isConnected
                        ) { viewModel.setContrast($0) }

                        ControlSliderRow(
                            title: "Saturation",
                            value: viewModel.state.saturation,
                            range: viewModel.capabilities.saturation,
                            isDisabled: !viewModel.isConnected
                        ) { viewModel.setSaturation($0) }

                        ControlSliderRow(
                            title: "Sharpness",
                            value: viewModel.state.sharpness,
                            range: viewModel.capabilities.sharpness,
                            isDisabled: !viewModel.isConnected
                        ) { viewModel.setSharpness($0) }

                        Divider()
                            .padding(.vertical, 2)

                        WhiteBalanceControlView(
                            isAuto: viewModel.state.whiteBalanceAuto,
                            temperature: viewModel.state.whiteBalanceTemperature,
                            range: viewModel.capabilities.whiteBalanceTemperature,
                            tint: viewModel.state.whiteBalanceTint,
                            tintRange: viewModel.capabilities.whiteBalanceTint,
                            isDisabled: !viewModel.isConnected,
                            onToggleAuto: { viewModel.setWhiteBalanceAuto($0) },
                            onChangeTemp: { viewModel.setWhiteBalanceTemperature($0) },
                            onChangeTint: { viewModel.setWhiteBalanceTint($0) }
                        )
                    }
                }

                if let info = viewModel.deviceInfo {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("HARDWARE")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        metadataRow("Model", "\(info.productName) (\(info.usbIDString))")
                        metadataRow("Firmware", info.firmwareVersion ?? "Legacy (< 1.4)")
                        metadataRow("Serial", info.serialNumber)
                        metadataRow("USB Bus", "\(info.locationHex) · \(info.linkSpeedMbps ?? 480) Mb/s")
                    }
                    .padding(12)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(14)
        }
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption2.monospaced())
                .foregroundStyle(.primary)
        }
    }
}

private struct InspectorCard<Content: View>: View {
    let title: String
    let isConnected: Bool
    let resetAction: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                Button("Reset") { resetAction() }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .disabled(!isConnected)
            }
            content()
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.primary.opacity(0.06), lineWidth: 1)
        )
    }
}
