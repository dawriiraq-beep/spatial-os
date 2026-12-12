import RealityKit
import SwiftUI

/// SwiftUI artwork for the floating glass control bar. Slot geometry mirrors `ControlBarLayout`
/// so ray hits on the bar map to the same buttons that are drawn here.
struct ControlBarArtwork: View {
    let title: String
    let controls: [WindowControl]
    let enabled: Set<WindowControl>
    let isLoading: Bool
    let isCinema: Bool

    static let canvas = CGSize(width: 900, height: 90)

    var body: some View {
        let w = Self.canvas.width
        let slotsWidth = CGFloat(ControlBarLayout.slotsEnd - ControlBarLayout.slotsStart) * w
        let slotWidth = slotsWidth / CGFloat(max(controls.count, 1))
        HStack(spacing: 0) {
            Color.clear.frame(width: 0.02 * w)
            HStack(spacing: 8) {
                if isLoading {
                    Circle().fill(Color.white.opacity(0.9)).frame(width: 12, height: 12)
                }
                Text(title)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 0.25 * w, alignment: .leading)
            Color.clear.frame(width: 0.02 * w)
            HStack(spacing: 0) {
                ForEach(controls, id: \.self) { control in
                    let on = enabled.contains(control)
                    let active = control == .cinema && isCinema
                    ZStack {
                        if active {
                            Circle().fill(Color.white.opacity(0.28)).frame(width: 58, height: 58)
                        }
                        Image(systemName: control.symbol)
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(control == .close ? Color(red: 1, green: 0.45, blue: 0.45) : .white)
                            .opacity(on ? 1 : 0.32)
                    }
                    .frame(width: slotWidth, height: Self.canvas.height)
                }
            }
            .frame(width: slotsWidth)
            Spacer(minLength: 0)
        }
        .frame(width: w, height: Self.canvas.height)
    }
}

@MainActor
enum ControlBarRenderer {
    static func render(for window: SpatialWindow) -> TextureResource? {
        let content = window.content
        var enabled = Set(window.controls)
        if !content.canGoBack { enabled.remove(.back) }
        if !content.canGoForward { enabled.remove(.forward) }
        let artwork = ControlBarArtwork(title: window.title, controls: window.controls, enabled: enabled,
                                        isLoading: content.isLoading, isCinema: window.isCinema)
        let renderer = ImageRenderer(content: artwork)
        renderer.scale = 2
        renderer.isOpaque = false
        guard let image = renderer.cgImage else { return nil }
        return try? TextureResource(image: image, withName: nil, options: .init(semantic: .raw))
    }
}
