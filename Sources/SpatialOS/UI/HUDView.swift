import SwiftUI
import simd

/// Phone-screen chrome shown over the AR camera: a tiny status dot, the air-hand cursor, depth dial,
/// immersion dial and a floating glass dock. (Window controls live on each window's own glass capsule.)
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
                DepthDialView()
                    .padding(.leading, 8)
                Spacer()
                ImmersionDialView()
                    .padding(.trailing, 8)
            }
            .frame(maxHeight: .infinity)

            VStack(spacing: 0) {
                HStack {
                    StatusDot()
                    Spacer()
                }
                .padding(.top, 58).padding(.leading, 20)
                Spacer()
                if model.assistant.phase != .idle {
                    AssistantChip()
                        .padding(.bottom, 8)
                }
                DockView()
                    .padding(.bottom, 24)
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

/// Replaces the old text diagnostics bar: one small dot (tap for details).
private struct StatusDot: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let color: Color = {
            if !model.ar.hasHadNormalTracking && model.ar.trackingText != "Tracking" { return .gray }
            if model.trackingFrozen { return .orange }
            switch ThermalGovernor.shared.level {
            case .nominal, .fair: return model.ar.trackingText == "Tracking" ? .green : .yellow
            case .serious: return .orange
            case .critical: return .red
            }
        }()
        Button {
            model.announce("\(model.ar.trackingText) · \(model.ar.lidarActive ? "LiDAR" : "no LiDAR") · \(model.ar.mappingText) · \(ThermalGovernor.shared.title) · \(model.framesPerSecond) fps")
        } label: {
            Circle()
                .fill(color)
                .frame(width: 11, height: 11)
                .shadow(color: color.opacity(0.8), radius: 5)
                .padding(10)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Status")
    }
}

/// Vertical window-depth dial (pull the focused window toward you / push it away).
private struct DepthDialView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let window = model.windows.focusedWindow, !window.isCinema {
            let viewer = model.currentViewer
            let distance = Double(simd_distance(window.targetPosition, viewer.position))
            VStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 12, weight: .bold))
                GeometryReader { geo in
                    ZStack(alignment: .bottom) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(.white.opacity(0.85))
                            .frame(height: geo.size.height * CGFloat(((distance - 0.5) / 5.5).clamped(to: 0...1)))
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                        let fraction = 1 - Double(drag.location.y / geo.size.height).clamped(to: 0...1)
                        model.windows.setDistance(window.id, to: Float(0.5 + fraction * 5.5), viewer: model.currentViewer)
                    })
                }
                .frame(width: 10, height: 150)
                Image(systemName: "minus").font(.system(size: 12, weight: .bold))
            }
            .padding(.vertical, 14).padding(.horizontal, 12)
            .glassPanel(cornerRadius: 22)
        }
    }
}

private struct DockView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(WebService.allCases) { service in
                    DockButton(symbol: service.symbol, title: service.title, tint: tint(for: service)) { model.open(service) }
                }
                DockButton(symbol: "display", title: "PC Mirror", tint: .teal) { model.beginPCMirror() }
                DockButton(symbol: "visionpro", title: "VR Mode", tint: .indigo) { model.enterVR() }
                DockButton(symbol: "circle.grid.3x3.fill", title: "Apps", tint: .purple) { model.toggleLauncher() }
                Menu {
                    ForEach(ImmersiveEnvironment.allCases) { env in
                        Button { model.environments.select(env) } label: { Label(env.title, systemImage: env.symbol) }
                    }
                    Button("Real room", systemImage: "camera.viewfinder") { model.environments.select(nil) }
                } label: {
                    DockIcon(symbol: "globe.europe.africa.fill", title: "Worlds", tint: .cyan)
                }
                .buttonStyle(SpringPressStyle())
                DockButton(symbol: model.assistant.phase == .listening ? "waveform.circle.fill" : "mic.fill",
                           title: "Assistant", tint: .pink) { model.assistant.toggleListening() }
                DockButton(symbol: "text.bubble", title: "Ask AI", tint: .mint) { model.presentAssistantKeyboard() }
                if model.focusedWebContent != nil {
                    DockButton(symbol: "link", title: "Address", tint: .blue) { model.presentAddressKeyboard() }
                }
                DockButton(symbol: "circle.grid.3x3", title: "Arrange", tint: .orange) { model.arrange() }
                DockButton(symbol: "square.and.arrow.down", title: "Save Room", tint: .green) { model.saveRoom() }
                DockButton(symbol: "gearshape.fill", title: "Settings", tint: .gray) { model.showSettings = true }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .glassPanel(cornerRadius: 34)
    }

    private func tint(for service: WebService) -> Color {
        switch service {
        case .youtube: return .red
        case .tiktok: return Color(red: 0.1, green: 0.1, blue: 0.14)
        case .instagram: return .pink
        case .x: return Color(red: 0.15, green: 0.15, blue: 0.18)
        case .browser: return .blue
        case .chatgpt: return .teal
        case .whatsapp: return .green
        }
    }
}

/// Springy magnification when pressed (visionOS-style).
private struct SpringPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 1.22 : 1.0)
            .animation(.spring(response: 0.28, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

private struct DockButton: View {
    let symbol: String
    let title: String
    var tint: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) { DockIcon(symbol: symbol, title: title, tint: tint) }
            .buttonStyle(SpringPressStyle())
    }
}

private struct DockIcon: View {
    let symbol: String
    let title: String
    var tint: Color = .white

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.62)],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 0.5))
                .shadow(color: tint.opacity(0.45), radius: 6, y: 3)
            Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1).foregroundStyle(.white)
        }
        .frame(width: 62)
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
