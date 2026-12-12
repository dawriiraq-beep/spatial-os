import Observation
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
        DeviceApp("maps", "Maps", symbol: "map.fill", color: [0.2, 0.7, 0.4], web: "https://www.google.com/maps"),
        DeviceApp("spotify", "Spotify", symbol: "waveform", color: [0.1, 0.75, 0.35], web: "https://open.spotify.com"),
        DeviceApp("facebook", "Facebook", symbol: "person.2.fill", color: [0.1, 0.4, 0.9], web: "https://m.facebook.com"),
        DeviceApp("messenger", "Messenger", symbol: "bubble.left.and.bubble.right.fill", color: [0.3, 0.5, 1.0], web: "https://www.messenger.com"),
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
}

enum LauncherLayout {
    static let canvas = CGSize(width: 1000, height: 700)
    static let panelSize = SIMD2<Float>(1.0, 0.7)
    static let columns = 5
    static let rows = 3
    static var pageSize: Int { columns * rows }
    static let gridTop: CGFloat = 96
    static let cellWidth: CGFloat = 190
    static let cellHeight: CGFloat = 138
    static let gridLeft: CGFloat = (1000 - 190 * 5) / 2

    static func cellRect(_ index: Int) -> CGRect {
        let col = index % columns, row = index / columns
        return CGRect(x: gridLeft + CGFloat(col) * cellWidth, y: gridTop + CGFloat(row) * cellHeight,
                      width: cellWidth, height: cellHeight)
    }

    static func buttons(pageApps: [DeviceApp], hasPrev: Bool, hasNext: Bool) -> [PanelButton] {
        func norm(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX / canvas.width, y: r.minY / canvas.height, width: r.width / canvas.width, height: r.height / canvas.height)
        }
        var result = pageApps.enumerated().map { PanelButton(id: "app:\($1.id)", rect: norm(cellRect($0))) }
        result.append(PanelButton(id: "close", rect: norm(CGRect(x: 900, y: 0, width: 100, height: 90))))
        if hasPrev { result.append(PanelButton(id: "page-", rect: norm(CGRect(x: 20, y: 300, width: 80, height: 100)))) }
        if hasNext { result.append(PanelButton(id: "page+", rect: norm(CGRect(x: 900, y: 300, width: 80, height: 100)))) }
        return result
    }
}

struct LauncherArtworkState: Equatable {
    var pageApps: [DeviceApp]
    var page: Int
    var pageCount: Int

    var buttons: [PanelButton] {
        LauncherLayout.buttons(pageApps: pageApps, hasPrev: page > 0, hasNext: page < pageCount - 1)
    }
}

struct LauncherArtwork: View {
    let state: LauncherArtworkState

    var body: some View {
        let c = LauncherLayout.canvas
        ZStack(alignment: .topLeading) {
            HStack {
                Text("Apps · التطبيقات").font(.system(size: 34, weight: .semibold, design: .rounded))
                Spacer()
                Text("\(state.page + 1)/\(max(state.pageCount, 1))").font(.system(size: 22)).opacity(0.6)
                Image(systemName: "xmark").font(.system(size: 28, weight: .bold))
                    .frame(width: 60, height: 60).background(Circle().fill(Color.white.opacity(0.2)))
            }
            .padding(.horizontal, 30).padding(.top, 14)
            .frame(width: c.width)

            ForEach(Array(state.pageApps.enumerated()), id: \.offset) { index, app in
                let rect = LauncherLayout.cellRect(index)
                VStack(spacing: 8) {
                    Image(systemName: app.symbol)
                        .font(.system(size: 40, weight: .semibold))
                        .frame(width: 98, height: 98)
                        .background(Circle().fill(app.swiftUIColor.opacity(0.85)))
                        .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1.5))
                    Text(app.name).font(.system(size: 20, weight: .medium, design: .rounded)).lineLimit(1)
                }
                .position(x: rect.midX, y: rect.midY)
            }
            if state.pageApps.isEmpty {
                Text("No apps")
                    .font(.system(size: 26)).opacity(0.7).frame(width: c.width).position(x: c.width / 2, y: 300)
            }
            if state.page > 0 {
                Image(systemName: "chevron.left").font(.system(size: 44, weight: .bold)).position(x: 60, y: 350)
            }
            if state.page < state.pageCount - 1 {
                Image(systemName: "chevron.right").font(.system(size: 44, weight: .bold)).position(x: 940, y: 350)
            }
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }
}

/// Paged catalogue of embedded web apps for the launcher panel.
@MainActor
@Observable
final class DeviceAppLauncher {
    private(set) var page = 0
    let apps = DeviceAppCatalog.all

    var pageCount: Int { max((apps.count + LauncherLayout.pageSize - 1) / LauncherLayout.pageSize, 1) }

    var pageApps: [DeviceApp] {
        let start = page * LauncherLayout.pageSize
        guard start < apps.count else { return [] }
        return Array(apps[start..<min(start + LauncherLayout.pageSize, apps.count)])
    }

    var artworkState: LauncherArtworkState {
        LauncherArtworkState(pageApps: pageApps, page: page, pageCount: pageCount)
    }

    func app(id: String) -> DeviceApp? { apps.first { $0.id == id } }
    func nextPage() { if page < pageCount - 1 { page += 1 } }
    func previousPage() { if page > 0 { page -= 1 } }
}
