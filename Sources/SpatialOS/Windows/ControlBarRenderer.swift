import RealityKit
import SwiftUI

/// SwiftUI artwork for a window's floating ornament: a row of glass-glyph buttons (the capsule itself is the
/// glass shader's bar mode). Slot geometry mirrors `ControlBarLayout`, so ray hits on the ornament map to the
/// same buttons that are drawn here.
struct ControlBarArtwork: View {
    struct Slot: Equatable {
        var control: WindowControl
        var enabled: Bool
        var active: Bool
        /// Text instead of the glyph (e.g. playback speed "×1.5").
        var label: String?
    }

    let slots: [Slot]
    let isLoading: Bool

    static func canvas(count: Int) -> CGSize {
        let ppm = CGFloat(ControlBarLayout.pixelsPerMetre)
        return CGSize(width: CGFloat(ControlBarLayout.width(count: count)) * ppm,
                      height: CGFloat(ControlBarLayout.height) * ppm)
    }

    var body: some View {
        let canvas = Self.canvas(count: slots.count)
        let ppm = CGFloat(ControlBarLayout.pixelsPerMetre)
        let slotWidth = CGFloat(ControlBarLayout.slotWidth) * ppm
        let padding = CGFloat(ControlBarLayout.padding) * ppm
        HStack(spacing: 0) {
            Color.clear.frame(width: padding)
            ForEach(Array(slots.enumerated()), id: \.offset) { _, slot in
                ZStack {
                    if slot.active, slot.control.highlightsWhenActive {
                        Circle().fill(Color.white.opacity(0.30)).frame(width: canvas.height * 0.74,
                                                                         height: canvas.height * 0.74)
                    }
                    if let label = slot.label {
                        Text(label)
                            .font(.system(size: canvas.height * 0.30, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    } else {
                        Image(systemName: slot.active ? slot.control.activeSymbol : slot.control.symbol)
                            .font(.system(size: canvas.height * 0.32, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                    }
                    if slot.control == .address, isLoading {
                        Circle().fill(Color.white.opacity(0.9)).frame(width: 10, height: 10)
                            .offset(x: canvas.height * 0.26, y: -canvas.height * 0.26)
                    }
                }
                .foregroundStyle(slot.control == .close ? Color(red: 1, green: 0.55, blue: 0.55) : .white)
                .opacity(slot.enabled ? 1 : 0.32)
                .frame(width: slotWidth, height: canvas.height)
            }
            Color.clear.frame(width: padding)
        }
        .frame(width: canvas.width, height: canvas.height)
    }
}

/// White ⌟ corner arc drawn at the bottom-right of every window (drag to resize), as in visionOS.
struct CornerHandleArtwork: View {
    static let canvas = CGSize(width: 140, height: 140)

    var body: some View {
        let c = Self.canvas
        Path { path in
            // Quarter-round corner: down the right side, around the corner, along the bottom.
            let inset: CGFloat = 26
            let radius: CGFloat = 46
            path.move(to: CGPoint(x: c.width - inset, y: inset))
            path.addLine(to: CGPoint(x: c.width - inset, y: c.height - inset - radius))
            path.addArc(center: CGPoint(x: c.width - inset - radius, y: c.height - inset - radius), radius: radius,
                        startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
            path.addLine(to: CGPoint(x: inset, y: c.height - inset))
        }
        .stroke(Color.white, style: StrokeStyle(lineWidth: 15, lineCap: .round, lineJoin: .round))
        .shadow(color: .black.opacity(0.35), radius: 4)
        .frame(width: c.width, height: c.height)
    }
}

@MainActor
enum ControlBarRenderer {
    static func render(for window: SpatialWindow) -> TextureResource? {
        let content = window.content
        let slots = window.controls.map { control -> ControlBarArtwork.Slot in
            var enabled = true
            if control == .back { enabled = content.canGoBack }
            if control == .forward { enabled = content.canGoForward }
            let active = control == .cinema ? window.isCinema : content.isActive(control)
            return ControlBarArtwork.Slot(control: control, enabled: enabled, active: active,
                                          label: content.label(for: control))
        }
        let renderer = ImageRenderer(content: ControlBarArtwork(slots: slots, isLoading: content.isLoading))
        renderer.scale = 1
        renderer.isOpaque = false
        guard let image = renderer.cgImage else { return nil }
        return try? TextureResource(image: image, withName: nil, options: .init(semantic: .raw))
    }

    private static var cachedCorner: TextureResource?

    /// The ⌟ handle texture, rendered once and shared by every window in every eye.
    static func cornerTexture() -> TextureResource? {
        if let cachedCorner { return cachedCorner }
        let renderer = ImageRenderer(content: CornerHandleArtwork())
        renderer.scale = 2
        renderer.isOpaque = false
        guard let image = renderer.cgImage,
              let texture = try? TextureResource(image: image, withName: nil, options: .init(semantic: .raw)) else {
            return nil
        }
        cachedCorner = texture
        return texture
    }
}
