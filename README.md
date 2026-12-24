<p align="center">
  <img src="Islet/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" alt="Islet icon">
</p>

<h1 align="center">Islet</h1>

<p align="center">
  <a href="https://github.com/Xazratbek/islet/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Xazratbek/islet"></a>
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-black">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-notch-black">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-blue"></a>
</p>

Islet is a native SwiftUI app for macOS that turns the MacBook notch into an iPhone-style Dynamic Island.

The notch shows one island at a time. It expands for incoming calls, notifications, and volume or brightness changes. When nothing new is happening, it stays compact and shows whatever is running in the background, such as music, a download, a screen recording, or a timer. Hover over it or click it to open the full panel.

> **Before you install.** Islet is a personal project. It uses private macOS APIs and runs with App Sandbox and Hardened Runtime turned off, so it can't be on the App Store, and a macOS update can break any feature without warning. The downloads are not notarized by Apple.

[Install](#install) · [Features](#features) · [Permissions](#permissions) · [Privacy and security](#privacy-and-security) · [Build from source](#build-from-source) · [Contributing](#contributing)

## Install

1. Download the zip from the [latest release](https://github.com/Xazratbek/islet/releases/latest), unzip it and move `Islet.app` to `/Applications`.
2. The app is signed with a self-signed certificate and is not notarized, so remove the quarantine flag before the first launch:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Islet.app
   ```
   Only do this for an app you trust. You can also [build it yourself](#build-from-source).
3. Open Islet and grant what you need in **Settings › Permissions**.

You need a MacBook with a notch, Apple Silicon and macOS 26 (Tahoe) or later.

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

## Build from source

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). The notch doesn't exist in the Simulator, so run Islet on real hardware.

```bash
git clone https://github.com/Xazratbek/islet.git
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

## Privacy and security

Islet has no accounts, analytics or telemetry. It goes online only for these:

| Service | What is sent |
| --- | --- |
| [LRCLIB](https://lrclib.net), NetEase Cloud Music | Details of the current track, to find lyrics |
| [Open-Meteo](https://open-meteo.com) | Your approximate location or chosen city, for weather |
| Hugging Face (through FluidAudio) | Nothing about you. Downloads the speech model on first use |

Know these risks before you turn the features on:

- **Face unlock is not Touch ID.** It uses an ordinary 2D camera. The liveness checks make spoofing harder, not impossible. It also stores your login password (encrypted, in the Keychain) and types it for you.
- **The fan helper is setuid-root.** Any process running on your Mac can call it to set fan speeds within the hardware's own minimum and maximum, or return them to automatic. To remove it: `sudo rm "/Library/Application Support/Islet/IsletFanHelper"`.
- **Full Disk Access is broad.** Islet uses it to read the notification database, but macOS grants access to much more than that.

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

## Contributing

Issues and pull requests are welcome. There is no test suite, so say which Mac and macOS version you tried your change on. If you add a private API, keep it behind a single file.

## License

Islet's source code is under the [MIT License](LICENSE).

The bundled ArcFace face-recognition model is **for non-commercial research use only**. See [third-party notices](THIRD_PARTY_NOTICES.md).
