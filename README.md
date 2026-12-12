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

## Controls

* **Look** at a window (front-camera eye gaze) → frame glows, haptic tick, audio rises; others duck.
* **Touch**: drag the glass bezel to move, tap content to click, pinch to resize, two-finger vertical drag to
  push / pull, double-tap to toggle curved cinema.
* **Air pinch** (back camera sees your hand): pinch = click, pinch + move = drag / scroll.
* **Glasses**: plug in XREAL / Rokid / VITURE over USB-C → the scene moves to the glasses, the phone
  becomes an all-black trackpad (1-finger move, tap, 2-finger scroll / right-click, 3-finger drag).

## Known platform limits

* iPhone has no true eye tracker; gaze uses ARKit user-face tracking (`lookAtPoint`) and falls back to
  the device-centre ray where unsupported.
* ARKit and the QR scanner both need the camera, so the AR session pauses while scanning.
* Glasses mode has no head tracking (the phone is not on your head); use the trackpad's turn / recenter keys.
* DRM video (Netflix etc.) does not render through snapshot textures.
