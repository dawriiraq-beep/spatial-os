import Foundation

/// Wire protocol shared with the Rust PC host (`pc-host/src/protocol.rs`).
///
/// Every message is `[type: u8][length: u32 big-endian][payload]`.
enum MirrorMessageType: UInt8 {
    case clientHello = 0x01      // phone → host   JSON ClientHello
    case hostHello = 0x02        // host  → phone  JSON HostHello
    case video = 0x03            // host  → phone  [pts_us: u64 BE][flags: u8][Annex-B HEVC access unit]
    case input = 0x04            // phone → host   JSON MirrorInputEvent
    case clipboard = 0x05        // both           UTF-8 text
    case ping = 0x06             // both           [timestamp_us: u64 BE]
    case pong = 0x07             // both           echoes ping payload
    case requestKeyframe = 0x08  // phone → host   empty
    case bye = 0x09              // both           UTF-8 reason
}

struct ClientHello: Codable, Sendable {
    var token: String
    var name: String
    var maxWidth: Int
    var maxHeight: Int
    var fps: Int
}

struct HostHello: Codable, Sendable {
    var width: Int
    var height: Int
    var fps: Int
    var codec: String
    var hostName: String
}

/// Input event forwarded to the PC. Coordinates for `move`/`click`/`down`/`up` are normalized (0…1)
/// over the mirrored display; `rel` carries pixel deltas for trackpad mode.
struct MirrorInputEvent: Codable, Sendable {
    var t: String
    var x: Double?
    var y: Double?
    var dx: Double?
    var dy: Double?
    var b: String?
    var n: Int?
    var code: String?
    var down: Bool?
    var s: String?

    static func move(x: Double, y: Double) -> Self { .init(t: "move", x: x, y: y) }
    static func relative(dx: Double, dy: Double) -> Self { .init(t: "rel", dx: dx, dy: dy) }
    static func button(_ name: String, down: Bool) -> Self { .init(t: "button", b: name, down: down) }
    static func click(_ name: String = "left", count: Int = 1) -> Self { .init(t: "click", b: name, n: count) }
    static func scroll(dx: Double, dy: Double) -> Self { .init(t: "scroll", dx: dx, dy: dy) }
    static func key(_ code: String, down: Bool) -> Self { .init(t: "key", code: code, down: down) }
    static func keyTap(_ code: String) -> Self { .init(t: "key", code: code) }
    static func text(_ value: String) -> Self { .init(t: "text", s: value) }
}

/// Parsed content of the QR code printed by the PC host:
/// `spatialos://connect?h=192.168.1.20,10.0.0.5&p=47800&k=<token>&n=<name>`
struct MirrorEndpoint: Sendable, Equatable {
    var hosts: [String]
    var port: UInt16
    var token: String
    var name: String

    init?(qrPayload: String) {
        guard let comps = URLComponents(string: qrPayload.trimmingCharacters(in: .whitespacesAndNewlines)),
              comps.scheme == "spatialos", comps.host == "connect" else { return nil }
        let items = comps.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let h = value("h"), let p = value("p"), let port = UInt16(p), let k = value("k"), !k.isEmpty else { return nil }
        let hosts = h.split(separator: ",").map(String.init).filter { !$0.isEmpty }
        guard !hosts.isEmpty else { return nil }
        self.hosts = hosts
        self.port = port
        self.token = k
        self.name = value("n") ?? "PC"
    }
}

/// Incremental parser for the length-prefixed stream.
struct MirrorFrameParser: Sendable {
    private var buffer = Data()
    static let maxPayload = 64 * 1024 * 1024

    enum ParseError: Error { case oversizedPayload, unknownType(UInt8) }

    mutating func append(_ data: Data) { buffer.append(data) }

    mutating func next() throws -> (MirrorMessageType, Data)? {
        guard buffer.count >= 5 else { return nil }
        let base = buffer.startIndex
        let rawType = buffer[base]
        let length = Int(buffer[base + 1]) << 24 | Int(buffer[base + 2]) << 16 | Int(buffer[base + 3]) << 8 | Int(buffer[base + 4])
        guard length <= Self.maxPayload else { throw ParseError.oversizedPayload }
        guard buffer.count >= 5 + length else { return nil }
        let payload = buffer.subdata(in: (base + 5)..<(base + 5 + length))
        buffer.removeSubrange(base..<(base + 5 + length))
        guard let type = MirrorMessageType(rawValue: rawType) else { throw ParseError.unknownType(rawType) }
        return (type, payload)
    }
}

enum MirrorFraming {
    static func encode(_ type: MirrorMessageType, payload: Data = Data()) -> Data {
        var out = Data(capacity: 5 + payload.count)
        out.append(type.rawValue)
        let n = UInt32(payload.count)
        out.append(UInt8((n >> 24) & 0xFF))
        out.append(UInt8((n >> 16) & 0xFF))
        out.append(UInt8((n >> 8) & 0xFF))
        out.append(UInt8(n & 0xFF))
        out.append(payload)
        return out
    }
}
