#!/bin/bash
# Build + ký 2 app vào dist/. Chữ ký cố định giúp quyền Trợ năng không mất sau mỗi lần build.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -f scripts/local.env ]; then . scripts/local.env; fi
BUNDLE_ID="${BUNDLE_ID:-io.github.macremote}"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')}"
[ -n "$IDENTITY" ] || { echo "Không thấy chứng chỉ Developer ID (đặt SIGN_IDENTITY=...)"; exit 1; }
swift build -c release
BIN="$(swift build -c release --show-bin-path)"
mkdir -p dist
bundle() { # tên, bundle id
  local app="dist/$1.app"
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
  cp "$BIN/$1" "$app/Contents/MacOS/"
  cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>$1</string>
<key>CFBundleExecutable</key><string>$1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSBluetoothAlwaysUsageDescription</key><string>MacRemote dùng Bluetooth để biết hai máy ở gần nhau và để điều khiển khi mất mạng.</string>
<key>NSLocalNetworkUsageDescription</key><string>MacRemote gửi gói đánh thức tới Mac mini qua mạng LAN khi máy đó ngủ.</string>
</dict></plist>
P
  codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$app"
  codesign --verify --strict "$app"
}
bundle MacRemote "$BUNDLE_ID"
bundle MacRemoteAgent "$BUNDLE_ID.agent"
echo "Xong: dist/MacRemote.app, dist/MacRemoteAgent.app"
