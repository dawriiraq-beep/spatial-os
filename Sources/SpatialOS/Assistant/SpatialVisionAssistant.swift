@preconcurrency import AVFoundation
import Foundation
import NaturalLanguage
import Observation

/// Spatial Vision Co-Pilot: listens (Arabic by default), looks at the room camera frame and the
/// window you are using, and answers by voice and on a floating glass card.
/// Reading / translating text and describing scenes work fully on-device; an OpenAI / Gemini key
/// (Settings) upgrades free-form questions to a cloud vision model.
@MainActor
@Observable
final class SpatialVisionAssistant: NSObject, AVSpeechSynthesizerDelegate {
    enum Phase: Equatable { case idle, listening, thinking, speaking }

    private(set) var phase: Phase = .idle
    private(set) var transcript = ""
    private(set) var answer = ""
    private(set) var isCloudAnswer = false

    let settings = AssistantSettings.shared
    let translator = TranslationBroker()

    /// JPEG of the room camera (current AR frame).
    @ObservationIgnored var captureRoom: (@MainActor () -> Data?)?
    /// JPEG of the window being looked at / last used.
    @ObservationIgnored var captureWindow: (@MainActor () -> Data?)?
    /// Called with every answer (the app shows the floating card).
    @ObservationIgnored var onAnswer: (@MainActor (_ question: String, _ answer: String) -> Void)?
    @ObservationIgnored var onStatus: (@MainActor (String) -> Void)?

    @ObservationIgnored private let speech = SpeechInput()
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var workTask: Task<Void, Never>?

    override init() {
        super.init()
        synthesizer.delegate = self
        speech.onPartial = { [weak self] text in self?.transcript = text }
        speech.onFinal = { [weak self] text in self?.ask(text) }
        speech.onError = { [weak self] message in
            self?.phase = .idle
            self?.onStatus?(message)
        }
    }

    // MARK: Voice

    func toggleListening() {
        if phase == .listening { speech.stop(); return }
        startListening()
    }

    func startListening() {
        stopSpeaking()
        workTask?.cancel()
        transcript = ""
        phase = .listening
        let locale = settings.speechLocale
        Task { await speech.start(localeID: locale) }
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        if phase == .speaking { phase = .idle }
    }

    // MARK: Questions

    private enum Intent { case read, translate, describe, general }

    private func intent(for text: String) -> Intent {
        let t = text.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        if has(["ترجم", "ترجمة", "translate"]) { return .translate }
        if has(["اقرأ", "إقرأ", "قراءة", "read", "ماذا يقول", "ماذا مكتوب"]) { return .read }
        if has(["اشرح", "ما هذا", "ما هذه", "ماذا أمامي", "ماذا امامي", "صف", "describe", "what is", "what's", "explain"]) { return .describe }
        return .general
    }

    func ask(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        transcript = trimmed
        phase = .thinking
        workTask?.cancel()
        workTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.produceAnswer(for: trimmed)
            guard !Task.isCancelled else { return }
            self.deliver(question: trimmed, answer: result.text, cloud: result.cloud)
        }
    }

    private func produceAnswer(for question: String) async -> (text: String, cloud: Bool) {
        let intent = intent(for: question)
        let windowJPEG = captureWindow?()
        let roomJPEG = captureRoom?()
        let arabic = settings.speechLocale.hasPrefix("ar") || LocalVisionAnalyzer.dominantLanguage(of: question) == "ar"

        switch intent {
        case .read, .translate:
            // OCR the window first (screens), then the room (signs, documents).
            var lines: [String] = []
            if let windowJPEG { lines = await LocalVisionAnalyzer.recognizeText(in: windowJPEG) }
            if lines.isEmpty, let roomJPEG { lines = await LocalVisionAnalyzer.recognizeText(in: roomJPEG) }
            guard !lines.isEmpty else {
                return (arabic ? "لم أجد أي نص واضح. قرّب الكاميرا من النص وحاول مرة أخرى."
                               : "I could not find any readable text. Move closer and try again.", false)
            }
            let text = lines.joined(separator: "\n")
            if intent == .read { return (text, false) }
            let source = LocalVisionAnalyzer.dominantLanguage(of: text)
            let target = Locale.Language(identifier: source == "ar" ? "en" : "ar")
            if let translated = await translator.translate(text, to: target) { return (translated, false) }
            return (text + (arabic ? "\n\n(الترجمة غير متاحة الآن — نزّل لغة الترجمة من الإعدادات)"
                                   : "\n\n(Translation is unavailable — download the language in Settings.)"), false)

        case .describe, .general:
            let images = [windowJPEG, roomJPEG].compactMap { $0 }
            if let provider = settings.activeCloudProvider, let key = settings.apiKey(for: provider), !images.isEmpty {
                let model = provider == .openAI ? settings.openAIModel : settings.geminiModel
                do {
                    let reply = try await CloudVisionClient.ask(provider: provider, model: model, apiKey: key,
                                                                question: question, images: images)
                    return (reply, true)
                } catch {
                    let note = arabic ? "تعذّر الاتصال بالخدمة السحابية، هذا تحليل محلي:\n" : "Cloud request failed, using on-device analysis:\n"
                    return (note + (await localDescription(window: windowJPEG, room: roomJPEG, arabic: arabic)), false)
                }
            }
            return (await localDescription(window: windowJPEG, room: roomJPEG, arabic: arabic), false)
        }
    }

    /// On-device scene explanation: classification labels + visible text.
    private func localDescription(window: Data?, room: Data?, arabic: Bool) async -> String {
        guard window != nil || room != nil else {
            return arabic ? "لا توجد صورة متاحة حالياً. تأكد من تشغيل الكاميرا." : "No camera image is available right now."
        }
        var parts: [String] = []
        if let room {
            let labels = await LocalVisionAnalyzer.classify(room)
            if !labels.isEmpty {
                var names = labels.map(\.name).joined(separator: ", ")
                if arabic, let ar = await translator.translate(names, to: Locale.Language(identifier: "ar")) { names = ar }
                parts.append(arabic ? "أمامك على الأرجح: \(names)." : "In front of you: \(names).")
            }
        }
        if let window {
            let lines = await LocalVisionAnalyzer.recognizeText(in: window)
            if !lines.isEmpty {
                let preview = lines.prefix(6).joined(separator: " — ")
                parts.append(arabic ? "النافذة النشطة تعرض: \(preview)" : "The active window shows: \(preview)")
            }
        } else if let room {
            let lines = await LocalVisionAnalyzer.recognizeText(in: room)
            if !lines.isEmpty {
                parts.append(arabic ? "نص ظاهر: \(lines.prefix(5).joined(separator: " — "))" : "Visible text: \(lines.prefix(5).joined(separator: " — "))")
            }
        }
        if parts.isEmpty { return arabic ? "لم أتعرف على شيء واضح في الصورة." : "I could not recognize anything clearly." }
        return parts.joined(separator: "\n")
    }

    // MARK: Output

    private func deliver(question: String, answer: String, cloud: Bool) {
        self.answer = answer
        isCloudAnswer = cloud
        onAnswer?(question, answer)
        if settings.speakAnswers { speak(answer) } else { phase = .idle }
    }

    func speak(_ text: String) {
        stopSpeaking()
        let language = LocalVisionAnalyzer.dominantLanguage(of: text) ?? "ar"
        let identifier = language == "ar" ? "ar-SA" : (language == "en" ? "en-US" : settings.speechLocale)
        let utterance = AVSpeechUtterance(string: String(text.prefix(900)))
        utterance.voice = AVSpeechSynthesisVoice(language: identifier)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        utterance.pitchMultiplier = 1.0
        phase = .speaking
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in if self?.phase == .speaking { self?.phase = .idle } }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in if self?.phase == .speaking { self?.phase = .idle } }
    }
}
