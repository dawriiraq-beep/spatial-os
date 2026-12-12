@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

/// Push-to-talk speech recognition (Arabic by default) with on-device recognition when available.
@MainActor
final class SpeechInput {
    enum SpeechError: Error { case notAuthorized, unavailable }

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var latestTranscript = ""
    private var finished = false

    var onPartial: (@MainActor (String) -> Void)?
    var onFinal: (@MainActor (String) -> Void)?
    var onError: (@MainActor (String) -> Void)?

    var isRunning: Bool { engine.isRunning }

    static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in cont.resume(returning: status == .authorized) }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    func start(localeID: String) async {
        stop(deliver: false)
        guard await Self.requestPermissions() else {
            onError?("Microphone or speech-recognition permission was denied.")
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)), recognizer.isAvailable else {
            onError?("Speech recognition is unavailable for \(localeID).")
            return
        }
        self.recognizer = recognizer
        finished = false
        latestTranscript = ""

        let session = AVAudioSession.sharedInstance()
        do {
            var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .mixWithOthers]
            if #available(iOS 26.0, *) { options.insert(.allowBluetoothHFP) } else { options.insert(.allowBluetooth) }
            try session.setCategory(.playAndRecord, mode: .default, options: options)
            try session.setActive(true)
        } catch {
            onError?("Audio session error: \(error.localizedDescription)")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let box = UncheckedBox(request)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            box.value.append(buffer)
        }
        engine.prepare()
        do { try engine.start() } catch {
            onError?("Could not start the microphone: \(error.localizedDescription)")
            cleanup()
            return
        }

        task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in self?.handle(text: text, isFinal: isFinal, failed: failed) }
        }
        armSilenceTimer(seconds: 8)          // give up if nothing is said
    }

    private func handle(text: String?, isFinal: Bool, failed: Bool) {
        guard !finished else { return }
        if let text, !text.isEmpty {
            latestTranscript = text
            onPartial?(text)
            armSilenceTimer(seconds: 1.5)    // end of utterance
        }
        if isFinal || failed { finish() }
    }

    private func armSilenceTimer(seconds: Double) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        let text = latestTranscript
        cleanup()
        if text.isEmpty { onError?("I did not hear anything.") } else { onFinal?(text) }
    }

    /// Stops listening. When `deliver` is true the transcript so far is delivered.
    func stop(deliver: Bool = true) {
        if deliver, engine.isRunning, !finished { finish() } else { cleanup(); finished = true }
    }

    private func cleanup() {
        silenceTimer?.cancel()
        silenceTimer = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
    }
}
