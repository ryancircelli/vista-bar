#!/bin/bash
# Builds MediaRemoteAdapter.framework from the vendored ungive/mediaremote-adapter
# sources (BSD-3) without cmake. Output: $1 (default .build/MediaRemoteAdapter.framework).
set -euo pipefail
cd "$(dirname "$0")/mediaremote-adapter"
OUT="${1:-../../.build/MediaRemoteAdapter.framework}"
V="$OUT/Versions/A"
rm -rf "$OUT"; mkdir -p "$V/Resources" "$V/Headers"
SRCS=(src/adapter/{env,get,globals,keys,now_playing,repeat,seek,send,shuffle,speed,stream,test}.m src/private/MediaRemote.m src/utility/{Debounce,helpers}.m)
clang -arch arm64 -arch x86_64 -dynamiclib -fobjc-arc -fvisibility=default -O2 -Wno-everything \
  -Iinclude -Isrc "${SRCS[@]}" -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
  -install_name @rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter -o "$V/MediaRemoteAdapter"
cp include/MediaRemoteAdapter.h "$V/Headers/"
cat > "$V/Resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.vandenbe.MediaRemoteAdapter</string>
<key>CFBundleName</key><string>MediaRemoteAdapter</string>
<key>CFBundleExecutable</key><string>MediaRemoteAdapter</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
</dict></plist>
PLIST
ln -s A "$OUT/Versions/Current"
ln -s Versions/Current/MediaRemoteAdapter "$OUT/MediaRemoteAdapter"
ln -s Versions/Current/Headers "$OUT/Headers"
ln -s Versions/Current/Resources "$OUT/Resources"
