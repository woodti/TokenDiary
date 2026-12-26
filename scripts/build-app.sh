#!/bin/bash
# 打包 dist/TokenDiary.app；设置 NOTARY_PROFILE 时另外公证并生成 DMG。
#   VERSION=1.0.1 NOTARY_PROFILE=notary ./scripts/build-app.sh
#   FEED_URL、BUILD 只在测试更新时改
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
VERSION="${VERSION:-1.0.0}"
BUILD="${BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
DIST="$PWD/dist"
APP="$DIST/TokenDiary.app"

if [[ ! -f Resources/AppIcon.icns && -f scripts/make-icon.swift ]]; then
    swift scripts/make-icon.swift
fi

swift build -c "$CONFIG" --arch arm64 --product TokenDiary
BIN_DIR="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/TokenDiary" "$APP/Contents/MacOS/TokenDiary"

# 发出去的版本只认这把公钥，不能随便换。私钥在钥匙串里。
UPDATE_PUBLIC_KEY="$(cat Resources/update-public-key.txt)"
FEED_URL="${FEED_URL:-https://dl.woodui.com/tokendiary/appcast.xml}"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" -e "s|__FEED_URL__|$FEED_URL|" \
    -e "s|__UPDATE_PUBLIC_KEY__|$UPDATE_PUBLIC_KEY|" Resources/Info.plist > "$APP/Contents/Info.plist"
cp -R Resources/zh-Hans.lproj Resources/en.lproj "$APP/Contents/Resources/"
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

# 自动更新用的 Sparkle：只留 arm64 和中英文。XPC 服务只有沙盒应用才需要。
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$APP/Contents/Frameworks"
ditto "$BIN_DIR/Sparkle.framework" "$SPARKLE"
rm -rf "$SPARKLE"/{Headers,PrivateHeaders,Modules,XPCServices} "$SPARKLE"/Versions/B/{Headers,PrivateHeaders,Modules,XPCServices}
find "$SPARKLE" -name '*.lproj' ! -name 'Base.lproj' ! -name 'en.lproj' ! -name 'zh_CN.lproj' -prune -exec rm -rf {} +
for f in Sparkle Autoupdate Updater.app/Contents/MacOS/Updater; do
    if lipo -archs "$SPARKLE/Versions/B/$f" | grep -q x86_64; then
        lipo "$SPARKLE/Versions/B/$f" -thin arm64 -output "$SPARKLE/Versions/B/$f"
    fi
done

# 去掉调试符号，主程序小一半以上。符号另存一份，分析崩溃日志时用。
if [[ "$CONFIG" == release ]]; then
    rm -rf "$DIST/TokenDiary-$VERSION.dSYM"
    dsymutil "$BIN_DIR/TokenDiary" -o "$DIST/TokenDiary-$VERSION.dSYM" 2>/dev/null
    strip -rSTx "$APP/Contents/MacOS/TokenDiary" 2>/dev/null
fi

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | grep -o '"Developer ID Application[^"]*"' | head -1 | tr -d '"' || true)"
fi
if [[ -n "$SIGN_IDENTITY" ]]; then
    SIGN_ARGS=(--force --options runtime --sign "$SIGN_IDENTITY")
    [[ "$CONFIG" == release ]] && SIGN_ARGS=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
    # 从里到外签：先 Sparkle，再整个应用
    for item in "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app" "$SPARKLE" "$APP"; do
        codesign "${SIGN_ARGS[@]}" "$item"
    done
    echo "签名：$SIGN_IDENTITY"
else
    codesign --force --deep --sign - "$APP"
    echo "签名：ad-hoc"
fi
codesign --verify --deep --strict "$APP"

notarize_item() {
    local target="$1"
    local out id
    out="$(xcrun notarytool submit "$target" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || true
    echo "$out" | grep -E "id:|status:" | head -n 4 || true
    if ! echo "$out" | grep -q "status: Accepted"; then
        id="$(echo "$out" | sed -n 's/^ *id: //p' | head -n 1)"
        [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || echo "$out" >&2
        exit 1
    fi
}

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    [[ -n "$SIGN_IDENTITY" ]] || { echo "公证需要 Developer ID Application 证书" >&2; exit 1; }
    ZIP="$DIST/TokenDiary-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    notarize_item "$ZIP"
    xcrun stapler staple -q "$APP"
    rm -f "$ZIP"

    STAGE="$(mktemp -d)"
    trap 'rm -rf "$STAGE"' EXIT
    ditto "$APP" "$STAGE/TokenDiary.app"
    ln -s /Applications "$STAGE/Applications"
    DMG="$DIST/TokenDiary-$VERSION-arm64.dmg"
    rm -f "$DMG"
    hdiutil create -quiet -volname "Token 日记 $VERSION" -srcfolder "$STAGE" -format ULMO -ov "$DMG"
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG"
    notarize_item "$DMG"
    xcrun stapler staple -q "$DMG"
    shasum -a 256 "$DMG" | tee "$DMG.sha256"
fi

echo "产物：$APP"
du -sh "$APP"
