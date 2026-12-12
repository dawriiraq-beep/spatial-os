import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var keyDraft = ""

    var body: some View {
        @Bindable var model = model
        @Bindable var glasses = model.glasses
        @Bindable var windows = model.windows
        @Bindable var hands = model.hands
        @Bindable var vr = model.vr
        @Bindable var assistant = model.assistant.settings
        NavigationStack {
            Form {
                Section("Interaction") {
                    Toggle("Eye gaze focus (front camera)", isOn: $model.gazeEnabled)
                    Toggle("Air hand tracking", isOn: $hands.isEnabled)
                    Toggle("Gaze dwell fallback when no hand is visible", isOn: $model.dwellFallback)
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

                Section("VR headset & worlds") {
                    Button("Enter VR headset mode") {
                        dismiss()
                        model.enterVR()
                    }
                    if model.isGyroHeadTracking {
                        Button("Recenter view (yaw only)") { model.recenterHead() }
                    }
                    Stepper("IPD: \(model.vr.ipdMillimeters) mm", value: $vr.ipdMillimeters, in: 55...72)
                    Stepper("Lens correction: \(model.vr.lensStrength)", value: $vr.lensStrength, in: 0...50, step: 2)
                    Picker("World", selection: Binding(
                        get: { model.environments.current?.rawValue ?? -1 },
                        set: { model.environments.select(ImmersiveEnvironment(rawValue: $0)) })) {
                        Text("Real room").tag(-1)
                        ForEach(ImmersiveEnvironment.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    VStack(alignment: .leading) {
                        Text("Immersion: \(model.environments.percentText)")
                        Slider(value: Binding(get: { Double(model.environments.immersionTarget) },
                                              set: { model.environments.setImmersion(Float($0)) }), in: 0...1)
                    }
                }

                Section {
                    Picker("Provider", selection: $assistant.provider) {
                        ForEach(AssistantSettings.Provider.allCases) { Text($0.title).tag($0) }
                    }
                    if assistant.provider != .local {
                        SecureField("API key", text: $keyDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save API key") {
                            assistant.setAPIKey(keyDraft, for: assistant.provider)
                            keyDraft = ""
                        }
                        .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        LabeledContent("Key stored", value: (assistant.provider == .openAI ? assistant.hasOpenAIKey : assistant.hasGeminiKey) ? "Yes (Keychain)" : "No")
                        TextField("Model", text: assistant.provider == .openAI ? $assistant.openAIModel : $assistant.geminiModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Picker("Voice language", selection: $assistant.speechLocale) {
                        Text("العربية (السعودية)").tag("ar-SA")
                        Text("العربية (الإمارات)").tag("ar-AE")
                        Text("English (US)").tag("en-US")
                    }
                    Toggle("Speak answers", isOn: $assistant.speakAnswers)
                } header: {
                    Text("Vision Co-Pilot")
                } footer: {
                    Text("Reading text, translating and describing scenes run on-device with no key. With a key, camera pictures for free-form questions are sent to the selected provider.")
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
