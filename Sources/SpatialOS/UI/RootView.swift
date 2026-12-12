import PhotosUI
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var pickedItem: PhotosPickerItem?

    var body: some View {
        @Bindable var model = model
        // Live web pages are hosted by `WebHostContainer` directly inside the key UIWindow (behind this
        // view hierarchy) and sampled into RealityKit textures by `WebFramePump`.
        ZStack {
            // Edge to edge: no letterbox bars above / below the camera or the stereo view.
            SpatialRenderView(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.all)
                .opacity(model.glassesActive || model.vrActive ? 0.01 : 1)

            if let controller = model.vr.controller, model.vrActive {
                VRStereoHost(controller: controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.all)
            }

            if !model.glassesActive && !model.vrActive {
                HUDView()
                HandCursorOverlay(hands: model.hands)
            }

            if model.qrScanning && !model.vrActive {
                QRScanOverlay()
            }

            if model.cameraAccessDenied || model.ar.cameraDenied {
                CameraAccessCard()
            }

            // Build number + live sensor state (Build | Cam | Hand | VR), top-left, in every mode.
            DiagnosticsStrip()

            TranslationHost(broker: model.assistant.translator)
                .frame(width: 1, height: 1)

            if let target = model.keyboardTarget {
                VStack {
                    Spacer()
                    VirtualKeyboardView(target: target) { model.keyboardTarget = nil }
                        .padding(.bottom, 8)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if model.trackpadTarget != nil {
                TrackpadScreen()
                    .transition(.opacity)
            }

            if let toast = model.toast {
                VStack {
                    Text(toast)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .glassPanel(cornerRadius: 18)
                        .padding(.top, 70)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.all)
        // Nothing opaque behind / over the live camera: the AR view is the base layer. Black only where the
        // phone screen is not the room view (VR headset, USB-C glasses).
        .background(model.vrActive || model.glassesActive ? Color.black : Color.clear)
        .animation(.smooth(duration: 0.25), value: model.keyboardTarget != nil)
        .animation(.smooth(duration: 0.25), value: model.toast)
        .animation(.smooth(duration: 0.25), value: model.trackpadTarget)
        .fullScreenCover(isPresented: $model.showQRScanner) {
            QRScannerSheet()
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsView()
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $model.showWorkspaces) {
            WorkspacesView()
                .presentationDetents([.medium, .large])
        }
        // Gallery (handheld): pick a photo or video; it opens on the giant curved screen.
        .photosPicker(isPresented: $model.showPhotosPicker, selection: $pickedItem,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onChange(of: pickedItem) { _, item in
            guard let item else { return }
            model.openPicked(item)
            pickedItem = nil
        }
    }
}

extension View {
    /// Frosted-glass card used by all HUD chrome.
    func glassPanel(cornerRadius: CGFloat = 22) -> some View {
        self
            .foregroundStyle(.white)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
    }
}

struct QRScannerSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            QRScannerView(
                onCode: { model.finishScanning(code: $0) },
                onFailure: { message in
                    model.finishScanning(code: nil)
                    model.announce(message)
                })
            .ignoresSafeArea()

            VStack {
                HStack {
                    Spacer()
                    Button {
                        model.finishScanning(code: nil)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .frame(width: 44, height: 44)
                            .glassPanel(cornerRadius: 22)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 60)
                Spacer()
                VStack(spacing: 6) {
                    Text("Scan the QR code shown by the SpatialOS PC host")
                        .font(.subheadline.weight(.semibold))
                    Text("Run `spatialos-host` on your computer, then point the camera at the terminal.")
                        .font(.footnote).opacity(0.8)
                }
                .multilineTextAlignment(.center)
                .padding(16)
                .glassPanel()
                .padding(.horizontal, 24).padding(.bottom, 60)
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Hosts the side-by-side stereo renderer (one ARView per eye) full screen.
struct VRStereoHost: UIViewControllerRepresentable {
    let controller: ExternalDisplayController

    func makeUIViewController(context: Context) -> ExternalDisplayController { controller }

    func updateUIViewController(_ uiViewController: ExternalDisplayController, context: Context) {}
}
