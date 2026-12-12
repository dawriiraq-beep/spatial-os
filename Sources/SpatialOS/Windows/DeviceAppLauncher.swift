import SwiftUI

/// An app the launcher can open. Every app runs inside SpatialOS as an embedded 3D web window —
/// nothing here leaves the app (no `UIApplication.open`, no custom URL schemes).
struct DeviceApp: Identifiable, Equatable {
    let id: String
    let name: String
    let symbol: String
    let color: [Double]                  // RGB 0…1
    /// Dedicated web surface (YouTube / TikTok …) when SpatialOS has one.
    let service: WebService?
    let webURL: String?

    init(_ id: String, _ name: String, symbol: String, color: [Double], web: String? = nil, service: WebService? = nil) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.color = color
        self.webURL = web
        self.service = service
    }

    var swiftUIColor: Color { Color(red: color[0], green: color[1], blue: color[2]) }
}

enum DeviceAppCatalog {
    static let all: [DeviceApp] = [
        DeviceApp("youtube", "YouTube", symbol: "play.rectangle.fill", color: [0.9, 0.1, 0.1], service: .youtube),
        DeviceApp("instagram", "Instagram", symbol: "camera.circle.fill", color: [0.85, 0.25, 0.5], service: .instagram),
        DeviceApp("tiktok", "TikTok", symbol: "music.note", color: [0.05, 0.05, 0.08], service: .tiktok),
        DeviceApp("x", "X", symbol: "at", color: [0.1, 0.1, 0.12], service: .x),
        DeviceApp("browser", "Browser", symbol: "safari.fill", color: [0.2, 0.5, 0.95], service: .browser),
        DeviceApp("chatgpt", "ChatGPT", symbol: "sparkles", color: [0.1, 0.6, 0.5], service: .chatgpt),
        DeviceApp("whatsapp", "WhatsApp", symbol: "message.fill", color: [0.15, 0.75, 0.35], service: .whatsapp),
        DeviceApp("telegram", "Telegram", symbol: "paperplane.fill", color: [0.16, 0.6, 0.9], web: "https://web.telegram.org"),
        DeviceApp("snapchat", "Snapchat", symbol: "ghost.fill", color: [0.98, 0.85, 0.1], web: "https://web.snapchat.com"),
        DeviceApp("maps", "Maps", symbol: "map.fill", color: [0.2, 0.7, 0.4], service: .maps),
        DeviceApp("spotify", "Spotify", symbol: "waveform", color: [0.1, 0.75, 0.35], web: "https://open.spotify.com"),
        DeviceApp("facebook", "Facebook", symbol: "person.2.fill", color: [0.1, 0.4, 0.9], web: "https://m.facebook.com"),
        DeviceApp("messenger", "Messenger", symbol: "bubble.left.and.bubble.right.fill", color: [0.3, 0.5, 1.0], service: .messenger),
        DeviceApp("linkedin", "LinkedIn", symbol: "briefcase.fill", color: [0.1, 0.4, 0.7], web: "https://www.linkedin.com"),
        DeviceApp("reddit", "Reddit", symbol: "bubble.left.fill", color: [1.0, 0.35, 0.1], web: "https://www.reddit.com"),
        DeviceApp("discord", "Discord", symbol: "gamecontroller.fill", color: [0.35, 0.4, 0.95], web: "https://discord.com/app"),
        DeviceApp("netflix", "Netflix", symbol: "film.fill", color: [0.8, 0.05, 0.1], web: "https://www.netflix.com"),
        DeviceApp("twitch", "Twitch", symbol: "tv.fill", color: [0.55, 0.3, 0.95], web: "https://www.twitch.tv"),
        DeviceApp("gmail", "Gmail", symbol: "envelope.fill", color: [0.85, 0.25, 0.2], web: "https://mail.google.com"),
        DeviceApp("outlook", "Outlook", symbol: "envelope.badge.fill", color: [0.1, 0.45, 0.85], web: "https://outlook.live.com"),
        DeviceApp("pinterest", "Pinterest", symbol: "pin.fill", color: [0.85, 0.1, 0.2], web: "https://www.pinterest.com"),
        DeviceApp("slack", "Slack", symbol: "number", color: [0.4, 0.15, 0.45], web: "https://app.slack.com"),
        DeviceApp("teams", "Teams", symbol: "person.3.fill", color: [0.35, 0.35, 0.75], web: "https://teams.microsoft.com"),
        DeviceApp("music", "Apple Music", symbol: "music.quarternote.3", color: [0.95, 0.2, 0.35], web: "https://music.apple.com"),
        DeviceApp("podcasts", "Podcasts", symbol: "mic.circle.fill", color: [0.7, 0.3, 0.9], web: "https://podcasts.apple.com"),
        DeviceApp("waze", "Waze", symbol: "car.fill", color: [0.3, 0.75, 0.95], web: "https://www.waze.com/live-map")
    ]

    static func app(id: String) -> DeviceApp? { all.first { $0.id == id } }
}
