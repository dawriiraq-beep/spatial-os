import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        @Bindable var glasses = model.glasses
        @Bindable var windows = model.windows
        @Bindable var hands = model.hands
        NavigationStack {
            Form {
                Section("Interaction") {
                    Toggle("Eye gaze focus (front camera)", isOn: $model.gazeEnabled)
                    Toggle("Air hand tracking", isOn: $hands.isEnabled)
                    Toggle("Auto-arrange new windows", isOn: $windows.autoArrange)
                    Toggle("Show LiDAR scene mesh", isOn: $model.showSceneMesh)
                }

                Section("Room") {
                    LabeledContent("Tracking", value: model.ar.trackingText)
                    LabeledContent("Mapping", value: model.ar.mappingText)
                    LabeledContent("LiDAR", value: model.ar.lidarActive ? "Active" : "Unavailable")
                    LabeledContent("Saved room", value: model.ar.hasSavedMap ? "Yes" : "No")
                    Button("Save room & window layout") { model.saveRoom() }
                    Button("Reset space", role: .destructive) {
                        model.resetSpace()
                        dismiss()
                    }
                }

                Section("PC mirror") {
                    switch model.mirror.state {
                    case .idle: LabeledContent("Status", value: "Not connected")
                    case .connecting(let n): LabeledContent("Status", value: "Connecting to \(n)…")
                    case .connected(let n): LabeledContent("Status", value: "Connected to \(n)")
                    case .failed(let m): LabeledContent("Status", value: m)
                    }
                    if let info = model.mirror.hostInfo {
                        LabeledContent("Stream", value: "\(info.width)×\(info.height) @ \(info.fps) fps \(info.codec.uppercased())")
                    }
                    if let ms = model.mirror.latencyMilliseconds {
                        LabeledContent("Latency", value: String(format: "%.0f ms", ms))
                    }
                    if model.mirror.isActive {
                        Button("Disconnect", role: .destructive) { model.mirror.disconnect() }
                    } else {
                        Button("Scan QR to connect") {
                            dismiss()
                            model.beginPCMirror()
                        }
                    }
                }

                Section("USB-C glasses") {
                    LabeledContent("Display", value: model.glasses.displayName)
                    if model.glasses.isConnected {
                        LabeledContent("Signal", value: model.glasses.resolutionText)
                    }
                    Toggle("Side-by-side stereo (3D mode)", isOn: $glasses.stereoSideBySide)
                    VStack(alignment: .leading) {
                        Text("Field of view: \(Int(glasses.verticalFieldOfView))° vertical")
                        Slider(value: $glasses.verticalFieldOfView, in: 18...40, step: 1)
                    }
                    if model.glassesActive {
                        Button("Recenter view") { model.recenterGlasses() }
                    }
                }

                Section("Display") {
                    LabeledContent("Render rate", value: "\(model.framesPerSecond) fps (ProMotion 120 Hz)")
                }
            }
            .navigationTitle("SpatialOS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }
}
