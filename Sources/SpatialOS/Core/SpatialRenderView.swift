import RealityKit
import SwiftUI
import UIKit

/// The AR camera + RealityKit scene (LiDAR mesh occlusion, grounding shadows, environment reflections).
///
/// Touch model (120 Hz, raycast every touch event):
///  • one finger on a window's glass → direct touch into the page (tap = click, swipe = scroll / pan);
///  • one finger on the white grab pill → move the window (spring-damped);
///  • one finger on a corner → resize;
///  • two-finger pinch anywhere over a window → scale that window;
///  • double-tap the grab pill → curved cinema screen.
struct SpatialRenderView: UIViewRepresentable {
    let model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> ARView {
        // `.nonAR` where ARKit world tracking does not exist (Simulator); `AppModel.attach` sets the mode.
        let arView = ARView(frame: .zero, cameraMode: AppModel.worldTrackingAvailable ? .ar : .nonAR,
                            automaticallyConfigureSession: false)
        // The camera feed is the base layer (`environment.background = .cameraFeed()` in `AppModel.attach`);
        // no opaque colour of its own under it.
        arView.backgroundColor = .clear
        arView.isMultipleTouchEnabled = true
        model.attach(arView: arView)

        let c = context.coordinator
        let press = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.handlePress(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.numberOfTouchesRequired = 1
        press.delaysTouchesBegan = false
        press.cancelsTouchesInView = false

        let doubleTap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delaysTouchesEnded = false
        doubleTap.cancelsTouchesInView = false

        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.handlePinch(_:)))

        for g in [press, doubleTap, pinch] as [UIGestureRecognizer] {
            g.delegate = c
            arView.addGestureRecognizer(g)
        }
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: AppModel
        private var touchActive = false

        init(model: AppModel) { self.model = model }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handlePress(_ g: UILongPressGestureRecognizer) {
            let p = g.location(in: g.view)
            switch g.state {
            case .began:
                touchActive = true
                model.pointerBegan(screenPoint: p)
            case .changed:
                if touchActive { model.pointerMoved(screenPoint: p) }
            case .ended:
                if touchActive { model.pointerEnded(screenPoint: p, cancelled: false) }
                touchActive = false
            case .cancelled, .failed:
                if touchActive { model.pointerEnded(screenPoint: p, cancelled: true) }
                touchActive = false
            default:
                break
            }
        }

        @objc func handleDoubleTap(_ g: UITapGestureRecognizer) {
            guard g.state == .ended else { return }
            model.touchDoubleTap(screenPoint: g.location(in: g.view))
        }

        /// Two-finger pinch scales the window under the fingers (spring-smoothed by the window manager).
        @objc func handlePinch(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began:
                if touchActive {
                    model.pointerEnded(screenPoint: g.location(in: g.view), cancelled: true)
                    touchActive = false
                }
                model.pinchBegan(screenPoint: g.location(in: g.view))
                g.scale = 1
            case .changed:
                model.touchPinch(delta: g.scale)
                g.scale = 1
            case .ended, .cancelled, .failed:
                model.pinchEnded()
            default:
                break
            }
        }
    }
}
