import Foundation
import Observation
import SwiftUI
@preconcurrency import Translation

/// Bridges Apple's on-device Translation framework (which only vends sessions through a SwiftUI
/// modifier) to async/await. `TranslationHost` must be present in the view hierarchy.
@MainActor
@Observable
final class TranslationBroker {
    private(set) var configuration: TranslationSession.Configuration?
    private(set) var pendingText = ""
    @ObservationIgnored private var continuation: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var timeout: Task<Void, Never>?

    /// Translates `text` into `target`; returns nil when translation is unavailable.
    func translate(_ text: String, to target: Locale.Language) async -> String? {
        finish(nil)   // cancel any previous job
        pendingText = text
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            continuation = cont
            configuration = nil
            configuration = TranslationSession.Configuration(source: nil, target: target)
            timeout?.cancel()
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled else { return }
                self?.finish(nil)
            }
        }
    }

    /// Runs the pending job on the main actor. `session` never leaves the main actor.
    func run(session: TranslationSession) async {
        let text = pendingText
        guard !text.isEmpty else { return }
        let result = try? await session.translate(text).targetText
        finish(result)
    }

    func finish(_ result: String?) {
        timeout?.cancel()
        timeout = nil
        continuation?.resume(returning: result)
        continuation = nil
        pendingText = ""
    }
}

/// Invisible view that hosts the `translationTask` for the broker.
struct TranslationHost: View {
    let broker: TranslationBroker

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .translationTask(broker.configuration) { @MainActor session in
                await broker.run(session: session)
            }
    }
}
