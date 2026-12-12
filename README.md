# SpatialOS

A visionOS-style spatial computing shell for **iPhone 16 Pro Max** (iOS 18+, Swift 6) with a companion
Rust PC host for 4K-class screen mirroring.

| Area | Implementation |
|---|---|
| Mixed reality core | `ARSessionController` — `sceneReconstruction = .mesh` (LiDAR), `environmentTexturing = .automatic`, ARWorldMap + window-layout persistence (`WorldMapStore`), 120 Hz `DisplayLinkDriver` |
| Glass UI | `GlassShader.metal` (RealityKit surface shader), `SpatialWindowManager`, Spatial Snap Grid, curved cinema mesh, gaze reticle + CoreHaptics |
| Media | `WebWindowContent` (YouTube / TikTok / Instagram / X / Browser → `LiveTexture`), glass control bar, `SpatialAudioEngine` |
| PC mirror | `QRScannerView` (AVFoundation) → `MirrorClient` (Network.framework) → `HEVCDecoder` (VideoToolbox) → `MirrorWindowContent`; virtual keyboard, trackpad, clipboard sync |
| Hands & glasses | `HandTracker` (Vision `VNDetectHumanHandPoseRequest`, air pinch / drag), `GlassesManager` + `ExternalDisplayController` (USB-C XREAL / Rokid / VITURE), OLED-black `TrackpadScreen` |
| Cloud build | `project.yml` (XcodeGen) + `.github/workflows/build-ipa.yml` → `SpatialOS.ipa` artifact |

## Build the iPhone app

```bash
brew install xcodegen
xcodegen generate
open SpatialOS.xcodeproj      # run on a physical iPhone (ARKit / LiDAR / TrueDepth need hardware)
```

GitHub Actions (`build-ipa.yml`) archives on `macos-latest` and uploads **SpatialOS.ipa**. The CI IPA is
*unsigned*: re-sign it with your own certificate (Sideloadly, AltStore, `fastlane resign`, Xcode Organizer…)
before installing.

## Run the PC host (Windows / Linux)

Requirements: [FFmpeg](https://ffmpeg.org/) on `PATH` (HEVC encoder: NVENC, QuickSync, AMF or libx265),
Rust 1.75+. On Linux an X11 session plus `libxcb`, `libxdo`, `libxtst` dev packages.

```bash
cd pc-host
cargo run --release -- --fps 60            # prints the pairing QR in the terminal
```

Useful flags: `--display N`, `--origin X,Y` (secondary display position), `--scale 50`, `--bitrate 40`,
`--encoder hevc_nvenc|hevc_qsv|hevc_amf|libx265`, `--light-terminal`, `--no-input`, `--no-clipboard`,
`--list-displays`. On the phone: **PC Mirror → scan the QR**. Both devices must be on the same network;
allow the host through the firewall on first run (default port `47800`).

Wire protocol: `[type u8][len u32 BE][payload]` — see `MirrorProtocol.swift` / `pc-host/src/protocol.rs`.

## VR headset, worlds & assistant (Phase 7)

* **VR Mode** (dock): landscape side-by-side stereo for a phone-in-headset viewer. Calibrate IPD (55–72 mm) and
  lens correction on the floating bar, then control everything hands-free: look at a button for 1.2 s (ring fills,
  glass click + haptic). Look down for the Control Center (apps, worlds, assistant, clock, battery, notifications).
* **Worlds**: IMAX hall, night summit with aurora, cosmic nebula, rainy zen garden. Immersion Dial 0–100 %
  (HUD knob, Control Center, or Camera Control picker). Hands and people stay visible via ARKit segmentation.
* **Vision Co-Pilot**: tap the mic (or dwell on it) and ask in Arabic — "اقرأ", "ترجم", "اشرح ما أمامي".
  Reading / translating / describing works offline; add an OpenAI or Gemini key in Settings for free-form questions.
* **Camera Control / volume**: swipe Camera Control for Window Depth and Immersion; full press pins the window;
  volume up / down pushes / pulls the selected window.

## Hand gestures, glass keyboard & apps (Phase 8)

* **Air gestures** (back camera, 25 Hz): pinch = click (glass click + haptic); pinch + move = drag a window, or
  resize it by dragging a corner; open palm for 0.8 s = toggle the control center; pinch with both hands and move
  them apart / together = scale the window. With no hand in view, gaze dwell takes over for panels.
* **3D glass keyboard**: curved panel in the scene (visible in both VR eyes). English / عربي / 123, space, delete,
  return / search, dictation. Press by pinch, touch or 0.7 s gaze. Feeds the browser address bar, web pages,
  the PC and the Vision Co-Pilot.
* **Apps**: Control Center or dock → Apps. Shows installed apps (40 known schemes). Pick one, then
  *Open in glasses · 3D Window* (web version in a floating window, works inside the 360° worlds) or *Open native app*.

## Live web apps, glass dock, VR & keyboard (Phase 10)

* **Web apps** (YouTube, Instagram, TikTok, X, Google Maps, Messenger, WhatsApp Web, ChatGPT, Browser) render live:
  the hidden `WebHostContainer` sits inside the app window behind the AR view, `WebFramePump` captures at 30 fps on
  its own clock and `TextureUploadWorker` uploads frames in the background — the 120 Hz touch / render loop never waits.
* **Dock**: one floating glass capsule (≤ 340 pt) — Apps · Worlds · VR · Assistant · Keyboard · More.
* **VR**: tap **Exit VR** (top of either eye) or tap with two fingers anywhere to leave; inside the headset look
  down 25° for the mini dock (dwell 1.2 s on an icon — volume buttons may also click when the system still delivers them
  with the camera off), 40° for the control center.
  The camera and LiDAR are off in VR (gyroscope head tracking, a 360° world as backdrop) to keep the phone cool.
* **Keyboard**: appears only when you tap a text field in a page or press a keyboard button; it docks under the
  window, tilted toward you, and closes with its ✕.

## Controls

* **Look** at a window (front-camera eye gaze) → frame glows, haptic tick, audio rises; others duck.
* **Touch**: touch / swipe the page directly (tap = click, swipe = scroll with momentum, drag = pan maps), drag the
  white grab pill to move the window, drag a corner to resize, pinch with two fingers to scale, depth bar on the
  left edge to push / pull, double-tap the grab pill to toggle curved cinema.
* **Air pinch** (back camera sees your hand): pinch = click, pinch + move = drag / scroll.
* **Glasses**: plug in XREAL / Rokid / VITURE over USB-C → the scene moves to the glasses, the phone
  becomes an all-black trackpad (1-finger move, tap, 2-finger scroll / right-click, 3-finger drag).

## Known platform limits

* iPhone has no true eye tracker; gaze uses ARKit user-face tracking (`lookAtPoint`) and falls back to
  the device-centre ray where unsupported.
* ARKit and the QR scanner both need the camera, so the AR session pauses while scanning.
* Glasses mode has no head tracking (the phone is not on your head); use the trackpad's turn / recenter keys.
* DRM video (Netflix etc.) does not render through snapshot textures.

## Phase 9 notes

* Apps (YouTube, Instagram, TikTok, X, Browser, ChatGPT, WhatsApp Web …) always open as embedded 3D web windows
  with persistent logins; nothing launches external apps.
* Windows are tied to ARAnchors; when ARKit reports limited tracking they are frozen until it recovers.
* When a world reaches ~100 % immersion the camera / LiDAR / ARKit pause and the gyroscope drives the view
  (cooler, longer battery). Lower the dial to resume AR. Thermal state throttles frame rate, web rendering and particles.
* Volume buttons act as an instant click while the phone is in the headset (VR mode).
