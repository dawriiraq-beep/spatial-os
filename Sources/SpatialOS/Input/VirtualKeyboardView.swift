import SwiftUI

/// Where virtual keyboard input is delivered.
@MainActor
struct KeyboardTarget {
    var title: String
    var sendText: (String) -> Void
    /// key name (see PC host key table) + active modifiers ("ctrl", "alt", "shift", "meta").
    var sendKey: (String, [String]) -> Void
}

/// Glass full QWERTY keyboard with modifier latches, arrows and function keys.
struct VirtualKeyboardView: View {
    let target: KeyboardTarget
    var onClose: () -> Void

    @State private var shift = false
    @State private var ctrl = false
    @State private var alt = false
    @State private var meta = false
    @State private var showFunctionRow = false

    private let rowNumbers = Array("1234567890-=")
    private let rowTop = Array("qwertyuiop[]\\")
    private let rowMid = Array("asdfghjkl;'")
    private let rowBottom = Array("zxcvbnm,./")

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Label(target.title, systemImage: "keyboard").font(.footnote.weight(.semibold))
                Spacer()
                Button { showFunctionRow.toggle() } label: { Text("Fn").font(.footnote.weight(.bold)) }
                Button(action: onClose) { Image(systemName: "chevron.down.circle.fill").font(.title3) }
            }
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 10)

            if showFunctionRow {
                WeightedRow {
                    ForEach(1...12, id: \.self) { n in special("F\(n)", code: "f\(n)") }
                }
            }
            WeightedRow {
                special("esc", code: "escape")
                ForEach(rowNumbers, id: \.self) { character($0) }
                special("⌫", code: "backspace", weight: 1.6)
            }
            WeightedRow {
                special("tab", code: "tab", weight: 1.4)
                ForEach(rowTop, id: \.self) { character($0) }
            }
            WeightedRow {
                latch("⇪", isOn: $shift, weight: 1.5)
                ForEach(rowMid, id: \.self) { character($0) }
                special("return", code: "enter", weight: 1.8)
            }
            WeightedRow {
                latch("ctrl", isOn: $ctrl)
                latch("alt", isOn: $alt)
                latch("⌘", isOn: $meta)
                ForEach(rowBottom, id: \.self) { character($0) }
                special("↑", code: "up")
            }
            WeightedRow {
                special("home", code: "home")
                special("space", code: "space", weight: 5)
                special("end", code: "end")
                special("←", code: "left")
                special("↓", code: "down")
                special("→", code: "right")
            }
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.25), lineWidth: 1))
        .padding(.horizontal, 6)
    }

    private var activeModifiers: [String] {
        var m: [String] = []
        if ctrl { m.append("ctrl") }
        if alt { m.append("alt") }
        if meta { m.append("meta") }
        return m
    }

    private func character(_ c: Character) -> some View {
        let shown = shift ? String(c).uppercased() : String(c)
        return KeyCap(label: shown, weight: 1) {
            let mods = activeModifiers
            if mods.isEmpty {
                target.sendText(shift ? shown : String(c))
            } else {
                target.sendKey(String(c), shift ? mods + ["shift"] : mods)
                ctrl = false; alt = false; meta = false
            }
        }
    }

    private func special(_ label: String, code: String, weight: CGFloat = 1) -> some View {
        KeyCap(label: label, weight: weight) {
            var mods = activeModifiers
            if shift { mods.append("shift") }
            target.sendKey(code, mods)
            ctrl = false; alt = false; meta = false
        }
    }

    private func latch(_ label: String, isOn: Binding<Bool>, weight: CGFloat = 1) -> some View {
        KeyCap(label: label, weight: weight, highlighted: isOn.wrappedValue) { isOn.wrappedValue.toggle() }
    }
}

private struct KeyCap: View {
    let label: String
    var weight: CGFloat = 1
    var highlighted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(highlighted ? Color.white.opacity(0.38) : Color.white.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .keyWeight(weight)
    }
}

private struct KeyWeight: LayoutValueKey {
    static let defaultValue: CGFloat = 1
}

private extension View {
    func keyWeight(_ weight: CGFloat) -> some View { layoutValue(key: KeyWeight.self, value: weight) }
}

/// Lays children out in one row, sharing the width proportionally to their `keyWeight`.
private struct WeightedRow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 320, height: 38)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let total = subviews.reduce(CGFloat(0)) { $0 + $1[KeyWeight.self] }
        let available = bounds.width - spacing * CGFloat(subviews.count - 1)
        var x = bounds.minX
        for subview in subviews {
            let w = available * subview[KeyWeight.self] / max(total, 0.001)
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: w, height: bounds.height))
            x += w + spacing
        }
    }
}
