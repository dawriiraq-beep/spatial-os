import Foundation
import Observation
import UIKit

/// Connection lifecycle for one PC mirror: QR payload → TCP → HEVC → window content,
/// plus input forwarding and two-way clipboard sync.
@MainActor
@Observable
final class MirrorSession {
    enum State: Equatable {
        case idle
        case connecting(String)
        case connected(String)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var latencyMilliseconds: Double?
    private(set) var hostInfo: HostHello?

    @ObservationIgnored private var client: MirrorClient?
    @ObservationIgnored private(set) var content: MirrorWindowContent?
    @ObservationIgnored var onConnected: (@MainActor (MirrorWindowContent) -> Void)?
    @ObservationIgnored var onDisconnected: (@MainActor () -> Void)?

    @ObservationIgnored private var clipboardTask: Task<Void, Never>?
    @ObservationIgnored private var lastChangeCount = UIPasteboard.general.changeCount
    @ObservationIgnored private var lastSyncedHash: Int?

    var isActive: Bool {
        switch state {
        case .connecting, .connected: return true
        case .idle, .failed: return false
        }
    }

    @discardableResult
    func connect(qrPayload: String) -> Bool {
        guard let endpoint = MirrorEndpoint(qrPayload: qrPayload) else {
            state = .failed("That QR code is not a SpatialOS host code.")
            return false
        }
        disconnect()
        state = .connecting(endpoint.name)
        let client = MirrorClient(endpoint: endpoint, deviceName: UIDevice.current.name) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        self.client = client
        client.start()
        return true
    }

    func disconnect() {
        clipboardTask?.cancel()
        clipboardTask = nil
        let hadWindow = content != nil
        client?.stop()
        client = nil
        content = nil
        hostInfo = nil
        latencyMilliseconds = nil
        if case .failed = state {} else { state = .idle }
        if hadWindow { onDisconnected?() }
    }

    /// Called by the window content when the user closes the mirror window.
    func windowClosed() {
        guard content != nil else { return }
        content = nil
        disconnect()
    }

    // MARK: Input

    func send(_ event: MirrorInputEvent) { client?.send(input: event) }

    func sendText(_ text: String) { send(.text(text)) }

    func sendKey(_ code: String, modifiers: [String] = []) {
        for m in modifiers { send(.key(m, down: true)) }
        send(.keyTap(code))
        for m in modifiers.reversed() { send(.key(m, down: false)) }
    }

    // MARK: Events

    private func handle(_ event: MirrorClient.Event) {
        switch event {
        case .connecting(let host):
            if case .connecting(let name) = state { state = .connecting("\(name) (\(host))") }
        case .connected(let hello):
            guard let client else { return }
            hostInfo = hello
            state = .connected(hello.hostName)
            do {
                let window = try MirrorWindowContent(session: self, client: client, hello: hello)
                content = window
                onConnected?(window)
                startClipboardSync()
            } catch {
                state = .failed("Could not create the mirror surface: \(error.localizedDescription)")
                client.stop()
                self.client = nil
            }
        case .clipboard(let text):
            lastSyncedHash = text.hashValue
            UIPasteboard.general.string = text
            lastChangeCount = UIPasteboard.general.changeCount
        case .latency(let ms):
            latencyMilliseconds = ms
        case .warning:
            break
        case .disconnected(let reason):
            let hadWindow = content != nil
            clipboardTask?.cancel()
            clipboardTask = nil
            client = nil
            content = nil
            hostInfo = nil
            latencyMilliseconds = nil
            if let reason, !reason.isEmpty, !hadWindow || reason != "client closed" {
                state = .failed(reason)
            } else {
                state = .idle
            }
            if hadWindow { onDisconnected?() }
        }
    }

    // MARK: Clipboard sync

    private func startClipboardSync() {
        clipboardTask?.cancel()
        lastChangeCount = UIPasteboard.general.changeCount
        clipboardTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, !Task.isCancelled else { return }
                self.pollClipboard()
            }
        }
    }

    private func pollClipboard() {
        guard UIApplication.shared.applicationState == .active else { return }
        let board = UIPasteboard.general
        guard board.changeCount != lastChangeCount else { return }
        lastChangeCount = board.changeCount
        guard board.hasStrings, let text = board.string, !text.isEmpty, text.utf8.count < 1_000_000 else { return }
        guard text.hashValue != lastSyncedHash else { return }
        lastSyncedHash = text.hashValue
        client?.send(clipboard: text)
    }
}
