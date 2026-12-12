import SwiftUI

/// Full-black OLED trackpad: every pixel is off (zero power) except a few dim controls, so the phone
/// can sit in a pocket or hand while the glasses show the spatial scene.
struct TrackpadScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TrackpadSurface(
                onMove: { model.trackpadMove($0) },
                onTap: { model.trackpadTap(fingers: $0) },
                onScroll: { model.trackpadScroll($0) },
                onDragBegan: { model.trackpadDragBegan() },
                onDragMoved: { model.trackpadDragMoved($0) },
                onDragEnded: { model.trackpadDragEnded() },
                onPinch: { model.trackpadPinch($0) })
            .ignoresSafeArea()

            VStack {
                HStack(spacing: 18) {
                    control("keyboard") { model.presentKeyboard(for: model.windows.focusedWindow) }
                    if model.glassesActive {
                        control("arrow.left.circle") { model.turnGlassesView(byDegrees: 15) }
                        control("scope") { model.recenterGlasses() }
                        control("arrow.right.circle") { model.turnGlassesView(byDegrees: -15) }
                    }
                    Spacer()
                    if model.trackpadTarget == .pc && model.glassesActive {
                        control("rectangle.on.rectangle") { model.trackpadTarget = .spatial }
                    } else if model.trackpadTarget == .spatial && model.mirror.isActive {
                        control("display") { model.trackpadTarget = .pc }
                    }
                    if !model.glassesActive {
                        control("xmark.circle") { model.exitTrackpad() }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 56)
                Spacer()
                VStack(spacing: 4) {
                    Text(model.glassesActive ? model.glasses.displayName : "PC trackpad")
                    Text(hint).font(.system(size: 10))
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.22))
                .padding(.bottom, 40)
                .allowsHitTesting(false)
            }
        }
    }

    private var hint: String {
        switch model.trackpadTarget {
        case .pc: return "drag: move · tap: click · 2-finger tap: right click · 2-finger drag: scroll · 3-finger drag: drag"
        case .spatial: return "drag: pointer · tap: select · 2-finger tap: cinema · 3-finger drag: move window · pinch: resize"
        case nil: return ""
        }
    }

    private func control(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.white.opacity(0.38))
                .frame(width: 44, height: 44)
        }
    }
}
