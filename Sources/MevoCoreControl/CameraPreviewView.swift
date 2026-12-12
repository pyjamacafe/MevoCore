import AppKit
import AVFoundation
import MevoCoreKit
import SwiftUI

struct CameraPreviewView: NSViewRepresentable, Equatable {
    let session: AVCaptureSession

    static func == (lhs: CameraPreviewView, rhs: CameraPreviewView) -> Bool {
        lhs.session === rhs.session
    }

    func makeNSView(context: Context) -> PreviewHostNSView {
        let view = PreviewHostNSView()
        view.previewLayer.session = session
        return view
    }

    func updateNSView(_ nsView: PreviewHostNSView, context: Context) {
        if nsView.previewLayer.session !== session {
            nsView.previewLayer.session = session
        }
    }
}

final class PreviewHostNSView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        previewLayer.videoGravity = .resizeAspect
        previewLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()
    }
}

/// Computes the exact 16:9 aspect-fit video rect inside a container so click-to-focus
/// coordinates and ROI overlays align 1:1 with the camera sensor frame.
func aspectFitVideoRect(in container: CGSize, videoAspect: CGFloat = 16.0 / 9.0) -> CGRect {
    guard container.width > 0, container.height > 0 else { return .zero }
    let containerAspect = container.width / container.height
    if containerAspect > videoAspect {
        let height = container.height
        let width = height * videoAspect
        return CGRect(x: (container.width - width) / 2.0, y: 0, width: width, height: height)
    } else {
        let width = container.width
        let height = width / videoAspect
        return CGRect(x: 0, y: (container.height - height) / 2.0, width: width, height: height)
    }
}

struct ViewfinderGridOverlay: View {
    let mode: GridOverlayMode
    let videoAspect: CGFloat

    var body: some View {
        GeometryReader { geo in
            let rect = aspectFitVideoRect(in: geo.size, videoAspect: videoAspect)
            switch mode {
            case .none:
                EmptyView()
            case .thirds:
                Path { path in
                    for fraction in [1.0 / 3.0, 2.0 / 3.0] {
                        let x = rect.minX + rect.width * fraction
                        let y = rect.minY + rect.height * fraction
                        path.move(to: CGPoint(x: x, y: rect.minY))
                        path.addLine(to: CGPoint(x: x, y: rect.maxY))
                        path.move(to: CGPoint(x: rect.minX, y: y))
                        path.addLine(to: CGPoint(x: rect.maxX, y: y))
                    }
                }
                .stroke(.white.opacity(0.28), lineWidth: 0.75)
            case .crosshair:
                ZStack {
                    Path { path in
                        let cx = rect.midX
                        let cy = rect.midY
                        let arm: CGFloat = 18
                        path.move(to: CGPoint(x: cx - arm, y: cy))
                        path.addLine(to: CGPoint(x: cx + arm, y: cy))
                        path.move(to: CGPoint(x: cx, y: cy - arm))
                        path.addLine(to: CGPoint(x: cx, y: cy + arm))
                    }
                    .stroke(.white.opacity(0.55), lineWidth: 1)

                    Circle()
                        .stroke(.white.opacity(0.35), lineWidth: 1)
                        .frame(width: 48, height: 48)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Interactive click-to-focus layer + cinema corner-bracket ROI reticle synced to hardware `XU 11` / `CT 0x14`.
struct FocusROIOverlayView: View {
    let roi: FocusRegionOfInterest?
    let isAutoFocus: Bool
    let showReticle: Bool
    let pulseID: Int
    let videoAspect: CGFloat
    let onTapFocus: (Double, Double) -> Void

    @State private var pulseScale: CGFloat = 1.0

    var body: some View {
        GeometryReader { geo in
            let videoRect = aspectFitVideoRect(in: geo.size, videoAspect: videoAspect)

            ZStack {
                // Transparent click target over the exact video rect
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard videoRect.contains(location) else { return }
                        let nx = (location.x - videoRect.minX) / videoRect.width
                        let ny = (location.y - videoRect.minY) / videoRect.height
                        onTapFocus(Double(nx), Double(ny))
                    }

                if showReticle, let roi {
                    let norm = roi.normalizedRect
                    let boxW = videoRect.width * norm.width
                    let boxH = videoRect.height * norm.height
                    let centerX = videoRect.minX + (norm.x + norm.width / 2.0) * videoRect.width
                    let centerY = videoRect.minY + (norm.y + norm.height / 2.0) * videoRect.height
                    let color: Color = isAutoFocus ? Color.yellow : Color.cyan

                    CornerBracketBox(color: color)
                        .frame(width: boxW, height: boxH)
                        .scaleEffect(pulseScale)
                        .position(x: centerX, y: centerY)
                        .allowsHitTesting(false)
                        .animation(.spring(duration: 0.25, bounce: 0), value: roi)
                }
            }
        }
        .onChange(of: pulseID) { _, _ in
            pulseScale = 1.16
            withAnimation(.spring(duration: 0.3, bounce: 0.2)) {
                pulseScale = 1.0
            }
        }
    }
}

private struct CornerBracketBox: View {
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let arm = min(w, h) * 0.22

            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(color.opacity(0.05))

                Path { path in
                    // Top-left
                    path.move(to: CGPoint(x: 0, y: arm))
                    path.addLine(to: CGPoint(x: 0, y: 0))
                    path.addLine(to: CGPoint(x: arm, y: 0))
                    // Top-right
                    path.move(to: CGPoint(x: w - arm, y: 0))
                    path.addLine(to: CGPoint(x: w, y: 0))
                    path.addLine(to: CGPoint(x: w, y: arm))
                    // Bottom-right
                    path.move(to: CGPoint(x: w, y: h - arm))
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.addLine(to: CGPoint(x: w - arm, y: h))
                    // Bottom-left
                    path.move(to: CGPoint(x: arm, y: h))
                    path.addLine(to: CGPoint(x: 0, y: h))
                    path.addLine(to: CGPoint(x: 0, y: h - arm))
                }
                .stroke(color.opacity(0.92), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                // Subtle center dot
                Circle()
                    .fill(color.opacity(0.85))
                    .frame(width: 4, height: 4)
            }
        }
    }
}
