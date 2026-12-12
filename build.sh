#!/bin/bash
# Builds ~/Applications/Vista Bar.app.
# --install also adds a LaunchAgent that starts it at login and keeps it running.
# Set SIGN_IDENTITY="Your Cert Name" for a stable local code-signing identity so
# macOS Accessibility and Screen Recording grants survive rebuilds.
set -euo pipefail
cd "$(dirname "$0")"
DEST="$HOME/Applications/Vista Bar.app"
# Build and sign a staged copy, then swap it in with the bar stopped. If the
# running bar captures the screen while the installed bundle is half-built or
# unsigned, macOS revokes its Screen Recording permission.
APP="$PWD/.build/stage/Vista Bar.app"
ID="${BUNDLE_ID:-com.ryancircelli.vista-bar}"
swift build -c release
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/VistaBar "$APP/Contents/MacOS/VistaBar"
cp -R Resources/. "$APP/Contents/Resources/"
# Now Playing: ungive/mediaremote-adapter (BSD-3), run by /usr/bin/perl.
Vendor/build-mediaremote.sh "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
cp Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>Vista Bar</string>
<key>CFBundleExecutable</key><string>VistaBar</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSServices</key><array>
<dict>
  <key>NSMenuItem</key><dict><key>default</key><string>Pin to Taskbar</string></dict>
  <key>NSMessage</key><string>pinToTaskbar</string>
  <key>NSPortName</key><string>Vista Bar</string>
  <key>NSSendFileTypes</key><array><string>public.item</string></array>
  <key>NSRequiredContext</key><dict/>
</dict>
<dict>
  <key>NSMenuItem</key><dict><key>default</key><string>Unpin from Taskbar</string></dict>
  <key>NSMessage</key><string>unpinFromTaskbar</string>
  <key>NSPortName</key><string>Vista Bar</string>
  <key>NSSendFileTypes</key><array><string>public.item</string></array>
  <key>NSRequiredContext</key><dict/>
</dict>
</array>
<key>NSAppleEventsUsageDescription</key><string>Vista Bar controls media players from the Now Playing widget.</string>
<key>NSLocationWhenInUseUsageDescription</key><string>Vista Bar shows Wi-Fi network names in the network flyout; macOS treats them as location data.</string>
<key>NSLocationUsageDescription</key><string>Vista Bar shows Wi-Fi network names in the network flyout; macOS treats them as location data.</string>
<key>NSBluetoothAlwaysUsageDescription</key><string>Vista Bar lists and connects your Bluetooth devices in the Bluetooth flyout.</string>
</dict></plist>
PLIST
# Optional stable local code-signing identity (set SIGN_IDENTITY) so
# Accessibility / Screen Recording grants survive rebuilds; ad-hoc fallback
# works out of the box but requires re-granting after rebuilds.
IDENTITY="${SIGN_IDENTITY:-}"
if [[ -n "$IDENTITY" ]] && security find-identity -p codesigning | grep -q "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
  codesign --force --sign "$IDENTITY" "$APP"
else
  if [[ -n "$IDENTITY" ]]; then
    echo "warning: '$IDENTITY' not found, signing ad-hoc" >&2
  fi
  codesign --force --sign - "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
  codesign --force --sign - "$APP"
fi
launchctl bootout "gui/$(id -u)/$ID" 2>/dev/null && WAS_AGENT=1 || WAS_AGENT=0
pkill -x VistaBar 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x VistaBar >/dev/null || break; sleep 0.2; done
rm -rf "$DEST.old"
[[ -e "$DEST" ]] && mv "$DEST" "$DEST.old"
mv "$APP" "$DEST"
rm -rf "$DEST.old"
APP="$DEST"
if [[ "${1:-}" != --install && $WAS_AGENT == 1 ]]; then
  launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$ID.plist"
fi
if [[ "${1:-}" == --install ]]; then
  PL="$HOME/Library/LaunchAgents/$ID.plist"
  launchctl bootout "gui/$(id -u)/$ID" 2>/dev/null || true
  cat > "$PL" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$ID</string>
<key>ProgramArguments</key><array><string>$APP/Contents/MacOS/VistaBar</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
</dict></plist>
PLIST
  launchctl bootstrap "gui/$(id -u)" "$PL"
fi
