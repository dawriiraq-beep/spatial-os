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

            VStack(spacing: 0) {
                StatusPill()
                    .padding(.top, 54)
                Spacer()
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
                    button("link", "Address") { model.showURLEntry = true }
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
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .semibold))
                    .frame(width: 46, height: 46)
                    .background(.white.opacity(0.14), in: Circle())
                Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .frame(width: 58)
        }
        .buttonStyle(.plain)
    }
}
