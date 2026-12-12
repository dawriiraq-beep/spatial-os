import Foundation
import simd

/// A saved arrangement of windows ("Spatial Workspace"). Poses are stored relative to the viewer's heading at
/// save time, not in ARKit world coordinates: the world origin changes every session, but "the YouTube screen
/// a little to my left, ChatGPT on the right" should come back around you wherever you restore it.
struct SpatialWorkspace: Codable, Sendable, Identifiable, Equatable {
    struct Window: Codable, Sendable, Equatable {
        /// `WebService.rawValue`.
        var service: String
        var url: String?
        /// Position in the viewer-heading frame (metres; −Z = straight ahead, +Y = up, eye at the origin).
        var x: Float
        var y: Float
        var z: Float
        /// Window heading relative to the viewer heading (radians about +Y).
        var yaw: Float
        var scale: Float
        var isCinema: Bool
    }

    var id: UUID
    var name: String
    var createdAt: Date
    var windows: [Window]
    /// `ImmersiveEnvironment.rawValue`, nil = real room.
    var environment: Int?
    var immersion: Float

    var summary: String {
        let count = windows.count == 1 ? "1 window" : "\(windows.count) windows"
        if let raw = environment, let world = ImmersiveEnvironment(rawValue: raw) {
            return "\(count) · \(world.title) \(Int((immersion * 100).rounded()))%"
        }
        return "\(count) · Real room"
    }
}

/// The heading frame used by workspaces: yaw only, −Z along the viewer's horizontal forward.
private func headingFrame(_ viewer: ViewerPose) -> simd_quatf {
    yawFacing(-viewer.horizontalForward)
}

extension SpatialWindowManager {
    /// Snapshot of every web window (mirror windows need a live PC connection and are skipped).
    func workspaceWindows(viewer: ViewerPose) -> [SpatialWorkspace.Window] {
        let frame = headingFrame(viewer)
        let inverse = frame.inverse
        return windows.compactMap { w -> SpatialWorkspace.Window? in
            guard case .web(let service) = w.kind else { return nil }
            let pose = w.restingPose
            let local = inverse.act(pose.position - viewer.position)
            let facing = (inverse * pose.orientation).act(SIMD3<Float>(0, 0, 1))
            return SpatialWorkspace.Window(service: service.rawValue, url: w.content.persistedURL,
                                           x: local.x, y: local.y, z: local.z,
                                           yaw: atan2f(facing.x, facing.z), scale: pose.scale,
                                           isCinema: w.isCinema)
        }
    }

    /// Closes every window and re-opens the workspace around `viewer`. Returns how many windows opened.
    @discardableResult
    func restore(_ workspace: SpatialWorkspace, viewer: ViewerPose) -> Int {
        closeAll()
        let frame = headingFrame(viewer)
        var opened = 0
        var cinemaID: UUID?
        for entry in workspace.windows {
            guard let service = WebService(rawValue: entry.service) else { continue }
            let url = entry.url.flatMap { URL(string: $0) }
            let position = viewer.position + frame.act(SIMD3<Float>(entry.x, entry.y, entry.z))
            let orientation = frame * simd_quatf(angle: entry.yaw, axis: SIMD3<Float>(0, 1, 0))
            guard let w = try? openWeb(service, url: url, viewer: viewer, position: position,
                                       orientation: orientation) else { continue }
            setScale(w.id, entry.scale)
            if entry.isCinema { cinemaID = w.id }
            opened += 1
        }
        if let cinemaID { toggleCinema(cinemaID, viewer: viewer) }
        return opened
    }
}
