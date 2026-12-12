import Foundation
import simd

/// Embedded web apps. Raw values are persisted in the saved layout — never rename them.
/// Case order is the order shown in the app library.
enum WebService: String, Codable, CaseIterable, Sendable, Identifiable {
    case youtube, instagram, tiktok, x, maps, messenger, whatsapp, chatgpt, browser, claude, gemini

    var id: String { rawValue }

    var title: String {
        switch self {
        case .youtube: return "YouTube"
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .x: return "X"
        case .maps: return "Maps"
        case .messenger: return "Messenger"
        case .whatsapp: return "WhatsApp"
        case .chatgpt: return "ChatGPT"
        case .browser: return "Browser"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        }
    }

    /// Label on the Arabic launcher.
    var arabicTitle: String {
        switch self {
        case .youtube: return "يوتيوب"
        case .instagram: return "إنستغرام"
        case .tiktok: return "تيك توك"
        case .x: return "إكس"
        case .maps: return "الخرائط"
        case .messenger: return "ماسنجر"
        case .whatsapp: return "واتساب"
        case .chatgpt: return "ChatGPT"
        case .browser: return "المتصفح"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        }
    }

    var symbol: String {
        switch self {
        case .youtube: return "play.rectangle.fill"
        case .instagram: return "camera.fill"
        case .tiktok: return "music.note"
        case .x: return "at"
        case .maps: return "map.fill"
        case .messenger: return "bubble.left.and.bubble.right.fill"
        case .whatsapp: return "phone.bubble.left.fill"
        case .chatgpt: return "bubble.left.and.text.bubble.right.fill"
        case .browser: return "safari.fill"
        case .claude: return "sparkles"
        case .gemini: return "wand.and.stars"
        }
    }

    /// Full HTTPS entry point of each web app.
    var homeURL: URL {
        let string: String
        switch self {
        case .youtube: string = "https://www.youtube.com/"
        case .instagram: string = "https://www.instagram.com/"
        case .tiktok: string = "https://www.tiktok.com/foryou"
        case .x: string = "https://x.com/home"
        case .maps: string = "https://www.google.com/maps/"
        case .messenger: string = "https://www.messenger.com/"
        case .whatsapp: string = "https://web.whatsapp.com/"
        case .chatgpt: string = "https://chatgpt.com/"
        case .browser: string = "https://www.google.com/"
        case .claude: string = "https://claude.ai/new"
        case .gemini: string = "https://gemini.google.com/app"
        }
        return URL(string: string) ?? URL(fileURLWithPath: "/")
    }

    /// CSS-pixel viewport the page is laid out in — the hidden `WKWebView`'s real frame. Landscape apps use
    /// 960×600 (snapshots and textures are then 1:1, ≤ 960 px wide); the portrait feeds keep their phone
    /// shape so their mobile layouts are not squeezed into a landscape box.
    var viewport: CGSize {
        switch self {
        case .youtube, .browser, .maps, .chatgpt, .whatsapp, .messenger, .claude, .gemini:
            return CGSize(width: 960, height: 600)
        case .tiktok, .instagram: return CGSize(width: 540, height: 960)
        case .x: return CGSize(width: 640, height: 960)
        }
    }

    /// Desktop layout for apps that block or degrade mobile Safari (WhatsApp Web, Messenger, ChatGPT,
    /// Maps, TikTok's app-install wall); mobile layout for the portrait feeds (Instagram, X).
    var prefersDesktop: Bool {
        switch self {
        case .youtube, .browser, .chatgpt, .whatsapp, .messenger, .maps, .tiktok, .claude, .gemini: return true
        case .instagram, .x: return false
        }
    }

    /// Current Safari identity matching the layout (desktop macOS Safari or iPhone Safari, iOS 18).
    var userAgent: String {
        if prefersDesktop {
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15"
        }
        return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
    }

    /// Default panel width in meters.
    var defaultWidth: Float {
        switch self {
        case .youtube, .browser, .maps: return 0.96
        case .chatgpt, .whatsapp, .messenger, .claude, .gemini: return 0.92
        case .tiktok, .instagram, .x: return 0.52
        }
    }

    /// Brand tint (sRGB 0…1) used sparingly for glass icon highlights.
    var tint: SIMD3<Double> {
        switch self {
        case .youtube: return SIMD3(1.0, 0.22, 0.22)
        case .instagram: return SIMD3(0.93, 0.33, 0.62)
        case .tiktok: return SIMD3(0.25, 0.92, 0.92)
        case .x: return SIMD3(0.85, 0.87, 0.92)
        case .maps: return SIMD3(0.30, 0.80, 0.45)
        case .messenger: return SIMD3(0.45, 0.45, 1.0)
        case .whatsapp: return SIMD3(0.25, 0.85, 0.45)
        case .chatgpt: return SIMD3(0.35, 0.85, 0.70)
        case .browser: return SIMD3(0.35, 0.65, 1.0)
        case .claude: return SIMD3(0.85, 0.47, 0.34)
        case .gemini: return SIMD3(0.45, 0.55, 1.0)
        }
    }
}

enum WindowKind: Sendable, Equatable {
    case web(WebService)
    case mirror
    /// The gallery (photo library / picked media on the giant screen).
    case media

    var persistenceKey: String {
        switch self {
        case .web(let s): return s.rawValue
        case .mirror: return "mirror"
        case .media: return "media"
        }
    }
}

/// Buttons of a window's floating ornament (the glass capsule under it). Content decides which it shows.
enum WindowControl: String, Sendable, CaseIterable, Hashable {
    case minimize, scrollTop, voiceSearch, address, back, forward, cinema, close
    case keyboard, trackpad
    /// Gallery: back to the photo grid, and the player controls.
    case library, rewind, playPause, fastForward, speed, mute

    var symbol: String {
        switch self {
        case .minimize: return "minus"
        case .scrollTop: return "arrow.up.to.line"
        case .voiceSearch: return "mic.fill"
        case .address: return "magnifyingglass"
        case .back: return "chevron.left"
        case .forward: return "chevron.right"
        case .cinema: return "arrow.up.left.and.arrow.down.right"
        case .close: return "xmark"
        case .keyboard: return "keyboard"
        case .trackpad: return "rectangle.and.hand.point.up.left.filled"
        case .library: return "square.grid.3x3.fill"
        case .rewind: return "gobackward.10"
        case .playPause: return "play.fill"
        case .fastForward: return "goforward.10"
        case .speed: return "speedometer"
        case .mute: return "speaker.wave.2.fill"
        }
    }

    /// Symbol while the control is "on" (cinema screen showing, playing, muted).
    var activeSymbol: String {
        switch self {
        case .cinema: return "arrow.down.right.and.arrow.up.left"
        case .playPause: return "pause.fill"
        case .mute: return "speaker.slash.fill"
        default: return symbol
        }
    }

    /// "On" is also shown as a bright glass disc behind the glyph (a toggle, not a state-changing glyph).
    var highlightsWhenActive: Bool { self == .cinema || self == .mute }
}

enum HitRegion: Sendable, Equatable {
    case content
    /// Small corner zone of the glass (drag to resize). The rest of the glass forwards touches to the page.
    case bezel
    /// White ⌟ resize handle just outside the bottom-right corner.
    case corner
    /// Wide white grab pill under the ornament (drag handle).
    case grab
    case bar(WindowControl?)
}

struct WindowHit: Sendable {
    var windowID: UUID
    var distance: Float
    var point: SIMD3<Float>
    var u: Float
    var v: Float
    var region: HitRegion
}

/// One floating window in the room. Pose values are in ARKit world coordinates.
@MainActor
final class SpatialWindow: Identifiable {
    let id: UUID
    let kind: WindowKind
    let content: WindowContent

    var title: String
    var position: SIMD3<Float>
    /// Always a pure yaw: windows never pitch, roll or flip, whatever writes the orientation (ARKit anchor
    /// refinements, restored layouts, drags). Re-assigning inside `didSet` does not re-trigger it.
    var orientation: simd_quatf {
        didSet { orientation = yawOnly(orientation) }
    }
    var scale: Float = 1

    var targetPosition: SIMD3<Float>
    var targetOrientation: simd_quatf {
        didSet { targetOrientation = yawOnly(targetOrientation) }
    }
    var targetScale: Float = 1
    /// Another window is in cinema mode: this one is hidden and not hit-testable until cinema ends.
    var isHiddenByCinema = false
    /// Minimized from its ornament: hidden and not hit-testable (its page keeps playing quietly); restored from
    /// the launcher's Open Windows tab or "Arrange in front of me".
    var isMinimized = false
    /// Neither minimized nor hidden behind a cinema screen.
    var isShown: Bool { !isHiddenByCinema && !isMinimized }

    private(set) var geometry: WindowGeometry
    private(set) var geometryRevision = 0
    private(set) var barRevision = 0
    private(set) var isCinema = false
    private var restorePose: (SIMD3<Float>, simd_quatf, Float, WindowGeometry)?
    let flatWidth: Float

    /// Locked in place (Camera Control full press): ignores drag, depth changes and auto-arrange.
    var isPinned = false
    var focus: Float = 0               // smoothed glow 0…1
    var attention: Float = 0           // smoothed audio attention 0…1
    var lastInteraction: CFTimeInterval = 0
    var lastAppliedParams = SIMD4<Float>(repeating: -999)
    var velocity = SIMD3<Float>.zero
    var scaleVelocity: Float = 0
    /// ARAnchor that keeps this window locked to the real room (set by AppModel).
    var anchorIdentifier: UUID?

    init(id: UUID = UUID(), kind: WindowKind, content: WindowContent, width: Float,
         position: SIMD3<Float>, orientation: simd_quatf) {
        self.id = id
        self.kind = kind
        self.content = content
        self.title = content.title
        self.flatWidth = width
        self.position = position
        self.orientation = yawOnly(orientation)
        self.targetPosition = position
        self.targetOrientation = yawOnly(orientation)
        let aspect = max(content.contentAspect, 0.2)
        self.geometry = .flat(width: width, height: width / aspect)
    }

    var controls: [WindowControl] { content.controls }

    /// The window's own (flat) pose — the pre-cinema pose while it is a cinema screen.
    var restingPose: (position: SIMD3<Float>, orientation: simd_quatf, scale: Float) {
        if let r = restorePose { return (r.0, r.1, r.2) }
        return (targetPosition, targetOrientation, targetScale)
    }

    func markBarDirty() { barRevision += 1 }

    // MARK: Cinema

    /// Switches between a flat window and a giant curved cinema screen wrapped around the viewer
    /// (3 m radius, ~95° wide, centred slightly above eye level).
    func setCinema(_ enabled: Bool, viewer: SIMD3<Float>, forward: SIMD3<Float>) {
        guard enabled != isCinema else { return }
        if enabled {
            restorePose = (targetPosition, targetOrientation, targetScale, geometry)
            let flatForward = simd_normalize(SIMD3<Float>(forward.x, 0, forward.z).isZeroLength ? SIMD3<Float>(0, 0, -1)
                                              : SIMD3<Float>(forward.x, 0, forward.z))
            let radius: Float = 3.0
            let aspect = max(content.contentAspect, 0.2)
            // Portrait feeds get a tall screen instead of an absurdly wide one.
            let height = min(radius * 1.65 / aspect, 3.0)
            let width = min(height * aspect, radius * 1.65)
            geometry = .curved(width: width, height: height, radius: radius)
            targetScale = 1
            targetPosition = SIMD3<Float>(viewer.x, viewer.y + 0.12, viewer.z) + flatForward * radius
            targetOrientation = yawFacing(-flatForward)
            isCinema = true
        } else {
            isCinema = false
            if let r = restorePose {
                targetPosition = r.0
                targetOrientation = r.1
                targetScale = r.2
                geometry = r.3
            } else {
                geometry = .flat(width: flatWidth, height: flatWidth / max(content.contentAspect, 0.2))
            }
            restorePose = nil
        }
        position = targetPosition
        orientation = targetOrientation
        scale = targetScale
        geometryRevision += 1
        markBarDirty()
    }

    // MARK: Hit testing

    /// Width of this window's ornament capsule (unscaled; depends on how many controls its content shows).
    var barWidth: Float { ControlBarLayout.width(count: controls.count) }

    /// The ornament and grab pill grow with the 3 m cinema screen so they stay as easy to hit (by gaze dwell
    /// too) as under a window at arm's length.
    var ornamentScale: Float { isCinema ? 2.2 : 1 }

    /// The ornament floats `ControlBarLayout.gap` (20 pt ≈ 2 cm) below the window's bottom edge.
    var barLocalCenter: SIMD3<Float> {
        let s = ornamentScale
        return SIMD3<Float>(0, -(geometry.height / 2) - (ControlBarLayout.gap + ControlBarLayout.height / 2) * s, 0.012)
    }

    var grabLocalCenter: SIMD3<Float> {
        let s = ornamentScale
        return SIMD3<Float>(0, barLocalCenter.y - (ControlBarLayout.height / 2 + ControlBarLayout.grabGap) * s, 0.012)
    }

    /// Centre of the ⌟ resize handle, just outside the bottom-right corner.
    var cornerLocalCenter: SIMD3<Float> {
        let inset = ControlBarLayout.cornerSize * 0.5 - ControlBarLayout.cornerOverlap
        return SIMD3<Float>(geometry.width / 2 + inset, -geometry.height / 2 - inset, 0.008)
    }

    func hit(_ ray: Ray) -> WindowHit? {
        guard isShown else { return nil }
        let inv = simd_inverse(orientation)
        let localOrigin = (inv.act(ray.origin - position)) / scale
        let localDir = inv.act(ray.direction) / scale

        var best: WindowHit?
        if let h = geometry.intersect(origin: localOrigin, direction: localDir) {
            // Only the very corners are a resize handle; every other point of the glass is direct touch.
            let cornerFraction: Float = 0.06
            let edgeU = min(h.u, 1 - h.u) * geometry.aspect
            let edgeV = min(h.v, 1 - h.v)
            let region: HitRegion = (!geometry.isCurved && edgeU < cornerFraction && edgeV < cornerFraction) ? .bezel : .content
            best = WindowHit(windowID: id, distance: h.t, point: ray.point(at: h.t), u: h.u, v: h.v, region: region)
        }

        // ⌟ resize handle (flat windows only): a forgiving hit box around it.
        if !geometry.isCurved {
            let co = localOrigin - cornerLocalCenter
            let size = ControlBarLayout.cornerHitSize
            if let ch = WindowGeometry.intersectPlane(origin: co, direction: localDir, width: size, height: size),
               best == nil || ch.t < (best?.distance ?? .greatestFiniteMagnitude) {
                best = WindowHit(windowID: id, distance: ch.t, point: ray.point(at: ch.t), u: ch.u, v: ch.v, region: .corner)
            }
        }

        // Ornament (always flat, floats under the panel).
        let c = barLocalCenter
        let o = localOrigin - c
        let s = ornamentScale
        if let bh = WindowGeometry.intersectPlane(origin: o, direction: localDir,
                                                  width: barWidth * s, height: ControlBarLayout.height * s),
           best == nil || bh.t < (best?.distance ?? .greatestFiniteMagnitude) {
            let controls = self.controls
            let idx = ControlBarLayout.slotIndex(forU: bh.u, count: controls.count)
            let control = idx.map { controls[$0] }
            best = WindowHit(windowID: id, distance: bh.t, point: ray.point(at: bh.t), u: bh.u, v: bh.v, region: .bar(control))
        }

        // Grab pill: large forgiving hit box.
        let go = localOrigin - grabLocalCenter
        if let gh = WindowGeometry.intersectPlane(origin: go, direction: localDir,
                                                  width: ControlBarLayout.grabHitWidth * s,
                                                  height: ControlBarLayout.grabHitHeight * s),
           best == nil || gh.t < (best?.distance ?? .greatestFiniteMagnitude) {
            best = WindowHit(windowID: id, distance: gh.t, point: ray.point(at: gh.t), u: gh.u, v: gh.v, region: .grab)
        }
        return best
    }
}

extension SIMD3 where Scalar == Float {
    var isZeroLength: Bool { simd_length(self) < 1e-5 }
}
