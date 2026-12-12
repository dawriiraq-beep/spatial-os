import RealityKit
import SwiftUI
import UIKit

/// The AR camera + RealityKit scene (LiDAR mesh occlusion, grounding shadows, environment reflections).
struct SpatialRenderView: UIViewRepresentable {
    let model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        arView.backgroundColor = .black
        model.attach(arView: arView)

        let c = context.coordinator
        let press = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.handlePress(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.numberOfTouchesRequired = 1

        let doubleTap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2

        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.handlePinch(_:)))

        let push = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handlePush(_:)))
        push.minimumNumberOfTouches = 2
        push.maximumNumberOfTouches = 2

        for g in [press, doubleTap, pinch, push] as [UIGestureRecognizer] {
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

        @objc func handlePinch(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began:
                if touchActive {
                    model.pointerEnded(screenPoint: g.location(in: g.view), cancelled: true)
                    touchActive = false
                }
            case .changed:
                model.touchPinch(delta: g.scale)
                g.scale = 1
            default:
                break
            }
        }

        /// Two-finger vertical drag pushes the focused window away (up) or pulls it closer (down).
        @objc func handlePush(_ g: UIPanGestureRecognizer) {
            guard g.state == .changed else { return }
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            model.touchPush(delta: t.y)
        }
    }
}
