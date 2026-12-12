import Foundation

/// Persists the ARWorldMap archive and the window layout next to it.
/// All disk I/O happens off the main actor.
actor WorldMapStore {
    static let shared = WorldMapStore()

    private let directory: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = base.appendingPathComponent("SpatialOS", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private var mapURL: URL { directory.appendingPathComponent("room.worldmap") }
    private var layoutURL: URL { directory.appendingPathComponent("layout.json") }
    private var workspacesURL: URL { directory.appendingPathComponent("workspaces.json") }

    func saveMap(_ data: Data) throws {
        try data.write(to: mapURL, options: [.atomic, .completeFileProtection])
    }

    func loadMap() -> Data? {
        try? Data(contentsOf: mapURL, options: .mappedIfSafe)
    }

    func hasMap() -> Bool {
        FileManager.default.fileExists(atPath: mapURL.path)
    }

    func saveLayout(_ layout: PersistedLayout) throws {
        let data = try JSONEncoder().encode(layout)
        try data.write(to: layoutURL, options: [.atomic, .completeFileProtection])
    }

    func loadLayout() -> PersistedLayout? {
        guard let data = try? Data(contentsOf: layoutURL) else { return nil }
        return try? JSONDecoder().decode(PersistedLayout.self, from: data)
    }

    func saveWorkspaces(_ workspaces: [SpatialWorkspace]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(workspaces)
        try data.write(to: workspacesURL, options: [.atomic, .completeFileProtection])
    }

    func loadWorkspaces() -> [SpatialWorkspace] {
        guard let data = try? Data(contentsOf: workspacesURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SpatialWorkspace].self, from: data)) ?? []
    }

    /// Clears the room map and the auto-saved layout. Named workspaces are viewer-relative and survive.
    func clear() {
        try? FileManager.default.removeItem(at: mapURL)
        try? FileManager.default.removeItem(at: layoutURL)
    }
}

/// Serializable description of every open window, in ARWorldMap coordinates.
struct PersistedLayout: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var id: UUID
        var service: String
        var url: String?
        var position: [Float]       // x y z
        var orientation: [Float]    // x y z w
        var scale: Float
        var isCinema: Bool
    }
    var savedAt: Date
    var windows: [Entry]
}
