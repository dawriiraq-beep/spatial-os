import SwiftUI
import UIKit

/// 2D air-hand cursor drawn over the camera: a ring that follows the thumb–index midpoint (screen points, the
/// same space as the ARView, which fills the screen) and turns into a filled green ring while pinching, so
/// hand tracking is visibly working the moment a hand enters the back camera's view.
struct HandCursorOverlay: View {
    let hands: HandGestureTracker

    var body: some View {
        ZStack {
            if hands.handVisible, let point = hands.cursor {
                let pinching = hands.isPinching || hands.isTwoHand
                let tint: Color = pinching ? .green : .white
                let diameter: CGFloat = pinching ? 30 : 42
                Circle()
                    .fill(tint.opacity(pinching ? 0.35 : 0.08))
                    .overlay(Circle().stroke(tint, lineWidth: pinching ? 4 : 3))
                    .overlay(Circle().fill(tint).frame(width: 6, height: 6))
                    .frame(width: diameter, height: diameter)
                    .shadow(color: pinching ? Color.green.opacity(0.8) : Color.black.opacity(0.55), radius: 6)
                    .position(point)
                    // Vision updates at 15 Hz: glide between samples instead of jumping.
                    .animation(.linear(duration: 1.0 / 15.0), value: point)
                    .animation(.spring(duration: 0.15), value: pinching)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Live diagnostics strip in the top-left corner, in every mode (handheld, VR headset, glasses):
///     Build: #N · sha
///     Cam: live | Hand: seen | VR: off
/// `CFBundleVersion` is the commit count and `SOSGitCommit` the short hash, both injected by the CI build
/// (`.github/workflows/build-ipa.yml`), so the installed IPA can be matched to its commit; the second line is
/// the camera (live / hand 15fps / off / denied / none), hand tracking and VR state, sampled twice a second.
struct DiagnosticsStrip: View {
    @Environment(AppModel.self) private var model

    static let buildText: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let build = (info["CFBundleVersion"] as? String) ?? "?"
        let commit = (info["SOSGitCommit"] as? String) ?? ""
        let hasCommit = !commit.isEmpty && commit != "dev" && !commit.hasPrefix("$(")
        return hasCommit ? "Build: #\(build) · \(commit)" : "Build: #\(build)"
    }()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            VStack {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.buildText)
                        Text(model.diagnosticsText)
                    }
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            // Handheld portrait: just below the Dynamic Island band, above the status dot. Landscape VR: inside
            // the left eye's top-left corner.
            .padding(.top, model.vrActive ? 10 : 52)
            .padding(.leading, model.vrActive ? 64 : 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.all)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shown instead of a silent black screen when camera access is denied or restricted.
struct CameraAccessCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill")
                .font(.system(size: 30, weight: .semibold))
            Text("Camera access is off")
                .font(.headline)
            Text("SpatialOS shows your room through the camera. Allow Camera for SpatialOS in Settings, then come back.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .opacity(0.85)
            Button {
                model.openCameraSettings()
            } label: {
                Text("Open Settings")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(.white.opacity(0.2), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(22)
        .glassPanel()
        .padding(.horizontal, 32)
    }
}

/// PC pairing: corner brackets over the live camera while Vision looks for the QR code, with a hint and Cancel.
struct QRScanOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            ZStack {
                ForEach(0..<4, id: \.self) { corner in
                    QRCornerBracket()
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                        .frame(width: 54, height: 54)
                        .rotationEffect(.degrees(Double(corner) * 90))
                        .offset(x: corner == 0 || corner == 3 ? -98 : 98, y: corner < 2 ? -98 : 98)
                }
            }
            .frame(width: 250, height: 250)
            .shadow(color: .black.opacity(0.5), radius: 6)
            Spacer()
            VStack(spacing: 6) {
                Text("وجّه الكاميرا نحو رمز QR على شاشة الكمبيوتر")
                    .font(.subheadline.weight(.semibold))
                Text("Run spatialos-host on your PC")
                    .font(.footnote).opacity(0.8)
            }
            .multilineTextAlignment(.center)
            .padding(16)
            .glassPanel()
            Button {
                model.cancelQRScan()
            } label: {
                Text("إلغاء")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 26).padding(.vertical, 10)
                    .glassPanel(cornerRadius: 20)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 110)
        }
        .padding(.horizontal, 24)
    }
}

/// Top-left corner bracket (rotated for the other three corners).
struct QRCornerBracket: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 14))
        path.addQuadCurve(to: CGPoint(x: rect.minX + 14, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}
