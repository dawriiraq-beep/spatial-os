# SpatialOS — Build Plan

Target: iPhone 16 Pro Max · iOS 18+ · Swift 6 · ARKit / RealityKit / Metal / Vision / VideoToolbox
Companion: Rust PC host (`pc-host/`) for H.265 screen mirroring.

## Phase 1 — Core Spatial & LiDAR Engine
- [x] ARKit session: `sceneReconstruction = .mesh`, `environmentTexturing = .automatic`
- [x] LiDAR occlusion + receivesLighting + grounding shadows
- [x] ARWorldMap save / restore + window layout persistence
- [x] 120 Hz ProMotion driver (`CADisableMinimumFrameDurationOnPhone`, `CADisplayLink` 120 Hz range)

## Phase 2 — Glass UI & Metal Shaders
- [x] `GlassShader.metal` (frosted glass, room-light rim reflection, focus glow)
- [x] `SpatialWindowManager` (open / move / resize / zoom / close)
- [x] Spatial Snap Grid (arc arrangement)
- [x] Curved Cinema Mesh
- [x] Gaze Hover Reticle + CoreHaptics

## Phase 3 — Spatial Media & Audio
- [x] Web surfaces (YouTube / TikTok / Instagram / X / Browser) on RealityKit textures
- [x] Floating glass control bar
- [x] `SpatialAudioEngine` (focus-driven ducking)

## Phase 4 — PC Mirroring
- [x] QR scanner (AVFoundation)
- [x] Low-latency receiver + VideoToolbox HEVC hardware decode
- [x] Touch trackpad, virtual keyboard, clipboard sync
- [x] Rust host: capture → HEVC → TCP, terminal QR

## Phase 5 — Air Hand Tracking & USB-C Glasses
- [x] Vision hand pose, air pinch / drag
- [x] USB-C AR glasses detection + external display scene (mono / side-by-side)
- [x] OLED-black Spatial Trackpad mode

## Phase 6 — Cloud pipeline & final audit
- [x] `project.yml` (XcodeGen) + Info.plist
- [x] `.github/workflows/build-ipa.yml`
- [x] Final audit (Swift 6 concurrency, imports, plist, project refs, Rust build)

## Phase 7 — VR headset mode, 360° worlds, AI co-pilot, Camera Control
- [x] Side-by-side stereo renderer (`ExternalDisplayController` ×2 ARViews), head tracking, IPD 55–72 mm calibration panel, Metal lens-distortion post-process (`LensDistortion.metal`, `LensDistortionPass`)
- [x] Camera passthrough per eye + person/hand segmentation overlay (`PassthroughRenderer`)
- [x] Hands-free gaze dwell click (1.2 s filling reticle arc, glass-click earcon, haptic) on window controls and panel buttons
- [x] Look-down Control Center (circular glass buttons, clock / battery, notification center) — `PanelCoordinator`, `PanelArtwork`
- [x] `ImmersiveEnvironmentManager` + `Environments.metal`: IMAX hall (ambient spill from video), night summit + aurora, cosmic nebula + orbiting planets, rainy zen garden with interactive ripples
- [x] Immersion Dial (HUD knob, control-center ±, Camera Control picker) 0 %→100 %, LiDAR occlusion lifted while immersed, `.personSegmentationWithDepth`
- [x] `SpatialVisionAssistant`: Arabic speech in (`SFSpeechRecognizer`), voice out (`AVSpeechSynthesizer`), floating answer card, on-device OCR / classification / translation, optional OpenAI & Gemini Vision (Keychain-stored key)
- [x] `CameraControlBridge`: `AVCaptureEventInteraction` (press = pin, volume = depth nudge) + Camera Control slider (depth) and picker (immersion)
- [x] `project.yml` / Info.plist: Speech, microphone, camera, landscape-right; frameworks Speech / Translation / NaturalLanguage / Security / ImageIO

## Phase 8 — Hand gestures, 3D glass keyboard, device app launcher
- [x] `HandGestureTracker` (Vision, private serial queue, 25 Hz, Sendable `HandFrame` → `@MainActor`): pinch click (<0.045, glass click + haptic), pinch & drag (move window / corner resize), open palm 0.8 s → control center, two-hand pinch scale; gaze dwell fallback when no hand is visible
- [x] `SpatialGlassKeyboard`: curved 3D glass panel drawn into every scene binding (both eyes), English / Arabic / symbols, space, delete, return/search, dictation; pinch, touch or 0.7 s gaze dwell with key highlight
- [x] `SpatialTextInputBridge` → browser address, focused web page, PC mirror, Vision Co-Pilot question field
- [x] `DeviceAppLauncher`: 40 `LSApplicationQueriesSchemes`, `canOpenURL` scan, circular glass app grid panel, "Open in glasses (3D window)" and "Open native app"
- [x] `project.yml`: `LSApplicationQueriesSchemes` (40), verified YAML

## Phase 9 — visionOS-grade UI, embedded apps, LiDAR locking, thermal engine
- [x] Glass windows: no grey frame (content to the rounded edge), 0.5 pt specular rim, one capsule (back, reload, keyboard, recenter, −, +, close) + wide white grab pill with enlarged hit boxes (bar, pill, corners)
- [x] HUD: status dot replaces the text bar, floating colour glass dock with spring magnification, depth dial; removed duplicated window bar
- [x] All apps open inside SpatialOS (embedded `WKWebView` windows, shared `WKWebsiteDataStore.default()`, per-service desktop/mobile User-Agent, inline video); ChatGPT + WhatsApp Web added; no `UIApplication.open` / URL schemes
- [x] Every window has an `ARAnchor` (re-anchored when it settles, refined by ARKit); tracking-loss freeze (.limited / .relocalizing); "recenter" button
- [x] One-finger drag on a spherical path with critically-damped spring (`smoothDamp`), pinch-to-scale, depth dial, touch passthrough to web pages
- [x] VR: look-down 30° shows / hides a 3D Dock + Control Center in both eyes, 1.5 s dwell ring + haptic, volume buttons = instant click, IPD panel hide / reopen (saved)
- [x] Worlds: cross-fade transitions, 3D light particles (motes / fireflies / stardust / petals), ambient light tints window glass
- [x] Pro AR: `.personSegmentationWithDepth` + `.sceneDepth`, LiDAR occlusion, light estimation + environment texturing
- [x] Thermal & battery: `ThermalGovernor` (fps, web snapshot rate / resolution, particles), ARKit + camera + LiDAR paused when fully immersed (gyroscope head tracking), LiDAR mesh frozen after the first scan and woken by >0.5 m movement

## Phase 10 — Live web rendering, glass dock, VR exit & roll-free stereo, docked keyboard, direct touch
- [x] Black web windows fixed: `WebHostContainer` lives in the key `UIWindow` at index 0 behind the ARView (alpha 0.011, touches off, group opacity off, scale-to-fit transform so every tile is exposed); each `WKWebView` at its real CSS size and full opacity (the old 0.02 per-view alpha leaked into every capture)
- [x] `WebFramePump`: own 30 Hz `CADisplayLink`, decoupled from the 120 Hz render / touch loop; `takeSnapshot` (`afterScreenUpdates = true`, out-of-process) for pages, render-server `drawHierarchy` only while hardware video plays
- [x] `TextureUploadWorker`: scaling, GPU upload and average-colour readback on a background queue with its own `CIContext` / command queue; `DrawableQueue` drawable presented back on the main actor (kept instead of `replace(withImage:)`, which re-creates and uploads a texture synchronously on the main thread)
- [x] Web apps with full HTTPS URLs and matching Safari 18 User-Agents: YouTube, Instagram, TikTok, X, Google Maps, Messenger, WhatsApp Web, ChatGPT, Browser (Maps / Messenger promoted to first-class services)
- [x] Floating visionOS glass dock: one centred capsule ≤ 340 pt, 28 pt corners, `.ultraThinMaterial`, 0.5 pt specular rim, soft shadow, six SF Symbol glyphs (glass gradient, glow when active) — no clipping; app library card + "more" menu for everything else; slim side depth bar
- [x] VR: "Exit VR" capsule centred at the top of both eyes, two-finger tap to exit, dock "Exit VR" item; roll-free camera (`levelCameraRotation`) so windows / keyboard stay upright with horizontal eye offsets
- [x] VR: 1.2 s gaze dwell with hover haptic, reticle always visible; 25° look-down mini glass dock (capsule panel), 40° adds the control center under it
- [x] 3D keyboard hidden by default; opens on a text-field tap inside a page (click JS reports editability) or a keyboard button, closes from a header ✕ / tapping elsewhere / closing the window; docked under the window (top edge 0.12 m below the control capsule), level, tilted 15° toward the user, spring-followed
- [x] Direct touch: raycast → page CSS point via `visualViewport`; coalesced scrolling (native `UIScrollView` offset for documents, one in-flight JS call for inner scrollers) with fling momentum; pointer drag forwarding for Maps / canvases; editing via `execCommand`
- [x] Moving only by the grab pill (damped spring `springStep`), corner resize, pinch scales the window under the fingers, two-finger push removed (conflicted with pinch)
- [x] Extruded 3D glass slab behind every flat window (`GlassSlabMesh`, clear-coated PBR glass, matching rounded silhouette)
- [x] ARKit camera + LiDAR off in VR and fully immersive worlds: gyroscope head pose (`MotionHeadTracker`, see below), phone view switches to a non-AR gyroscope camera; in AR mode ARKit's own pose is the only head pose (tracking freeze holds windows during `.limited` / `.relocalizing`)

## Phase 11 — visionOS-grade polish: instant camera, zero-lag capture, air hands, Home View, 6 worlds
- [x] Instant live camera: `ARSessionController.start` runs the session synchronously (no map wait); the saved ARWorldMap is read + unarchived off the main actor and relocalizes afterwards; highest-resolution 60 fps back-camera format chosen once for every re-run; launch always at 0 % immersion with the camera-feed background
- [x] Exit VR → `restoreLivePassthrough()`: world cleared, immersion 0 % rendered instantly, AR camera mode + `.cameraFeed()`, ARKit re-run; camera watchdog re-runs a stalled session (no grey / frozen backdrop)
- [x] Power policy keyed on the dial target: ARKit stops only at 100 % (after the world faded fully in) or in VR, resumes the moment the dial drops below 100 %; dial detents at 0 % / 100 %
- [x] Focus-based capture: exactly one primary window (cinema → pointer → focused) at 30 fps; all others 4 fps, one background capture per pump tick (round-robin); textures ≤ 1280×720 (portrait 720×1280), background captures ≤ 960×540; video `drawHierarchy` drawn at texture size; panel materials only re-assigned on change; shared panel placeholder (no per-panel DrawableQueue); unused `.sceneDepth` dropped
- [x] Back-camera hands: Vision at 30 Hz on its own queue with upright `.right` orientation (mapping back to sensor space before `displayTransform`), One-Euro cursor filter, pinch dead zone (air tap never scrolls), pinch-and-hold 0.45 s grabs a window, independent `.hand` / `.touch` / `.trackpad` pointer streams (touch and air pinch work at the same time)
- [x] 3D air cursor ring (reticle hand mode): follows the hand ray onto windows / panels or 1 m out, halo while hovering, tightens into a glowing ring on pinch
- [x] Roll lock: `SpatialWindow.orientation` / `targetOrientation` are projected to pure yaw in `didSet` (ARKit anchor refinements, restored layouts, drags)
- [x] Tidy: arc arrangement counts the capsule + grab pill under every window (no overlapping rows); dock "Tidy" glyph, control-center "Tidy"
- [x] Cinema Mode button on every window capsule: 3 m-radius ~95° curved screen, other windows hidden, surroundings dimmed by a fading dark sphere; one cinema screen at a time
- [x] Six Metal 360° worlds in `Environments.metal` (≤ 3 fbm4 per pixel, seam-free periodic noise): Alpine Lake Dawn (rippling mirror lake, alpenglow, dawn clouds, mist), Desert Night Stars (Milky Way with dust lanes, twinkling stars, moon, shooting stars, rippled dunes), Above the Clouds (golden cloud sea, god rays, cirrus), Tropical Lagoon (caustics, turquoise shallows, islands, sun glitter), IMAX Theater (true ambilight: left / centre / right screen colours packed 24-bit into `custom_parameter`), Rainy Neon Loft (skyline, flickering neon, balcony, wet tiles, rain); per-world 3D particles (pollen, embers, sparkles, spray, dust, rain) and a `DirectionalLight` key light (IMAX: the picture's colour / brightness); gaze ripples on the water worlds
- [x] Progressive immersion: the world opens as a soft-edged portal anchored to the heading at selection and widens with the dial until it wraps around at 100 %
- [x] visionOS Home View (`HomeView`): curved 6×3 grid on a 1.35 m arc (bowl: outer rows nearer), every icon its own 3D sprite panel (glossy gradient sphere, specular, glyph, rim, label) — hover floats it 4.5 cm toward you, grows 12 % and adds a glass halo (`glassSurface` sprite mode); staggered cascade; Apps / Worlds tabs + paging capsule; replaces the flat launcher and the 2D library card
- [x] Spatial Workspaces: named, viewer-relative window arrangements (+ world and immersion) in `workspaces.json`; one-tap restore from the dock's More ▸ Workspaces menu, manage sheet (save with name, rename, delete)

## Phase 12 — On-device runtime fixes (no new features)
- [x] Black camera at launch: camera permission checked / requested before `ARSession.run` (denied → "Camera access is off" card with Open Settings instead of a silent black screen); every (re)start runs a lean `ARWorldTrackingConfiguration` (no front-camera face gaze, segmentation, LiDAR mesh or initial map) and adds them ~1 s after the first frame; the saved-map relocalization waits for a live camera; session failures re-run with fewer extras (front camera dropped first, then lean only) instead of re-running the failing configuration; `.cameraFeed()` background and 0 % immersion at launch; Camera Control's AVCaptureSession starts only after ARKit streams; foreground return re-runs a stalled camera at once
- [x] Black web windows: `drawHierarchy` capture path removed — `WKWebView.takeSnapshot` only (no `CALayer.render(in:)` anywhere), 15 fps for the active window / 2 fps for background windows, ≤ 960 px wide; landscape web views have a real 960×600 frame (portrait feeds keep 540×960 / 640×960); host container alpha 0.02 on that one level, web views `isUserInteractionEnabled = false`; a snapshot WebKit never answers is dropped after 1 s and `afterScreenUpdates` switched off
- [x] Hand tracking: Vision hand pose at 15 Hz on `DispatchQueue.global(qos: .userInitiated)` (below the 120 Hz touch / render path), fed from `session(_:didUpdate:)`; `VNImageRequestHandler(cvPixelBuffer:orientation:)` gets `.right` in portrait / `.up` in landscape-right, plus `displayTransform`, from the window scene's real interface orientation; only thumb + index tips required (wrist may be out of frame); 2D `HandCursorOverlay` ring follows the fingertips and turns green on pinch
- [x] Head tracking rebuilt (no hand-written rotation conventions): AR mode (ARKit running, immersion < 100 %) uses ARKit's `camera.transform` only (`ARWorldTrackingConfiguration`, `.gravity`) — CoreMotion is stopped and never rotates the camera, scene or windows (the old tracking-loss gyro fallback, scene-root compensation and `latchConvention`-style conjugation are gone). VR headset / fully immersive worlds (ARKit paused): `MotionHeadTracker` polls one static `CMMotionManager` (`.xArbitraryZVertical`, 100 Hz) from the 120 Hz tick and converts directly: `yaw · Rx(−90°) · q · Rz(θ_interface)` (portrait 0°, landscape-right −90°, landscape-left +90°); the yaw aligns CoreMotion's arbitrary heading with ARKit's at hand-off; `recenter()` changes only that yaw (pitch / roll untouched) — wired to VR calibration "Done", the control center's Home button in gyro mode and Settings › "Recenter view"
- [x] Input independence: touch (direct raycast per touch event), gaze ray and volume-button gaze click run on the main 120 Hz path regardless of camera hand tracking; in VR (camera off, so `AVCaptureEventInteraction` gets no events) `VolumeButtonObserver` detects volume presses via `AVAudioSession.outputVolume` KVO and restores the volume with a hidden `MPVolumeView`
- [x] Build badge: "Build: #<commit count> · <short sha>" top-left (`CFBundleVersion` + `SOSGitCommit` injected by `build-ipa.yml` with full-history checkout)

## Phase 13 — visionOS principles on iPhone: silent haptics, live passthrough, VR air hands, ornaments, Arabic launcher, gallery, 7 environments
- [x] Silent micro-haptics: no interface sound anywhere (earcon synthesis and every pinch / dwell / window earcon removed); one `UIImpactFeedbackGenerator(style: .light)` click at intensity 0.65, kept `prepare()`d (re-prepared after every click and whenever a hand is visible)
- [x] Instant live passthrough: nothing opaque under / over the AR view at 0 % (clear SwiftUI + ARView backgrounds, black only in VR / glasses); per-tick guard keeps AR camera mode + `.cameraFeed()` whenever ARKit owns the head pose; the Camera Control sliders' capture session is stopped for good (ARKit re-run) if it interrupts ARKit within 8 s of starting
- [x] VR air hands: ARKit stays paused (gyro head pose untouched); `HandCameraFeed` (back camera 640×480 @ 15 fps, sensor-native, Vision `.up` in landscape-right) → hand pose; hand points become world rays via the camera FOV and the gyro head pose; hand ring + gaze reticle drawn in both eyes; click by air pinch, 1.2 s dwell or volume buttons (de-duplicated); ARKit restarts only after the feed released the camera
- [x] Window ornaments: capsule 20 pt below each window — minimize · to top · voice search · search / address · back · forward · giant cinema · close (mirror / gallery have their own sets); white ⌟ resize handle at the bottom-right; minimize / restore from the launcher
- [x] Ergonomics: windows, arcs and the launcher on the eye line (8° below eye level in the headset); dynamic distance scaling keeps a window's angular size when pushed away / pulled closer
- [x] visionOS launcher (Arabic, right to left): glass plate with tabs التطبيقات · البيئات · النوافذ المفتوحة; apps ChatGPT, واتساب, تيك توك, إنستغرام, يوتيوب / المعرض, المتصفح, Claude, Gemini; "رتّب قدامي" + "إخفاء"; immersion ± on the environments tab; open windows + save / restore Spatial Workspaces on the windows tab
- [x] Palm flip (open hand turned over < 1.2 s) → quick capsule: time, battery, immersion ±, VR on / off, launcher
- [x] Gallery (المعرض): PhotosPicker handheld, in-window Photos library grid in VR; photos and videos on the giant curved screen with −10 s · play / pause · +10 s · speed · mute
- [x] Voice search (SFSpeechRecognizer, Arabic or English by keyboard language) with live transcript and auto-submit; glass AR / EN keyboard under the active window
- [x] Seven environments: your room (live camera), dark cinema (pure black, camera off), beach, sea sunrise, lake, starry night, luxury lounge (Metal); retired IMAX / clouds / neon shaders and the ambilight GPU readback removed
- [x] PC pairing QR via `VNDetectBarcodesRequest` on live ARKit / VR-feed frames (no camera hand-off); AVFoundation scanner kept only when no camera stream exists
- [x] Liquid Glass: lighter translucent frost, top-edge specular and a view-dependent highlight gliding over windows and panels
- [x] Claude + Gemini web apps
- [x] PC pairing from the launcher (الكمبيوتر icon, works inside the headset with a glass cue card + ✕ cancel); cinema-screen ornament / grab pill scaled 2.2× for gaze dwell; VR hand camera frame rate set after the session commit, ray aspect from the real buffer size

## Phase 14 — Visual self-verification + five on-device fixes
- [x] CI visual loop: `build-ipa.yml` job "Simulator screenshots (iPhone 16 Pro Max)" (parallel to the IPA archive) builds for the Simulator, picks / creates an iPhone 16 Pro Max, grants privacy, launches `-SOSCapture home|launcher|keyboard|vr` (`ScreenshotDirector`) and uploads `screen_1_home.png` … `screen_4_vr.png` + app logs as `simulator-screenshots`; CLAUDE.md rule 8 makes reading every screenshot after each push mandatory
- [x] No-camera mode: without ARKit world tracking (Simulator) the app never asks for the camera or runs ARKit; it opens the Lake world at 100 % on the non-AR camera instead of a black backdrop
- [x] Voice search crash ("تحدث الآن"): permissions checked first (requested only when undetermined), fresh `AVAudioEngine` per session after the audio session is active, input format validated before `installTap` (its NSException is uncatchable), every throwing step in `do/catch`, one microphone owner between the keyboard and the Co-Pilot; privacy strings also mirrored as `INFOPLIST_KEY_*`
- [x] No iOS keyboard for web pages (handheld and VR): WebKit's content view gets a runtime subclass with an empty `inputView` / nil accessory bar; a document-start script sets `inputmode="none"` on focus, remembers the field (`__sosField`, typing target for the glass keyboard) and posts `sosFocus` → glass AR / EN keyboard under the window (within 2 s of a tap; page autofocus does not pop it). The field is not blurred — blurring would leave the glass keyboard nothing to type into. The HUD's system-keyboard address alert is gone
- [x] Single active cursor: a visible hand hides the gaze reticle at once (handheld: the 2D fingertip ring is the cursor; VR: the 3D hand ring in both eyes); the reticle returns 0.8 s after the hand left; gaze dwell pauses meanwhile and VR volume clicks go to the hand's target; the 15 fps VR hand feed and silent haptics unchanged
- [x] Edge to edge: `.frame(maxWidth/maxHeight: .infinity)` + `.ignoresSafeArea(.all)` on the root, the AR view and the stereo host; the stereo controller ignores layout margins; `.cameraFeed()` at 0 %
- [x] Roll lock for every panel (IPD / lens calibration, control center, answer card): pure-yaw `yawFacing` toward the viewer (windows were already yaw-only)
- [x] Diagnostics strip top-left in every mode: `Build: #N · sha` + `Cam | Hand | VR`, refreshed twice a second

## Verification status

| Check | Result |
|---|---|
| Rust host `cargo check` (Linux, rustc stable) | pass, 0 warnings in crate |
| Rust unit tests (protocol, AU splitter) + real FFmpeg/x265 pipeline → AU/keyframe framing | pass |
| Rust final link on this build box | not possible here (X11 dev libs `libxdo`/`libxcb-shm`/`libxcb-randr` absent); CI `build-host.yml` installs them |
| Phase 1–6 Swift files: `swiftc -parse` + `MirrorProtocol.swift` Swift 6 compile (done once, before the no-Swift-on-Linux rule) | pass |
| Phase 7–8 Swift / Metal files | manual review only (Swift toolchains are forbidden on this server); first compile = `build-ipa.yml` on macOS |
| Phase 10 Swift / Metal files | manual review (Swift 6 isolation, `@Sendable` boxes for cross-queue frames, imports) + bracket-balance check; compiled by `build-ipa.yml` |
| Phase 14 Swift files | manual review (Swift 6 isolation of the WebKit runtime-subclass blocks, `@Sendable` speech / notification callbacks, imports); compiled by both `build-ipa.yml` jobs and checked visually from `simulator-screenshots` |
| Phase 13 Swift / Metal files | manual review (Swift 6 isolation, `@Sendable` Photos / capture / Vision callbacks, imports) + bracket-balance check; compiled by `build-ipa.yml` |
| Phase 12 Swift files | manual review (Swift 6 isolation, Sendable captures in the Vision / snapshot / permission callbacks, imports); compiled by `build-ipa.yml` |
| Phase 11 Swift / Metal files | manual review + bracket-balance check; 11A compiled green in `build-ipa.yml` (run 48958911863), 11B compiled by `build-ipa.yml` |
| Swift files importing ARKit / RealityKit / Metal / VideoToolbox / Vision / SwiftUI | **not compiled** (no Xcode/macOS here); first full compile happens in the `build-ipa.yml` job |
| `project.yml` / workflows YAML parse | pass |
| Concurrency audit (manual): `@MainActor` isolation for all UI/AR/RealityKit types, `@Sendable` system callbacks, `@unchecked Sendable` only for lock/queue-confined `MirrorClient`, `HEVCDecoder`, `FrameMailbox`, `PixelBufferBox`, `UncheckedBox` | done |
| Info.plist keys: camera, local network, motion, microphone, Face (TrueDepth gaze), `CADisableMinimumFrameDurationOnPhone`, background audio, multi-scene (external display), `arkit` capability | done |
