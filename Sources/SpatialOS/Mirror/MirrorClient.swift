import Foundation
@preconcurrency import Network
import UIKit

/// Low-latency TCP receiver for the PC host stream. Decodes HEVC on a dedicated serial queue and
/// publishes the newest frame through `mailbox`.
final class MirrorClient: @unchecked Sendable {
    enum Event: Sendable {
        case connecting(host: String)
        case connected(HostHello)
        case clipboard(String)
        case latency(milliseconds: Double)
        case warning(String)
        case disconnected(reason: String?)
    }

    let mailbox = FrameMailbox()
    private let endpoint: MirrorEndpoint
    private let deviceName: String
    private let handler: @Sendable (Event) -> Void
    private let queue = DispatchQueue(label: "com.spatialos.mirror.net", qos: .userInteractive)

    // Everything below is confined to `queue`.
    private var connection: NWConnection?
    private var parser = MirrorFrameParser()
    private var decoder: HEVCDecoder?
    private var hostIndex = 0
    private var finished = false
    private var connectedOnce = false
    private var pingTimer: DispatchSourceTimer?
    private var lastKeyframeRequest: DispatchTime = .now()
    private var connectTimeout: DispatchWorkItem?
    private var connectAttempt = 0

    init(endpoint: MirrorEndpoint, deviceName: String, handler: @escaping @Sendable (Event) -> Void) {
        self.endpoint = endpoint
        self.deviceName = deviceName
        self.handler = handler
    }

    func start() {
        queue.async { [self] in
            finished = false
            connect(hostIndex: 0)
        }
    }

    func stop() {
        queue.async { [self] in
            guard !finished else { return }
            if connectedOnce {
                send(.bye, payload: Data("client closed".utf8))
            }
            teardown(reason: nil, notify: true)
        }
    }

    // MARK: Sending

    func send(input event: MirrorInputEvent) {
        guard let data = try? JSONEncoder().encode(event) else { return }
        queue.async { [self] in send(.input, payload: data) }
    }

    func send(clipboard text: String) {
        queue.async { [self] in send(.clipboard, payload: Data(text.utf8)) }
    }

    private func send(_ type: MirrorMessageType, payload: Data = Data()) {
        guard let connection, !finished else { return }
        connection.send(content: MirrorFraming.encode(type, payload: payload),
                        completion: .contentProcessed { _ in })
    }

    // MARK: Connection

    private func connect(hostIndex index: Int) {
        guard !finished else { return }
        guard index < endpoint.hosts.count else {
            teardown(reason: "Could not reach \(endpoint.name). Make sure the phone and PC are on the same network.", notify: true)
            return
        }
        hostIndex = index
        let host = endpoint.hosts[index]
        handler(.connecting(host: host))

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.connectionTimeout = 4
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .interactiveVideo
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else {
            teardown(reason: "Invalid port", notify: true)
            return
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: port, using: params)
        connection = conn
        parser = MirrorFrameParser()

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.connectTimeout?.cancel()
                self.sendClientHello()
                self.receive(on: conn)
            case .failed(let error):
                if self.connectedOnce {
                    self.teardown(reason: error.localizedDescription, notify: true)
                } else {
                    conn.cancel()
                    self.connect(hostIndex: self.hostIndex + 1)
                }
            case .waiting:
                break
            case .cancelled:
                break
            default:
                break
            }
        }
        connectAttempt += 1
        let attempt = connectAttempt
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.connectAttempt == attempt, !self.connectedOnce, !self.finished else { return }
            self.connection?.cancel()
            self.connect(hostIndex: self.hostIndex + 1)
        }
        connectTimeout = timeout
        queue.asyncAfter(deadline: .now() + 5, execute: timeout)
        conn.start(queue: queue)
    }

    private func sendClientHello() {
        let hello = ClientHello(token: endpoint.token, name: deviceName, maxWidth: 3840, maxHeight: 2160, fps: 120)
        guard let data = try? JSONEncoder().encode(hello) else { return }
        send(.clientHello, payload: data)
    }

    private func receive(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.connection === conn else { return }
            if let data, !data.isEmpty {
                self.parser.append(data)
                self.drain()
            }
            if let error {
                self.teardown(reason: error.localizedDescription, notify: true)
                return
            }
            if isComplete {
                self.teardown(reason: self.connectedOnce ? "The PC closed the connection." : "Connection refused.", notify: true)
                return
            }
            self.receive(on: conn)
        }
    }

    private func drain() {
        do {
            while let (type, payload) = try parser.next() {
                handle(type, payload)
                if finished { return }
            }
        } catch {
            teardown(reason: "Protocol error: \(error)", notify: true)
        }
    }

    private func handle(_ type: MirrorMessageType, _ payload: Data) {
        switch type {
        case .hostHello:
            guard let hello = try? JSONDecoder().decode(HostHello.self, from: payload) else {
                teardown(reason: "Invalid host hello", notify: true)
                return
            }
            connectedOnce = true
            decoder = HEVCDecoder(
                mailbox: mailbox,
                onError: { [handler] message in handler(.warning(message)) },
                onNeedKeyframe: { [weak self] in self?.requestKeyframe() })
            startPing()
            handler(.connected(hello))
        case .video:
            guard payload.count > 9, let decoder else { return }
            let base = payload.startIndex
            var pts: UInt64 = 0
            for i in 0..<8 { pts = (pts << 8) | UInt64(payload[base + i]) }
            decoder.decode(accessUnit: payload.subdata(in: (base + 9)..<payload.endIndex), ptsMicroseconds: Int64(bitPattern: pts))
        case .clipboard:
            if let text = String(data: payload, encoding: .utf8) { handler(.clipboard(text)) }
        case .ping:
            send(.pong, payload: payload)
        case .pong:
            if payload.count == 8 {
                var sent: UInt64 = 0
                for byte in payload { sent = (sent << 8) | UInt64(byte) }
                let now = DispatchTime.now().uptimeNanoseconds / 1000
                if now >= sent { handler(.latency(milliseconds: Double(now - sent) / 1000.0)) }
            }
        case .bye:
            teardown(reason: String(data: payload, encoding: .utf8), notify: true)
        case .clientHello, .input, .requestKeyframe:
            break
        }
    }

    private func requestKeyframe() {
        queue.async { [self] in
            let now = DispatchTime.now()
            guard now.uptimeNanoseconds - lastKeyframeRequest.uptimeNanoseconds > 250_000_000 else { return }
            lastKeyframeRequest = now
            send(.requestKeyframe)
        }
    }

    private func startPing() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            var t = DispatchTime.now().uptimeNanoseconds / 1000
            var bytes = [UInt8](repeating: 0, count: 8)
            for i in stride(from: 7, through: 0, by: -1) { bytes[i] = UInt8(t & 0xFF); t >>= 8 }
            self.send(.ping, payload: Data(bytes))
        }
        pingTimer = timer
        timer.resume()
    }

    private func teardown(reason: String?, notify: Bool) {
        guard !finished else { return }
        finished = true
        connectTimeout?.cancel()
        pingTimer?.cancel()
        pingTimer = nil
        decoder?.invalidate()
        decoder = nil
        connection?.cancel()
        connection = nil
        mailbox.reset()
        if notify { handler(.disconnected(reason: reason)) }
    }
}
