#!/bin/zsh
# Builds "VNC Launcher.app" next to this script. Pass --install to copy it to ~/Applications.
set -e
cd "${0:A:h}"
APP="build/VNC Launcher.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 main.swift -o "$APP/Contents/MacOS/VNCLauncher" \
  -framework AppKit -framework Security -framework ServiceManagement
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
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $APP"
if [[ "$1" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x VNCLauncher 2>/dev/null && sleep 1 || true
  rm -rf ~/Applications/"VNC Launcher.app"
  cp -R "$APP" ~/Applications/
  open ~/Applications/"VNC Launcher.app"
  echo "Installed to ~/Applications and started"
fi
