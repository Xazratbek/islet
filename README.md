# Islet

Islet is a native SwiftUI app for macOS that turns the MacBook notch into an iPhone-style Dynamic Island.

The notch shows one island at a time. It expands for incoming calls, notifications, and volume or brightness changes. When nothing new is happening, it stays compact and shows whatever is running in the background, such as music, a download, a screen recording, or a timer. Hover over it or click it to open the full panel.

> **Personal project.** Islet uses private macOS APIs and runs with App Sandbox and Hardened Runtime turned off. It is not on the App Store and never will be. A macOS update can break any of these features without warning.

## Features

**Compact island**
- Now Playing with album art, an audio spectrum, and synced lyrics. The island widens to fit each lyric line.
- Ongoing calls, downloads, screen recordings, and timers.

**Transient activities.** These go through a priority queue (calls > notifications > HUD > …), so they never overlap.
- Incoming calls from FaceTime, Google Meet, Telegram, and other messengers, with Answer and Decline buttons.
- Meeting reminders from your calendar.
- Notifications mirrored from Notification Center.
- HUD for volume, display brightness, and keyboard brightness that replaces the system overlay.
- Bluetooth device connections with battery levels (AirPods report each bud and the case), Mac battery and charging state, Focus changes, new screenshots, finished downloads, and finished timers.

**Expanded tabs**
- **Home**: media player, calendar, and weather.
- **Shelf**: drag files into the notch to keep them for later. Files can also be added from the Services menu ("Add to Islet Shelf").
- **Clipboard**: clipboard history.
- **Notifications**: list of recent notifications.
- **To-Do**: your Reminders.
- **Timer**: a countdown timer.
- **System**: CPU and GPU temperatures from the SMC, plus manual fan control.
- **Mirror**: the camera as a mirror.

**Voice (NVIDIA Parakeet v3, on-device).** Speech-to-text runs on the Neural Engine through [FluidAudio](https://github.com/FluidInference/FluidAudio)'s Core ML port of Parakeet TDT 0.6B v3. The model (~480 MB) downloads on first use, and audio never leaves the Mac. It understands 25 European languages, including English and Russian (Uzbek is not supported).
- **Dictation**: hold Right Option and speak, then release to type the text into the active app. Tap the key once for hands-free mode and tap again to finish. Esc cancels. The live transcript appears under the notch.
- **Live call captions**: during a detected call, what the other side says appears under the notch. You can also caption your own microphone and save each call's transcript.
- **Voice reminders**: a mic button in the To-Do tab, or Shift together with the dictation key. "Call Anna tomorrow at 5 pm" becomes a reminder due at that time.

**Face unlock (experimental).** Unlocks the Mac with your face from the lock screen. An ArcFace Core ML model does the recognition and liveness checks. Your login password is stored in the Keychain, encrypted with AES-GCM under a key gated by Touch ID.

**Other**
- The island also appears on the real lock screen.
- Three styles: Island, Minimal, and Classic. The island can live on the built-in display or on the primary display.
- A global keyboard shortcut toggles the island.

## Requirements

- A MacBook with a notch. The notch doesn't exist in the Simulator, so Islet has to run on real hardware.
- macOS 26 (Tahoe) or later
- Xcode 26 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build and run

```bash
git clone git@github.com:Xazratbek/islet.git
cd islet
scripts/build.sh Debug --run          # build and run from build/
scripts/build.sh Release --install    # build, install to /Applications, relaunch
```

The configuration (`Debug` or `Release`) must be the **first** argument.

`project.yml` is the source of truth for the Xcode project. `build.sh` runs `xcodegen generate` before every build, so `Islet.xcodeproj` is not in the repo. To work in Xcode, run `xcodegen generate` once and open the generated project.

### Keeping privacy permissions across rebuilds

macOS ties privacy permissions to the app's code signature. An ad-hoc signed app gets a new signature on every build, so the permissions reset each time. To avoid this, create a self-signed code-signing certificate named **`Islet Local Signing`**:

1. Open **Keychain Access**, then **Certificate Assistant**, then **Create a Certificate…**
2. For **Name**, enter `Islet Local Signing`. For **Identity Type**, choose *Self-Signed Root*. For **Certificate Type**, choose *Code Signing*.

`build.sh` finds this certificate and re-signs the app with it. Without the certificate, the app stays ad-hoc signed, and you have to grant the permissions again after every build.

## Permissions

Each feature asks only for the access it needs:

| Permission | Used for |
| --- | --- |
| Full Disk Access | Mirroring notifications (reads the `usernoted` database, read-only) |
| Accessibility | Detecting calls, answering notification calls, HUD, Face unlock typing |
| Screen Recording | Detecting call windows that Accessibility can't see (OCR) |
| Camera | Mirror tab, Face unlock |
| Calendars, Reminders | Calendar and To-Do |
| Location | Local weather |
| Bluetooth | Device connection alerts |
| Automation (Apple Events) | Media controls, favoriting songs in Music |

The first time you use fan control, macOS asks for your administrator password once. This installs a small setuid-root helper at `/Library/Application Support/Islet/IsletFanHelper`, because writing to the SMC requires root. A built-in watchdog switches the fans back to automatic when the temperature gets too high, when Islet quits, and on the next launch after a crash.

## How it works

- **One state machine.** `NotchStateManager` decides what the island shows: compact, transient, expanded, or closed. Its priority queue keeps activities from competing with each other.
- **One window.** A single transparent, click-through `NSPanel` covers the whole notch strip and is never resized. The visible size and shape of the island come from a SwiftUI frame that animates from `NotchStateManager.layout(for:)`.
- **Private APIs, one file each.** When a macOS update breaks something, only one file needs fixing:
  - Now Playing: MediaRemote, through a small Obj-C dylib that Apple's `/usr/bin/perl` loads (`Helpers/MediaRemoteAdapter/`)
  - Lock screen: SkyLight `SLSSpace*` calls
  - Temperatures and fans: the AppleSMC IOKit user client
  - Screen recording detection: `CGSIsScreenWatcherPresent`
  - Notifications: the `usernoted` SQLite database

[`CLAUDE.md`](CLAUDE.md) explains the architecture in more detail.

### Debugging

Islet has no test suite. To see what it's doing, read the logs:

```bash
tail -f ~/Library/Application\ Support/Islet/{faceid,calls,notif,hud}.log
```

## Credits

- Face unlock is ported from [jonnyoo/glance](https://github.com/jonnyoo/glance) (MIT License). The ArcFace model and the unlock animations come from there too.
- Lyrics come from [LRCLIB](https://lrclib.net), with NetEase Cloud Music as a fallback.
- Weather comes from [Open-Meteo](https://open-meteo.com).
