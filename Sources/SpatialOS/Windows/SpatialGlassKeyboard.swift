import SwiftUI

// 3D glass keyboard. It is a flat `SpatialPanel` drawn into every scene binding (so both eyes of the
// stereoscopic renderer see it), hidden by default and attached under the active window: level (no roll),
// tilted 15° toward the user. Keys are hit-tested with the same ray as everything else: touch, air pinch or
// gaze dwell (0.7 s). A clear ✕ in the header closes it.

enum KeyboardLayoutKind: String, Equatable, Sendable {
    case english, arabic, symbols
}

struct KeyDef: Equatable {
    enum Style { case normal, action, accent }
    let id: String
    let label: String
    let weight: CGFloat
    var style: Style = .normal
}

struct KeyboardArtworkState: Equatable {
    var kind: KeyboardLayoutKind
    var shift: Bool
    var highlight: String?
    var title: String
    var draft: String
    var returnLabel: String
    var listening: Bool
}

enum GlassKeyboardLayout {
    static let canvas = CGSize(width: 1100, height: 440)
    /// Physical size (same 2.5 : 1 aspect as the canvas) — fits under a typical window.
    static let panelSize = SIMD2<Float>(0.82, 0.328)
    /// Tilt toward the user (degrees) when docked under a window.
    static let tiltDegrees: Float = 15
    static let headerHeight: CGFloat = 70
    /// Header close button (canvas points).
    static let closeRect = CGRect(x: 1022, y: 8, width: 66, height: 56)
    private static let rowTop: CGFloat = 80
    private static let rowHeight: CGFloat = 86
    private static let rowGap: CGFloat = 4
    private static let sideMargin: CGFloat = 14

    private static func letters(_ chars: [String]) -> [KeyDef] {
        chars.map { KeyDef(id: "k:\($0)", label: $0, weight: 1) }
    }

    static func rows(kind: KeyboardLayoutKind, shift: Bool, returnLabel: String) -> [[KeyDef]] {
        let back = KeyDef(id: "act:back", label: "⌫", weight: 1.6, style: .action)
        let ret = KeyDef(id: "act:return", label: returnLabel, weight: 1.9, style: .accent)
        let langLabel = kind == .arabic ? "EN" : "عربي"
        let bottom: [KeyDef] = [
            KeyDef(id: "act:sym", label: kind == .symbols ? "ABC" : "123", weight: 1.3, style: .action),
            KeyDef(id: "act:lang", label: langLabel, weight: 1.3, style: .action),
            KeyDef(id: "act:mic", label: "🎤", weight: 1.2, style: .action),
            KeyDef(id: "act:space", label: kind == .arabic ? "مسافة" : "space", weight: 5.7),
            KeyDef(id: "k:.", label: ".", weight: 1),
            KeyDef(id: "k:,", label: kind == .arabic ? "،" : ",", weight: 1)
        ]
        switch kind {
        case .english:
            let transform: (String) -> String = { shift ? $0.uppercased() : $0 }
            func row(_ s: String) -> [KeyDef] {
                s.map { String($0) }.map { KeyDef(id: "k:\($0)", label: transform($0), weight: 1) }
            }
            let shiftKey = KeyDef(id: "act:shift", label: shift ? "⇧" : "⇪", weight: 1.5, style: shift ? .accent : .action)
            let question = KeyDef(id: "k:?", label: "?", weight: 1)
            let bang = KeyDef(id: "k:!", label: "!", weight: 1)
            var row1: [KeyDef] = row("qwertyuiop")
            row1.append(back)
            var row2: [KeyDef] = row("asdfghjkl")
            row2.append(ret)
            var row3: [KeyDef] = [shiftKey]
            row3.append(contentsOf: row("zxcvbnm"))
            row3.append(contentsOf: [question, bang])
            return [row1, row2, row3, bottom]
        case .arabic:
            return [letters(["ض", "ص", "ث", "ق", "ف", "غ", "ع", "ه", "خ", "ح", "ج", "د"]) + [back],
                    letters(["ش", "س", "ي", "ب", "ل", "ا", "ت", "ن", "م", "ك", "ط"]) + [ret],
                    letters(["ئ", "ء", "ؤ", "ر", "لا", "ى", "ة", "و", "ز", "ظ", "ذ", "؟"]),
                    bottom]
        case .symbols:
            return [letters(Array("1234567890").map(String.init)) + [back],
                    letters(["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""]) + [ret],
                    letters([".", ",", "?", "!", "'", "%", "+", "=", "*", "#", "_", "~"]),
                    bottom]
        }
    }

    /// Key rectangles in canvas points.
    static func rects(for rows: [[KeyDef]]) -> [(key: KeyDef, rect: CGRect)] {
        var result: [(key: KeyDef, rect: CGRect)] = []
        for (rowIndex, row) in rows.enumerated() {
            let y = rowTop + CGFloat(rowIndex) * (rowHeight + rowGap)
            let totalWeight = row.reduce(CGFloat(0)) { $0 + $1.weight }
            let width = canvas.width - sideMargin * 2
            var x = sideMargin
            for key in row {
                let w = width * key.weight / totalWeight
                result.append((key: key, rect: CGRect(x: x + 3, y: y, width: w - 6, height: rowHeight)))
                x += w
            }
        }
        return result
    }

    static func buttons(kind: KeyboardLayoutKind, shift: Bool, returnLabel: String) -> [PanelButton] {
        var result = rects(for: rows(kind: kind, shift: shift, returnLabel: returnLabel)).map {
            PanelButton(id: $0.key.id, rect: normalized($0.rect))
        }
        result.append(PanelButton(id: "act:close", rect: normalized(closeRect)))
        return result
    }

    private static func normalized(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX / canvas.width, y: r.minY / canvas.height,
               width: r.width / canvas.width, height: r.height / canvas.height)
    }
}

struct GlassKeyboardArtwork: View {
    let state: KeyboardArtworkState

    var body: some View {
        let c = GlassKeyboardLayout.canvas
        let layout = GlassKeyboardLayout.rects(
            for: GlassKeyboardLayout.rows(kind: state.kind, shift: state.shift, returnLabel: state.returnLabel))
        ZStack(alignment: .topLeading) {
            // Header: target + what has been typed.
            HStack(spacing: 14) {
                Image(systemName: state.listening ? "waveform.circle.fill" : "keyboard")
                    .font(.system(size: 30, weight: .semibold))
                Text(state.title)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .frame(maxWidth: 260, alignment: .leading)
                Text(state.draft.isEmpty ? " " : state.draft)
                    .font(.system(size: 32, weight: .regular, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.14)))
                    .environment(\.layoutDirection, state.kind == .arabic ? .rightToLeft : .leftToRight)
            }
            .padding(.leading, 20).padding(.top, 10)
            .frame(width: GlassKeyboardLayout.closeRect.minX - 12, height: GlassKeyboardLayout.headerHeight, alignment: .leading)

            // Close (✕) — always visible in the header.
            let close = GlassKeyboardLayout.closeRect
            let closeHovered = state.highlight == "act:close"
            Image(systemName: "xmark")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: close.height, height: close.height)
                .background(Circle().fill(Color.white.opacity(closeHovered ? 0.6 : 0.24)))
                .overlay(Circle().stroke(Color.white.opacity(closeHovered ? 0.95 : 0.5), lineWidth: closeHovered ? 3 : 1.2))
                .scaleEffect(closeHovered ? 1.08 : 1)
                .position(x: close.midX, y: close.midY)

            ForEach(Array(layout.enumerated()), id: \.offset) { _, item in
                let hovered = state.highlight == item.key.id
                Text(item.key.label)
                    .font(.system(size: item.key.style == .normal ? 38 : 28, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: item.rect.width, height: item.rect.height)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(fill(item.key.style, hovered)))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(hovered ? 0.95 : 0.3), lineWidth: hovered ? 3 : 1.2))
                    .scaleEffect(hovered ? 1.05 : 1)
                    .position(x: item.rect.midX, y: item.rect.midY)
            }
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }

    private func fill(_ style: KeyDef.Style, _ hovered: Bool) -> Color {
        if hovered { return Color.white.opacity(0.62) }
        switch style {
        case .normal: return Color.white.opacity(0.16)
        case .action: return Color.white.opacity(0.28)
        case .accent: return Color.cyan.opacity(0.45)
        }
    }
}
