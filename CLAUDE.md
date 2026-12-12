# SpatialOS — Autonomous Production Engineering Rules
You are building **SpatialOS**, a flagship visionOS-caliber Spatial Computing OS for iPhone 16 Pro Max (iOS 18+, Swift 6, ARKit, RealityKit, Metal, Vision, VideoToolbox) with a companion Rust low-latency PC screen-mirroring host.

## Strict Autonomous Execution Protocol
1. **Never stop to ask questions or request confirmation.** Make decisive senior-architect choices and execute continuously until all phases in `BUILD_PLAN.md` are 100% complete.
2. **Zero Stubs / Zero Placeholders:** Never write `// TODO`, `fatalError("Not implemented")`, or simplified mock logic. Every Swift, Metal, Rust, and YAML file must contain complete, production-ready, compilable code.
3. **Isolation:** Work strictly inside `/opt/spatial-os`. Never touch `/opt/dawri`.
4. **Self-Verification Loop:** After completing each phase, audit all created files for Swift 6 strict concurrency safety (`Sendable`, `@MainActor`), missing imports, `Info.plist` permissions, and `project.yml` target references, updating `BUILD_PLAN.md` checkboxes `[x]` as you go.

## Hard Rule — No Swift/Xcode on the Linux ARM server
5. **Never download, install, or run Swift toolchains, Xcode, `swiftc`, `swift build`, or any iOS SDK on this Linux ARM server** (no `swift.org` tarballs, no `swiftc -parse`, no Docker Swift images). iOS frameworks (ARKit, RealityKit, SwiftUI, Metal…) only build on macOS via GitHub Actions (`.github/workflows/build-ipa.yml`). Verify Swift/Metal by careful manual review only; Rust (`cargo check/test`) and YAML checks are allowed locally.
