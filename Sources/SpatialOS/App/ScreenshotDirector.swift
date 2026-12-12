import Foundation
import Metal
import UIKit

/// The four screens the CI simulator job photographs (`.github/workflows/build-ipa.yml`, job "Simulator
/// screenshots"). CI launches the app with `-SOSCapture <scene>`, waits, then runs
/// `xcrun simctl io <device> screenshot`. Without that launch argument nothing in this file runs.
enum CaptureScene: String, Sendable {
    /// Fresh launch, nothing touched (`screen_1_home.png`).
    case home
    /// The glass launcher with its three tabs (`screen_2_launcher.png`).
    case launcher
    /// Browser window, a page field tapped through the real touch path → glass keyboard (`screen_3_keyboard.png`).
    case keyboard
    /// Stereo VR headset mode (`screen_4_vr.png`).
    case vr
}

/// Drives the app into a `CaptureScene` through the same entry points the user's input reaches, and logs what
/// it did (`[SOSCapture] …` lines in the CI app log) — including every time iOS tried to raise its own keyboard.
@MainActor
final class ScreenshotDirector {
    static let shared = ScreenshotDirector()

    private var systemKeyboardShows = 0
    private var observer: NSObjectProtocol?
    private var started = false

    /// The scene requested on the command line (`-SOSCapture keyboard` → `UserDefaults` argument domain).
    static var requestedScene: CaptureScene? {
        UserDefaults.standard.string(forKey: "SOSCapture").flatMap(CaptureScene.init(rawValue:))
    }

    func runIfRequested(model: AppModel) {
        guard !started, let scene = Self.requestedScene else { return }
        started = true
        let metal = MTLCreateSystemDefaultDevice()?.name ?? "none"
        log("scene=\(scene.rawValue) metal=\(metal) worldTracking=\(AppModel.worldTrackingAvailable)")
        observer = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                ScreenshotDirector.shared.systemKeyboardShows += 1
                ScreenshotDirector.shared.log("iOS system keyboard will show (count \(ScreenshotDirector.shared.systemKeyboardShows))")
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            switch scene {
            case .home:
                break
            case .launcher:
                if !model.homeOpen { model.toggleHome() }
            case .keyboard:
                await self.runKeyboardScene(model: model)
            case .vr:
                model.enterVR()
            }
            self.log("ready scene=\(scene.rawValue) \(model.diagnosticsText)")
            try? await Task.sleep(for: .seconds(6))
            self.log("settled scene=\(scene.rawValue) systemKeyboardShows=\(self.systemKeyboardShows) \(model.diagnosticsText)")
        }
    }

    /// Opens the browser, waits for the page, then taps its first text field via the window's own pointer path
    /// (`pointerBegan` / `pointerEnded` → click JS → `onTextFieldTap`), exactly like a finger or an air pinch.
    private func runKeyboardScene(model: AppModel) async {
        model.open(.browser)
        guard let web = model.windows.windows.last?.content as? WebWindowContent else {
            log("keyboard: browser window did not open")
            return
        }
        // Up to 15 s for the page to finish loading.
        for _ in 0..<30 where web.isLoading {
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await Task.sleep(for: .seconds(1))
        if let field = await web.locateEditableField() {
            log("keyboard: tapping page field at u=\(field.u) v=\(field.v)")
            web.pointerBegan(u: field.u, v: field.v)
            web.pointerEnded(u: field.u, v: field.v, cancelled: false)
            try? await Task.sleep(for: .seconds(2))
        } else {
            log("keyboard: no text field found on \(web.persistedURL ?? "?")")
        }
        if !model.textInput.isVisible {
            // The page offered no field (offline runner): the address field opens the same glass keyboard.
            log("keyboard: glass keyboard not open after the tap — opening it on the address field")
            model.textInput.present(.webAddress(web), title: web.title)
        }
        log("keyboard: glass keyboard visible=\(model.textInput.isVisible)")
    }

    /// Unbuffered (stderr), so every line is in the CI log even if the app is terminated right after.
    func log(_ message: String) {
        FileHandle.standardError.write(Data("[SOSCapture] \(message)\n".utf8))
    }
}
