import SwiftUI
import UIKit

/// Multi-touch trackpad surface.
///  • 1-finger pan  → pointer movement (relative, with mild acceleration)
///  • 1-finger tap  → left click      • 2-finger tap → right click
///  • 2-finger pan  → scroll          • 3-finger pan → drag (button held)
///  • 2-finger pinch → zoom / resize
struct TrackpadSurface: UIViewRepresentable {
    var onMove: (CGSize) -> Void
    var onTap: (_ fingers: Int) -> Void
    var onScroll: (CGSize) -> Void
    var onDragBegan: () -> Void
    var onDragMoved: (CGSize) -> Void
    var onDragEnded: () -> Void
    var onPinch: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.isMultipleTouchEnabled = true
        let c = context.coordinator

        let move = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handleMove(_:)))
        move.minimumNumberOfTouches = 1
        move.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handleScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        let drag = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handleDrag(_:)))
        drag.minimumNumberOfTouches = 3
        drag.maximumNumberOfTouches = 3
        let tap1 = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleTap1(_:)))
        tap1.numberOfTouchesRequired = 1
        let tap2 = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleTap2(_:)))
        tap2.numberOfTouchesRequired = 2
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.handlePinch(_:)))

        for g in [move, scroll, drag, tap1, tap2, pinch] as [UIGestureRecognizer] {
            g.delegate = c
            view.addGestureRecognizer(g)
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TrackpadSurface
        private var lastPinchScale: CGFloat = 1

        init(_ parent: TrackpadSurface) { self.parent = parent }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // pinch + 2-finger pan may run together; everything else is exclusive.
            (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer) ||
            (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
        }

        @objc func handleMove(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            let speed = hypot(t.x, t.y)
            let gain: CGFloat = 1.0 + min(speed / 18, 1.6)       // mild pointer acceleration
            parent.onMove(CGSize(width: t.x * gain, height: t.y * gain))
        }

        @objc func handleScroll(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            parent.onScroll(CGSize(width: t.x, height: t.y))
        }

        @objc func handleDrag(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began:
                parent.onDragBegan()
                g.setTranslation(.zero, in: g.view)
            case .changed:
                let t = g.translation(in: g.view)
                g.setTranslation(.zero, in: g.view)
                parent.onDragMoved(CGSize(width: t.x, height: t.y))
            case .ended, .cancelled, .failed:
                parent.onDragEnded()
            default: break
            }
        }

        @objc func handleTap1(_ g: UITapGestureRecognizer) { if g.state == .ended { parent.onTap(1) } }
        @objc func handleTap2(_ g: UITapGestureRecognizer) { if g.state == .ended { parent.onTap(2) } }

        @objc func handlePinch(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began: lastPinchScale = 1
            case .changed:
                let delta = g.scale / lastPinchScale
                lastPinchScale = g.scale
                parent.onPinch(delta)
            default: break
            }
        }
    }
}
