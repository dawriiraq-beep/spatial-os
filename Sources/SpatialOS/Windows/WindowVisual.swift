import RealityKit
import simd
import UIKit

/// RealityKit representation of one SpatialWindow inside one scene (phone AR view or glasses view).
@MainActor
final class WindowVisual {
    let windowID: UUID
    let root = Entity()
    private let panel = ModelEntity()
    /// Extruded glass pane behind the content (real 3D thickness; hidden for the curved cinema screen).
    private let slab = ModelEntity()
    private let bar = ModelEntity()
    private let grab = ModelEntity()
    /// White ⌟ resize handle at the bottom-right corner (flat windows).
    private let corner = ModelEntity()
    private var cornerMaterial: CustomMaterial?
    private var appliedCornerOpacity: Float = -1
    private var appliedBarCount = -1
    private var grabMaterial: CustomMaterial
    private var panelMaterial: CustomMaterial
    private var barMaterial: CustomMaterial
    private var appliedGeometryRevision = -1
    private var appliedBarRevision = -1
    private var appliedPanelParams = SIMD4<Float>(repeating: -999)
    private var appliedBarParams = SIMD4<Float>(repeating: -999)

    init(window: SpatialWindow, castsShadow: Bool, sortGroup: ModelSortGroup) throws {
        windowID = window.id
        let placeholder = window.content.texture.resource
        panelMaterial = try GlassMaterial.make(texture: placeholder, aspect: window.geometry.aspect, barMode: false)
        let barAspect = window.barWidth / ControlBarLayout.height
        barMaterial = try GlassMaterial.make(texture: placeholder, aspect: barAspect, barMode: true)

        let grabAspect = ControlBarLayout.grabWidth / ControlBarLayout.grabHeight
        grabMaterial = try GlassMaterial.make(texture: try GlassMaterial.whiteTexture(), aspect: grabAspect, barMode: true)
        grabMaterial.custom.value = GlassMaterial.parameters(focus: 0.6, ambient: 1, warmth: 0, aspect: grabAspect, barMode: true)
        grab.model = ModelComponent(mesh: try WindowGeometry.flat(width: ControlBarLayout.grabWidth,
                                                                   height: ControlBarLayout.grabHeight).makeMesh(),
                                    materials: [grabMaterial])
        grab.components.set(ModelSortGroupComponent(group: sortGroup, order: 1))
        grab.name = "grab"
        root.name = "window-\(window.id.uuidString)"
        panel.name = "panel"
        bar.name = "bar"
        panel.model = ModelComponent(mesh: try window.geometry.makeMesh(), materials: [panelMaterial])
        bar.model = ModelComponent(mesh: try WindowGeometry.flat(width: window.barWidth,
                                                                 height: ControlBarLayout.height).makeMesh(),
                                   materials: [barMaterial])
        appliedBarCount = window.controls.count
        // Panel material references the live content texture (updated through its DrawableQueue).
        panelMaterial.custom.texture = .init(window.content.texture.resource)
        panel.model?.materials = [panelMaterial]
        if castsShadow {
            panel.components.set(GroundingShadowComponent(castsShadow: true))
        }
        panel.components.set(ModelSortGroupComponent(group: sortGroup, order: 0))
        bar.components.set(ModelSortGroupComponent(group: sortGroup, order: 1))
        slab.name = "slab"
        slab.model = ModelComponent(mesh: try Self.slabMesh(for: window.geometry), materials: [GlassMaterial.makeSlab()])
        slab.components.set(ModelSortGroupComponent(group: sortGroup, order: -1))
        slab.isEnabled = !window.geometry.isCurved
        root.addChild(slab)
        root.addChild(panel)
        root.addChild(bar)
        root.addChild(grab)
        if let texture = ControlBarRenderer.cornerTexture() {
            var material = try GlassMaterial.makePanel(texture: texture, aspect: 1, cornerRadius: -1)
            material.custom.value = GlassMaterial.panelParameters(glow: 0, opacity: 0.6, aspect: 1, cornerRadius: -1)
            corner.model = ModelComponent(mesh: try WindowGeometry.flat(width: ControlBarLayout.cornerSize,
                                                                        height: ControlBarLayout.cornerSize).makeMesh(),
                                          materials: [material])
            corner.components.set(ModelSortGroupComponent(group: sortGroup, order: 2))
            corner.name = "corner"
            cornerMaterial = material
            root.addChild(corner)
        }
        corner.position = window.cornerLocalCenter
        corner.isEnabled = !window.geometry.isCurved
        grab.position = window.grabLocalCenter
        bar.scale = SIMD3<Float>(repeating: window.ornamentScale)
        grab.scale = SIMD3<Float>(repeating: window.ornamentScale)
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
        // Cinema mode shows only the cinema screen; minimized windows are hidden.
        let visible = window.isShown
        if root.isEnabled != visible { root.isEnabled = visible }
        guard visible else { return }
        root.transform = Transform(scale: SIMD3<Float>(repeating: window.scale),
                                   rotation: window.orientation,
                                   translation: window.position)

        if window.geometryRevision != appliedGeometryRevision {
            appliedGeometryRevision = window.geometryRevision
            if let mesh = try? window.geometry.makeMesh() {
                panel.model?.mesh = mesh
            }
            if window.geometry.isCurved {
                slab.isEnabled = false
            } else if let mesh = try? Self.slabMesh(for: window.geometry) {
                slab.model?.mesh = mesh
                slab.isEnabled = true
            }
            bar.position = window.barLocalCenter
            grab.position = window.grabLocalCenter
            bar.scale = SIMD3<Float>(repeating: window.ornamentScale)
            grab.scale = SIMD3<Float>(repeating: window.ornamentScale)
            corner.position = window.cornerLocalCenter
            corner.isEnabled = !window.geometry.isCurved && cornerMaterial != nil
            appliedPanelParams = SIMD4<Float>(repeating: -999)
        }
        if window.controls.count != appliedBarCount {
            // The content switched its ornament (e.g. gallery grid ↔ player): new capsule width.
            appliedBarCount = window.controls.count
            if let mesh = try? WindowGeometry.flat(width: window.barWidth, height: ControlBarLayout.height).makeMesh() {
                bar.model?.mesh = mesh
            }
            appliedBarParams = SIMD4<Float>(repeating: -999)
            refreshBarTexture(for: window)
        } else if window.barRevision != appliedBarRevision {
            refreshBarTexture(for: window)
        }
        // The ⌟ handle brightens with the window's focus glow.
        if var material = cornerMaterial, corner.isEnabled {
            let opacity = 0.5 + 0.5 * clamp(window.focus, 0, 1)
            if abs(opacity - appliedCornerOpacity) > 0.02 {
                appliedCornerOpacity = opacity
                material.custom.value = GlassMaterial.panelParameters(glow: 0, opacity: opacity, aspect: 1, cornerRadius: -1)
                cornerMaterial = material
                corner.model?.materials = [material]
            }
        }

        let panelParams = GlassMaterial.parameters(focus: window.focus, ambient: lighting.ambient, warmth: lighting.warmth,
                                                   aspect: window.geometry.aspect, barMode: false)
        if Self.differs(panelParams, appliedPanelParams) {
            appliedPanelParams = panelParams
            panelMaterial.custom.value = panelParams
            panel.model?.materials = [panelMaterial]
        }
        let barAspect = window.barWidth / ControlBarLayout.height
        let barParams = GlassMaterial.parameters(focus: window.focus, ambient: lighting.ambient, warmth: lighting.warmth,
                                                 aspect: barAspect, barMode: true)
        if Self.differs(barParams, appliedBarParams) {
            appliedBarParams = barParams
            barMaterial.custom.value = barParams
            bar.model?.materials = [barMaterial]
        }
    }

    /// Slab for the flat footprint of `geometry` (the curved cinema screen never shows it).
    private static func slabMesh(for geometry: WindowGeometry) throws -> MeshResource {
        try GlassSlabMesh.make(width: geometry.width, height: geometry.height)
    }

    private static func differs(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
        abs(a.x - b.x) > 0.004 || abs(a.y - b.y) > 0.01 || abs(a.z - b.z) > 0.01 || abs(a.w - b.w) > 0.0001
    }
}

