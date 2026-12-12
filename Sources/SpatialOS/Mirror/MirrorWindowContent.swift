import CoreVideo
import Foundation
import UIKit

/// Window content that shows the decoded PC screen and forwards spatial pointer input
/// (gaze/pinch, touch, air gestures) as absolute mouse events on the PC.
@MainActor
final class MirrorWindowContent: WindowContent {
    let texture: LiveTexture
    let contentAspect: Float
    var onChange: (@MainActor () -> Void)?
    private(set) var title: String
    let isLoading = false
    let canGoBack = false
    let canGoForward = false
    let persistedURL: String? = nil

    var controls: [WindowControl] { [.keyboard, .trackpad, .cinema, .recenter, .smaller, .larger, .close] }

    private weak var session: MirrorSession?
    private let client: MirrorClient
    private let mailbox: FrameMailbox
    private var framesShown: UInt64 = 0
    private var fpsWindowStart: CFTimeInterval = 0
    private var fpsWindowFrames: UInt64 = 0
    private(set) var measuredFPS: Double = 0

    // pointer
    private var downU: Float = 0, downV: Float = 0
    private var dragging = false

    init(session: MirrorSession, client: MirrorClient, hello: HostHello) throws {
        self.session = session
        self.client = client
        self.mailbox = client.mailbox
        self.title = hello.hostName
        let w = min(max(hello.width, 640), 3840)
        let h = min(max(hello.height, 360), 2160)
        self.texture = try LiveTexture(width: w, height: h)
        self.contentAspect = Float(hello.width) / Float(max(hello.height, 1))
    }

    func start() {}

    func stop() {
        session?.windowClosed()
    }

    func tick(now: CFTimeInterval, isFocused: Bool) {
        // Upload happens on the background worker; leave the newest frame in the mailbox until it is free.
        if !texture.isUploading, let frame = mailbox.take() {
            texture.present(pixelBuffer: frame.buffer)
            framesShown &+= 1
            fpsWindowFrames &+= 1
        }
        if now - fpsWindowStart >= 1 {
            measuredFPS = Double(fpsWindowFrames) / max(now - fpsWindowStart, 0.001)
            fpsWindowFrames = 0
            fpsWindowStart = now
        }
    }

    // MARK: Pointer → mouse

    func pointerBegan(u: Float, v: Float) {
        downU = u; downV = v
        dragging = false
        client.send(input: .move(x: Double(u), y: Double(v)))
    }

    func pointerMoved(u: Float, v: Float) {
        if !dragging, abs(u - downU) > 0.012 || abs(v - downV) > 0.012 {
            dragging = true
            client.send(input: .move(x: Double(downU), y: Double(downV)))
            client.send(input: .button("left", down: true))
        }
        if dragging { client.send(input: .move(x: Double(u), y: Double(v))) }
    }

    func pointerEnded(u: Float, v: Float, cancelled: Bool) {
        if dragging {
            client.send(input: .move(x: Double(u), y: Double(v)))
            client.send(input: .button("left", down: false))
        } else if !cancelled {
            client.send(input: .click("left", count: 1))
        }
        dragging = false
    }

    func scroll(dx: Float, dy: Float) {
        client.send(input: .scroll(dx: Double(dx) * 20, dy: Double(dy) * 20))
    }

    func perform(_ control: WindowControl) {}

    func setSpatialGain(_ gain: Float) {}
}
