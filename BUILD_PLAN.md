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

## Verification status (Phase 6 audit)

| Check | Result |
|---|---|
| Rust host `cargo check` (Linux, rustc stable) | pass, 0 warnings in crate |
| Rust unit tests (protocol, AU splitter) + real FFmpeg/x265 pipeline → AU/keyframe framing | pass |
| Rust final link on this build box | not possible here (X11 dev libs `libxdo`/`libxcb-shm`/`libxcb-randr` absent); CI `build-host.yml` installs them |
| All 34 Swift files: `swiftc -parse -swift-version 6` | pass (syntax) |
| `MirrorProtocol.swift` compiled in Swift 6 mode on Linux + wire-format round-trip vs Rust JSON field names | pass |
| Swift files importing ARKit / RealityKit / Metal / VideoToolbox / Vision / SwiftUI | **not compiled** (no Xcode/macOS here); first full compile happens in the `build-ipa.yml` job |
| `project.yml` / workflows YAML parse | pass |
| Concurrency audit (manual): `@MainActor` isolation for all UI/AR/RealityKit types, `@Sendable` system callbacks, `@unchecked Sendable` only for lock/queue-confined `MirrorClient`, `HEVCDecoder`, `FrameMailbox`, `PixelBufferBox`, `UncheckedBox` | done |
| Info.plist keys: camera, local network, motion, microphone, Face (TrueDepth gaze), `CADisableMinimumFrameDurationOnPhone`, background audio, multi-scene (external display), `arkit` capability | done |
