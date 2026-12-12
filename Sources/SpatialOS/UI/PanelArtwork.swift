import RealityKit
import SwiftUI

// SwiftUI artwork for the floating VR panels. Hit rectangles (`PanelButton`) are computed from the
// same layout constants so what you dwell on is exactly what is drawn.

struct ControlCenterState: Equatable {
    var time: String
    var batteryPercent: Int
    var charging: Bool
    var environmentTitle: String
    var immersionPercent: Int
    var notifications: [String]
    var listening: Bool
    var cinema: Bool
}

enum ControlCenterLayout {
    static let canvas = CGSize(width: 780, height: 500)
    static let items: [(id: String, symbol: String, label: String)] = [
        ("home", "rectangle.3.group.fill", "Tidy"),
        ("apps", "circle.grid.3x3.fill", "Apps"),
        ("environment", "globe.europe.africa.fill", "World"),
        ("assistant", "mic.fill", "Assistant"),
        ("cinema", "rectangle.curved.inset.filled", "Cinema"),
        ("dimmer", "circle.lefthalf.filled", "Less"),
        ("brighter", "circle.fill", "More")
    ]
    static let columnWidth: CGFloat = 104
    static let left: CGFloat = 26
    static let rowTop: CGFloat = 100
    static let rowHeight: CGFloat = 150

    static func buttons() -> [PanelButton] {
        var result: [PanelButton] = items.enumerated().map { index, item in
            PanelButton(id: item.id, rect: CGRect(x: (left + CGFloat(index) * columnWidth) / canvas.width,
                                                  y: rowTop / canvas.height,
                                                  width: columnWidth / canvas.width,
                                                  height: rowHeight / canvas.height))
        }
        result.append(PanelButton(id: "power", rect: CGRect(x: 700 / canvas.width, y: 4 / canvas.height,
                                                            width: 76 / canvas.width, height: 76 / canvas.height)))
        return result
    }
}

struct ControlCenterArtwork: View {
    let state: ControlCenterState

    var body: some View {
        let c = ControlCenterLayout.canvas
        ZStack(alignment: .topLeading) {
            // Status strip
            HStack(spacing: 14) {
                Text(state.time).font(.system(size: 34, weight: .semibold, design: .rounded))
                Spacer()
                Image(systemName: state.charging ? "battery.100percent.bolt" : "battery.75percent")
                    .font(.system(size: 28))
                Text("\(state.batteryPercent)%").font(.system(size: 26, weight: .medium, design: .rounded))
                Image(systemName: "power")
                    .font(.system(size: 28, weight: .semibold))
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(Color.white.opacity(0.2)))
            }
            .padding(.horizontal, 30).padding(.top, 14)
            .frame(width: c.width, alignment: .leading)

            // Circular glass buttons
            ForEach(Array(ControlCenterLayout.items.enumerated()), id: \.offset) { index, item in
                let active = (item.id == "assistant" && state.listening) || (item.id == "cinema" && state.cinema)
                VStack(spacing: 10) {
                    Image(systemName: item.symbol)
                        .font(.system(size: 34, weight: .semibold))
                        .frame(width: 84, height: 84)
                        .background(Circle().fill(Color.white.opacity(active ? 0.55 : 0.2)))
                        .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 1.5))
                    Text(label(for: item)).font(.system(size: 20, weight: .medium, design: .rounded))
                }
                .frame(width: ControlCenterLayout.columnWidth)
                .position(x: ControlCenterLayout.left + (CGFloat(index) + 0.5) * ControlCenterLayout.columnWidth,
                          y: ControlCenterLayout.rowTop + 70)
            }

            // Notification center
            VStack(alignment: .leading, spacing: 8) {
                Text("Notifications").font(.system(size: 20, weight: .semibold)).opacity(0.7)
                if state.notifications.isEmpty {
                    Text("No new notifications").font(.system(size: 22)).opacity(0.5)
                } else {
                    ForEach(Array(state.notifications.prefix(3).enumerated()), id: \.offset) { _, line in
                        HStack(spacing: 10) {
                            Image(systemName: "bell.fill").font(.system(size: 18))
                            Text(line).font(.system(size: 22, weight: .regular)).lineLimit(1)
                        }
                    }
                }
            }
            .padding(18)
            .frame(width: c.width - 60, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(0.12)))
            .position(x: c.width / 2, y: 390)
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }

    private func label(for item: (id: String, symbol: String, label: String)) -> String {
        switch item.id {
        case "environment": return state.environmentTitle
        case "dimmer", "brighter": return item.id == "dimmer" ? "−" : "\(state.immersionPercent)%"
        default: return item.label
        }
    }
}

struct CalibrationState: Equatable {
    var ipdMillimeters: Int
    var lensStrength: Int      // 0…50
}

enum CalibrationLayout {
    static let canvas = CGSize(width: 900, height: 280)
    static let ipdRange = 55...72

    static func buttons() -> [PanelButton] {
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x / canvas.width, y: y / canvas.height, width: w / canvas.width, height: h / canvas.height)
        }
        return [
            PanelButton(id: "ipd-", rect: rect(10, 60, 130, 90)),
            PanelButton(id: "ipd+", rect: rect(760, 60, 130, 90)),
            PanelButton(id: "lens-", rect: rect(10, 150, 130, 70)),
            PanelButton(id: "lens+", rect: rect(760, 150, 130, 70)),
            PanelButton(id: "done", rect: rect(330, 215, 240, 60))
        ]
    }
}

struct CalibrationArtwork: View {
    let state: CalibrationState

    var body: some View {
        let c = CalibrationLayout.canvas
        let fraction = CGFloat(state.ipdMillimeters - 55) / 17
        ZStack {
            Text("Interpupillary distance  \(state.ipdMillimeters) mm")
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .position(x: c.width / 2, y: 34)
            circle("minus").position(x: 75, y: 105)
            circle("plus").position(x: 825, y: 105)
            Capsule().fill(Color.white.opacity(0.25)).frame(width: 560, height: 10).position(x: c.width / 2, y: 105)
            Capsule().fill(Color.white.opacity(0.9)).frame(width: 560 * fraction, height: 10)
                .position(x: 170 + 280 * fraction, y: 105)
            Circle().fill(.white).frame(width: 34, height: 34).position(x: 170 + 560 * fraction, y: 105)
            Text("Lens correction  \(state.lensStrength)")
                .font(.system(size: 24, weight: .medium, design: .rounded)).opacity(0.85)
                .position(x: c.width / 2, y: 185)
            circle("minus", size: 54).position(x: 75, y: 185)
            circle("plus", size: 54).position(x: 825, y: 185)
            Text("Done")
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .frame(width: 240, height: 52)
                .background(Capsule().fill(Color.white.opacity(0.28)))
                .position(x: c.width / 2, y: 245)
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }

    private func circle(_ symbol: String, size: CGFloat = 70) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .bold))
            .frame(width: size, height: size)
            .background(Circle().fill(Color.white.opacity(0.22)))
            .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 1.5))
    }
}

struct AnswerCardState: Equatable {
    var question: String
    var answer: String
    var cloud: Bool
    var speaking: Bool
    var arabic: Bool
}

enum AnswerCardLayout {
    static let canvas = CGSize(width: 800, height: 500)
    static func buttons() -> [PanelButton] {
        [PanelButton(id: "close", rect: CGRect(x: 720 / canvas.width, y: 0, width: 80 / canvas.width, height: 84 / canvas.height)),
         PanelButton(id: "speak", rect: CGRect(x: 636 / canvas.width, y: 0, width: 84 / canvas.width, height: 84 / canvas.height)),
         PanelButton(id: "type", rect: CGRect(x: 552 / canvas.width, y: 0, width: 84 / canvas.width, height: 84 / canvas.height))]
    }
}

struct AnswerCardArtwork: View {
    let state: AnswerCardState

    var body: some View {
        let c = AnswerCardLayout.canvas
        ZStack(alignment: .topLeading) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").font(.system(size: 28, weight: .semibold))
                Text(state.arabic ? "المساعد البصري" : "Vision Co-Pilot")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                Text(state.cloud ? "☁︎" : "⌁ on-device").font(.system(size: 20)).opacity(0.6)
                Spacer()
                Image(systemName: "keyboard")
                    .font(.system(size: 28))
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(Color.white.opacity(0.2)))
                Image(systemName: state.speaking ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 28))
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(Color.white.opacity(0.2)))
                Image(systemName: "xmark")
                    .font(.system(size: 28, weight: .bold))
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(Color.white.opacity(0.2)))
            }
            .padding(.horizontal, 24).padding(.top, 12)
            .frame(width: c.width)
            .environment(\.layoutDirection, .leftToRight)

            VStack(alignment: .leading, spacing: 14) {
                if !state.question.isEmpty {
                    Text("“\(state.question)”")
                        .font(.system(size: 22, weight: .regular)).opacity(0.65).lineLimit(2)
                }
                Text(state.answer)
                    .font(.system(size: 29, weight: .regular, design: .rounded))
                    .lineLimit(9)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 30)
            .padding(.top, 100).padding(.bottom, 24)
            .frame(width: c.width, height: c.height, alignment: .topLeading)
            .environment(\.layoutDirection, state.arabic ? .rightToLeft : .leftToRight)
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }
}

@MainActor
enum PanelRenderer {
    static func texture<V: View>(_ view: V) -> TextureResource? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.isOpaque = false
        guard let image = renderer.cgImage else { return nil }
        return try? TextureResource(image: image, withName: nil, options: .init(semantic: .raw))
    }
}

// MARK: Look-down mini Dock (VR) — compact glass capsule of SF Symbol glyphs in the 3D scene

enum DockLayout {
    static let canvas = CGSize(width: 1000, height: 160)
    /// Physical size (same aspect as the canvas): a compact capsule, ~6 cm per item.
    static let panelSize = SIMD2<Float>(0.62, 0.0992)
    static let items: [(id: String, symbol: String, label: String, tint: Color)] = {
        func tint(_ s: WebService) -> Color { Color(red: s.tint.x, green: s.tint.y, blue: s.tint.z) }
        let services: [WebService] = [.youtube, .instagram, .tiktok, .x, .chatgpt, .whatsapp]
        var result: [(id: String, symbol: String, label: String, tint: Color)] = services.map { service in
            (id: "open:\(service.rawValue)", symbol: service.symbol, label: service.title, tint: tint(service))
        }
        result.append((id: "apps", symbol: "square.grid.2x2.fill", label: "Apps", tint: Color(red: 0.7, green: 0.6, blue: 1.0)))
        result.append((id: "control", symbol: "switch.2", label: "Control", tint: Color(red: 0.6, green: 0.85, blue: 1.0)))
        result.append((id: "ipd", symbol: "eyeglasses", label: "IPD", tint: Color(red: 1.0, green: 0.75, blue: 0.4)))
        result.append((id: "exit", symbol: "xmark.circle.fill", label: "Exit VR", tint: Color(red: 1.0, green: 0.45, blue: 0.45)))
        return result
    }()

    static func buttons() -> [PanelButton] {
        let w = canvas.width / CGFloat(items.count)
        return items.enumerated().map { index, item in
            PanelButton(id: item.id, rect: CGRect(x: CGFloat(index) * w / canvas.width, y: 0, width: w / canvas.width, height: 1))
        }
    }
}

struct DockArtwork: View {
    /// Button id under the gaze reticle (soft glow).
    var highlight: String?

    var body: some View {
        let c = DockLayout.canvas
        let w = c.width / CGFloat(DockLayout.items.count)
        ZStack {
            ForEach(Array(DockLayout.items.enumerated()), id: \.offset) { index, item in
                let selected = highlight == item.id
                VStack(spacing: 6) {
                    Image(systemName: item.symbol)
                        .font(.system(size: 34, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 74, height: 74)
                        .background(Circle().fill(LinearGradient(
                            colors: [item.tint.opacity(selected ? 0.55 : 0.28), Color.white.opacity(selected ? 0.18 : 0.06)],
                            startPoint: .topLeading, endPoint: .bottomTrailing)))
                        .overlay(Circle().stroke(Color.white.opacity(selected ? 0.9 : 0.35), lineWidth: selected ? 2.5 : 1))
                        .shadow(color: selected ? item.tint.opacity(0.9) : .clear, radius: selected ? 14 : 0)
                        .scaleEffect(selected ? 1.1 : 1)
                    Text(item.label)
                        .font(.system(size: 17, weight: .medium, design: .rounded))
                        .lineLimit(1)
                        .opacity(selected ? 1 : 0.8)
                }
                .frame(width: w)
                .position(x: (CGFloat(index) + 0.5) * w, y: c.height / 2)
            }
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }
}

// MARK: Palm-flip quick capsule (visionOS) — time, battery, immersion, VR mode

struct QuickCapsuleState: Equatable {
    var time: String
    var batteryPercent: Int
    var charging: Bool
    var immersionPercent: Int
    var vrActive: Bool
}

enum QuickCapsuleLayout {
    static let canvas = CGSize(width: 1240, height: 180)
    /// Physical size (same aspect as the canvas).
    static let panelSize = SIMD2<Float>(0.62, 0.09)

    static let immersionMinus = CGRect(x: 452, y: 30, width: 120, height: 120)
    static let immersionPlus = CGRect(x: 700, y: 30, width: 120, height: 120)
    static let vr = CGRect(x: 846, y: 30, width: 170, height: 120)
    static let home = CGRect(x: 1026, y: 30, width: 96, height: 120)
    static let close = CGRect(x: 1128, y: 30, width: 96, height: 120)

    static func buttons() -> [PanelButton] {
        func normalized(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX / canvas.width, y: r.minY / canvas.height, width: r.width / canvas.width, height: r.height / canvas.height)
        }
        return [
            PanelButton(id: "quick-imm-", rect: normalized(immersionMinus)),
            PanelButton(id: "quick-imm+", rect: normalized(immersionPlus)),
            PanelButton(id: "quick-vr", rect: normalized(vr)),
            PanelButton(id: "quick-home", rect: normalized(home)),
            PanelButton(id: "quick-close", rect: normalized(close))
        ]
    }
}

struct QuickCapsuleArtwork: View {
    let state: QuickCapsuleState
    let highlight: String?

    var body: some View {
        let c = QuickCapsuleLayout.canvas
        let mid = c.height / 2
        ZStack {
            Text(state.time)
                .font(.system(size: 58, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .position(x: 140, y: mid)
            HStack(spacing: 8) {
                Image(systemName: state.charging ? "battery.100percent.bolt" : batterySymbol)
                    .font(.system(size: 34, weight: .medium))
                Text("\(state.batteryPercent)%").font(.system(size: 34, weight: .medium, design: .rounded)).monospacedDigit()
            }
            .position(x: 340, y: mid)
            round("minus", id: "quick-imm-", rect: QuickCapsuleLayout.immersionMinus)
            VStack(spacing: 0) {
                Text("\(state.immersionPercent)%").font(.system(size: 38, weight: .bold, design: .rounded)).monospacedDigit()
                Text("الانغماس").font(.system(size: 20, weight: .medium, design: .rounded)).opacity(0.75)
            }
            .position(x: (QuickCapsuleLayout.immersionMinus.maxX + QuickCapsuleLayout.immersionPlus.minX) / 2, y: mid)
            round("plus", id: "quick-imm+", rect: QuickCapsuleLayout.immersionPlus)
            HStack(spacing: 8) {
                Image(systemName: "visionpro").font(.system(size: 34, weight: .semibold))
                Text(state.vrActive ? "خروج" : "VR").font(.system(size: 30, weight: .semibold, design: .rounded))
            }
            .frame(width: QuickCapsuleLayout.vr.width, height: 96)
            .background(Capsule().fill(Color.white.opacity(state.vrActive ? 0.42 : (highlight == "quick-vr" ? 0.30 : 0.16))))
            .position(x: QuickCapsuleLayout.vr.midX, y: mid)
            round("square.grid.2x2.fill", id: "quick-home", rect: QuickCapsuleLayout.home)
            round("xmark", id: "quick-close", rect: QuickCapsuleLayout.close)
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }

    private var batterySymbol: String {
        switch state.batteryPercent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private func round(_ symbol: String, id: String, rect: CGRect) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 34, weight: .bold))
            .frame(width: 88, height: 88)
            .background(Circle().fill(Color.white.opacity(highlight == id ? 0.34 : 0.16)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2))
            .position(x: rect.midX, y: rect.midY)
    }
}
