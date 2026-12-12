import Foundation

/// A source of pixels + interaction behind a window (web page, PC mirror …).
@MainActor
protocol WindowContent: AnyObject {
    var texture: LiveTexture { get }
    var contentAspect: Float { get }
    var controls: [WindowControl] { get }
    var title: String { get }
    var isLoading: Bool { get }
    var canGoBack: Bool { get }
    var canGoForward: Bool { get }
    /// Fired when title / loading state changes so the control bar can be redrawn.
    var onChange: (@MainActor () -> Void)? { get set }

    func start()
    func stop()
    /// Called every display frame.
    func tick(now: CFTimeInterval, isFocused: Bool)

    func pointerBegan(u: Float, v: Float)
    func pointerMoved(u: Float, v: Float)
    func pointerEnded(u: Float, v: Float, cancelled: Bool)
    /// Scroll by a fraction of the content size (positive y scrolls the content up).
    func scroll(dx: Float, dy: Float)
    func perform(_ control: WindowControl)

    /// 0…1 volume multiplier supplied by the spatial audio engine.
    func setSpatialGain(_ gain: Float)
    var persistedURL: String? { get }

    /// The control is "on" (drawn highlighted in the ornament), e.g. playing / muted.
    func isActive(_ control: WindowControl) -> Bool
    /// Text drawn instead of the control's glyph (e.g. playback speed), nil for the glyph.
    func label(for control: WindowControl) -> String?
}

extension WindowContent {
    func isActive(_ control: WindowControl) -> Bool { false }
    func label(for control: WindowControl) -> String? { nil }
}
