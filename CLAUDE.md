# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

**Islet** — a native SwiftUI macOS app (target: macOS 26 / Tahoe) that turns the MacBook notch into an iPhone-style Dynamic Island. Menu-bar/accessory app (`LSUIElement`), **App Sandbox OFF** and **Hardened Runtime OFF** on purpose, because most features depend on private APIs. Personal use only (no App Store), so fragile/private APIs are acceptable.

## Build & run

```bash
scripts/build.sh [Debug|Release] [--run|--install]
```

- The **configuration must be the first positional arg** (`scripts/build.sh Release --install`). Getting this wrong silently builds/installs the wrong thing.
- `--install` replaces `/Applications/Islet.app` and relaunches; `--run` runs from the build dir.
- The script runs `xcodegen generate` first, then `xcodebuild`, then **re-signs with the `Islet Local Signing` identity** so that TCC/privacy grants (Full Disk Access, Screen Recording, Accessibility, Camera) **survive rebuilds**. Without that identity it falls back to ad-hoc signing and grants reset every build.
- The person usually runs the install build themselves (via a `!`-prefixed shell line) because the installed app needs those persistent privacy grants.
- There is **no test suite** — this is a UI/overlay app verified by running it on a real notched Mac (the notch doesn't exist in the Simulator).

**Debugging is done through logs, not a debugger.** `IsletLog.write(category, message)` appends to `~/Library/Application Support/Islet/<category>.log`. Categories in use: `faceid`, `calls`, `notif`, `hud`. Read these to confirm what the running app actually did.

**xcodegen is the source of truth.** Edit `project.yml`, never `Islet.xcodeproj` by hand (`build.sh` regenerates it). Any file added under `Islet/` is auto-included by the recursive source glob except the paths under `excludes:`.

## Architecture (the big picture)

**One owner, one state machine, one window.**

- `App/IsletApp.swift` → `AppDelegate` → `AppModel.shared.start()`. `AppModel` is a single `@MainActor @Observable` that **owns every service** and wires each service's `onEvent`/callback into the island's state. Service lifecycle (start/stop on settings changes) lives in `AppModel.startOptionalServices()` / `applySettings()` / `observeSettings()`.

- `Notch/NotchStateManager.swift` is the **single source of truth for what the island shows**. `presentation` is computed by priority: sticky transient → face-setup → transient activity → expanded → compact → closed. A **priority queue** of `TransientActivity` (calls > notifications > HUD > …, see `IslandActivities.swift`) is what makes the notch feel like one coherent island instead of competing overlays. The compact mode (music/call/download/recording/timer) is chosen by the `compactProvider` closure that `AppModel` injects.

- `Notch/IslandWindowController.swift` hosts **one fixed-size, transparent, click-through `NSPanel`** at `CGShieldingWindowLevel` covering the whole notch strip. **The window never resizes.** The island's *visible* size and shape are a SwiftUI frame produced by `NotchStateManager.layout(for:presentation:)`, animated reactively.

  **Key pattern — reactive island sizing:** to change the island's size/shape, change what `layout(for:)` returns. Because `layout(for:)` is read inside the SwiftUI view body and reads `@Observable` state, any observable it touches makes the size reactive and animated (via `.animation(value: layout)` in `IslandRootView`). Examples: `compactMusicLyricWidth` (island widens to fit the current lyric line), `selectedTab == .system` (taller for fan sliders). Prefer this over touching the window.

- `Notch/Views/` renders it: `IslandRootView` → `IslandContainer` (clips to `NotchShape`, animates on `layout`) → `IslandContent` routes `.compact(...)` / `.transient(...)` / `.expanded` / `.peek`. Expanded tabs are `ExpandedTab` (enum in `App/AppSettings.swift`); add a tab there + in `ExpandedIslandView.tabContent` + `isTabEnabled`.

- `Features/<Area>/` — each feature is a `@MainActor @Observable` service plus its views. Settings live in `App/AppSettings.swift` (a single `@Observable` backed by `UserDefaults`; each flag is `load(key, default)` in init and `save` in `didSet`).

## Private APIs & native helpers (the fragile, non-obvious parts)

Each private-API dependency is **isolated behind one file** so an OS update only breaks one place. When extending these, keep that isolation.

- **Now Playing** (`Features/Media/NowPlayingService.swift`): the private MediaRemote framework is reached through a small Obj-C **dylib + perl adapter** in `Helpers/MediaRemoteAdapter/`, run as a subprocess.
- **Notification mirroring** (`Features/Notifications/NotificationMirrorProvider.swift`): read-only tail of usernoted's SQLite DB at `~/Library/Group Containers/group.com.apple.usernoted/db2/db` (binary-plist blobs). **Needs Full Disk Access.** Apps that coalesce messages update one record in place, so the reader tracks a content-hashed window of recent rows, not a rec_id high-water mark.
- **Lock screen** (`Shared/SkyLightLockScreen.swift`): private SkyLight `SLSSpace*` calls to show the island on the real lock screen; requires App Sandbox OFF. Real lock state is read from `CGSessionCopyCurrentDictionary()["CGSSessionScreenIsLocked"]`.
- **Face unlock** (`Features/FaceID/`): ported from `github.com/jonnyoo/glance` (MIT). A Touch-ID/LAContext-gated session key wraps the AES-GCM-encrypted login password in the Keychain; `KeystrokeInjector` types it via `CGEvent` at `.cghidEventTap`; recognition uses an ArcFace Core ML model (`Resources/Models/ArcFace.mlpackage`).
- **SMC — temps & fans** (`Features/System/SMCService.swift`): AppleSMC IOKit user client. Reads use **raw 80-byte buffers with fixed field offsets**, NOT a Swift struct mirror of `SMCKeyData_t` — Swift's struct layout does not match the C ABI and silently makes every call fail. Temp sensor keys are discovered at runtime (this hardware uses `Te*`/`TC*` for CPU, `Tg*` for GPU; `Tp*` reads garbage).
- **Screen-recording detection** (`Features/ScreenRecording/ScreenRecordingMonitor.swift`): private `CGSIsScreenWatcherPresent()` resolved via `dlsym`. It reports *any* screen watcher (not only recordings), so it's off by default.
- **Fan control** (`Features/System/FanController.swift` + `Helpers/FanHelper/islet_fan_helper.c`): SMC *writes* need root (`kIOReturnNotPrivileged` otherwise). A tiny C tool is installed **setuid-root** to `/Library/Application Support/Islet/IsletFanHelper` via one `osascript ... with administrator privileges` prompt, then invoked without further prompts. Safety: a watchdog re-asserts the target, reverts all fans to auto above a temperature limit, on quit, and on next launch (crash recovery).
- **Call detection** (`Features/Calls/`): Accessibility for window controls, plus ScreenCaptureKit + Vision OCR for messenger call windows that expose nothing to AX (Telegram draws its own; some are Metal-rendered so capture the *display* and crop). Notification-only calls (Meet/FaceTime) are answered by pressing the macOS banner's own button via Accessibility (`SystemNotificationCall`).

**Native (non-Swift) helpers are compiled by clang in `project.yml` `postCompileScripts`** and placed into the app bundle (the MediaRemote dylib into `Resources/`, the fan helper into `Contents/Helpers/`); their source dirs are in the Swift `excludes:`. Add new native helpers the same way rather than creating separate Xcode targets.
