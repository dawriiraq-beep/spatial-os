import SwiftUI
import simd

/// Phone-screen chrome shown over the AR camera: a tiny status dot, the air-hand cursor, a slim depth bar
/// (left edge), the immersion dial (right edge) and a compact floating visionOS-style glass dock centred at the
/// bottom. Window controls live on each window's own glass capsule.
struct HUDView: View {
    @Environment(AppModel.self) private var model
    @State private var urlText = ""
    @State private var showLibrary = false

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
                DepthBarView()
                    .padding(.leading, 10)
                Spacer()
                ImmersionDialView()
                    .padding(.trailing, 10)
            }
            .frame(maxHeight: .infinity)

            VStack(spacing: 10) {
                HStack {
                    StatusDot()
                    Spacer()
                }
                .padding(.top, 58).padding(.leading, 20)
                Spacer()
                if model.assistant.phase != .idle {
                    AssistantChip()
                }
                if showLibrary {
                    AppLibraryCard(isPresented: $showLibrary)
                        .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.92)))
                }
                GlassDock(showLibrary: $showLibrary)
                    .padding(.bottom, 26)
            }
            .padding(.horizontal, 16)
            .animation(.spring(response: 0.34, dampingFraction: 0.82), value: showLibrary)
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

// MARK: Depth bar

/// Slim vertical glass depth bar on the left edge: drag to pull the focused window toward you / push it away.
/// Vertically centred, so it never overlaps the status dot (top) or the dock (bottom).
private struct DepthBarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let window = model.windows.focusedWindow, !window.isCinema {
            let viewer = model.currentViewer
            let distance = Double(simd_distance(window.targetPosition, viewer.position))
            let fraction = CGFloat(((distance - 0.5) / 5.5).clamped(to: 0...1))
            VStack(spacing: 8) {
                Image(systemName: "arrow.up.to.line.compact")
                    .font(.system(size: 11, weight: .semibold))
                    .opacity(0.8)
                GeometryReader { geo in
                    ZStack(alignment: .bottom) {
                        Capsule().fill(.white.opacity(0.16))
                        Capsule()
                            .fill(LinearGradient(colors: [.white, .white.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                            .frame(height: max(geo.size.height * fraction, 6))
                    }
                    .contentShape(Rectangle().inset(by: -14))
                    .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                        let f = 1 - Double(drag.location.y / max(geo.size.height, 1)).clamped(to: 0...1)
                        model.windows.setDistance(window.id, to: Float(0.5 + f * 5.5), viewer: model.currentViewer)
                    })
                }
                .frame(width: 6, height: 150)
                Image(systemName: "arrow.down.to.line.compact")
                    .font(.system(size: 11, weight: .semibold))
                    .opacity(0.8)
            }
            .foregroundStyle(.white)
            .padding(.vertical, 12).padding(.horizontal, 11)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Self.rim, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
            .accessibilityLabel("Window depth")
            .transition(.opacity)
        }
    }

    static let rim = LinearGradient(colors: [.white.opacity(0.7), .white.opacity(0.12)],
                                    startPoint: .top, endPoint: .bottom)
}

// MARK: Floating glass dock

/// Compact visionOS dock: a single floating glass capsule, centred, at most 340 pt wide, 28 pt corners,
/// `.ultraThinMaterial` with a 0.5 pt specular rim and a soft shadow. Six SF Symbol glyphs with a glassy
/// gradient; the active one glows. Everything else lives in the app library card or the "more" menu, so no
/// icon is ever clipped.
private struct GlassDock: View {
    @Environment(AppModel.self) private var model
    @Binding var showLibrary: Bool

    static let maxWidth: CGFloat = 340
    static let cornerRadius: CGFloat = 28
    static let glyph: CGFloat = 46
    static let spacing: CGFloat = 6
    static let padding: CGFloat = 10

    var body: some View {
        let listening = model.assistant.phase == .listening
        HStack(spacing: Self.spacing) {
            DockGlyphButton(symbol: "square.grid.2x2.fill", label: "Apps", selected: showLibrary) {
                showLibrary.toggle()
            }
            Menu {
                ForEach(ImmersiveEnvironment.allCases) { env in
                    Button { model.environments.select(env) } label: { Label(env.title, systemImage: env.symbol) }
                }
                Divider()
                Button("Real room", systemImage: "camera.viewfinder") { model.environments.select(nil) }
            } label: {
                DockGlyph(symbol: model.environments.current?.symbol ?? "globe.europe.africa.fill",
                          selected: model.environments.current != nil)
            }
            .buttonStyle(SpringPressStyle())
            .accessibilityLabel("Worlds")
            DockGlyphButton(symbol: "visionpro", label: "VR mode", selected: model.vrActive) {
                showLibrary = false
                model.enterVR()
            }
            DockGlyphButton(symbol: listening ? "waveform" : "mic.fill", label: "Assistant", selected: listening) {
                model.assistant.toggleListening()
            }
            .contextMenu {
                Button("Type a question", systemImage: "text.bubble") { model.presentAssistantKeyboard() }
            }
            DockGlyphButton(symbol: "keyboard", label: "Keyboard", selected: model.textInput.isVisible) {
                model.toggleKeyboard()
            }
            Menu {
                Button("PC Mirror", systemImage: "display") { model.beginPCMirror() }
                Button("Address / Search", systemImage: "link") { model.presentAddressKeyboard() }
                Button("Ask AI (type)", systemImage: "text.bubble") { model.presentAssistantKeyboard() }
                Button("Arrange windows", systemImage: "rectangle.3.group") { model.arrange() }
                Button("Save room", systemImage: "square.and.arrow.down") { model.saveRoom() }
                Divider()
                Button("Settings", systemImage: "gearshape") { model.showSettings = true }
            } label: {
                DockGlyph(symbol: "ellipsis", selected: false)
            }
            .buttonStyle(SpringPressStyle())
            .accessibilityLabel("More")
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, 8)
        .frame(maxWidth: Self.maxWidth)
        .glassCapsule(cornerRadius: Self.cornerRadius)
    }
}

/// Springy magnification when pressed (visionOS-style).
private struct SpringPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 1.14 : 1.0)
            .animation(.spring(response: 0.26, dampingFraction: 0.58), value: configuration.isPressed)
    }
}

private struct DockGlyphButton: View {
    let symbol: String
    let label: String
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { DockGlyph(symbol: symbol, selected: selected) }
            .buttonStyle(SpringPressStyle())
            .accessibilityLabel(label)
    }
}

/// One glass glyph: hierarchical SF Symbol with a white→frost gradient inside a faint glass disc; selected
/// glyphs get a brighter disc, a crisper rim and a soft cyan glow.
private struct DockGlyph: View {
    let symbol: String
    var selected = false
    var tint: Color = .cyan

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 19, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.74)], startPoint: .top, endPoint: .bottom))
            .frame(maxWidth: GlassDock.glyph, minHeight: GlassDock.glyph, maxHeight: GlassDock.glyph)
            .aspectRatio(1, contentMode: .fit)
            .background(
                Circle().fill(LinearGradient(colors: [.white.opacity(selected ? 0.34 : 0.14),
                                                      .white.opacity(selected ? 0.10 : 0.03)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(Circle().strokeBorder(.white.opacity(selected ? 0.6 : 0.2), lineWidth: 0.5))
            .shadow(color: selected ? tint.opacity(0.6) : .clear, radius: selected ? 10 : 0)
            .contentShape(Circle())
            .animation(.smooth(duration: 0.2), value: selected)
    }
}

// MARK: App library

/// Glass card above the dock with every embedded web app plus the device-app launcher and PC mirror.
private struct AppLibraryCard: View {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(WebService.allCases) { service in
                let tint = Color(red: service.tint.x, green: service.tint.y, blue: service.tint.z)
                LibraryTile(symbol: service.symbol, title: service.title, tint: tint,
                            selected: model.focusedService == service) {
                    model.open(service)
                    isPresented = false
                }
            }
            LibraryTile(symbol: "circle.grid.3x3.fill", title: "More Apps", tint: .purple, selected: false) {
                model.toggleLauncher()
                isPresented = false
            }
            LibraryTile(symbol: "display", title: "PC Mirror", tint: .teal, selected: model.mirror.isActive) {
                model.beginPCMirror()
                isPresented = false
            }
        }
        .padding(14)
        .frame(maxWidth: GlassDock.maxWidth)
        .glassCapsule(cornerRadius: GlassDock.cornerRadius)
    }
}

private struct LibraryTile: View {
    let symbol: String
    let title: String
    let tint: Color
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 21, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.78)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(LinearGradient(colors: [tint.opacity(selected ? 0.6 : 0.38), .white.opacity(0.05)],
                                                             startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .overlay(Circle().strokeBorder(.white.opacity(selected ? 0.7 : 0.25), lineWidth: 0.5))
                    .shadow(color: selected ? tint.opacity(0.7) : .clear, radius: selected ? 9 : 0)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(SpringPressStyle())
        .accessibilityLabel(title)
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
        .frame(maxWidth: GlassDock.maxWidth)
        .glassCapsule(cornerRadius: 18)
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
    private let size: CGFloat = 76

    var body: some View {
        let value = CGFloat(model.environments.immersionTarget)
        let angle = Angle.degrees(-135 + Double(value) * 270)
        ZStack {
            Circle().fill(.ultraThinMaterial)
            Circle().stroke(.white.opacity(0.2), lineWidth: 4).padding(8)
            Circle().trim(from: 0, to: value * 0.75)
                .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(135))
                .padding(8)
            Circle().fill(.white).frame(width: 8, height: 8)
                .offset(y: -(size / 2 - 8))
                .rotationEffect(angle)
            VStack(spacing: 0) {
                Image(systemName: model.environments.current?.symbol ?? "camera.viewfinder").font(.system(size: 13))
                Text(model.environments.percentText).font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(DepthBarView.rim, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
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

extension View {
    /// Floating visionOS glass: ultra-thin material, 0.5 pt specular rim (bright top-left → faint
    /// bottom-right) and a soft drop shadow.
    func glassCapsule(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .foregroundStyle(.white)
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.18), .white.opacity(0.05)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                                        lineWidth: 0.5))
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
    }
}
