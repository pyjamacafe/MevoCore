import MevoCoreKit
import SwiftUI

// MARK: - 2D Pan / Tilt Control Pad (Canvas-backed for 120fps drag)

struct PanTiltPadView: View {
    let pan: Int
    let tilt: Int
    let zoom: Int
    let zoomMin: Int
    let isCentered: Bool
    let isDisabled: Bool
    let onChange: (Int, Int) -> Void
    let onCenter: () -> Void
    let onNudge: (Int, Int) -> Void

    @State private var isDragging = false

    private var coordLabel: String {
        if isCentered {
            let signedP = pan - 50
            let signedT = tilt - 50
            return "P \(signedP >= 0 ? "+" : "")\(signedP) · T \(signedT >= 0 ? "+" : "")\(signedT)"
        }
        return "P \(pan)% · T \(tilt)%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Pan & Tilt")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(coordLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.5), in: Capsule())
            }

            GeometryReader { geo in
                let padInset: CGFloat = 12
                let usableW = max(1, geo.size.width - padInset * 2)
                let usableH = max(1, geo.size.height - padInset * 2)
                let panFrac = CGFloat(pan) / 100.0
                let tiltFrac = CGFloat(tilt) / 100.0
                let activeDragging = isDragging

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.background.secondary)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(activeDragging ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.12), lineWidth: 1)
                        )

                    Canvas { ctx, size in
                        let uw = max(1, size.width - padInset * 2)
                        let uh = max(1, size.height - padInset * 2)
                        let rx = padInset + panFrac * uw
                        let ry = padInset + tiltFrac * uh

                        var grid = Path()
                        for f in [0.25, 0.5, 0.75] as [CGFloat] {
                            let gx = padInset + uw * f
                            let gy = padInset + uh * f
                            grid.move(to: CGPoint(x: gx, y: padInset))
                            grid.addLine(to: CGPoint(x: gx, y: size.height - padInset))
                            grid.move(to: CGPoint(x: padInset, y: gy))
                            grid.addLine(to: CGPoint(x: size.width - padInset, y: gy))
                        }
                        ctx.stroke(grid, with: .color(.primary.opacity(0.08)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))

                        var cross = Path()
                        cross.move(to: CGPoint(x: rx, y: padInset))
                        cross.addLine(to: CGPoint(x: rx, y: size.height - padInset))
                        cross.move(to: CGPoint(x: padInset, y: ry))
                        cross.addLine(to: CGPoint(x: size.width - padInset, y: ry))
                        ctx.stroke(cross, with: .color(.accentColor.opacity(activeDragging ? 0.6 : 0.28)), lineWidth: 1)

                        let haloSize: CGFloat = activeDragging ? 30 : 24
                        let haloRect = CGRect(x: rx - haloSize / 2, y: ry - haloSize / 2, width: haloSize, height: haloSize)
                        ctx.fill(Path(ellipseIn: haloRect), with: .color(.accentColor.opacity(activeDragging ? 0.25 : 0.14)))

                        let dotSize: CGFloat = 11
                        let dotRect = CGRect(x: rx - dotSize / 2, y: ry - dotSize / 2, width: dotSize, height: dotSize)
                        ctx.fill(Path(ellipseIn: dotRect), with: .color(.accentColor))
                        ctx.stroke(Path(ellipseIn: dotRect), with: .color(.white.opacity(0.92)), lineWidth: 1.5)
                    }
                    .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard !isDisabled else { return }
                            if !isDragging { isDragging = true }
                            let normX = (value.location.x - padInset) / usableW
                            let normY = (value.location.y - padInset) / usableH
                            let nextPan = Int((min(max(normX, 0), 1) * 100.0).rounded())
                            let nextTilt = Int((min(max(normY, 0), 1) * 100.0).rounded())
                            onChange(nextPan, nextTilt)
                        }
                        .onEnded { _ in
                            isDragging = false
                        }
                )
            }
            .frame(height: 120)
            .opacity(isDisabled ? 0.45 : 1.0)

            HStack(spacing: 6) {
                Button("Center") { onCenter() }
                    .controlSize(.small)

                Spacer()

                HStack(spacing: 2) {
                    nudgeButton("chevron.left", dPan: -5, dTilt: 0)
                    nudgeButton("chevron.up", dPan: 0, dTilt: -5)
                    nudgeButton("chevron.down", dPan: 0, dTilt: 5)
                    nudgeButton("chevron.right", dPan: 5, dTilt: 0)
                }
            }
            .disabled(isDisabled)

            if zoom <= zoomMin {
                Text("Increase Digital Zoom above 1.0× to shift the crop window.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func nudgeButton(_ symbol: String, dPan: Int, dTilt: Int) -> some View {
        Button {
            onNudge(dPan, dTilt)
        } label: {
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
                .frame(width: 22, height: 20)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

// MARK: - Smooth Control Slider Row

struct ControlSliderRow: View {
    let title: String
    let value: Int
    let range: ControlRange
    let formattedValue: String?
    let unit: String
    let isDimmed: Bool
    let isDisabled: Bool
    let onChange: (Int) -> Void

    init(
        title: String,
        value: Int,
        range: ControlRange,
        formattedValue: String? = nil,
        unit: String = "",
        isDimmed: Bool = false,
        isDisabled: Bool = false,
        onChange: @escaping (Int) -> Void
    ) {
        self.title = title
        self.value = value
        self.range = range
        self.formattedValue = formattedValue
        self.unit = unit
        self.isDimmed = isDimmed
        self.isDisabled = isDisabled
        self.onChange = onChange
    }

    private var isModified: Bool {
        value != range.safeDefault
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(isDimmed ? .secondary : .primary)
                Spacer()
                if isModified && !isDisabled && !isDimmed {
                    Button {
                        onChange(range.safeDefault)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Reset \(title) to default")
                }
                Text(formattedValue ?? "\(value)\(unit)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(isDimmed ? .secondary : (isModified ? .primary : .secondary))
                    .frame(minWidth: 52, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        if !isDisabled {
                            onChange(range.safeDefault)
                        }
                    }
            }

            // Omit `step:` so AppKit NSSlider tracks pixel-smooth at 120Hz; clamp/snap cleanly in setter.
            Slider(
                value: Binding(
                    get: { Double(range.clamp(value)) },
                    set: { onChange(range.clamp(Int($0.rounded()))) }
                ),
                in: Double(range.min)...Double(max(range.min + 1, range.max))
            )
            .controlSize(.small)
            .disabled(isDisabled)
            .opacity(isDimmed ? 0.55 : 1.0)
        }
    }
}

// MARK: - White Balance Card

struct WhiteBalanceControlView: View {
    let isAuto: Bool
    let temperature: Int
    let range: ControlRange
    let tint: Int?
    let tintRange: ControlRange?
    let isDisabled: Bool
    let onToggleAuto: (Bool) -> Void
    let onChangeTemp: (Int) -> Void
    let onChangeTint: (Int) -> Void

    private let kelvinPresets: [(label: String, kelvin: Int)] = [
        ("3200K", 3200),
        ("4300K", 4300),
        ("5600K", 5600),
        ("6500K", 6500),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("White Balance")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Toggle("Auto", isOn: Binding(
                    get: { isAuto },
                    set: { onToggleAuto($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(isDisabled)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Temperature")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(temperature) K")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(isAuto ? .secondary : .primary)
                }

                LinearGradient(
                    colors: [
                        Color(red: 1.0, green: 0.68, blue: 0.36),
                        Color(red: 1.0, green: 0.96, blue: 0.90),
                        Color(red: 0.68, green: 0.84, blue: 1.0),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: 4)
                .clipShape(Capsule())
                .opacity(isAuto ? 0.35 : 0.85)

                Slider(
                    value: Binding(
                        get: { Double(temperature) },
                        set: {
                            let snapped = Int(($0 / 50.0).rounded()) * 50
                            onChangeTemp(snapped)
                        }
                    ),
                    in: Double(range.min)...Double(range.max)
                )
                .controlSize(.small)
                .disabled(isDisabled)
            }

            HStack(spacing: 5) {
                ForEach(kelvinPresets, id: \.kelvin) { preset in
                    let isSelected = !isAuto && abs(temperature - preset.kelvin) <= 75
                    Button(preset.label) {
                        onChangeTemp(preset.kelvin)
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .accentColor : nil)
                    .controlSize(.small)
                    .font(.caption2.monospacedDigit())
                    .frame(maxWidth: .infinity)
                    .disabled(isDisabled)
                }
            }

            if let tint, let tintRange {
                ControlSliderRow(
                    title: "Tint (G ↔ M)",
                    value: tint,
                    range: tintRange,
                    formattedValue: tint > 0 ? "+\(tint)" : "\(tint)",
                    isDisabled: isDisabled,
                    onChange: onChangeTint
                )
                .padding(.top, 2)
            }
        }
    }
}

// MARK: - Live Audio Meter & Input Console (Isolated Observation + Canvas VU)

struct AudioConsoleBar: View {
    let volume: Double
    let isMuted: Bool
    let meter: AudioMeterModel
    let audioDevice: AudioDeviceInfo?
    let isDisabled: Bool
    let onToggleMute: () -> Void
    let onChangeVolume: (Double) -> Void

    var body: some View {
        HStack(spacing: 14) {
            Button(action: onToggleMute) {
                Label(isMuted ? "Muted" : "Mic Live", systemImage: isMuted ? "mic.slash.fill" : "mic.fill")
                    .font(.caption.weight(.semibold))
                    .frame(minWidth: 78)
            }
            .buttonStyle(.borderedProminent)
            .tint(isMuted ? .red : .secondary.opacity(0.28))
            .foregroundStyle(isMuted ? .white : .primary)
            .controlSize(.regular)
            .disabled(isDisabled)
            .help("Toggle USB microphone mute (⌘M)")

            // Dedicated child view observes `meter.level` so 25 Hz VU updates never touch parent views.
            AudioLevelStrip(
                meter: meter,
                isMuted: isMuted,
                deviceLabel: audioDevice.map { "\($0.name) · \(Int($0.sampleRate / 1000)) kHz Mono" } ?? "Mevo USB Audio"
            )

            Divider()
                .frame(height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Gain")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((volume * 100).rounded()))%")
                        .font(.caption2.monospacedDigit().weight(.medium))
                }
                Slider(
                    value: Binding(
                        get: { volume },
                        set: { onChangeVolume($0) }
                    ),
                    in: 0...1
                )
                .controlSize(.small)
                .disabled(isDisabled)
            }
            .frame(width: 130)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct AudioLevelStrip: View {
    let meter: AudioMeterModel
    let isMuted: Bool
    let deviceLabel: String

    private var levelText: String {
        if isMuted { return "MUTED" }
        if meter.level.averageDecibels <= -59.5 { return "-∞ dB" }
        return String(format: "%.1f dB", meter.level.averageDecibels)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(deviceLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(levelText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            CanvasLevelMeter(
                level: isMuted ? 0 : meter.level.normalizedLevel,
                peak: isMuted ? 0 : meter.level.normalizedPeak
            )
            .frame(height: 8)
        }
    }
}

struct CanvasLevelMeter: View {
    let level: Double
    let peak: Double
    private let segments = 28

    var body: some View {
        Canvas { ctx, size in
            let spacing: CGFloat = 2
            let totalSpacing = spacing * CGFloat(segments - 1)
            let segW = max(2, (size.width - totalSpacing) / CGFloat(segments))
            let activeCount = Int((min(max(level, 0), 1) * Double(segments)).rounded())
            let peakIndex = Int((min(max(peak, 0), 1) * Double(segments)).rounded()) - 1

            for index in 0..<segments {
                let x = CGFloat(index) * (segW + spacing)
                let rect = CGRect(x: x, y: 0, width: segW, height: size.height)
                let path = Path(roundedRect: rect, cornerRadius: 1.5)
                let ratio = Double(index) / Double(segments)
                let isLit = index < activeCount || index == peakIndex
                let color: Color = if !isLit {
                    Color.primary.opacity(0.10)
                } else if ratio >= 0.85 {
                    .red
                } else if ratio >= 0.68 {
                    .orange
                } else {
                    .green
                }
                ctx.fill(path, with: .color(color))
            }
        }
    }
}
