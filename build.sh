#!/bin/sh
# Builds busic.app here. Needs only Apple's command line tools.
set -eu
cd "$(dirname "$0")"
app=busic.app/Contents
rm -rf busic.app
mkdir -p $app/MacOS
set --
if [ "${BUSIC_BLOOD-}" = 1 ]; then
  dir=$(mktemp -d)
  trap 'rm -rf "$dir"' EXIT
  blood build busic --release --opt z --emit staticlib --emit-header "$dir/busic.h" -o "$dir/busic.a"
  set -- -DBUSIC_BLOOD -I"$dir" "$dir/busic.a"
fi
clang main.m "$@" -o $app/MacOS/busic -Os -flto -fobjc-arc -mmacosx-version-min=14.0 \
  -framework Cocoa -framework AVFoundation -framework CoreMedia -framework MediaPlayer -framework ServiceManagement -Wl,-dead_strip -Wl,-x ${BUSIC_FLAGS-}
strip $app/MacOS/busic
cat > $app/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>busic</string>
<key>CFBundleIdentifier</key><string>dev.maria.busic${BUSIC_ID-}</string>
<key>CFBundleName</key><string>busic</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - busic.app 2>/dev/null
