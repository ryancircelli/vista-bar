# Vista Bar

A Windows Vista / Windows 7 Aero taskbar, Start menu, and notification area for macOS, built in Swift with AppKit and SwiftUI.

![Vista Bar full taskbar with active Now Playing controls](docs/screenshots/taskbar.png)

## Screenshots

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/start-menu.png" alt="Start Menu" width="380"><br><sub><b>Start Menu &amp; Glass Orb</b></sub></td>
    <td align="center"><img src="docs/screenshots/settings.png" alt="Taskbar Settings" width="340"><br><sub><b>Live Taskbar Settings</b></sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/control-center.png" alt="Control Center Flyout" width="380"><br><sub><b>Control Center Flyout</b></sub></td>
    <td align="center"><img src="docs/screenshots/calendar.png" alt="Clock and Calendar Flyout" width="380"><br><sub><b>Clock &amp; Calendar Flyout</b></sub></td>
  </tr>
  <tr>
    <td align="center" colspan="2"><img src="docs/screenshots/now-playing.png" alt="Now Playing Flyout" width="480"><br><sub><b>Now Playing Widget &amp; Flyout</b></sub></td>
  </tr>
</table>

## Features

- **Glass Taskbar & Live Settings**: Choose between **Aero glass** (blurred, color-saturated backdrop), **Liquid Glass** (macOS 26+), and **Classic** (opaque dark Aero). Darkness, blur radius, and saturation are adjustable live for the taskbar and Start orb independently via right-click → **Taskbar settings…**
- **Start Orb & Vista Start Menu**: Procedural macOS `⌘` glass Start orb (`tools/make-orb.swift`) that opens a Vista-style Start menu (or press `⌘Space`). Includes pinned and recent apps, All Programs, Spotlight-backed Start Search (with inline calculations and System Settings panes), user account picture, user folders, Recent Items, and Sleep / Lock / Log Off / Restart / Shut Down controls.
- **Taskbar Buttons & Window Previews**: Pinned and running apps (one button per app with stacked edges for multi-window apps), drag-to-reorder pins, Finder Services (`Pin to Taskbar` / `Unpin from Taskbar`) for apps, files, and folders, and live hover window preview thumbnails with close buttons.
- **Task View & Show Desktop**: Optional Mission Control button next to the Start orb and Windows 7-style Show Desktop strip at the right edge.
- **Notification Area & Flyouts**:
  - Live-mirrored third-party menu bar icons with drag-to-reorder and a hidden-icons overflow (`^`), plus an optional menu bar icon cover that leaves app menus visible.
  - **Now Playing** widget and flyout for any system media player.
  - **Control Center** flyout with Bluetooth device switcher, Night Shift and Dark Mode toggles, volume & output device picker, and display brightness sliders (built-in displays and external monitors via DDC/CI on Apple silicon).
  - **Network** (Wi-Fi / Ethernet), **Battery**, and **Clock / Calendar** flyouts.
- **Window Management & HUD**: Automatically keeps windows from sliding beneath the taskbar, hides during full-screen apps and Mission Control, and replaces the volume/brightness HUD with a 1%-step Aero overlay.

## Requirements

- macOS 14 or later (macOS 26+ for Liquid Glass mode)
- Xcode Command Line Tools (`xcode-select --install`)

## Build & Install

```sh
./build.sh            # builds ~/Applications/Vista Bar.app
./build.sh --install  # builds and installs a LaunchAgent to start at login
```

### Code Signing (Recommended)

By default, `build.sh` signs ad-hoc, which means macOS may ask you to re-grant Accessibility and Screen Recording permissions after rebuilding. To preserve permissions across rebuilds, create a self-signed Code Signing certificate in **Keychain Access** and pass its name via `SIGN_IDENTITY`:

```sh
SIGN_IDENTITY="My Local Signing Cert" ./build.sh --install
```

You can also override the bundle identifier with `BUNDLE_ID=...`.

### Permissions

Vista Bar asks for macOS permissions as features are used:
- **Accessibility**: Window Guard (keeping windows above the bar), `⌘Space` Start menu shortcut, 1% volume/brightness keys, window previews, and clicking mirrored menu bar icons.
- **Screen Recording**: Live window preview thumbnails, live-mirrored menu bar icons, and the menu bar icon cover.
- **Location Services**: Displaying Wi-Fi SSIDs in the Network flyout (required by macOS CoreWLAN).
- **Bluetooth**: Listing and connecting paired Bluetooth devices.
- **Automation (System Events / Finder)**: Dark Mode toggle, Computer/Network places, and Sleep/Log Off/Restart/Shut Down.

### Uninstall

Right-click an empty area of the bar and choose **Exit Vista Bar**, or unload and remove the LaunchAgent and app bundle:

```sh
launchctl bootout "gui/$(id -u)/com.ryancircelli.vista-bar" 2>/dev/null || true
rm -f ~/Library/LaunchAgents/com.ryancircelli.vista-bar.plist
rm -rf ~/Applications/"Vista Bar.app"
```

## Notes & Compatibility

Vista Bar relies on several private macOS frameworks (`CABackdropLayer`/`CAFilter`, `SkyLight`, `DisplayServices`, `CoreBrightness`, `Spotlight.framework`, `CoreDockSendNotification`, and `MediaRemote` via `mediaremote-adapter`) to provide native-grade glass, search, media, and window integration. Fallbacks are built in where possible, though future macOS updates may change private APIs.

## Third-Party Credits & Licenses

Vista Bar itself is licensed under the [MIT License](LICENSE). It bundles or draws from:

- **[Selawik](Resources/selawik-LICENSE.txt)** by Microsoft Corporation — SIL Open Font License 1.1 (`Resources/selawik.ttf`).
- **[mediaremote-adapter](Vendor/mediaremote-adapter/LICENSE)** by Jonas van den Berg — BSD 3-Clause License (`Vendor/mediaremote-adapter/`).
- DDC/CI packet format and `IOAVService` handling in `Display.swift` follow [MonitorControl](https://github.com/MonitorControl/MonitorControl) (MIT License).
