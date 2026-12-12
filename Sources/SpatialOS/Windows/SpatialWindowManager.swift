import Foundation
import Observation
import simd
import UIKit

struct ViewerPose: Sendable {
    var transform: simd_float4x4
    var position: SIMD3<Float> { transform.translation }
    var forward: SIMD3<Float> { transform.forward }
    var horizontalForward: SIMD3<Float> {
        let f = SIMD3<Float>(transform.forward.x, 0, transform.forward.z)
        return simd_length(f) > 1e-3 ? simd_normalize(f) : SIMD3<Float>(0, 0, -1)
    }
}

/// Independent pointer streams. Each has its own interaction state, so a finger on the screen and an air
/// pinch in front of the camera work at the same time without ending each other's drags.
enum PointerSource: Hashable, Sendable {
    case touch, hand, trackpad
}

/// Owns every spatial window: lifecycle, arrangement (Spatial Snap Grid), cinema mode, focus / gaze,
/// pointer interaction (touch, air pinch, trackpad) and layout persistence.
@MainActor
@Observable
final class SpatialWindowManager {
    // MARK: Observable UI state
    private(set) var windows: [SpatialWindow] = []
    private(set) var focusedID: UUID?
    private(set) var gazeWindowID: UUID?
    private(set) var revision = 0
    var autoArrange = true
    /// ARKit tracking is limited / relocalizing: windows are held in place and cannot be dragged.
    var isFrozen = false
    /// The viewer is a head (VR headset), not a phone held at chest height: content sits on the ergonomic
    /// eye line (a little below eye level) instead of level with the camera.
    @ObservationIgnored var headMounted = false

    // MARK: Collaborators
    let haptics: HapticsEngine
    let audio: SpatialAudioEngine
    @ObservationIgnored var bindings: [SpatialSceneBinding] = []
    @ObservationIgnored var onRequestKeyboard: (@MainActor (SpatialWindow) -> Void)?
    @ObservationIgnored var onRequestTrackpad: (@MainActor (SpatialWindow) -> Void)?
    /// Ornament: voice search / address field for a web window.
    @ObservationIgnored var onRequestVoiceSearch: (@MainActor (SpatialWindow) -> Void)?
    @ObservationIgnored var onRequestAddress: (@MainActor (SpatialWindow) -> Void)?
    @ObservationIgnored var onWindowsChanged: (@MainActor () -> Void)?
    /// A window finished moving (drag end, arrange, recenter): re-anchor it in the real room.
    @ObservationIgnored var onWindowRemoved: (@MainActor (SpatialWindow) -> Void)?
    @ObservationIgnored var onWindowSettled: (@MainActor (SpatialWindow) -> Void)?
    /// A tap landed inside a web page; `true` when it focused a text field.
    @ObservationIgnored var onWebTextFieldTap: (@MainActor (SpatialWindow, Bool) -> Void)?

    // MARK: Pointer / gaze state
    @ObservationIgnored private(set) var pointerHit: WindowHit?
    @ObservationIgnored private var dwellCandidate: UUID?
    @ObservationIgnored private var dwellTime: Float = 0
    @ObservationIgnored private var pointers: [PointerSource: ActivePointer] = [:]
    @ObservationIgnored private var lastLighting = RoomLighting()
    @ObservationIgnored private var lastViewer = ViewerPose(transform: matrix_identity_float4x4)
    /// 0…1 smoothed background dim while a window is in cinema mode.
    @ObservationIgnored private(set) var cinemaDim: Float = 0

    /// 1 while any pointer is down on a window (reticle feedback).
    var pinchAmount: Float { pointers.isEmpty ? 0 : 1 }

    private struct ActivePointer {
        enum Mode { case dragWindow, resizeWindow(startScale: Float, startDistance: Float), content, bar(WindowControl?) }
        var windowID: UUID
        var mode: Mode
        var distance: Float
        var grabOffset: SIMD3<Float>
        var lastU: Float
        var lastV: Float
        /// Distance from the viewer kept constant while dragging (spherical path).
        var radius: Float = 0
    }

    init(haptics: HapticsEngine, audio: SpatialAudioEngine) {
        self.haptics = haptics
        self.audio = audio
    }

    // MARK: Lookup

    func window(_ id: UUID?) -> SpatialWindow? {
        guard let id else { return nil }
        return windows.first { $0.id == id }
    }

    /// True while any pointer (touch, hand, trackpad) is interacting with window `id`.
    func isInteracting(_ id: UUID) -> Bool {
        pointers.values.contains { $0.windowID == id }
    }

    /// The single window that is "active" for rendering: the cinema screen, else the window under a pointer,
    /// else the focused one. Only this window's web page is captured at 15 fps.
    var primaryWindowID: UUID? {
        if let cinema = windows.first(where: { $0.isCinema }) { return cinema.id }
        if let touch = pointers[.touch] { return touch.windowID }
        if let other = pointers.values.first { return other.windowID }
        return window(focusedID)?.id ?? windows.last?.id
    }

    var focusedWindow: SpatialWindow? {
        if let w = window(focusedID), w.isShown { return w }
        if let w = window(gazeWindowID), w.isShown { return w }
        return windows.last { $0.isShown }
    }

    // MARK: Ergonomics

    /// Height of content centred `distance` metres away: on the comfortable eye line — about 8° below eye level
    /// in the headset (visionOS places windows slightly below the horizon so the neck stays relaxed), and just
    /// under the camera when the phone is held in the hand.
    func eyeLineY(viewerY: Float, distance: Float) -> Float {
        headMounted ? viewerY - distance * Self.eyeLineDropTangent : viewerY - 0.05
    }

    /// tan(8°).
    static let eyeLineDropTangent: Float = 0.1405

    /// Dynamic distance scaling: a window pushed away grows (and one pulled closer shrinks) by the ratio of the
    /// distances, so it keeps the same angular size and stays readable at any depth.
    private func applyDistanceScaling(_ w: SpatialWindow, from oldDistance: Float, to newDistance: Float) {
        guard oldDistance > 0.05, newDistance > 0.05 else { return }
        w.targetScale = (w.targetScale * newDistance / oldDistance).clamped(to: 0.35...3.0)
    }

    /// Window that shows `content` (identity match).
    func window(containing content: AnyObject) -> SpatialWindow? {
        windows.first { $0.content === content }
    }

    // MARK: Lifecycle

    /// Opens a web app. Without `position` it spawns in front of the viewer (and auto-arranges); with one it is
    /// placed exactly there (workspace restore).
    @discardableResult
    func openWeb(_ service: WebService, url: URL? = nil, viewer: ViewerPose,
                 position: SIMD3<Float>? = nil, orientation: simd_quatf? = nil) throws -> SpatialWindow {
        let content = try WebWindowContent(service: service, url: url)
        return add(kind: .web(service), content: content, width: service.defaultWidth, viewer: viewer,
                   position: position, orientation: orientation)
    }

    @discardableResult
    func openMirror(content: MirrorWindowContent, viewer: ViewerPose) -> SpatialWindow {
        add(kind: .mirror, content: content, width: 1.25, viewer: viewer)
    }

    /// The gallery window (one at a time).
    @discardableResult
    func openMedia(content: MediaWindowContent, viewer: ViewerPose) -> SpatialWindow {
        add(kind: .media, content: content, width: 1.4, viewer: viewer)
    }

    private func add(kind: WindowKind, content: WindowContent, width: Float, viewer: ViewerPose,
                     id: UUID = UUID(), position: SIMD3<Float>? = nil, orientation: simd_quatf? = nil) -> SpatialWindow {
        let forward = viewer.horizontalForward
        var defaultSpawn = viewer.position + forward * 1.6
        defaultSpawn.y = eyeLineY(viewerY: viewer.position.y, distance: 1.6)
        let spawn = position ?? defaultSpawn
        let facing = orientation ?? yawFacing(viewer.position - spawn)
        let window = SpatialWindow(id: id, kind: kind, content: content, width: width, position: spawn, orientation: facing)
        window.lastInteraction = CACurrentMediaTime()
        content.onChange = { [weak window] in
            guard let window else { return }
            window.title = window.content.title
            window.markBarDirty()
        }
        if let web = content as? WebWindowContent {
            web.onTextFieldTap = { [weak self, weak window] _, editable in
                guard let self, let window else { return }
                self.onWebTextFieldTap?(window, editable)
            }
        }
        windows.append(window)
        content.start()
        focusedID = window.id
        revision += 1
        haptics.play(.windowOpen)
        if autoArrange && position == nil { arrangeInArc(viewer: viewer) }
        onWindowSettled?(window)
        onWindowsChanged?()
        return window
    }

    func close(_ id: UUID) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        let window = windows.remove(at: index)
        onWindowRemoved?(window)
        window.content.stop()
        for (source, pointer) in pointers where pointer.windowID == id { pointers[source] = nil }
        if focusedID == id { focusedID = windows.last?.id }
        if gazeWindowID == id { gazeWindowID = nil }
        // Closing the cinema screen brings every other window back.
        if window.isCinema { updateCinemaVisibility() }
        revision += 1
        if autoArrange { arrangeInArc(viewer: lastViewer) }
        onWindowsChanged?()
    }

    func closeAll() {
        for w in windows { close(w.id) }
    }

    func focus(_ id: UUID?) {
        focusedID = id
        if let w = window(id) { w.lastInteraction = CACurrentMediaTime() }
    }

    // MARK: Spatial Snap Grid

    /// Tidy: every free window side by side on a comfortable arc in front of the viewer, no overlaps
    /// (spring-animated into place, re-anchored in the room afterwards).
    func tidy(viewer: ViewerPose) {
        for w in windows where w.isMinimized { w.isMinimized = false }
        revision += 1
        arrangeInArc(viewer: viewer)
    }

    // MARK: Minimize / restore

    /// Ornament "minimize": the window folds away (hidden, not hit-testable, its page keeps playing quietly).
    func minimize(_ id: UUID, viewer: ViewerPose) {
        guard let w = window(id), !w.isMinimized else { return }
        if w.isCinema { toggleCinema(id, viewer: viewer) }
        w.isMinimized = true
        for (source, pointer) in pointers where pointer.windowID == id { pointers[source] = nil }
        if gazeWindowID == id { gazeWindowID = nil }
        if focusedID == id { focusedID = windows.last { $0.isShown }?.id }
        haptics.play(.snap)
        revision += 1
        onWindowsChanged?()
    }

    /// Brings a (minimized) window back, in front of the viewer, focused.
    func restoreWindow(_ id: UUID, viewer: ViewerPose) {
        guard let w = window(id) else { return }
        w.isMinimized = false
        if w.isCinema {
            focus(id)
        } else {
            let target = SIMD3<Float>(viewer.position.x, eyeLineY(viewerY: viewer.position.y, distance: 1.5), viewer.position.z)
                + viewer.horizontalForward * 1.5
            w.targetPosition = target
            w.targetOrientation = yawFacing(viewer.position - target)
            // Appear from where it is headed, not fly across the room.
            w.position = target - viewer.horizontalForward * 0.25
            w.velocity = .zero
            focus(id)
            onWindowSettled?(w)
        }
        haptics.play(.windowOpen)
        revision += 1
        onWindowsChanged?()
    }

    /// Lays all windows out on a horizontal arc centred on the viewer (multiple rows when crowded). Each
    /// window's angular span includes a gap; each row's height includes the glass capsule and grab pill that
    /// hang under the window, so neither windows nor their controls overlap.
    func arrangeInArc(viewer: ViewerPose) {
        let items = windows.filter { !$0.isCinema && !$0.isPinned && !$0.isMinimized }
        guard !items.isEmpty else { return }
        let origin = viewer.position
        let forward = viewer.horizontalForward
        let radius: Float = 1.65
        let gap: Float = 0.10
        let maxArc: Float = 2.3
        /// Chrome under a window: gap + capsule + grab pill (+ its margin), in unscaled metres.
        let chrome = ControlBarLayout.gap + ControlBarLayout.height + 0.05 + ControlBarLayout.grabHeight + 0.03
        let rowGap: Float = 0.10

        func azimuth(of w: SpatialWindow) -> Float {
            let d = SIMD3<Float>(w.targetPosition.x - origin.x, 0, w.targetPosition.z - origin.z)
            guard simd_length(d) > 1e-3 else { return 0 }
            let dn = simd_normalize(d)
            return atan2f(simd_cross(forward, dn).y, simd_dot(forward, dn))
        }

        let ordered = items.sorted { azimuth(of: $0) > azimuth(of: $1) }   // left → right
        func span(_ w: SpatialWindow) -> Float { (w.flatWidth * w.targetScale) / radius + gap }

        var rows: [[SpatialWindow]] = [[]]
        var rowSpan: Float = 0
        for w in ordered {
            let s = span(w)
            if rowSpan + s > maxArc, !rows[rows.count - 1].isEmpty {
                rows.append([])
                rowSpan = 0
            }
            rows[rows.count - 1].append(w)
            rowSpan += s
        }

        // Row slot = tallest window + its chrome; the window sits at the top of its slot.
        let glassHeights: [Float] = rows.map { row in row.map { $0.geometry.height * $0.targetScale }.max() ?? 0.5 }
        let slotHeights: [Float] = rows.map { row in row.map { ($0.geometry.height + chrome) * $0.targetScale }.max() ?? 0.7 }
        let totalHeight = slotHeights.reduce(0, +) + Float(max(rows.count - 1, 0)) * rowGap
        // Centre the glass (not the chrome) of a single row on the comfortable eye line.
        let baseY = eyeLineY(viewerY: origin.y, distance: radius)
            - (slotHeights.count == 1 ? (slotHeights[0] - glassHeights[0]) / 2 : 0)
        var cursorY = baseY + totalHeight / 2

        for (rowIndex, row) in rows.enumerated() {
            let h = glassHeights[rowIndex]
            let centerY = cursorY - h / 2
            cursorY -= slotHeights[rowIndex] + rowGap
            let total = row.reduce(0) { $0 + span($1) } - gap
            var angle = total / 2
            for w in row {
                let s = span(w) - gap
                let center = angle - s / 2
                angle -= span(w)
                let rotation = simd_quatf(angle: center, axis: SIMD3<Float>(0, 1, 0))
                let dir = rotation.act(forward)
                var p = origin + dir * radius
                p.y = centerY
                w.targetPosition = p
                w.targetOrientation = yawFacing(origin - p)
            }
        }
        haptics.play(.snap)
        for w in items { onWindowSettled?(w) }
    }

    // MARK: Per-window commands

    /// Cinema Mode: the window becomes a giant curved screen, every other window is hidden and the
    /// surroundings dim (see `cinemaDim`); toggling again (or closing it) restores everything.
    func toggleCinema(_ id: UUID, viewer: ViewerPose) {
        guard let w = window(id) else { return }
        let entering = !w.isCinema
        if entering {
            // Only one cinema screen at a time.
            for other in windows where other.isCinema && other.id != id {
                other.setCinema(false, viewer: viewer.position, forward: viewer.horizontalForward)
            }
        }
        w.setCinema(entering, viewer: viewer.position, forward: viewer.horizontalForward)
        focus(id)
        updateCinemaVisibility()
        haptics.play(.cinema)
        revision += 1
        if !w.isCinema && autoArrange { arrangeInArc(viewer: viewer) }
        onWindowsChanged?()
    }

    private func updateCinemaVisibility() {
        let cinemaID = windows.first(where: { $0.isCinema })?.id
        for w in windows { w.isHiddenByCinema = cinemaID != nil && w.id != cinemaID }
        if cinemaID != nil {
            for (source, pointer) in pointers where pointer.windowID != cinemaID { pointers[source] = nil }
        }
    }

    var isCinemaActive: Bool { windows.contains { $0.isCinema } }

    func scale(_ id: UUID, by factor: Float, haptic: Bool = true) {
        guard let w = window(id), !w.isCinema else { return }
        w.targetScale = (w.targetScale * factor).clamped(to: 0.35...3.0)
        if haptic { haptics.play(.tap) }
    }

    func setScale(_ id: UUID, _ value: Float) {
        guard let w = window(id), !w.isCinema else { return }
        w.targetScale = value.clamped(to: 0.35...3.0)
        w.scale = w.targetScale
    }

    /// Moves a window along the line to the viewer (negative delta = closer).
    func nudgeDistance(_ id: UUID, by delta: Float, viewer: ViewerPose, haptic: Bool = true) {
        guard let w = window(id), !w.isCinema, !w.isPinned else { return }
        let toWindow = w.targetPosition - viewer.position
        let distance = simd_length(toWindow)
        guard distance > 0.01 else { return }
        let newDistance = (distance + delta).clamped(to: 0.5...6)
        w.targetPosition = viewer.position + toWindow / distance * newDistance
        applyDistanceScaling(w, from: distance, to: newDistance)
        if haptic { haptics.play(.tap) }
    }

    /// Absolute distance (metres) from the viewer, used by the Camera Control depth slider.
    func setDistance(_ id: UUID, to distance: Float, viewer: ViewerPose) {
        guard let w = window(id), !w.isCinema, !w.isPinned else { return }
        let toWindow = w.targetPosition - viewer.position
        let current = simd_length(toWindow)
        guard current > 0.01 else { return }
        let newDistance = distance.clamped(to: 0.5...6)
        w.targetPosition = viewer.position + toWindow / current * newDistance
        applyDistanceScaling(w, from: current, to: newDistance)
    }

    /// Locks / unlocks a window in 3D space. Returns the new state.
    @discardableResult
    func togglePin(_ id: UUID) -> Bool {
        guard let w = window(id) else { return false }
        w.isPinned.toggle()
        haptics.play(.snap)
        revision += 1
        return w.isPinned
    }

    func perform(_ control: WindowControl, on id: UUID, viewer: ViewerPose) {
        // No haptic here: the caller already gave the one soft click (pinch / touch down, dwell, volume button).
        guard let w = window(id) else { return }
        switch control {
        case .close: close(id)
        case .minimize: minimize(id, viewer: viewer)
        case .cinema: toggleCinema(id, viewer: viewer)
        case .keyboard: onRequestKeyboard?(w)
        case .trackpad: onRequestTrackpad?(w)
        case .voiceSearch: onRequestVoiceSearch?(w)
        case .address: onRequestAddress?(w)
        case .back, .forward, .scrollTop, .library, .rewind, .playPause, .fastForward, .speed, .mute:
            w.content.perform(control)
        }
        w.markBarDirty()
    }

    // MARK: Pointer interaction (touch, air pinch, trackpad)

    func nearestHit(_ ray: Ray) -> WindowHit? {
        var best: WindowHit?
        for w in windows {
            guard let h = w.hit(ray) else { continue }
            if best == nil || h.distance < best!.distance { best = h }
        }
        return best
    }

    /// Another source is already driving `id`'s page (one page receives one pointer stream at a time).
    private func contentBusy(_ id: UUID, except source: PointerSource) -> Bool {
        pointers.contains { entry in
            guard entry.key != source, entry.value.windowID == id, case .content = entry.value.mode else { return false }
            return true
        }
    }

    /// Returns true when the pointer landed on a window (a press on empty space returns false).
    @discardableResult
    func pointerBegan(ray: Ray, viewer: ViewerPose, source: PointerSource = .touch) -> Bool {
        // A stale stream of the same source (hand lost mid-pinch) ends cleanly before the new one starts.
        if let stale = pointers[source], case .content = stale.mode, let w = window(stale.windowID) {
            w.content.pointerEnded(u: stale.lastU, v: stale.lastV, cancelled: true)
        }
        pointers[source] = nil
        guard let hit = nearestHit(ray), let w = window(hit.windowID) else { return false }
        focus(w.id)
        haptics.play(.pinchDown)
        switch hit.region {
        case .bezel where !w.isCinema && !w.isPinned && !isFrozen:
            // Corner handle → resize.
            let startDistance = max(simd_length(hit.point - w.position), 0.05)
            pointers[source] = ActivePointer(windowID: w.id,
                                             mode: .resizeWindow(startScale: w.targetScale, startDistance: startDistance),
                                             distance: hit.distance, grabOffset: .zero, lastU: hit.u, lastV: hit.v)
        case .corner where !w.isCinema && !w.isPinned && !isFrozen:
            // ⌟ handle → resize, scaling by the distance from the window centre.
            let startDistance = max(simd_length(hit.point - w.position), 0.05)
            pointers[source] = ActivePointer(windowID: w.id,
                                             mode: .resizeWindow(startScale: w.targetScale, startDistance: startDistance),
                                             distance: hit.distance, grabOffset: .zero, lastU: hit.u, lastV: hit.v)
        case .grab where !w.isCinema && !w.isPinned && !isFrozen:
            // The white grab pill is the move handle: spring-damped follow.
            pointers[source] = ActivePointer(windowID: w.id, mode: .dragWindow, distance: hit.distance,
                                             grabOffset: w.targetPosition - hit.point, lastU: hit.u, lastV: hit.v,
                                             radius: simd_length(w.targetPosition - viewer.position))
        case .grab, .corner:
            break
        case .bezel, .content:
            // Direct touch: the 3D hit point becomes the page's (x, y).
            guard !contentBusy(w.id, except: source) else { return true }
            pointers[source] = ActivePointer(windowID: w.id, mode: .content, distance: hit.distance,
                                             grabOffset: .zero, lastU: hit.u, lastV: hit.v)
            w.content.pointerBegan(u: hit.u, v: hit.v)
        case .bar(let control):
            pointers[source] = ActivePointer(windowID: w.id, mode: .bar(control), distance: hit.distance,
                                             grabOffset: w.targetPosition - hit.point, lastU: hit.u, lastV: hit.v)
        }
        return true
    }

    /// Air pinch held still on a page: turn it into a window move (visionOS "pinch and hold to grab").
    /// The page sees a cancelled touch (no click). Returns true when the window is now being moved.
    @discardableResult
    func promoteToDrag(source: PointerSource, ray: Ray, viewer: ViewerPose) -> Bool {
        guard let a = pointers[source], case .content = a.mode, let w = window(a.windowID),
              !w.isCinema, !w.isPinned, !isFrozen, let hit = w.hit(ray) else { return false }
        w.content.pointerEnded(u: a.lastU, v: a.lastV, cancelled: true)
        pointers[source] = ActivePointer(windowID: w.id, mode: .dragWindow, distance: hit.distance,
                                         grabOffset: w.targetPosition - hit.point, lastU: hit.u, lastV: hit.v,
                                         radius: simd_length(w.targetPosition - viewer.position))
        haptics.play(.snap)
        return true
    }

    /// The pointer of `source` is scrolling / dragging inside a page.
    func isOnContent(_ source: PointerSource) -> Bool {
        guard let a = pointers[source], case .content = a.mode else { return false }
        return true
    }

    func pointerMoved(ray: Ray, viewer: ViewerPose, source: PointerSource = .touch) {
        guard let a = pointers[source], let w = window(a.windowID) else { return }
        switch a.mode {
        case .dragWindow:
            // Move along a sphere around the viewer; the critically damped spring in `tick` smooths it.
            let p = ray.point(at: a.distance) + a.grabOffset
            let direction = p - viewer.position
            if simd_length(direction) > 0.05 {
                let radius = a.radius > 0.2 ? a.radius : simd_length(direction)
                let target = viewer.position + simd_normalize(direction) * radius
                w.targetPosition = target
                w.targetOrientation = yawFacing(viewer.position - target)
            }
        case .content:
            if let h = w.hit(ray), case .content = h.region {
                pointers[source]?.lastU = h.u
                pointers[source]?.lastV = h.v
                w.content.pointerMoved(u: h.u, v: h.v)
            } else if let h = w.hit(ray) {
                let u = h.u.clamped(to: 0...1), v = h.v.clamped(to: 0...1)
                pointers[source]?.lastU = u
                pointers[source]?.lastV = v
                w.content.pointerMoved(u: u, v: v)
            }
        case .resizeWindow(let startScale, let startDistance):
            // Intersect the ray with the window plane and scale by distance from the window centre.
            let normal = w.orientation.act(SIMD3<Float>(0, 0, 1))
            let denom = simd_dot(ray.direction, normal)
            if abs(denom) > 1e-4 {
                let t = simd_dot(w.position - ray.origin, normal) / denom
                if t > 0 {
                    let p = ray.point(at: t)
                    let distance = max(simd_length(p - w.position), 0.02)
                    w.targetScale = (startScale * distance / startDistance).clamped(to: 0.35...3.0)
                }
            }
        case .bar:
            break
        }
    }

    func pointerEnded(ray: Ray?, viewer: ViewerPose, cancelled: Bool = false, source: PointerSource = .touch) {
        guard let a = pointers[source] else { return }
        pointers[source] = nil
        guard let w = window(a.windowID) else { return }
        switch a.mode {
        case .dragWindow:
            snapToGrid(w, viewer: viewer)
            onWindowSettled?(w)
        case .resizeWindow:
            haptics.play(.snap)
            onWindowSettled?(w)
        case .content:
            w.content.pointerEnded(u: a.lastU, v: a.lastV, cancelled: cancelled)
        case .bar(let control):
            guard !cancelled, let control, let ray, let h = w.hit(ray), case .bar(let endControl) = h.region,
                  endControl == control else { return }
            perform(control, on: w.id, viewer: viewer)
        }
    }

    /// Snaps a released window onto the nearest comfortable radius / 5° azimuth step, facing the viewer.
    private func snapToGrid(_ w: SpatialWindow, viewer: ViewerPose) {
        guard !w.isCinema else { return }
        let origin = viewer.position
        var offset = w.targetPosition - origin
        let horizontal = SIMD3<Float>(offset.x, 0, offset.z)
        let r = simd_length(horizontal)
        guard r > 0.2 else { return }
        var snapped = false

        let radii: [Float] = [1.1, 1.5, 1.9, 2.4, 3.0]
        var newR = r
        if let nearest = radii.min(by: { abs($0 - r) < abs($1 - r) }), abs(nearest - r) < 0.16 {
            newR = nearest
            snapped = true
        }
        let step: Float = 5 * .pi / 180
        let azimuth = atan2f(horizontal.x, horizontal.z)
        let snappedAzimuth = (azimuth / step).rounded() * step
        if abs(snappedAzimuth - azimuth) < step * 0.45 { snapped = true }
        var y = offset.y
        let comfortable = eyeLineY(viewerY: origin.y, distance: newR) - origin.y
        if abs(y - comfortable) < 0.12 { y = comfortable; snapped = true }
        offset = SIMD3<Float>(sinf(snappedAzimuth) * newR, y, cosf(snappedAzimuth) * newR)
        applyDistanceScaling(w, from: r, to: newR)
        w.targetPosition = origin + offset
        w.targetOrientation = yawFacing(origin - w.targetPosition)
        if snapped { haptics.play(.snap) }
    }

    // MARK: Frame update

    /// - Parameters:
    ///   - gazeRay: eye/head/pointer ray used for hover focus.
    ///   - reticleFallbackDistance: when set (VR, or a raised hand), the reticle is always drawn — at this
    ///     distance along the gaze / hand ray when it does not touch a window or panel.
    ///   - reticlePinch: 0…1 smoothed air-pinch amount (the ring tightens and glows even in empty air).
    ///   - reticleHandCursor: draw the reticle as the 3D air-hand cursor ring (halo + glow on pinch).
    ///   - showGazeReticle: false while a hand is the active cursor — the gaze reticle is not drawn at all, so
    ///     only one cursor is ever visible.
    func tick(dt: Float, now: CFTimeInterval, viewer: ViewerPose, gazeRay: Ray, lighting: RoomLighting,
              panels: [SpatialPanel] = [], environment: EnvironmentState = .none,
              dwell: Float = 0, reticleScale: Float = 1, reticleOverride: SIMD3<Float>? = nil,
              reticleFallbackDistance: Float? = nil, reticlePinch: Float = 0, reticleHandCursor: Bool = false,
              showGazeReticle: Bool = true,
              handCursorPoint: SIMD3<Float>? = nil, handCursorPinch: Float = 0) {
        lastViewer = viewer
        lastLighting = lighting
        let poseK = smoothingFactor(rate: 14, dt: dt)
        let glowK = smoothingFactor(rate: 9, dt: dt)
        let attentionK = smoothingFactor(rate: 4, dt: dt)

        // Hover target.
        let hit = nearestHit(gazeRay)
        pointerHit = hit
        let candidate = hit?.windowID
        if candidate == gazeWindowID {
            dwellCandidate = nil
            dwellTime = 0
        } else if candidate == dwellCandidate {
            dwellTime += dt
            let needed: Float = candidate == nil ? 0.30 : 0.09
            if dwellTime >= needed {
                gazeWindowID = candidate
                dwellCandidate = nil
                dwellTime = 0
                if candidate != nil {
                    haptics.play(.gazeFocus)
                }
            }
        } else {
            dwellCandidate = candidate
            dwellTime = 0
        }

        let primaryID = primaryWindowID
        cinemaDim += ((isCinemaActive ? 1 : 0) - cinemaDim) * smoothingFactor(rate: 5, dt: dt)
        for w in windows {
            // Pose: damped spring — snappy and slightly elastic under the finger, softer when settling.
            let dragging = isInteracting(w.id)
            if isFrozen && !dragging {
                w.velocity = .zero
            } else {
                w.position = springStep(w.position, w.targetPosition, velocity: &w.velocity,
                                        frequency: dragging ? 5.5 : 3.0, dampingRatio: dragging ? 0.78 : 0.92, dt: dt)
            }
            w.orientation = simd_slerp(w.orientation, w.targetOrientation, poseK)
            w.scale = smoothDamp(w.scale, w.targetScale, velocity: &w.scaleVelocity, smoothTime: 0.10, dt: dt)

            // Glow + audio attention.
            let hovered = w.id == gazeWindowID || dragging
            w.focus += ((hovered ? 1 : (w.id == focusedID ? 0.25 : 0)) - w.focus) * glowK
            let recent = max(0, 1 - Float(now - w.lastInteraction) / 4)
            let attentionTarget: Float = hovered ? 1 : (w.id == focusedID ? 0.6 * recent : 0)
            w.attention += (attentionTarget - w.attention) * attentionK

            // Exactly one window (the primary one) is captured at the active 15 fps rate.
            w.content.tick(now: now, isFocused: w.id == primaryID)
        }
        audio.update(listener: viewer.transform, windows: windows, dt: dt)

        var reticlePoint = reticleOverride ?? hit?.point
        if reticlePoint == nil, let distance = reticleFallbackDistance {
            reticlePoint = gazeRay.point(at: distance)
        }
        if !showGazeReticle { reticlePoint = nil }
        let reticle = ReticleState(
            point: reticlePoint,
            normal: reticlePoint.map { simd_normalize(viewer.position - $0) } ?? SIMD3<Float>(0, 0, 1),
            viewer: viewer.position,
            pinch: max(pinchAmount, reticlePinch),
            dwell: dwell,
            sizeScale: reticleScale,
            handCursor: reticleHandCursor)
        // Second ring for the air hand (VR headset), alongside the gaze reticle.
        let handCursor = handCursorPoint.map { point in
            ReticleState(point: point, normal: simd_normalize(viewer.position - point), viewer: viewer.position,
                         pinch: handCursorPinch, dwell: 0, sizeScale: reticleScale, handCursor: true)
        }
        for binding in bindings {
            binding.sync(windows: windows, lighting: lighting, reticle: reticle, handCursor: handCursor, panels: panels,
                         environment: environment, cinemaDim: cinemaDim)
        }
    }

    // MARK: Persistence

    func layoutSnapshot() -> PersistedLayout {
        let entries = windows.compactMap { w -> PersistedLayout.Entry? in
            guard case .web = w.kind else { return nil }
            let q = w.targetOrientation.vector
            return PersistedLayout.Entry(
                id: w.id, service: w.kind.persistenceKey, url: w.content.persistedURL,
                position: [w.targetPosition.x, w.targetPosition.y, w.targetPosition.z],
                orientation: [q.x, q.y, q.z, q.w], scale: w.targetScale, isCinema: false)
        }
        return PersistedLayout(savedAt: Date(), windows: entries)
    }

    func saveLayout() async {
        try? await WorldMapStore.shared.saveLayout(layoutSnapshot())
    }

    /// Re-creates saved windows at their ARWorldMap positions.
    func restoreLayout(viewer: ViewerPose) async {
        guard windows.isEmpty, let layout = await WorldMapStore.shared.loadLayout() else { return }
        for entry in layout.windows {
            guard let service = WebService(rawValue: entry.service),
                  entry.position.count == 3, entry.orientation.count == 4 else { continue }
            let url = entry.url.flatMap { URL(string: $0) }
            guard let content = try? WebWindowContent(service: service, url: url) else { continue }
            let p = SIMD3<Float>(entry.position[0], entry.position[1], entry.position[2])
            let q = simd_quatf(ix: entry.orientation[0], iy: entry.orientation[1], iz: entry.orientation[2], r: entry.orientation[3])
            let w = add(kind: .web(service), content: content, width: service.defaultWidth, viewer: viewer,
                        id: entry.id, position: p, orientation: q)
            w.targetScale = entry.scale
            w.scale = entry.scale
        }
    }
}
