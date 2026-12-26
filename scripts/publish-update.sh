#!/bin/bash
# 把公证过的 DMG 传到 dl.woodui.com，再发布签过名的更新信息。发布后已安装的应用就能收到更新。
#
#   VERSION=1.0.1 ./scripts/publish-update.sh          只传安装包，更新信息写到 dist/appcast.xml，用来测试
#   VERSION=1.0.1 PUBLISH=1 ./scripts/publish-update.sh  正式发布
#
# 需要：build-app.sh 生成的 DMG、docs/CHANGELOG.md 里这一版的说明、钥匙串里的更新密钥、登录过的 cf。
set -euo pipefail
cd "$(dirname "$0")/.."

: "${VERSION:?设置 VERSION，例如 VERSION=1.0.1}"
BASE="https://dl.woodui.com/tokendiary"
NAME="TokenDiary-$VERSION-arm64.dmg"
DMG="dist/$NAME"
FEED="dist/appcast.xml"
SIGN_UPDATE=".build/artifacts/sparkle/Sparkle/bin/sign_update"

put() { # 文件 路径 类型
    cf r2 objects put "tokendiary/$2" --bucket-name woodui-downloads --content-type "$3" --file "$1" >/dev/null
    # 下载回来比对，确认线上的就是这一份
    [[ "$(curl -fsSL "$BASE/$2" | shasum -a 256)" == "$(shasum -a 256 < "$1")" ]] || { echo "线上的 $2 和本地不一致" >&2; exit 1; }
    echo "已上传：$BASE/$2"
}

NOTES="$(awk -v v="$VERSION" '/^## /{on=($2==v);next} on' docs/CHANGELOG.md | sed '/^$/d')"
[[ -n "$NOTES" ]] || { echo "docs/CHANGELOG.md 里没有 $VERSION 的说明" >&2; exit 1; }
xcrun stapler validate -q "$DMG"

# 版本信息直接从 DMG 里的应用读，避免和 dist 里的其他构建弄混
MOUNT="$(mktemp -d)"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$MOUNT" "$DMG"
trap 'hdiutil detach -quiet "$MOUNT"' EXIT
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$MOUNT/TokenDiary.app/Contents/Info.plist"; }
BUILD="$(plist CFBundleVersion)"
[[ "$(plist CFBundleShortVersionString)" == "$VERSION" ]] || { echo "DMG 里的版本不是 $VERSION" >&2; exit 1; }
[[ "$(plist SUFeedURL)" == "$BASE/appcast.xml" ]] || { echo "DMG 里的更新地址不对" >&2; exit 1; }

# 应用按构建号比较新旧，构建号没变大就收不到更新
LIVE="$(curl -fsSL "$BASE/appcast.xml" 2>/dev/null | sed -n 's/.*<sparkle:version>\(.*\)<.*/\1/p' || true)"
[[ -z "$LIVE" || "$BUILD" -ge "$LIVE" ]] || { echo "构建号 $BUILD 比线上的 $LIVE 小" >&2; exit 1; }

SIGNATURE="$("$SIGN_UPDATE" --account com.woodui.tokendiary -p "$DMG")"
VERSION="$VERSION" BUILD="$BUILD" URL="$BASE/$NAME" SIGNATURE="$SIGNATURE" NOTES="$NOTES" SIZE="$(stat -f %z "$DMG")" python3 - "$FEED" <<'PY'
import os, sys
from email.utils import formatdate
from xml.sax.saxutils import escape, quoteattr
e = os.environ
open(sys.argv[1], "w", encoding="utf-8").write(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Token 日记</title>
    <link>https://github.com/woodti/TokenDiary</link>
    <item>
      <title>{e['VERSION']}</title>
      <pubDate>{formatdate()}</pubDate>
      <sparkle:version>{e['BUILD']}</sparkle:version>
      <sparkle:shortVersionString>{e['VERSION']}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown">{escape(e['NOTES'])}</description>
      <enclosure url={quoteattr(e['URL'])} length="{e['SIZE']}" type="application/x-apple-diskimage" sparkle:edSignature={quoteattr(e['SIGNATURE'])}/>
    </item>
  </channel>
</rss>
""")
PY

put "$DMG" "$NAME" application/x-apple-diskimage
if [[ "${PUBLISH:-0}" == 1 ]]; then
    put "$DMG" TokenDiary.dmg application/x-apple-diskimage # README 用的固定下载地址，始终是最新版
    put "$FEED" appcast.xml application/xml
else
    echo "更新信息：$FEED（未发布）"
fi
