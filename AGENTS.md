# Mobile Dive

Read README.md and Docs/Development.md first. Edit iOS, Tests, Tools and Website. Generated build trees are disposable. Keep the local tunnel scoped, preserve owner consent, foreground checks and sensitive-screen protections. Use offline tests before a device run. Use a physical device, paid service, signing team or release channel only when authorized. Never log or commit credentials, device records, pairing material, personal captures or developer support payloads.

## Universal Interaction & Anti-Patch Rule

Never write hardcoded coordinate magic numbers, single-device assumptions, or app-specific hacks to patch an isolated failure.
1. **Prompts & visual guidance** must teach human first-principles of iOS interaction and **visual control boundaries** (choose touch/drag start and end points strictly inside the target control's visible bounds and relative screen zones rather than memorized coordinates), so the same guidance works universally on slab iPhones (e.g., iPhone 17), foldable iPhones (folded outer & unfolded inner screens), portrait, landscape, and split-pane layouts.
2. **Center vs. Extreme-Edge Polarization**: Eliminate ambiguous border-zone touches. Regular taps, long-presses, and in-card/in-row swipes must start at the **dead center (interior heart)** of the target control—and cramped edge/bottom targets must be scrolled into the central screen comfort zone first—while system bezel gestures (Notification Center, Control Center, edge-back) must start right on the **0-pixel physical screen edge**.
3. **Native input physics & OperationGuard** must model general geometric and physical laws (such as bezel-edge touch entry curves, post-animation screen stability, in-place UI updates vs. cross-page loops, and direction/region-aware action bucketing), never app-specific business branches.

## Build Cache & Disk Hygiene

1. **Fixed DerivedData Reuse**: Always pass `-derivedDataPath build/DerivedData` for local `xcodebuild` builds and checks. Never place `DerivedData` inside `~/.gemini/antigravity/brain/`, `/tmp` timestamped folders, or per-run random directories, and avoid creating duplicate global `~/Library/Developer/Xcode/DerivedData/MobileDive-*` trees.
2. **Low-Concurrency & No Unauthorized Simulators**: Run at most one heavy `xcodebuild` / `swift` / `cargo` task at a time (`-jobs 2` for local checks, `-jobs 1` for Release archive). Never boot or reuse any iOS Simulator unless the user explicitly asks for simulator execution.
3. **Post-Release Cleanup**: Temporary `.xcarchive` bundles, unpacked validation payloads, and ad-hoc export directories created outside `scripts/ota/publish-ota.sh` must be deleted immediately after verification or upload succeeds; `scripts/ota/publish-ota.sh` automatically strips intermediate `DerivedData` and retains only the 2 most recent `.ota-build/` releases.
