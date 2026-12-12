import Observation
import SwiftUI
import UIKit

/// An app the launcher knows about. `scheme` must be listed in `LSApplicationQueriesSchemes`
/// (Info.plist) for `canOpenURL` to report whether it is installed.
struct DeviceApp: Identifiable, Equatable {
    let id: String
    let name: String
    let scheme: String
    let symbol: String
    let color: [Double]                  // RGB 0…1
    /// Web version that can run in a 3D glass window (nil = native only).
    let webURL: String?
    /// Dedicated web surface (YouTube / TikTok …) when SpatialOS has one.
    let service: WebService?
    /// URL opened for the native app (defaults to `scheme://`).
    let nativeURL: String?

    init(_ id: String, _ name: String, scheme: String, symbol: String, color: [Double],
         web: String? = nil, service: WebService? = nil, native: String? = nil) {
        self.id = id
        self.name = name
        self.scheme = scheme
        self.symbol = symbol
        self.color = color
        self.webURL = web
        self.service = service
        self.nativeURL = native
    }

    var queryURL: URL? { URL(string: scheme.contains(":") ? scheme : scheme + "://") }
    var openURL: URL? { URL(string: nativeURL ?? (scheme + "://")) }
    var supportsWeb: Bool { webURL != nil || service != nil }
    var swiftUIColor: Color { Color(red: color[0], green: color[1], blue: color[2]) }
}

/// 40 well-known apps. Their schemes are mirrored in `project.yml` → `LSApplicationQueriesSchemes`.
enum DeviceAppCatalog {
    static let all: [DeviceApp] = [
        DeviceApp("whatsapp", "WhatsApp", scheme: "whatsapp", symbol: "message.fill", color: [0.15, 0.75, 0.35], web: "https://web.whatsapp.com"),
        DeviceApp("telegram", "Telegram", scheme: "tg", symbol: "paperplane.fill", color: [0.16, 0.6, 0.9], web: "https://web.telegram.org"),
        DeviceApp("instagram", "Instagram", scheme: "instagram", symbol: "camera.circle.fill", color: [0.85, 0.25, 0.5], service: .instagram),
        DeviceApp("youtube", "YouTube", scheme: "youtube", symbol: "play.rectangle.fill", color: [0.9, 0.1, 0.1], service: .youtube),
        DeviceApp("x", "X", scheme: "twitter", symbol: "at", color: [0.1, 0.1, 0.12], service: .x),
        DeviceApp("tiktok", "TikTok", scheme: "snssdk1233", symbol: "music.note", color: [0.05, 0.05, 0.08], service: .tiktok),
        DeviceApp("snapchat", "Snapchat", scheme: "snapchat", symbol: "ghost.fill", color: [0.98, 0.9, 0.1], web: "https://web.snapchat.com"),
        DeviceApp("maps", "Maps", scheme: "maps", symbol: "map.fill", color: [0.2, 0.7, 0.4], web: "https://www.google.com/maps"),
        DeviceApp("chrome", "Chrome", scheme: "googlechrome", symbol: "globe", color: [0.25, 0.5, 0.95], web: "https://www.google.com"),
        DeviceApp("spotify", "Spotify", scheme: "spotify", symbol: "waveform", color: [0.1, 0.75, 0.35], web: "https://open.spotify.com"),
        DeviceApp("appstore", "App Store", scheme: "itms-apps", symbol: "a.circle.fill", color: [0.2, 0.5, 1.0]),
        DeviceApp("notes", "Notes", scheme: "mobilenotes", symbol: "note.text", color: [0.98, 0.8, 0.2]),
        DeviceApp("photos", "Photos", scheme: "photos-redirect", symbol: "photo.fill", color: [0.95, 0.5, 0.3]),
        DeviceApp("shortcuts", "Shortcuts", scheme: "shortcuts", symbol: "square.stack.3d.up.fill", color: [0.6, 0.3, 0.9]),
        DeviceApp("settings", "Settings", scheme: "App-Prefs", symbol: "gearshape.fill", color: [0.5, 0.5, 0.55], native: "App-Prefs:root"),
        DeviceApp("facebook", "Facebook", scheme: "fb", symbol: "f.cursive.circle.fill", color: [0.1, 0.4, 0.9], web: "https://m.facebook.com"),
        DeviceApp("messenger", "Messenger", scheme: "fb-messenger", symbol: "bubble.left.and.bubble.right.fill", color: [0.3, 0.5, 1.0], web: "https://www.messenger.com"),
        DeviceApp("linkedin", "LinkedIn", scheme: "linkedin", symbol: "briefcase.fill", color: [0.1, 0.4, 0.7], web: "https://www.linkedin.com"),
        DeviceApp("reddit", "Reddit", scheme: "reddit", symbol: "bubble.left.fill", color: [1.0, 0.35, 0.1], web: "https://www.reddit.com"),
        DeviceApp("discord", "Discord", scheme: "discord", symbol: "gamecontroller.fill", color: [0.35, 0.4, 0.95], web: "https://discord.com/app"),
        DeviceApp("netflix", "Netflix", scheme: "nflx", symbol: "film.fill", color: [0.8, 0.05, 0.1], web: "https://www.netflix.com"),
        DeviceApp("googlemaps", "Google Maps", scheme: "comgooglemaps", symbol: "mappin.circle.fill", color: [0.9, 0.3, 0.25], web: "https://www.google.com/maps"),
        DeviceApp("waze", "Waze", scheme: "waze", symbol: "car.fill", color: [0.3, 0.75, 0.95], web: "https://www.waze.com/live-map"),
        DeviceApp("uber", "Uber", scheme: "uber", symbol: "car.side.fill", color: [0.08, 0.08, 0.1], web: "https://m.uber.com"),
        DeviceApp("slack", "Slack", scheme: "slack", symbol: "number", color: [0.4, 0.15, 0.45], web: "https://app.slack.com"),
        DeviceApp("zoom", "Zoom", scheme: "zoomus", symbol: "video.fill", color: [0.15, 0.45, 0.95], web: "https://zoom.us/join"),
        DeviceApp("teams", "Teams", scheme: "msteams", symbol: "person.3.fill", color: [0.35, 0.35, 0.75], web: "https://teams.microsoft.com"),
        DeviceApp("skype", "Skype", scheme: "skype", symbol: "phone.bubble.fill", color: [0.0, 0.6, 0.9], web: "https://web.skype.com"),
        DeviceApp("messages", "Messages", scheme: "sms", symbol: "text.bubble.fill", color: [0.2, 0.8, 0.35]),
        DeviceApp("facetime", "FaceTime", scheme: "facetime", symbol: "video.circle.fill", color: [0.2, 0.75, 0.35]),
        DeviceApp("music", "Music", scheme: "music", symbol: "music.quarternote.3", color: [0.95, 0.2, 0.35], web: "https://music.apple.com"),
        DeviceApp("podcasts", "Podcasts", scheme: "podcasts", symbol: "mic.circle.fill", color: [0.7, 0.3, 0.9], web: "https://podcasts.apple.com"),
        DeviceApp("reminders", "Reminders", scheme: "x-apple-reminderapp", symbol: "checklist", color: [0.95, 0.4, 0.3]),
        DeviceApp("calendar", "Calendar", scheme: "calshow", symbol: "calendar", color: [0.95, 0.3, 0.3]),
        DeviceApp("gmail", "Gmail", scheme: "googlegmail", symbol: "envelope.fill", color: [0.85, 0.25, 0.2], web: "https://mail.google.com"),
        DeviceApp("outlook", "Outlook", scheme: "ms-outlook", symbol: "envelope.badge.fill", color: [0.1, 0.45, 0.85], web: "https://outlook.live.com"),
        DeviceApp("pinterest", "Pinterest", scheme: "pinterest", symbol: "pin.fill", color: [0.85, 0.1, 0.2], web: "https://www.pinterest.com"),
        DeviceApp("twitch", "Twitch", scheme: "twitch", symbol: "tv.fill", color: [0.55, 0.3, 0.95], web: "https://www.twitch.tv"),
        DeviceApp("shazam", "Shazam", scheme: "shazam", symbol: "shazam.logo.fill", color: [0.1, 0.5, 1.0]),
        DeviceApp("phone", "Phone", scheme: "tel", symbol: "phone.fill", color: [0.2, 0.75, 0.35])
    ]

    /// Schemes to declare under `LSApplicationQueriesSchemes` in project.yml (max 50 allowed by iOS).
    static var schemes: [String] { all.map(\.scheme) }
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

    static func buttons(pageApps: [DeviceApp], hasPrev: Bool, hasNext: Bool, hasSelection: Bool) -> [PanelButton] {
        func norm(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX / canvas.width, y: r.minY / canvas.height, width: r.width / canvas.width, height: r.height / canvas.height)
        }
        var result = pageApps.enumerated().map { PanelButton(id: "app:\($1.id)", rect: norm(cellRect($0))) }
        result.append(PanelButton(id: "close", rect: norm(CGRect(x: 900, y: 0, width: 100, height: 90))))
        if hasPrev { result.append(PanelButton(id: "page-", rect: norm(CGRect(x: 20, y: 300, width: 80, height: 100)))) }
        if hasNext { result.append(PanelButton(id: "page+", rect: norm(CGRect(x: 900, y: 300, width: 80, height: 100)))) }
        if hasSelection {
            result.append(PanelButton(id: "open3d", rect: norm(CGRect(x: 90, y: 560, width: 400, height: 90))))
            result.append(PanelButton(id: "native", rect: norm(CGRect(x: 510, y: 560, width: 400, height: 90))))
        }
        return result
    }
}

struct LauncherArtworkState: Equatable {
    var pageApps: [DeviceApp]
    var page: Int
    var pageCount: Int
    var selected: DeviceApp?

    var buttons: [PanelButton] {
        LauncherLayout.buttons(pageApps: pageApps, hasPrev: page > 0, hasNext: page < pageCount - 1,
                               hasSelection: selected != nil)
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
                let selected = state.selected?.id == app.id
                VStack(spacing: 8) {
                    Image(systemName: app.symbol)
                        .font(.system(size: 40, weight: .semibold))
                        .frame(width: 98, height: 98)
                        .background(Circle().fill(app.swiftUIColor.opacity(0.85)))
                        .overlay(Circle().stroke(Color.white.opacity(selected ? 0.95 : 0.35), lineWidth: selected ? 4 : 1.5))
                        .scaleEffect(selected ? 1.08 : 1)
                    Text(app.name).font(.system(size: 20, weight: .medium, design: .rounded)).lineLimit(1)
                }
                .position(x: rect.midX, y: rect.midY)
            }
            if state.pageApps.isEmpty {
                Text("No supported apps found on this iPhone")
                    .font(.system(size: 26)).opacity(0.7).frame(width: c.width).position(x: c.width / 2, y: 300)
            }
            if state.page > 0 {
                Image(systemName: "chevron.left").font(.system(size: 44, weight: .bold)).position(x: 60, y: 350)
            }
            if state.page < state.pageCount - 1 {
                Image(systemName: "chevron.right").font(.system(size: 44, weight: .bold)).position(x: 940, y: 350)
            }
            if let app = state.selected {
                HStack(spacing: 20) {
                    Text("Open in glasses · 3D Window")
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .frame(width: 400, height: 90)
                        .background(Capsule().fill(Color.white.opacity(app.supportsWeb ? 0.3 : 0.08)))
                        .opacity(app.supportsWeb ? 1 : 0.4)
                    Text("Open native app")
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .frame(width: 400, height: 90)
                        .background(Capsule().fill(Color.cyan.opacity(0.4)))
                }
                .frame(width: c.width)
                .position(x: c.width / 2, y: 605)
            }
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }
}

/// Finds which catalogue apps are installed (`canOpenURL`) and opens them natively or as 3D windows.
@MainActor
@Observable
final class DeviceAppLauncher {
    private(set) var installed: [DeviceApp] = []
    private(set) var page = 0
    private(set) var selected: DeviceApp?

    var pageCount: Int { max((installed.count + LauncherLayout.pageSize - 1) / LauncherLayout.pageSize, 1) }

    var pageApps: [DeviceApp] {
        let start = page * LauncherLayout.pageSize
        guard start < installed.count else { return [] }
        return Array(installed[start..<min(start + LauncherLayout.pageSize, installed.count)])
    }

    var artworkState: LauncherArtworkState {
        LauncherArtworkState(pageApps: pageApps, page: page, pageCount: pageCount, selected: selected)
    }

    func buttons() -> [PanelButton] {
        LauncherLayout.buttons(pageApps: pageApps, hasPrev: page > 0, hasNext: page < pageCount - 1,
                               hasSelection: selected != nil)
    }

    /// Re-scans the device. Apps whose scheme is not declared in Info.plist report as not installed.
    func refresh() {
        installed = DeviceAppCatalog.all.filter { app in
            guard let url = app.queryURL else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
        page = min(page, pageCount - 1)
        if let s = selected, !installed.contains(s) { selected = nil }
    }

    func select(id: String) { selected = installed.first { $0.id == id } }
    func nextPage() { if page < pageCount - 1 { page += 1; selected = nil } }
    func previousPage() { if page > 0 { page -= 1; selected = nil } }

    func openNative(_ app: DeviceApp) {
        guard let url = app.openURL else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}
