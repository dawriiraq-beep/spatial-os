@preconcurrency import AVFoundation
import Foundation
import simd

/// Dynamic spatial audio:
///  • window media volume follows attention — the window you look at / touch is brought up while side
///    windows are ducked (smoothed so changes are never abrupt), further shaped by distance and angle;
///  • every window owns an HRTF-rendered emitter (AVAudioEnvironmentNode) used for spatial earcons
///    (focus, open, snap) positioned exactly at the window in the room.
@MainActor
final class SpatialAudioEngine {
    enum Earcon { case focus, open, snap, close, glassClick }

    private let engine = AVAudioEngine()
    private let environment = AVAudioEnvironmentNode()
    private let monoFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var players: [UUID: AVAudioPlayerNode] = [:]
    private var smoothedGain: [UUID: Float] = [:]
    private var buffers: [Earcon: AVAudioPCMBuffer] = [:]
    private(set) var isRunning = false
    private var observingInterruptions = false

    /// Master switch for earcons (media ducking always applies).
    var earconsEnabled = true

    init() {
        engine.attach(environment)
        let output = engine.mainMixerNode.outputFormat(forBus: 0)
        engine.connect(environment, to: engine.mainMixerNode, format: output.channelCount > 0 ? output : nil)
        environment.outputType = .auto
        environment.distanceAttenuationParameters.distanceAttenuationModel = .inverse
        environment.distanceAttenuationParameters.referenceDistance = 1.0
        environment.distanceAttenuationParameters.maximumDistance = 25
        environment.distanceAttenuationParameters.rolloffFactor = 0.7
        environment.reverbParameters.enable = true
        environment.reverbParameters.loadFactoryReverbPreset(.mediumRoom)
        environment.reverbParameters.level = -20
        environment.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
        buffers = [
            .focus: Self.makeTone([(1400, 0.035)], gain: 0.22),
            .open: Self.makeTone([(660, 0.05), (990, 0.08)], gain: 0.28),
            .snap: Self.makeTone([(520, 0.03), (780, 0.05)], gain: 0.26),
            .close: Self.makeTone([(780, 0.04), (440, 0.07)], gain: 0.24),
            .glassClick: Self.makeTone([(2600, 0.012), (3900, 0.018), (1900, 0.03)], gain: 0.30)
        ]
    }

    func start() {
        guard !isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        do {
            engine.prepare()
            try engine.start()
            isRunning = true
        } catch {
            isRunning = false
        }
        guard !observingInterruptions else { return }
        observingInterruptions = true
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor in
                guard let self, let raw, AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                self.isRunning = false
                self.start()
            }
        }
    }

    func stop() {
        engine.stop()
        isRunning = false
    }

    // MARK: Emitters

    func register(windowID: UUID) {
        guard players[windowID] == nil else { return }
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: environment, format: monoFormat)
        node.renderingAlgorithm = .HRTFHQ
        node.sourceMode = .pointSource
        node.reverbBlend = 0.12
        node.volume = 1
        players[windowID] = node
        smoothedGain[windowID] = 0.55
        if isRunning { node.play() }
    }

    func unregister(windowID: UUID) {
        if let node = players.removeValue(forKey: windowID) {
            node.stop()
            engine.disconnectNodeOutput(node)
            engine.detach(node)
        }
        smoothedGain.removeValue(forKey: windowID)
    }

    func play(_ earcon: Earcon, at position: SIMD3<Float>, windowID: UUID) {
        guard earconsEnabled, isRunning, let node = players[windowID], let buffer = buffers[earcon] else { return }
        node.position = AVAudio3DPoint(x: position.x, y: position.y, z: position.z)
        if !node.isPlaying { node.play() }
        node.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
    }

    private let uiEmitter = UUID()

    /// Plays a UI sound (not tied to a window) at a position in the room.
    func playUI(_ earcon: Earcon, at position: SIMD3<Float>) {
        register(windowID: uiEmitter)
        play(earcon, at: position, windowID: uiEmitter)
    }

    // MARK: Per-frame update

    func update(listener: simd_float4x4, windows: [SpatialWindow], dt: Float) {
        let pos = listener.translation
        let fwd = listener.forward
        let up = listener.up
        environment.listenerPosition = AVAudio3DPoint(x: pos.x, y: pos.y, z: pos.z)
        environment.listenerVectorOrientation = AVAudio3DVectorOrientation(
            forward: AVAudio3DVector(x: fwd.x, y: fwd.y, z: fwd.z),
            up: AVAudio3DVector(x: up.x, y: up.y, z: up.z))

        let maxAttention = windows.map(\.attention).max() ?? 0
        let k = smoothingFactor(rate: 7, dt: dt)

        for window in windows {
            if let node = players[window.id] {
                node.position = AVAudio3DPoint(x: window.position.x, y: window.position.y, z: window.position.z)
            }
            let toWindow = window.position - pos
            let distance = max(simd_length(toWindow), 0.2)
            let direction = toWindow / distance
            let alignment = max(simd_dot(direction, fwd), 0)

            // Attention shaping: with a focused window the others duck to ~14 %.
            let base: Float = maxAttention < 0.05 ? 0.55 : 0.14 + 0.86 * clamp(window.attention, 0, 1)
            let angleFactor = 0.78 + 0.22 * alignment
            let distanceFactor = clamp(1.25 / (0.6 + 0.4 * distance), 0.45, 1.0)
            let target = clamp(base * angleFactor * distanceFactor, 0, 1)

            let previous = smoothedGain[window.id] ?? target
            let next = previous + (target - previous) * k
            smoothedGain[window.id] = next
            window.content.setSpatialGain(next)
        }
    }

    // MARK: Synthesis

    private static func makeTone(_ segments: [(frequency: Double, duration: Double)], gain: Float) -> AVAudioPCMBuffer {
        let sampleRate = 44_100.0
        let total = segments.reduce(0) { $0 + Int($1.duration * sampleRate) }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(total, 1)))!
        buffer.frameLength = AVAudioFrameCount(total)
        guard let data = buffer.floatChannelData?[0] else { return buffer }
        var index = 0
        for segment in segments {
            let n = Int(segment.duration * sampleRate)
            for i in 0..<n {
                let t = Double(i) / sampleRate
                let envelope = Float(sin(Double.pi * Double(i) / Double(max(n, 1))))   // smooth in / out
                data[index + i] = Float(sin(2 * Double.pi * segment.frequency * t)) * envelope * gain
            }
            index += n
        }
        return buffer
    }
}
