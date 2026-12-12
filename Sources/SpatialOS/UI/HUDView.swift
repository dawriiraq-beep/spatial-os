import SwiftUI

/// Phone-screen chrome shown over the AR camera: status pill, hand cursor, app dock and window actions.
struct HUDView: View {
    @Environment(AppModel.self) private var model
    @State private var urlText = ""

    var body: some View {
        @Bindable var model = model
        ZStack {
            if let c = model.handCursor {
                Circle()
                    .strokeBorder(.white.opacity(0.9), lineWidth: model.hands.isPinching ? 6 : 2)
                    .background(Circle().fill(model.hands.isPinching ? Color.cyan.opacity(0.6) : Color.white.opacity(0.12)))
                    .frame(width: model.hands.isPinching ? 26 : 38, height: model.hands.isPinching ? 26 : 38)
                    .position(c)
                    .allowsHitTesting(false)
                    .animation(.smooth(duration: 0.12), value: model.hands.isPinching)
            }

            HStack {
                Spacer()
                ImmersionDialView()
                    .padding(.trailing, 6)
            }
            .frame(maxHeight: .infinity)

            VStack(spacing: 0) {
                StatusPill()
                    .padding(.top, 54)
                Spacer()
                if model.assistant.phase != .idle {
                    AssistantChip()
                        .padding(.bottom, 8)
                }
                if model.keyboardTarget == nil {
                    FocusedWindowBar(urlText: $urlText)
                        .padding(.bottom, 8)
                    DockView()
                        .padding(.bottom, 26)
                }
            }
            .padding(.horizontal, 12)
        }
        .alert("Open address or search", isPresented: $model.showURLEntry) {
            TextField("example.com", text: $urlText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Go") {
                model.focusedWebContent?.navigate(to: urlText)
                urlText = ""
            }
            Button("Cancel", role: .cancel) { urlText = "" }
        }
    }
}

private struct StatusPill: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Label(model.ar.trackingText, systemImage: "viewfinder")
            if model.ar.lidarActive { Label("LiDAR", systemImage: "wave.3.right") }
            Label(model.ar.mappingText, systemImage: "map")
            if model.ar.faceGazeActive { Image(systemName: "eye") }
            if model.hands.handVisible { Image(systemName: "hand.pinch") }
            if case .connected = model.mirror.state, let ms = model.mirror.latencyMilliseconds {
                Label("\(Int(ms)) ms", systemImage: "display")
            }
            Text("\(model.framesPerSecond) fps").monospacedDigit()
        }
        .font(.caption2.weight(.semibold))
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glassPanel(cornerRadius: 20)
        .opacity(0.92)
        .allowsHitTesting(false)
    }
}

private struct FocusedWindowBar: View {
    @Environment(AppModel.self) private var model
    @Binding var urlText: String

    var body: some View {
        if let window = model.windows.focusedWindow {
            HStack(spacing: 14) {
                Text(window.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 110, alignment: .leading)
                Divider().frame(height: 18)
                button("arrow.down.right.and.arrow.up.left", "Closer") {
                    model.windows.nudgeDistance(window.id, by: -0.25, viewer: model.currentViewer)
                }
                button("arrow.up.left.and.arrow.down.right", "Farther") {
                    model.windows.nudgeDistance(window.id, by: 0.25, viewer: model.currentViewer)
                }
                button("rectangle.curved.inset.filled", "Cinema") {
                    model.windows.toggleCinema(window.id, viewer: model.currentViewer)
                }
                button("keyboard", "Keyboard") { model.presentKeyboard(for: window) }
                if window.content is WebWindowContent {
                    button("link", "Address") { model.presentAddressKeyboard() }
                }
                button("xmark", "Close") { model.windows.close(window.id) }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassPanel(cornerRadius: 20)
        }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).frame(width: 26, height: 26)
        }
        .accessibilityLabel(label)
    }
}

private struct DockView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(WebService.allCases) { service in
                    DockButton(symbol: service.symbol, title: service.title) { model.open(service) }
                }
                DockButton(symbol: "display", title: "PC Mirror") { model.beginPCMirror() }
                DockButton(symbol: "visionpro", title: "VR Mode") { model.enterVR() }
                DockButton(symbol: "circle.grid.3x3.fill", title: "Apps") { model.toggleLauncher() }
                Menu {
                    ForEach(ImmersiveEnvironment.allCases) { env in
                        Button { model.environments.select(env) } label: { Label(env.title, systemImage: env.symbol) }
                    }
                    Button("Real room", systemImage: "camera.viewfinder") { model.environments.select(nil) }
                } label: {
                    DockIcon(symbol: "globe.europe.africa.fill", title: "Worlds")
                }
                DockButton(symbol: model.assistant.phase == .listening ? "waveform.circle.fill" : "mic.fill",
                           title: "Assistant") { model.assistant.toggleListening() }
                DockButton(symbol: "text.bubble", title: "Ask AI") { model.presentAssistantKeyboard() }
                Divider().frame(height: 34)
                DockButton(symbol: "circle.grid.3x3.fill", title: "Arrange") { model.arrange() }
                DockButton(symbol: "square.and.arrow.down", title: "Save Room") { model.saveRoom() }
                DockButton(symbol: "gearshape.fill", title: "Settings") { model.showSettings = true }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .glassPanel(cornerRadius: 28)
    }
}

private struct DockButton: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { DockIcon(symbol: symbol, title: title) }
            .buttonStyle(.plain)
    }
}

private struct DockIcon: View {
    let symbol: String
    let title: String

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .frame(width: 46, height: 46)
                .background(.white.opacity(0.14), in: Circle())
            Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(.white)
        .frame(width: 58)
    }
}

private struct AssistantChip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let phase = model.assistant.phase
        HStack(spacing: 8) {
            Image(systemName: phase == .listening ? "waveform" : (phase == .speaking ? "speaker.wave.2.fill" : "sparkles"))
            Text(label(phase)).font(.footnote.weight(.semibold)).lineLimit(2)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glassPanel(cornerRadius: 18)
        .allowsHitTesting(false)
    }

    private func label(_ phase: SpatialVisionAssistant.Phase) -> String {
        let t = model.assistant.transcript
        switch phase {
        case .listening: return t.isEmpty ? "Listening…  تحدث الآن" : t
        case .thinking: return t.isEmpty ? "Thinking…" : "… \(t)"
        case .speaking: return model.assistant.answer
        case .idle: return ""
        }
    }
}

/// Digital-Crown-style Immersion Dial: drag around the ring, 0 % = real room, 100 % = full 360° world.
private struct ImmersionDialView: View {
    @Environment(AppModel.self) private var model
    private let size: CGFloat = 84

    var body: some View {
        let value = CGFloat(model.environments.immersionTarget)
        let angle = Angle.degrees(-135 + Double(value) * 270)
        ZStack {
            Circle().fill(.ultraThinMaterial)
            Circle().stroke(.white.opacity(0.2), lineWidth: 5).padding(8)
            Circle().trim(from: 0, to: value * 0.75)
                .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(135))
                .padding(8)
            Circle().fill(.white).frame(width: 9, height: 9)
                .offset(y: -(size / 2 - 8))
                .rotationEffect(angle)
            VStack(spacing: 0) {
                Image(systemName: model.environments.current?.symbol ?? "camera.viewfinder").font(.system(size: 14))
                Text(model.environments.percentText).font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            let dx = drag.location.x - size / 2
            let dy = drag.location.y - size / 2
            var degrees = atan2(dx, -dy) * 180 / .pi            // 0 = top, clockwise positive
            degrees = min(max(degrees, -135), 135)
            model.environments.setImmersion(Float((degrees + 135) / 270))
        })
        .accessibilityLabel("Immersion")
    }
}
