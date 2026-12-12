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

/// Tiny "Build: #N · sha" label in the top-left corner so the installed IPA can be matched to its commit.
/// `CFBundleVersion` is the commit count and `SOSGitCommit` the short hash, both injected by the CI build
/// (`.github/workflows/build-ipa.yml`); local builds show the project defaults.
struct BuildBadge: View {
    static let text: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let build = (info["CFBundleVersion"] as? String) ?? "?"
        let commit = (info["SOSGitCommit"] as? String) ?? ""
        let hasCommit = !commit.isEmpty && commit != "dev" && !commit.hasPrefix("$(")
        return hasCommit ? "Build: #\(build) · \(commit)" : "Build: #\(build)"
    }()

    var body: some View {
        VStack {
            HStack {
                Text(Self.text)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.4), in: Capsule())
                Spacer()
            }
            Spacer()
        }
        // Inside the rounded screen corner, left of the Dynamic Island, above the status dot.
        .padding(.top, 24).padding(.leading, 30)
        .ignoresSafeArea()
        .allowsHitTesting(false)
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
