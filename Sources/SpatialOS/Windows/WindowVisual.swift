import RealityKit
import simd
import UIKit

/// RealityKit representation of one SpatialWindow inside one scene (phone AR view or glasses view).
@MainActor
final class WindowVisual {
    let windowID: UUID
    let root = Entity()
    private let panel = ModelEntity()
    private let bar = ModelEntity()
    private var panelMaterial: CustomMaterial
    private var barMaterial: CustomMaterial
    private var appliedGeometryRevision = -1
    private var appliedBarRevision = -1
    private var appliedPanelParams = SIMD4<Float>(repeating: -999)
    private var appliedBarParams = SIMD4<Float>(repeating: -999)

    init(window: SpatialWindow, castsShadow: Bool) throws {
        windowID = window.id
        let placeholder = window.content.texture.resource
        panelMaterial = try GlassMaterial.make(texture: placeholder, aspect: window.geometry.aspect, barMode: false)
        let barAspect = ControlBarLayout.width / ControlBarLayout.height
        barMaterial = try GlassMaterial.make(texture: placeholder, aspect: barAspect, barMode: true)

        root.name = "window-\(window.id.uuidString)"
        panel.name = "panel"
        bar.name = "bar"
        panel.model = ModelComponent(mesh: try window.geometry.makeMesh(), materials: [panelMaterial])
        bar.model = ModelComponent(mesh: try WindowGeometry.flat(width: ControlBarLayout.width,
                                                                 height: ControlBarLayout.height).makeMesh(),
                                   materials: [barMaterial])
        // Panel material references the live content texture (updated through its DrawableQueue).
        panelMaterial.custom.texture = .init(window.content.texture.resource)
        panel.model?.materials = [panelMaterial]
        if castsShadow {
            panel.components.set(GroundingShadowComponent(castsShadow: true))
        }
        root.addChild(panel)
        root.addChild(bar)
        appliedGeometryRevision = window.geometryRevision
        bar.position = window.barLocalCenter
        refreshBarTexture(for: window)
    }

    private func refreshBarTexture(for window: SpatialWindow) {
        appliedBarRevision = window.barRevision
        guard let resource = ControlBarRenderer.render(for: window) else { return }
        barMaterial.custom.texture = .init(resource)
        bar.model?.materials = [barMaterial]
        appliedBarParams = SIMD4<Float>(repeating: -999)
    }

    func sync(window: SpatialWindow, lighting: RoomLighting) {
        root.transform = Transform(scale: SIMD3<Float>(repeating: window.scale),
                                   rotation: window.orientation,
                                   translation: window.position)

        if window.geometryRevision != appliedGeometryRevision {
            appliedGeometryRevision = window.geometryRevision
            if let mesh = try? window.geometry.makeMesh() {
                panel.model?.mesh = mesh
            }
            bar.position = window.barLocalCenter
            appliedPanelParams = SIMD4<Float>(repeating: -999)
        }
        if window.barRevision != appliedBarRevision {
            refreshBarTexture(for: window)
        }

        let panelParams = GlassMaterial.parameters(focus: window.focus, ambient: lighting.ambient, warmth: lighting.warmth,
                                                   aspect: window.geometry.aspect, barMode: false)
        if Self.differs(panelParams, appliedPanelParams) {
            appliedPanelParams = panelParams
            panelMaterial.custom.value = panelParams
            panel.model?.materials = [panelMaterial]
        }
        let barAspect = ControlBarLayout.width / ControlBarLayout.height
        let barParams = GlassMaterial.parameters(focus: window.focus, ambient: lighting.ambient, warmth: lighting.warmth,
                                                 aspect: barAspect, barMode: true)
        if Self.differs(barParams, appliedBarParams) {
            appliedBarParams = barParams
            barMaterial.custom.value = barParams
            bar.model?.materials = [barMaterial]
        }
    }

    private static func differs(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
        abs(a.x - b.x) > 0.004 || abs(a.y - b.y) > 0.01 || abs(a.z - b.z) > 0.01 || abs(a.w - b.w) > 0.0001
    }
}

/// Soft ring that follows the gaze / pointer hit point on a window.
@MainActor
final class ReticleEntity {
    let entity = ModelEntity()
    private var material: CustomMaterial?
    private var lastPinch: Float = -1

    init() {
        let mesh = MeshResource.generatePlane(width: 0.05, height: 0.05)
        if let m = try? GlassMaterial.makeReticle() {
            material = m
            entity.model = ModelComponent(mesh: mesh, materials: [m])
        } else {
            var fallback = UnlitMaterial(color: UIColor(white: 1, alpha: 0.8))
            fallback.blending = .transparent(opacity: 0.8)
            entity.model = ModelComponent(mesh: mesh, materials: [fallback])
        }
        entity.isEnabled = false
    }

    func update(point: SIMD3<Float>?, normalTowardViewer: SIMD3<Float>, viewer: SIMD3<Float>, pinch: Float) {
        guard let point else {
            entity.isEnabled = false
            return
        }
        entity.isEnabled = true
        let distance = max(simd_length(viewer - point), 0.3)
        let position = point + normalTowardViewer * 0.006
        entity.position = position
        entity.scale = SIMD3<Float>(repeating: distance * 0.55)
        entity.look(at: viewer, from: position, relativeTo: nil)
        if var m = material, abs(pinch - lastPinch) > 0.01 {
            lastPinch = pinch
            m.custom.value = SIMD4<Float>(pinch, 0, 0, 0)
            material = m
            entity.model?.materials = [m]
        }
    }
}

/// All visuals of one RealityKit scene root. The phone's ARView owns one; the USB-C glasses
/// output owns one per eye.
@MainActor
final class SpatialSceneBinding {
    let root = Entity()
    let isPrimary: Bool
    private var visuals: [UUID: WindowVisual] = [:]
    private let reticle = ReticleEntity()

    init(isPrimary: Bool) {
        self.isPrimary = isPrimary
        root.name = isPrimary ? "spatial-root-primary" : "spatial-root-external"
        root.addChild(reticle.entity)
    }

    struct ReticleState {
        var point: SIMD3<Float>?
        var normal: SIMD3<Float>
        var viewer: SIMD3<Float>
        var pinch: Float
    }

    func sync(windows: [SpatialWindow], lighting: RoomLighting, reticle state: ReticleState) {
        let liveIDs = Set(windows.map(\.id))
        for (id, visual) in visuals where !liveIDs.contains(id) {
            visual.root.removeFromParent()
            visuals.removeValue(forKey: id)
        }
        for window in windows {
            let visual: WindowVisual
            if let existing = visuals[window.id] {
                visual = existing
            } else if let created = try? WindowVisual(window: window, castsShadow: isPrimary) {
                visuals[window.id] = created
                root.addChild(created.root)
                visual = created
            } else {
                continue
            }
            visual.sync(window: window, lighting: lighting)
        }
        reticle.update(point: state.point, normalTowardViewer: state.normal, viewer: state.viewer, pinch: state.pinch)
    }
}
