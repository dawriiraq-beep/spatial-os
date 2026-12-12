import QuartzCore
import RealityKit
import simd
import SwiftUI

/// One round icon on the Home View.
struct HomeItem: Equatable {
    enum Action: Equatable {
        case app(String)
        case world(Int)          // ImmersiveEnvironment.rawValue, −1 = real room (live camera)
        case pcMirror
    }

    /// Texture cache key.
    let id: String
    let title: String
    let symbol: String
    let top: SIMD3<Double>
    let bottom: SIMD3<Double>
    let action: Action

    var buttonID: String {
        switch action {
        case .app(let id): return "app:\(id)"
        case .world(let raw): return "world:\(raw)"
        case .pcMirror: return "mirror"
        }
    }
}

enum HomeTab: String, Equatable {
    case apps, worlds
}

/// Geometry of the curved Home View. Icon sprites are 220×280 px: a 150 px glossy circle centred at
/// (110, 95) with the label under it — `glassSurface`'s sprite halo uses the same numbers.
enum HomeLayout {
    static let columns = 6
    static let rows = 3
    static var pageSize: Int { columns * rows }
    static let iconCanvas = CGSize(width: 220, height: 280)
    static let iconSize = SIMD2<Float>(0.17, 0.17 * 280 / 220)
    /// Arc radius around the eye position at opening (also the depth of the middle row).
    static let radius: Float = 1.35
    /// Spacing along the arc between columns, and between rows (metres).
    static let columnSpacing: Float = 0.205
    static let rowSpacing: Float = 0.235
    /// Top and bottom rows sit a little closer: a gentle bowl around the user.
    static let bowlDepth: Float = 0.035
    /// How far a hovered icon floats toward the user, and how much it grows.
    static let hoverLift: Float = 0.045
    static let hoverGrow: Float = 0.12

    static let barCanvas = CGSize(width: 1100, height: 120)
    static let barSize = SIMD2<Float>(0.64, 0.64 * 120 / 1100)

    static func barButtons() -> [PanelButton] {
        func rect(_ x: CGFloat, _ w: CGFloat) -> CGRect {
            CGRect(x: x / barCanvas.width, y: 0, width: w / barCanvas.width, height: 1)
        }
        return [
            PanelButton(id: "tab-apps", rect: rect(20, 230)),
            PanelButton(id: "tab-worlds", rect: rect(250, 230)),
            PanelButton(id: "page-", rect: rect(540, 120)),
            PanelButton(id: "page+", rect: rect(840, 120)),
            PanelButton(id: "close", rect: rect(975, 115))
        ]
    }
}

/// Glossy round visionOS icon: colour gradient sphere, inner shade, specular highlight, white glyph, glass rim,
/// label underneath. Transparent around it (the panel draws it as a sprite with a hover halo).
struct HomeIconArtwork: View {
    let item: HomeItem

    var body: some View {
        let top = Color(red: item.top.x, green: item.top.y, blue: item.top.z)
        let bottom = Color(red: item.bottom.x, green: item.bottom.y, blue: item.bottom.z)
        ZStack {
            ZStack {
                Circle().fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
                Circle().fill(RadialGradient(colors: [.clear, .black.opacity(0.28)], center: .center,
                                             startRadius: 38, endRadius: 78))
                Ellipse()
                    .fill(LinearGradient(colors: [.white.opacity(0.62), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 110, height: 60)
                    .offset(y: -40)
                Image(systemName: item.symbol)
                    .font(.system(size: 60, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.30), radius: 4, y: 2)
                Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0.12)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing),
                                      lineWidth: 2.5)
            }
            .frame(width: 150, height: 150)
            .shadow(color: .black.opacity(0.35), radius: 8, y: 5)
            .position(x: 110, y: 95)

            Text(item.title)
                .font(.system(size: 23, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                .frame(width: 210)
                .position(x: 110, y: 206)
        }
        .frame(width: HomeLayout.iconCanvas.width, height: HomeLayout.iconCanvas.height)
    }
}

/// Glass capsule under the grid: Apps / Worlds tabs, page arrows + dots, close.
struct HomeBarArtwork: View {
    let tab: HomeTab
    let page: Int
    let pageCount: Int
    let highlight: String?

    var body: some View {
        let c = HomeLayout.barCanvas
        ZStack {
            segment("Apps", symbol: "square.grid.3x3.fill", selected: tab == .apps, hovered: highlight == "tab-apps")
                .position(x: 135, y: c.height / 2)
            segment("Worlds", symbol: "mountain.2.fill", selected: tab == .worlds, hovered: highlight == "tab-worlds")
                .position(x: 365, y: c.height / 2)
            arrow("chevron.left", enabled: page > 0, hovered: highlight == "page-")
                .position(x: 600, y: c.height / 2)
            HStack(spacing: 12) {
                ForEach(0..<max(pageCount, 1), id: \.self) { i in
                    Circle().fill(Color.white.opacity(i == page ? 0.95 : 0.3)).frame(width: 14, height: 14)
                }
            }
            .position(x: 750, y: c.height / 2)
            arrow("chevron.right", enabled: page < pageCount - 1, hovered: highlight == "page+")
                .position(x: 900, y: c.height / 2)
            Image(systemName: "xmark")
                .font(.system(size: 34, weight: .bold))
                .frame(width: 76, height: 76)
                .background(Circle().fill(Color.white.opacity(highlight == "close" ? 0.38 : 0.18)))
                .position(x: 1032, y: c.height / 2)
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }

    private func segment(_ title: String, symbol: String, selected: Bool, hovered: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 28, weight: .semibold))
            Text(title).font(.system(size: 32, weight: .semibold, design: .rounded))
        }
        .frame(width: 216, height: 82)
        .background(Capsule().fill(Color.white.opacity(selected ? 0.34 : (hovered ? 0.18 : 0.0))))
    }

    private func arrow(_ symbol: String, enabled: Bool, hovered: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 36, weight: .bold))
            .opacity(enabled ? 1 : 0.25)
            .frame(width: 84, height: 84)
            .background(Circle().fill(Color.white.opacity(hovered && enabled ? 0.24 : 0.0)))
    }
}

/// visionOS-style Home View floating in the room: a curved grid of 3 rows of glossy round icons around the
/// user (top / bottom rows slightly closer, like a bowl), each icon its own 3D sprite panel that floats
/// toward you, grows and gains a glowing glass halo when the hand, gaze or finger is on it. Icons fade in with
/// a staggered cascade; Apps / Worlds tabs and paging in the glass capsule underneath.
@MainActor
final class HomeView {
    let icons: [SpatialPanel]
    let bar = SpatialPanel(id: "home-bar", size: HomeLayout.barSize)
    var panels: [SpatialPanel] { icons + [bar] }

    private(set) var isOpen = false
    private(set) var tab: HomeTab = .apps
    private(set) var page = 0
    /// Bar button under the pointer (set by the app each frame).
    var barHighlight: String?

    let apps: [HomeItem]
    let worlds: [HomeItem]

    private var origin = SIMD3<Float>.zero
    private var forward = SIMD3<Float>(0, 0, -1)
    private var shownAt: CFTimeInterval = 0
    private var textures: [String: TextureResource] = [:]
    private var slotItems: [String?]
    private var appear: [Float]
    private var barKey = ""

    init() {
        // Every stored property is initialised before `self` is touched (the bar is configured last).
        icons = (0..<HomeLayout.pageSize).map { slot in
            let panel = SpatialPanel(id: "home-\(slot)", size: HomeLayout.iconSize)
            panel.cornerRadius = -1          // sprite mode in `glassSurface` (no frosted plate, hover halo)
            panel.minRenderInterval = 0
            return panel
        }
        slotItems = Array(repeating: nil, count: HomeLayout.pageSize)
        appear = Array(repeating: 0, count: HomeLayout.pageSize)

        var appItems: [HomeItem] = DeviceAppCatalog.all.map { app in
            let c = SIMD3<Double>(app.color[0], app.color[1], app.color[2])
            let top = c + (SIMD3<Double>(repeating: 1) - c) * 0.28
            return HomeItem(id: "app:\(app.id)", title: app.name, symbol: app.symbol, top: top, bottom: c * 0.72,
                            action: .app(app.id))
        }
        appItems.append(HomeItem(id: "mirror", title: "PC Mirror", symbol: "display",
                                 top: SIMD3<Double>(0.45, 0.85, 0.85), bottom: SIMD3<Double>(0.08, 0.45, 0.50),
                                 action: .pcMirror))
        apps = appItems

        var worldItems: [HomeItem] = ImmersiveEnvironment.allCases.map { world in
            let colors = world.previewColors
            return HomeItem(id: "world:\(world.rawValue)", title: world.title, symbol: world.symbol,
                            top: colors.top, bottom: colors.bottom, action: .world(world.rawValue))
        }
        worldItems.append(HomeItem(id: "world:-1", title: "Real Room", symbol: "camera.viewfinder",
                                   top: SIMD3<Double>(0.75, 0.78, 0.82), bottom: SIMD3<Double>(0.25, 0.27, 0.30),
                                   action: .world(-1)))
        worlds = worldItems

        bar.cornerRadius = 0.5
        bar.minRenderInterval = 0.1
    }

    private var items: [HomeItem] { tab == .apps ? apps : worlds }

    var pageCount: Int { max((items.count + HomeLayout.pageSize - 1) / HomeLayout.pageSize, 1) }

    private var pageItems: [HomeItem] {
        let start = page * HomeLayout.pageSize
        guard start < items.count else { return [] }
        return Array(items[start..<min(start + HomeLayout.pageSize, items.count)])
    }

    func item(forButton id: String) -> HomeItem? {
        (apps + worlds).first { $0.buttonID == id }
    }

    // MARK: Open / close / paging

    func open(viewer: ViewerPose) {
        isOpen = true
        origin = viewer.position
        forward = viewer.horizontalForward
        restartCascade()
    }

    func close() {
        isOpen = false
    }

    func toggle(viewer: ViewerPose) {
        if isOpen { close() } else { open(viewer: viewer) }
    }

    func setTab(_ newTab: HomeTab) {
        guard newTab != tab else { return }
        tab = newTab
        page = 0
        restartCascade()
    }

    func nextPage() {
        guard page < pageCount - 1 else { return }
        page += 1
        restartCascade()
    }

    func previousPage() {
        guard page > 0 else { return }
        page -= 1
        restartCascade()
    }

    private func restartCascade() {
        shownAt = CACurrentMediaTime()
        for i in appear.indices { appear[i] = 0 }
    }

    // MARK: Frame update

    func update(dt: Float, now: CFTimeInterval, viewer: ViewerPose) {
        let fadeK = smoothingFactor(rate: 10, dt: dt)
        let current = pageItems
        var renderBudget = 3                 // SwiftUI icon renders per frame (cached afterwards)
        let columns = HomeLayout.columns
        let mid = Float(columns - 1) / 2

        for (slot, panel) in icons.enumerated() {
            let item = slot < current.count ? current[slot] : nil
            if let item, slotItems[slot] != item.id, isOpen {
                if let texture = textures[item.id] {
                    assign(texture, item: item, to: panel, slot: slot)
                } else if renderBudget > 0, let texture = PanelRenderer.texture(HomeIconArtwork(item: item)) {
                    renderBudget -= 1
                    textures[item.id] = texture
                    assign(texture, item: item, to: panel, slot: slot)
                }
            }
            let ready = item != nil && slotItems[slot] == item?.id
            let col = slot % columns, row = slot / columns
            let delay = Double(abs(Float(col) - mid)) * 0.03 + Double(row) * 0.05
            let visible = isOpen && ready && now - shownAt >= delay
            appear[slot] += ((visible ? 1 : 0) - appear[slot]) * fadeK
            if !visible && appear[slot] < 0.01 { appear[slot] = 0 }
            panel.opacity = appear[slot]

            // Place on the curved grid: columns along the arc, rows stacked, top / bottom rows nearer.
            let glow = panel.hoverGlow
            let angle = -(Float(col) - mid) * HomeLayout.columnSpacing / HomeLayout.radius
            let direction = simd_quatf(angle: angle, axis: SIMD3<Float>(0, 1, 0)).act(forward)
            var distance = HomeLayout.radius - (row == 1 ? 0 : HomeLayout.bowlDepth) - glow * HomeLayout.hoverLift
            distance += (1 - appear[slot]) * 0.25
            var position = origin + direction * distance
            position.y = origin.y - 0.02 + Float(1 - row) * HomeLayout.rowSpacing
            panel.position = position
            panel.orientation = faceRotation(from: position, toward: origin)
            panel.scale = (0.85 + 0.15 * appear[slot]) * (1 + HomeLayout.hoverGrow * glow)
        }

        // Glass capsule under the grid.
        let barTarget: Float = isOpen ? 1 : 0
        bar.opacity += (barTarget - bar.opacity) * fadeK
        if !isOpen && bar.opacity < 0.01 { bar.opacity = 0 }
        var barPosition = origin + forward * (HomeLayout.radius - 0.06)
        barPosition.y = origin.y - 0.02 - 1.5 * HomeLayout.rowSpacing - 0.09
        bar.position = barPosition
        bar.orientation = faceRotation(from: barPosition, toward: origin)
        if isOpen || bar.opacity > 0.01 {
            let highlight = bar.hoverGlow > 0.3 ? barHighlight : nil
            let key = "\(tab.rawValue)|\(page)|\(pageCount)|\(highlight ?? "")"
            if key != barKey,
               let texture = PanelRenderer.texture(HomeBarArtwork(tab: tab, page: page, pageCount: pageCount,
                                                                  highlight: highlight)) {
                barKey = key
                bar.setArtwork(texture, buttons: HomeLayout.barButtons())
            }
        }
    }

    private func assign(_ texture: TextureResource, item: HomeItem, to panel: SpatialPanel, slot: Int) {
        panel.setArtwork(texture, buttons: [PanelButton(id: item.buttonID, rect: CGRect(x: 0, y: 0, width: 1, height: 1))])
        slotItems[slot] = item.id
    }
}
