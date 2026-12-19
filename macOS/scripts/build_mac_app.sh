#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
VERSION="${ATP_VERSION:-1.5.0}"
APP_DIR="$ROOT_DIR/dist/ATP.app"
DMG_PATH="$ROOT_DIR/dist/ATP-${VERSION}-macOS-arm64.dmg"
SHA_PATH="$ROOT_DIR/dist/SHA256SUMS-v${VERSION}.txt"
LIBMPV_SRC="${ATP_LIBMPV_SRC:-/opt/homebrew/opt/mpv/lib/libmpv.2.dylib}"

echo "==> [1/6] 构建无界面轻量 Python 后端 (atp-server)..."
"$ROOT_DIR/.venv/bin/pyinstaller" \
  --noconfirm \
  --clean \
  --workpath "$ROOT_DIR/build/atp-server" \
  --distpath "$ROOT_DIR/dist" \
  "$ROOT_DIR/ATP-server-mac.spec"

if find "$ROOT_DIR/dist/atp-server" -iname '*PySide6*' -o -iname '*QtWebEngine*' | grep -q .; then
  echo "错误：atp-server 产物中意外包含 PySide6 / QtWebEngine！" >&2
  exit 1
fi
# 打包前立刻用临时目录实测 atp-server 冷启动握手与退出，确保无缺依赖问题
python3 - "$ROOT_DIR/dist/atp-server/atp-server" <<'PY'
import json, os, subprocess, sys, tempfile
with tempfile.TemporaryDirectory() as td:
    env = {**os.environ, "ATP_DATA_DIR": td, "HLS_DATA_DIR": td, "HLS_TOKEN": "build-smoke"}
    p = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, text=True)
    line = p.stdout.readline().strip()
    if not line:
        raise SystemExit("atp-server 启动握手失败:\n" + p.stderr.read())
    info = json.loads(line)
    assert isinstance(info.get("port"), int) and info["port"] > 0
    p.stdin.close()
    assert p.wait(timeout=5) == 0
PY
echo "    atp-server 体积: $(du -sh "$ROOT_DIR/dist/atp-server" | awk '{print $1}')（冷启动握手验收通过）"

echo "==> [2/6] 编译 macOS 原生 Swift 外壳 (arm64 release)..."
(cd "$ROOT_DIR/macOS" && swift build -c release --arch arm64)
SWIFT_BIN="$ROOT_DIR/macOS/.build/arm64-apple-macosx/release/ATP"
if [ ! -x "$SWIFT_BIN" ]; then
  SWIFT_BIN="$ROOT_DIR/macOS/.build/release/ATP"
fi
if otool -L "$SWIFT_BIN" | grep -q '/opt/homebrew/'; then
  echo "错误：原生 Swift 二进制意外硬链接了 /opt/homebrew/！" >&2
  otool -L "$SWIFT_BIN" >&2
  exit 1
fi

echo "==> [3/6] 生成应用图标 AppIcon.icns..."
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "$ICON_TMP"' EXIT
ICONSET="$ICON_TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
SRC_PNG="$ROOT_DIR/macOS/AppIcon-1024.png"
if [ ! -f "$SRC_PNG" ]; then
  SRC_PNG="$ROOT_DIR/server/static/atp.png"
fi
for sz in 16 32 128 256 512; do
  sips -z "$sz" "$sz" "$SRC_PNG" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sz2=$((sz * 2))
  sips -z "$sz2" "$sz2" "$SRC_PNG" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$ICON_TMP/AppIcon.icns"

echo "==> [4/6] 组装原生 ATP.app..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" \
         "$APP_DIR/Contents/Resources" \
         "$APP_DIR/Contents/Frameworks"

cp "$SWIFT_BIN" "$APP_DIR/Contents/MacOS/ATP"
chmod +x "$APP_DIR/Contents/MacOS/ATP"
strip -x "$APP_DIR/Contents/MacOS/ATP" || true

cp "$ICON_TMP/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$ROOT_DIR/LICENSE" "$APP_DIR/Contents/Resources/LICENSE"
cp -R "$ROOT_DIR/dist/atp-server" "$APP_DIR/Contents/Resources/atp-server"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>ATP</string>
  <key>CFBundleExecutable</key>
  <string>ATP</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>app.atp.player</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>ATP</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
</dict>
</plist>
PLIST

echo "==> [5/6] 内置并重定位 libmpv 及全部解码动态库..."
python3 "$ROOT_DIR/macOS/scripts/bundle_mpv.py" "$LIBMPV_SRC" "$APP_DIR/Contents/Frameworks/mpv"

echo "==> [6/6] 对 ATP.app 做深度签名校验并打包压缩 DMG..."
find "$APP_DIR/Contents/Resources/atp-server" -type f \( -name '*.dylib' -o -name '*.so' -o -name 'atp-server' -o -name 'Python' \) -print0 \
  | xargs -0 -I{} codesign --force --sign - "{}" 2>/dev/null || true
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict --verbose=1 "$APP_DIR"

DMG_STAGE="$ICON_TMP/dmg"
mkdir -p "$DMG_STAGE"
cp -R "$APP_DIR" "$DMG_STAGE/ATP.app"
ln -s /Applications "$DMG_STAGE/Applications"
rm -f "$DMG_PATH"
hdiutil create -volname "ATP" -srcfolder "$DMG_STAGE" -ov -format ULMO "$DMG_PATH" >/dev/null

(cd "$ROOT_DIR/dist" && shasum -a 256 "$(basename "$DMG_PATH")" > "$SHA_PATH")

echo ""
echo "✅ 构建完成："
echo "   ATP.app 解压体积 : $(du -sh "$APP_DIR" | awk '{print $1}')"
echo "     ├─ 原生外壳     : $(du -sh "$APP_DIR/Contents/MacOS/ATP" | awk '{print $1}')"
echo "     ├─ 内置 libmpv  : $(du -sh "$APP_DIR/Contents/Frameworks/mpv" | awk '{print $1}')"
echo "     └─ 轻量后端     : $(du -sh "$APP_DIR/Contents/Resources/atp-server" | awk '{print $1}')"
echo "   DMG 压缩安装包    : $(ls -lh "$DMG_PATH" | awk '{print $5}')  ($DMG_PATH)"
echo "   SHA-256          : $(cat "$SHA_PATH")"
