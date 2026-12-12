import QuartzCore
import RealityKit
import simd
import SwiftUI

/// One round glass icon on the launcher.
struct HomeItem: Equatable {
    enum Action: Equatable {
        case app(WebService)
        case gallery
        case pcMirror
        case world(Int)          // ImmersiveEnvironment.rawValue, −1 = your room (live camera)
        case window(UUID)
        case workspace(UUID)
        case saveWorkspace
    }

    /// Texture cache key: includes everything the icon draws (title, symbol, dimming).
    let id: String
    let title: String
    let symbol: String
    let top: SIMD3<Double>
    let bottom: SIMD3<Double>
    let action: Action
    /// Drawn faded (a minimized window).
    var dimmed = false

    var buttonID: String {
        switch action {
        case .app(let service): return "app:\(service.rawValue)"
        case .gallery: return "gallery"
        case .pcMirror: return "pc-mirror"
        case .world(let raw): return "world:\(raw)"
        case .window(let id): return "win:\(id.uuidString)"
        case .workspace(let id): return "ws:\(id.uuidString)"
        case .saveWorkspace: return "ws-save"
        }
    }

    static func app(_ service: WebService) -> HomeItem {
        let c = service.tint
        return HomeItem(id: "app:\(service.rawValue)", title: service.arabicTitle, symbol: service.symbol,
                        top: c + (SIMD3<Double>(repeating: 1) - c) * 0.30, bottom: c * 0.62, action: .app(service))
    }

    static let gallery = HomeItem(id: "gallery", title: "المعرض", symbol: "photo.on.rectangle.angled",
                                  top: SIMD3<Double>(1.0, 0.78, 0.42), bottom: SIMD3<Double>(0.86, 0.30, 0.45),
                                  action: .gallery)

    /// PC screen mirroring: scans the host's QR code in the live camera (also inside the headset).
    static let pcMirror = HomeItem(id: "pc-mirror", title: "الكمبيوتر", symbol: "display",
                                   top: SIMD3<Double>(0.45, 0.85, 0.85), bottom: SIMD3<Double>(0.08, 0.45, 0.50),
                                   action: .pcMirror)

    static let saveWorkspace = HomeItem(id: "ws-save", title: "حفظ المساحة", symbol: "plus.square.on.square",
                                        top: SIMD3<Double>(0.72, 0.80, 0.92), bottom: SIMD3<Double>(0.26, 0.32, 0.46),
                                        action: .saveWorkspace)

    @MainActor
    static func window(_ w: SpatialWindow) -> HomeItem {
        let symbol: String
        var tint = SIMD3<Double>(0.45, 0.85, 0.85)
        switch w.kind {
        case .web(let service):
            symbol = service.symbol
            tint = service.tint
        case .mirror:
            symbol = "display"
        case .media:
            symbol = "photo.on.rectangle.angled"
            tint = SIMD3<Double>(0.95, 0.55, 0.45)
        }
        let title = String(w.title.prefix(18))
        return HomeItem(id: "win:\(w.id.uuidString)|\(title)|\(w.isMinimized)", title: title, symbol: symbol,
                        top: tint + (SIMD3<Double>(repeating: 1) - tint) * 0.30, bottom: tint * 0.62,
                        action: .window(w.id), dimmed: w.isMinimized)
    }

    static func workspace(_ ws: SpatialWorkspace) -> HomeItem {
        HomeItem(id: "ws:\(ws.id.uuidString)|\(ws.name)", title: String(ws.name.prefix(18)), symbol: "square.stack.3d.up.fill",
                 top: SIMD3<Double>(0.62, 0.70, 1.0), bottom: SIMD3<Double>(0.30, 0.25, 0.62), action: .workspace(ws.id))
    }
}

enum HomeTab: String, Equatable {
    case apps, worlds, windows
}

/// Geometry of the launcher: a frosted glass plate centred on the eye line with three tabs at the top
/// (Apps · Environments · Open Windows, right to left), a 5 × 2 grid of round glass icons floating just in front
/// of it, and two glass buttons at the bottom ("Arrange in front of me", "Hide"). Arabic UI: everything reads
/// right to left (the first item is the right-most one).
enum HomeLayout {
    static let columns = 5
    static let rows = 2
    static var slotCount: Int { columns * rows }

    /// Icon sprites are 220×280 px: a 150 px glossy circle centred at (110, 95) with the label under it —
    /// `glassSurface`'s sprite halo uses the same numbers.
    static let iconCanvas = CGSize(width: 220, height: 280)
    static let iconSize = SIMD2<Float>(0.15, 0.15 * 280 / 220)

    static let plateCanvas = CGSize(width: 1040, height: 700)
    static let plateSize = SIMD2<Float>(1.04, 0.70)
    /// Distance in front of the viewer when it opens.
    static let distance: Float = 1.25
    /// Icons float this far in front of the plate; a hovered icon comes this much further and grows.
    static let iconLift: Float = 0.022
    static let hoverLift: Float = 0.04
    static let hoverGrow: Float = 0.12

    /// Icon centre in plate fractions (x from the left, y from the top). Slot 0 is the right-most column.
    static func iconCenter(slot: Int) -> SIMD2<Float> {
        let col = slot % columns, row = slot / columns
        let mid = Float(columns - 1) / 2
        return SIMD2<Float>(0.5 + (mid - Float(col)) * 0.18, row == 0 ? 0.38 : 0.665)
    }

    struct TabSpec {
        let tab: HomeTab
        let title: String
        let symbol: String
        let rect: CGRect
    }

    /// Right to left: Apps, Environments, Open Windows.
    static let tabs: [TabSpec] = [
        TabSpec(tab: .apps, title: "التطبيقات", symbol: "square.grid.2x2.fill", rect: CGRect(x: 660, y: 20, width: 280, height: 84)),
        TabSpec(tab: .worlds, title: "البيئات", symbol: "mountain.2.fill", rect: CGRect(x: 380, y: 20, width: 280, height: 84)),
        TabSpec(tab: .windows, title: "النوافذ المفتوحة", symbol: "macwindow.on.rectangle", rect: CGRect(x: 100, y: 20, width: 280, height: 84))
    ]

    static let arrangeRect = CGRect(x: 690, y: 590, width: 290, height: 80)
    static let hideRect = CGRect(x: 60, y: 590, width: 220, height: 80)
    static let immersionMinusRect = CGRect(x: 380, y: 590, width: 80, height: 80)
    static let immersionPlusRect = CGRect(x: 580, y: 590, width: 80, height: 80)

    static func plateButtons(tab: HomeTab) -> [PanelButton] {
        func normalized(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX / plateCanvas.width, y: r.minY / plateCanvas.height,
                   width: r.width / plateCanvas.width, height: r.height / plateCanvas.height)
        }
        var buttons = tabs.map { PanelButton(id: "tab-\($0.tab.rawValue)", rect: normalized($0.rect)) }
        buttons.append(PanelButton(id: "arrange", rect: normalized(arrangeRect)))
        buttons.append(PanelButton(id: "hide", rect: normalized(hideRect)))
        if tab == .worlds {
            buttons.append(PanelButton(id: "imm-", rect: normalized(immersionMinusRect)))
            buttons.append(PanelButton(id: "imm+", rect: normalized(immersionPlusRect)))
        }
        return buttons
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
            .opacity(item.dimmed ? 0.5 : 1)
            .shadow(color: .black.opacity(0.35), radius: 8, y: 5)
            .position(x: 110, y: 95)

            Text(item.title)
                .font(.system(size: 25, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                .frame(width: 214)
                .position(x: 110, y: 208)
        }
        .frame(width: HomeLayout.iconCanvas.width, height: HomeLayout.iconCanvas.height)
    }
}

/// The launcher's glass plate: tabs, the bottom buttons and (Environments tab) the immersion control. High-contrast
/// white type on the frosted glass; the plate itself is the glass shader's panel mode.
struct LauncherPlateArtwork: View {
    let tab: HomeTab
    let highlight: String?
    let immersionPercent: Int
    /// Centred message where the first icon row would be (e.g. no open windows).
    let hint: String?

    var body: some View {
        let c = HomeLayout.plateCanvas
        ZStack {
            Capsule()
                .fill(Color.white.opacity(0.10))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 1.5))
                .frame(width: 856, height: 96)
                .position(x: c.width / 2, y: 62)
            ForEach(HomeLayout.tabs, id: \.title) { spec in
                let selected = spec.tab == tab
                let hovered = highlight == "tab-\(spec.tab.rawValue)"
                HStack(spacing: 10) {
                    Text(spec.title).font(.system(size: 29, weight: .semibold, design: .rounded))
                    Image(systemName: spec.symbol).font(.system(size: 25, weight: .semibold))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: spec.rect.width - 12, height: spec.rect.height - 12)
                .background(Capsule().fill(Color.white.opacity(selected ? 0.34 : (hovered ? 0.18 : 0))))
                .position(x: spec.rect.midX, y: spec.rect.midY)
            }

            if let hint {
                Text(hint)
                    .font(.system(size: 30, weight: .medium, design: .rounded))
                    .opacity(0.75)
                    .position(x: c.width / 2, y: c.height * 0.38)
            }

            glassButton("رتّب قدامي", symbol: "rectangle.3.group", id: "arrange", rect: HomeLayout.arrangeRect)
            glassButton("إخفاء", symbol: "eye.slash", id: "hide", rect: HomeLayout.hideRect)

            if tab == .worlds {
                round("minus", id: "imm-", rect: HomeLayout.immersionMinusRect)
                VStack(spacing: 2) {
                    Text("\(immersionPercent)%").font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("الانغماس").font(.system(size: 17, weight: .medium, design: .rounded)).opacity(0.75)
                }
                .position(x: c.width / 2, y: HomeLayout.immersionMinusRect.midY)
                round("plus", id: "imm+", rect: HomeLayout.immersionPlusRect)
            }
        }
        .foregroundStyle(.white)
        .frame(width: c.width, height: c.height)
    }

    private func glassButton(_ title: String, symbol: String, id: String, rect: CGRect) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 28, weight: .semibold, design: .rounded))
            Image(systemName: symbol).font(.system(size: 25, weight: .semibold))
        }
        .frame(width: rect.width, height: rect.height)
        .background(Capsule().fill(Color.white.opacity(highlight == id ? 0.32 : 0.16)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2))
        .position(x: rect.midX, y: rect.midY)
    }

    private func round(_ symbol: String, id: String, rect: CGRect) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 30, weight: .bold))
            .frame(width: rect.width, height: rect.height)
            .background(Circle().fill(Color.white.opacity(highlight == id ? 0.32 : 0.16)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2))
            .position(x: rect.midX, y: rect.midY)
    }
}

/// visionOS-style launcher floating in the room: a frosted glass plate centred on the comfortable eye line with
/// three tabs, a 5 × 2 grid of round glass icons hovering just in front of it (each its own 3D sprite panel that
/// floats toward you, grows and gains a glowing halo under the hand, gaze or finger), and "Arrange in front of me"
/// / "Hide" at the bottom. Icons fade in with a staggered cascade.
@MainActor
final class HomeView {
    let plate = SpatialPanel(id: "home-plate", size: HomeLayout.plateSize)
    let icons: [SpatialPanel]
    var panels: [SpatialPanel] { [plate] + icons }

    private(set) var isOpen = false
    private(set) var tab: HomeTab = .apps
    /// Plate button under the pointer (set by the app each frame).
    var plateHighlight: String?
    /// Immersion shown on the Environments tab (set by the app).
    var immersionPercent = 0

    let apps: [HomeItem]
    let worlds: [HomeItem]
    /// Open Windows tab: open windows on the first row, "save" + saved workspaces on the second (set by the app).
    private(set) var windowSlots: [HomeItem?] = Array(repeating: nil, count: HomeLayout.slotCount)

    private var center = SIMD3<Float>.zero
    private var facing = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var shownAt: CFTimeInterval = 0
    private var textures: [String: TextureResource] = [:]
    private var slotItems: [String?]
    private var appear: [Float]
    private var plateKey = ""

    init() {
        icons = (0..<HomeLayout.slotCount).map { slot in
            let panel = SpatialPanel(id: "home-\(slot)", size: HomeLayout.iconSize)
            panel.cornerRadius = -1          // sprite mode in `glassSurface` (no frosted plate, hover halo)
            panel.minRenderInterval = 0
            return panel
        }
        slotItems = Array(repeating: nil, count: HomeLayout.slotCount)
        appear = Array(repeating: 0, count: HomeLayout.slotCount)
        // Row 1: ChatGPT, WhatsApp, TikTok, Instagram, YouTube · Row 2: Gallery, Browser, Claude, Gemini, PC.
        let firstRow: [WebService] = [.chatgpt, .whatsapp, .tiktok, .instagram, .youtube]
        apps = firstRow.map(HomeItem.app) + [HomeItem.gallery] + [WebService.browser, .claude, .gemini].map(HomeItem.app)
            + [HomeItem.pcMirror]
        worlds = HomeView.makeWorldItems()
        plate.cornerRadius = 0.09
        plate.minRenderInterval = 0.08
    }

    private static func makeWorldItems() -> [HomeItem] {
        let room = HomeItem(id: "world:-1", title: "غرفتك", symbol: "camera.viewfinder",
                            top: SIMD3<Double>(0.78, 0.80, 0.84), bottom: SIMD3<Double>(0.24, 0.26, 0.30),
                            action: .world(-1))
        return [room] + ImmersiveEnvironment.allCases.map { world in
            let colors = world.previewColors
            return HomeItem(id: "world:\(world.rawValue)", title: world.arabicTitle, symbol: world.symbol,
                            top: colors.top, bottom: colors.bottom, action: .world(world.rawValue))
        }
    }

    private var slots: [HomeItem?] {
        switch tab {
        case .apps: return Self.padded(apps)
        case .worlds: return Self.padded(worlds)
        case .windows: return windowSlots
        }
    }

    private static func padded(_ items: [HomeItem]) -> [HomeItem?] {
        (0..<HomeLayout.slotCount).map { $0 < items.count ? items[$0] : nil }
    }

    func item(forButton id: String) -> HomeItem? {
        (apps + worlds + windowSlots.compactMap { $0 }).first { $0.buttonID == id }
    }

    func setWindowSlots(_ slots: [HomeItem?]) {
        let fitted = (0..<HomeLayout.slotCount).map { $0 < slots.count ? slots[$0] : nil }
        guard fitted != windowSlots else { return }
        windowSlots = fitted
    }

    // MARK: Open / close / tabs

    /// Opens centred `HomeLayout.distance` in front of the viewer, at height `centerY` (the eye line), level.
    func open(viewer: ViewerPose, centerY: Float) {
        isOpen = true
        var c = viewer.position + viewer.horizontalForward * HomeLayout.distance
        c.y = centerY
        center = c
        facing = yawFacing(viewer.position - c)
        restartCascade()
    }

    func close() {
        isOpen = false
    }

    func setTab(_ newTab: HomeTab) {
        guard newTab != tab else { return }
        tab = newTab
        restartCascade()
    }

    private func restartCascade() {
        shownAt = CACurrentMediaTime()
        for i in appear.indices { appear[i] = 0 }
    }

    // MARK: Frame update

    func update(dt: Float, now: CFTimeInterval) {
        let fadeK = smoothingFactor(rate: 10, dt: dt)
        let current = slots
        var renderBudget = 3                 // SwiftUI icon renders per frame (cached afterwards)
        let normal = facing.act(SIMD3<Float>(0, 0, 1))
        let right = facing.act(SIMD3<Float>(1, 0, 0))
        let up = SIMD3<Float>(0, 1, 0)

        // Glass plate.
        plate.opacity += ((isOpen ? 1 : 0) - plate.opacity) * fadeK
        if !isOpen && plate.opacity < 0.01 { plate.opacity = 0 }
        plate.position = center
        plate.orientation = facing
        if isOpen || plate.opacity > 0.01 {
            let highlight = plate.hoverGlow > 0.3 ? plateHighlight : nil
            let hint: String? = (tab == .windows && windowSlots.prefix(HomeLayout.columns).allSatisfy { $0 == nil })
                ? "لا توجد نوافذ مفتوحة" : nil
            let key = "\(tab.rawValue)|\(highlight ?? "")|\(tab == .worlds ? immersionPercent : -1)|\(hint ?? "")"
            if key != plateKey,
               let texture = PanelRenderer.texture(LauncherPlateArtwork(tab: tab, highlight: highlight,
                                                                        immersionPercent: immersionPercent, hint: hint)) {
                plateKey = key
                plate.setArtwork(texture, buttons: HomeLayout.plateButtons(tab: tab))
            }
        }

        // Icons floating in front of the plate.
        for (slot, panel) in icons.enumerated() {
            let item = slot < current.count ? current[slot] : nil
            if let item, slotItems[slot] != item.id, isOpen {
                if let texture = textures[item.id] {
                    assign(texture, item: item, to: panel, slot: slot)
                } else if renderBudget > 0, let texture = PanelRenderer.texture(HomeIconArtwork(item: item)) {
                    renderBudget -= 1
                    if textures.count > 80 { textures.removeAll() }
                    textures[item.id] = texture
                    assign(texture, item: item, to: panel, slot: slot)
                }
            }
            if item == nil { slotItems[slot] = nil }
            let ready = item != nil && slotItems[slot] == item?.id
            let col = slot % HomeLayout.columns, row = slot / HomeLayout.columns
            let delay = Double(col) * 0.03 + Double(row) * 0.06
            let visible = isOpen && ready && now - shownAt >= delay
            appear[slot] += ((visible ? 1 : 0) - appear[slot]) * fadeK
            if !visible && appear[slot] < 0.01 { appear[slot] = 0 }
            panel.opacity = appear[slot]

            let glow = panel.hoverGlow
            let f = HomeLayout.iconCenter(slot: slot)
            let x = (f.x - 0.5) * HomeLayout.plateSize.x
            let y = (0.5 - f.y) * HomeLayout.plateSize.y
            let lift = HomeLayout.iconLift + glow * HomeLayout.hoverLift - (1 - appear[slot]) * 0.05
            panel.position = center + right * x + up * y + normal * lift
            panel.orientation = facing
            panel.scale = (0.85 + 0.15 * appear[slot]) * (1 + HomeLayout.hoverGrow * glow)
        }
    }

    private func assign(_ texture: TextureResource, item: HomeItem, to panel: SpatialPanel, slot: Int) {
        panel.setArtwork(texture, buttons: [PanelButton(id: item.buttonID, rect: CGRect(x: 0, y: 0, width: 1, height: 1))])
        slotItems[slot] = item.id
    }
}
