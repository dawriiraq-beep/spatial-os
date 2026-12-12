# SpatialOS — Autonomous Production Engineering Rules
You are building **SpatialOS**, a flagship visionOS-caliber Spatial Computing OS for iPhone 16 Pro Max (iOS 18+, Swift 6, ARKit, RealityKit, Metal, Vision, VideoToolbox) with a companion Rust low-latency PC screen-mirroring host.

## Strict Autonomous Execution Protocol
1. **Never stop to ask questions or request confirmation.** Make decisive senior-architect choices and execute continuously until all phases in `BUILD_PLAN.md` are 100% complete.
2. **Zero Stubs / Zero Placeholders:** Never write `// TODO`, `fatalError("Not implemented")`, or simplified mock logic. Every Swift, Metal, Rust, and YAML file must contain complete, production-ready, compilable code.
3. **Isolation:** Work strictly inside `/opt/spatial-os`. Never touch `/opt/dawri`.
4. **Self-Verification Loop:** After completing each phase, audit all created files for Swift 6 strict concurrency safety (`Sendable`, `@MainActor`), missing imports, `Info.plist` permissions, and `project.yml` target references, updating `BUILD_PLAN.md` checkboxes `[x]` as you go.

## Hard Rule — No Swift/Xcode on the Linux ARM server
5. **Never download, install, or run Swift toolchains, Xcode, `swiftc`, `swift build`, or any iOS SDK on this Linux ARM server** (no `swift.org` tarballs, no `swiftc -parse`, no Docker Swift images). iOS frameworks (ARKit, RealityKit, SwiftUI, Metal…) only build on macOS via GitHub Actions (`.github/workflows/build-ipa.yml`). Verify Swift/Metal by careful manual review only; Rust (`cargo check/test`) and YAML checks are allowed locally.

## Hard Rule — Head tracking & rotation math (no hand-written conventions)
6. **Never write hand-made quaternion conjugations, convention latching / guessing (e.g. `latchConvention`), anchor-delta re-expression (`q₀⁻¹·q` conjugated into another frame), or gyro "fallbacks" layered on top of ARKit.** These caused repeated wrong-axis / drifting head rotation.
   - **AR mode** (ARKit running, immersion < 100 %): the head pose is `ARFrame.camera.transform` only (`ARWorldTrackingConfiguration`, `worldAlignment = .gravity`). Do **not** start `CMMotionManager` or apply any CoreMotion rotation to the camera, scene root or windows — ARKit already fuses the gyroscope.
   - **Gyro mode** (VR headset / fully immersive 360° worlds, ARKit paused): use only `MotionHeadTracker`'s single conversion `yaw · Rx(−90°) · attitude.quaternion · Rz(θ_interface)` with `.xArbitraryZVertical` (portrait 0°, landscape-right −90°, landscape-left +90°, upside-down 180°). Its result is already the render-camera orientation; do not add a second display turn.
   - **Recenter** changes only the world-Y yaw term — never pitch or roll.
   - Any change to this math must be checked against concrete cases in a comment (phone upright in portrait → camera +Y = world +Y; landscape-right upright → device +X = world +Y; forward −Z horizontal in both).
7. **Hand tracking orientation:** `VNImageRequestHandler(cvPixelBuffer: ARFrame.capturedImage, orientation:)` gets `.right` in portrait and `.up` in landscape-right (from the window scene's real interface orientation). Touch, gaze and volume-button input must never depend on, or wait for, camera hand tracking.

## Hard Rule — Visual self-verification after every push
8. **After every push to `master`, look at the app before calling anything done.**
   - Wait for the "Build SpatialOS IPA" run of that commit to finish (both jobs: `Archive & package IPA` and `Simulator screenshots (iPhone 16 Pro Max)`); poll the GitHub Actions REST API. Never push again while that run is still in progress (the workflow's `concurrency` cancels it).
   - Download the run's `simulator-screenshots` artifact into a new, empty temporary folder on this server (scratchpad), unzip it, and open **every** PNG with the `Read` tool: `screen_1_home.png`, `screen_2_launcher.png`, `screen_3_keyboard.png`, `screen_4_vr.png`. Also read the `[SOSCapture]` lines in the `log_*.err.txt` files (scene state, `systemKeyboardShows`, crashes).
   - If any screen shows a **black screen**, **cut-off bars / letterboxing**, the **iOS system keyboard**, **two cursor rings at once**, or a **tilted panel**, fix the cause in the code at once, commit, push, and repeat the whole check, until all four screens are clean and the run produced `SpatialOS.ipa`.
   - Simulator limits (not bugs): there is no camera, ARKit world tracking or gyroscope, so the home screen shows the 360° Lake world instead of the live room (`AppModel.worldTrackingAvailable == false`) and the VR hand feed reports `Cam: off`. A black frame is still a bug.
