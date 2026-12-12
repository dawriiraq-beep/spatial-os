@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

/// Push-to-talk speech recognition (Arabic by default) with on-device recognition when available.
///
/// Crash safety ("تحدث الآن"):
///  • permissions are checked first and requested only when undetermined (`SFSpeechRecognizer` +
///    `AVAudioApplication`); a denied / restricted answer becomes a message, never a microphone start;
///  • a fresh `AVAudioEngine` is created for every session *after* the audio session is active, so the input
///    node never reports the stale format of a previous route (the classic
///    `format.sampleRate == hwFormat.sampleRate` NSException);
///  • the tap format is validated (sample rate > 0, channels > 0) before `installTap` — AVAudioEngine raises an
///    Objective-C exception, which Swift `do/catch` cannot intercept, for an invalid format;
///  • every throwing step (`setCategory`, `setActive`, `engine.start`) runs inside `do/catch`;
///  • only one `SpeechInput` (keyboard dictation or the Co-Pilot) owns the microphone at a time.
@MainActor
final class SpeechInput {
    enum SpeechError: Error { case notAuthorized, unavailable }

    /// The instance currently holding the microphone (there are two: glass keyboard and Co-Pilot).
    private static weak var active: SpeechInput?

    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var latestTranscript = ""
    private var finished = true
    private var tapInstalled = false
    /// Increments per `start`; an older start that resumes after a permission prompt is dropped.
    private var generation = 0

    var onPartial: (@MainActor (String) -> Void)?
    var onFinal: (@MainActor (String) -> Void)?
    var onError: (@MainActor (String) -> Void)?

    var isRunning: Bool { engine?.isRunning ?? false }

    /// Speech recognition + microphone permission. Asks only for what is still undetermined.
    static func requestPermissions() async -> Bool {
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        let speechGranted: Bool
        switch speechStatus {
        case .authorized:
            speechGranted = true
        case .notDetermined:
            speechGranted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                // Called on a background queue: the closure is `@Sendable` (no main-actor isolation check).
                SFSpeechRecognizer.requestAuthorization { @Sendable status in
                    cont.resume(returning: status == .authorized)
                }
            }
        case .denied, .restricted:
            speechGranted = false
        @unknown default:
            speechGranted = false
        }
        guard speechGranted else { return false }

        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    func start(localeID: String) async {
        stop(deliver: false)
        generation &+= 1
        let myGeneration = generation
        guard await Self.requestPermissions() else {
            onError?("Allow Microphone and Speech Recognition for SpatialOS in Settings to use voice search.")
            return
        }
        // A newer start / stop happened while the permission prompt was up.
        guard myGeneration == generation else { return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)), recognizer.isAvailable else {
            onError?("Speech recognition is unavailable for \(localeID).")
            return
        }
        // The other speech input (keyboard vs. Co-Pilot) gives the microphone up first.
        if let other = Self.active, other !== self { other.stop(deliver: false) }
        Self.active = self

        self.recognizer = recognizer
        finished = false
        latestTranscript = ""

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .measurement,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            fail("Audio session error: \(error.localizedDescription)")
            return
        }
        guard session.isInputAvailable else {
            fail("No microphone is available right now.")
            return
        }

        // New engine after the session is active: its input node reports the current hardware format.
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            fail("The microphone is busy (no audio input format). Try again in a moment.")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request

        let box = UncheckedBox(request)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            box.value.append(buffer)
        }
        tapInstalled = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            fail("Could not start the microphone: \(error.localizedDescription)")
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

    private func fail(_ message: String) {
        finished = true
        cleanup()
        onError?(message)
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
        generation &+= 1
        if deliver, isRunning, !finished { finish() } else { finished = true; cleanup() }
    }

    private func cleanup() {
        silenceTimer?.cancel()
        silenceTimer = nil
        let hadEngine = engine != nil
        if let engine {
            if engine.isRunning { engine.stop() }
            if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        }
        tapInstalled = false
        engine = nil
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        if Self.active === self { Self.active = nil }
        guard hadEngine else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            // Playback keeps its previous category; nothing else depends on this switch.
        }
    }
}
