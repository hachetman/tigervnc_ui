#!/bin/zsh
# Builds "VNC Launcher.app" next to this script. Pass --install to copy it to ~/Applications.
# The version comes from $VERSION, else the latest git tag (v1.2.3 -> 1.2.3).
set -e
cd "${0:A:h}"
APP="build/VNC Launcher.app"
MIN_MACOS=13.0
VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')}"
VERSION="${VERSION:-0.0.0}"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Universal binary (Apple silicon + Intel) that runs on macOS $MIN_MACOS and later.
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos$MIN_MACOS" main.swift -o "build/VNCLauncher-$arch" \
    -framework AppKit -framework Security -framework ServiceManagement
done
lipo -create build/VNCLauncher-arm64 build/VNCLauncher-x86_64 -output "$APP/Contents/MacOS/VNCLauncher"
"$APP/Contents/MacOS/VNCLauncher" --export-iconset build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>VNC Launcher</string>
  <key>CFBundleDisplayName</key><string>VNC Launcher</string>
  <key>CFBundleIdentifier</key><string>local.vnclauncher</string>
  <key>CFBundleExecutable</key><string>VNCLauncher</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $APP ($VERSION, build $BUILD_NUMBER)"
if [[ "$1" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x VNCLauncher 2>/dev/null && sleep 1 || true
  rm -rf ~/Applications/"VNC Launcher.app"
  cp -R "$APP" ~/Applications/
  open ~/Applications/"VNC Launcher.app"
  echo "Installed to ~/Applications and started"
fi
