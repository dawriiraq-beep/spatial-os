import Foundation
import simd

enum WebService: String, Codable, CaseIterable, Sendable, Identifiable {
    case youtube, tiktok, instagram, x, browser, chatgpt, whatsapp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .youtube: return "YouTube"
        case .tiktok: return "TikTok"
        case .instagram: return "Instagram"
        case .x: return "X"
        case .browser: return "Browser"
        case .chatgpt: return "ChatGPT"
        case .whatsapp: return "WhatsApp"
        }
    }

    var symbol: String {
        switch self {
        case .youtube: return "play.rectangle.fill"
        case .tiktok: return "music.note"
        case .instagram: return "camera.circle.fill"
        case .x: return "at"
        case .browser: return "safari.fill"
        case .chatgpt: return "sparkles"
        case .whatsapp: return "message.fill"
        }
    }

    var homeURL: URL {
        switch self {
        case .youtube: return URL(string: "https://www.youtube.com")!
        case .tiktok: return URL(string: "https://www.tiktok.com")!
        case .instagram: return URL(string: "https://www.instagram.com")!
        case .x: return URL(string: "https://x.com")!
        case .browser: return URL(string: "https://www.google.com")!
        case .chatgpt: return URL(string: "https://chatgpt.com")!
        case .whatsapp: return URL(string: "https://web.whatsapp.com")!
        }
    }

    /// CSS-pixel viewport the page is laid out in.
    var viewport: CGSize {
        switch self {
        case .youtube, .browser: return CGSize(width: 1280, height: 720)
        case .chatgpt, .whatsapp: return CGSize(width: 1100, height: 760)
        case .tiktok, .instagram: return CGSize(width: 540, height: 960)
        case .x: return CGSize(width: 640, height: 960)
        }
    }

    var prefersDesktop: Bool {
        switch self {
        case .youtube, .browser, .chatgpt, .whatsapp: return true
        case .tiktok, .instagram, .x: return false
        }
    }

    /// Desktop Safari or iPhone Safari identity, chosen per service (WhatsApp Web / ChatGPT need desktop).
    var userAgent: String {
        if prefersDesktop {
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        }
        return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    }

    /// Default panel width in meters.
    var defaultWidth: Float {
        switch self {
        case .youtube, .browser: return 0.96
        case .chatgpt, .whatsapp: return 0.92
        case .tiktok, .instagram, .x: return 0.52
        }
    }
}

enum WindowKind: Sendable, Equatable {
    case web(WebService)
    case mirror

    var persistenceKey: String {
        switch self {
        case .web(let s): return s.rawValue
        case .mirror: return "mirror"
        }
    }
}

enum WindowControl: String, Sendable, CaseIterable, Hashable {
    case back, forward, reload, smaller, larger, cinema, close, keyboard, trackpad, recenter

    var symbol: String {
        switch self {
        case .back: return "chevron.left"
        case .forward: return "chevron.right"
        case .reload: return "arrow.clockwise"
        case .smaller: return "minus"
        case .larger: return "plus"
        case .cinema: return "rectangle.curved.inset.filled"
        case .close: return "xmark"
        case .keyboard: return "keyboard"
        case .trackpad: return "rectangle.and.hand.point.up.left.filled"
        case .recenter: return "scope"
        }
    }
}

enum HitRegion: Sendable, Equatable {
    case content
    case bezel
    /// Wide white grab pill under the control capsule (drag handle).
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
    var orientation: simd_quatf
    var scale: Float = 1

    var targetPosition: SIMD3<Float>
    var targetOrientation: simd_quatf
    var targetScale: Float = 1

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
        self.orientation = orientation
        self.targetPosition = position
        self.targetOrientation = orientation
        let aspect = max(content.contentAspect, 0.2)
        self.geometry = .flat(width: width, height: width / aspect)
    }

    var controls: [WindowControl] { content.controls }

    func markBarDirty() { barRevision += 1 }

    // MARK: Cinema

    /// Switches between a flat window and a curved cinema screen wrapped around the viewer.
    func setCinema(_ enabled: Bool, viewer: SIMD3<Float>, forward: SIMD3<Float>) {
        guard enabled != isCinema else { return }
        if enabled {
            restorePose = (targetPosition, targetOrientation, targetScale, geometry)
            let flatForward = simd_normalize(SIMD3<Float>(forward.x, 0, forward.z).isZeroLength ? SIMD3<Float>(0, 0, -1)
                                              : SIMD3<Float>(forward.x, 0, forward.z))
            let radius: Float = 2.4
            let width = radius * 1.45
            let aspect = max(content.contentAspect, 0.2)
            let height = min(width / aspect, 2.6)
            geometry = .curved(width: width, height: height, radius: radius)
            targetScale = 1
            targetPosition = SIMD3<Float>(viewer.x, viewer.y, viewer.z) + flatForward * radius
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

    var barLocalCenter: SIMD3<Float> {
        SIMD3<Float>(0, -(geometry.height / 2) - ControlBarLayout.gap - ControlBarLayout.height / 2, 0.012)
    }

    var grabLocalCenter: SIMD3<Float> {
        SIMD3<Float>(0, barLocalCenter.y - ControlBarLayout.height / 2 - 0.05, 0.012)
    }

    func hit(_ ray: Ray) -> WindowHit? {
        let inv = simd_inverse(orientation)
        let localOrigin = (inv.act(ray.origin - position)) / scale
        let localDir = inv.act(ray.direction) / scale

        var best: WindowHit?
        if let h = geometry.intersect(origin: localOrigin, direction: localDir) {
            let bezelFraction: Float = 0.05      // generous invisible edge handle
            let edgeU = min(h.u, 1 - h.u) * geometry.aspect
            let edgeV = min(h.v, 1 - h.v)
            let region: HitRegion = min(edgeU, edgeV) < bezelFraction ? .bezel : .content
            best = WindowHit(windowID: id, distance: h.t, point: ray.point(at: h.t), u: h.u, v: h.v, region: region)
        }

        // Control bar (always flat, hangs under the panel).
        let c = barLocalCenter
        let o = localOrigin - c
        if let bh = WindowGeometry.intersectPlane(origin: o, direction: localDir,
                                                  width: ControlBarLayout.width, height: ControlBarLayout.height),
           best == nil || bh.t < (best?.distance ?? .greatestFiniteMagnitude) {
            let controls = self.controls
            let idx = ControlBarLayout.slotIndex(forU: bh.u, count: controls.count)
            let control = idx.map { controls[$0] }
            best = WindowHit(windowID: id, distance: bh.t, point: ray.point(at: bh.t), u: bh.u, v: bh.v, region: .bar(control))
        }

        // Grab pill: large forgiving hit box.
        let go = localOrigin - grabLocalCenter
        if let gh = WindowGeometry.intersectPlane(origin: go, direction: localDir,
                                                  width: ControlBarLayout.grabHitWidth, height: ControlBarLayout.grabHitHeight),
           best == nil || gh.t < (best?.distance ?? .greatestFiniteMagnitude) {
            best = WindowHit(windowID: id, distance: gh.t, point: ray.point(at: gh.t), u: gh.u, v: gh.v, region: .grab)
        }
        return best
    }
}

extension SIMD3 where Scalar == Float {
    var isZeroLength: Bool { simd_length(self) < 1e-5 }
}
