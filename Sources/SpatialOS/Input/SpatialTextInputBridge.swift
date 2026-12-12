import Foundation
import Observation

/// Shared text path for the 3D glass keyboard. Routes typed / dictated text to the browser address
/// field, the focused web page, the PC mirror or the Vision Co-Pilot question field.
@MainActor
@Observable
final class SpatialTextInputBridge {
    enum Target {
        /// Collects a URL / search query and navigates the browser window on return.
        case webAddress(WebWindowContent)
        /// Types straight into the focused element of the page.
        case webPage(WebWindowContent)
        /// Forwards keystrokes to the PC.
        case pc(MirrorSession)
        /// Collects a question and submits it to the assistant.
        case assistant
    }

    private(set) var target: Target?
    private(set) var title = ""
    private(set) var draft = ""
    private(set) var isDictating = false
    private(set) var kind: KeyboardLayoutKind
    private(set) var shift = false
    private var lettersKind: KeyboardLayoutKind

    var isVisible: Bool { target != nil }
    /// Dictation started from a window's voice-search button: the final transcript is submitted at once.
    private var submitAfterDictation = false

    /// Web page the keyboard is attached to (its address field or the page itself).
    var webContent: WebWindowContent? {
        switch target {
        case .webAddress(let web), .webPage(let web): return web
        case .pc, .assistant, nil: return nil
        }
    }

    /// True while keys go to the PC mirror.
    var isTargetingPC: Bool {
        if case .pc = target { return true }
        return false
    }

    /// True while keys type straight into `web`'s focused element.
    func isTypingIntoPage(_ web: WebWindowContent) -> Bool {
        if case .webPage(let current) = target { return current === web }
        return false
    }

    /// Called with the question text when the assistant field is submitted.
    @ObservationIgnored var onAssistantSubmit: (@MainActor (String) -> Void)?
    @ObservationIgnored var onStatus: (@MainActor (String) -> Void)?
    private let speech = SpeechInput()

    init() {
        let arabic = AssistantSettings.shared.speechLocale.hasPrefix("ar")
        let initialKind: KeyboardLayoutKind = arabic ? .arabic : .english
        kind = initialKind
        lettersKind = initialKind
        speech.onPartial = { [weak self] text in
            // Live transcript in the keyboard's field while collecting an address / question.
            guard let self, self.collectsDraft else { return }
            self.draft = text
        }
        speech.onFinal = { [weak self] text in
            guard let self else { return }
            self.isDictating = false
            if self.collectsDraft { self.draft = "" }
            self.insert(text)
            if self.submitAfterDictation {
                self.submitAfterDictation = false
                self.submit()
            }
        }
        speech.onError = { [weak self] message in
            self?.isDictating = false
            self?.submitAfterDictation = false
            self?.onStatus?(message)
        }
    }

    var returnLabel: String {
        switch target {
        case .webAddress: return lettersKind == .arabic ? "اذهب" : "Go"
        case .assistant: return lettersKind == .arabic ? "اسأل" : "Ask"
        case .webPage, .pc: return "↵"
        case nil: return "↵"
        }
    }

    /// The target collects text in `draft` (address / assistant question) rather than typing into a page.
    private var collectsDraft: Bool {
        switch target {
        case .webAddress, .assistant: return true
        case .webPage, .pc, nil: return false
        }
    }

    /// Speech locale that matches the keyboard's language (Arabic or English).
    var dictationLocale: String {
        lettersKind == .arabic ? "ar-SA" : "en-US"
    }

    // MARK: Lifecycle

    func present(_ target: Target, title: String) {
        self.target = target
        self.title = title
        draft = ""
        shift = false
    }

    /// Window ornament "voice search": the glass keyboard opens under the window in address mode and listens
    /// right away (Arabic or English, following the keyboard language); the recognized text is searched / opened
    /// as soon as you stop speaking.
    func startVoiceSearch(_ web: WebWindowContent, title: String) {
        present(.webAddress(web), title: title)
        submitAfterDictation = true
        isDictating = true
        let locale = dictationLocale
        Task { await speech.start(localeID: locale) }
    }

    func dismiss() {
        submitAfterDictation = false
        if isDictating { speech.stop(deliver: false); isDictating = false }
        target = nil
        draft = ""
    }

    // MARK: Keys

    /// Handles a key id from the keyboard panel (`k:<text>` or `act:<name>`).
    func handleKey(_ id: String) {
        if id.hasPrefix("k:") {
            var text = String(id.dropFirst(2))
            if kind == .english, shift { text = text.uppercased(); shift = false }
            insert(text)
            return
        }
        switch id {
        case "act:space": insert(" ")
        case "act:back": backspace()
        case "act:return": submit()
        case "act:shift": shift.toggle()
        case "act:lang":
            lettersKind = lettersKind == .english ? .arabic : .english
            kind = lettersKind
            shift = false
        case "act:sym": kind = kind == .symbols ? lettersKind : .symbols
        case "act:mic": toggleDictation()
        case "act:close": dismiss()
        default: break
        }
    }

    func insert(_ text: String) {
        guard let target, !text.isEmpty else { return }
        switch target {
        case .webAddress, .assistant:
            draft += text
        case .webPage(let web):
            web.insertText(text)
            draft = String((draft + text).suffix(28))
        case .pc(let session):
            session.sendText(text)
            draft = String((draft + text).suffix(28))
        }
    }

    func backspace() {
        guard let target else { return }
        switch target {
        case .webAddress, .assistant:
            if !draft.isEmpty { draft.removeLast() }
        case .webPage(let web):
            web.pressKey("Backspace")
            if !draft.isEmpty { draft.removeLast() }
        case .pc(let session):
            session.sendKey("backspace")
            if !draft.isEmpty { draft.removeLast() }
        }
    }

    func submit() {
        guard let target else { return }
        switch target {
        case .webAddress(let web):
            web.navigate(to: draft)
            dismiss()
        case .assistant:
            let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            dismiss()
            if !question.isEmpty { onAssistantSubmit?(question) }
        case .webPage(let web):
            web.pressKey("Enter")
            draft = ""
        case .pc(let session):
            session.sendKey("enter")
            draft = ""
        }
    }

    // MARK: Dictation

    func toggleDictation() {
        if isDictating {
            speech.stop(deliver: true)
            return
        }
        isDictating = true
        let locale = dictationLocale
        Task { await speech.start(localeID: locale) }
    }
}
