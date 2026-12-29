#!/bin/zsh
# 构建 Mac 端并组包：
#   zsh mac/build.sh             Debug 构建，产物在 mac/build/RemoteSync.app
#   zsh mac/build.sh --release   Release 构建
#   zsh mac/build.sh --install   构建并装进 /Applications，然后拉起
#   zsh mac/build.sh --release --dmg       再做成 DMG，产物在 mac/build/RemoteSync-<版本>.dmg
#   zsh mac/build.sh --release --install   参数可以同时给
# 本机安装用统一的苹果开发证书（.kit/sign.sh），重装后系统授权不丢；没有有效证书就停。
# 给别人用的包（CI，或只做 DMG 不安装）用 ad-hoc：开发证书里带着个人邮箱，对别人的机器也没有用。
set -euo pipefail
MAC="$(cd "$(dirname "$0")" && pwd)"
APP=RemoteSync
CONFIG=debug
INSTALL=0
DMG=0
for arg in "$@"; do
  case "$arg" in
    --release) CONFIG=release ;;
    --install) INSTALL=1 ;;
    --dmg) DMG=1 ;;
    *) echo "用法: zsh mac/build.sh [--release] [--install] [--dmg]" >&2; exit 2 ;;
    esac
done
KIT="$MAC/../.kit"
if [ "$INSTALL" = 0 ] && { [ -n "${CI:-}" ] || [ "$DMG" = 1 ]; }; then export KIT_SIGN_IDENTITY=-; fi
if [ "$INSTALL" = 1 ]; then sh "$KIT/sign.sh" check "$APP"; else sh "$KIT/sign.sh" check; fi

# SwiftPM 默认的构建系统把可执行文件分两步出：先编成 .o，再单独链接一次。
# 只链接的那一步拿不到 SDK 版本，二进制头里就把最低系统版本填进了 SDK 字段；
# 系统按这个字段决定窗口和控件用不用新外观，所以要显式传真实的 SDK 版本。
MIN_OS="$(grep -o 'macOS(\.v[0-9]*)' "$MAC/Package.swift" | head -n 1 | sed -E 's/^macOS\(\.v([0-9]+)\)$/\1.0/')"
SDK_VERSION="$(xcrun --show-sdk-version)"
if ! [[ "$MIN_OS" =~ ^[0-9]+\.[0-9]+$ && "$SDK_VERSION" =~ ^[0-9]+\.[0-9]+$ ]]; then
  echo "读不到 Package.swift 里的最低 macOS 版本（$MIN_OS）或 SDK 版本（$SDK_VERSION）" >&2
  exit 1
fi

echo "① swift build（$CONFIG）…"
swift build --package-path "$MAC" -c "$CONFIG" --product "$APP" \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_OS" -Xlinker "$SDK_VERSION"
BIN="$(swift build --package-path "$MAC" -c "$CONFIG" --show-bin-path)/$APP"
[ -x "$BIN" ] || { echo "找不到产物 $BIN" >&2; exit 1 }
HEADER="$(otool -l "$BIN" | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{m=$2} f&&/sdk/{print m, $2; exit}')"
if [ "$HEADER" != "$MIN_OS $SDK_VERSION" ]; then
  echo "二进制头里记的最低系统版本和 SDK 是「$HEADER」，应为「$MIN_OS $SDK_VERSION」，链接参数没有生效" >&2
  exit 1
fi

echo "② 组包…"
mkdir -p "$MAC/build"
OUT="$(zsh "$MAC/scripts/assemble-app.sh" "$BIN" "$MAC/Resources/Info.plist" "$MAC/build/$APP.app")"

echo "③ 签名…"
sh "$KIT/sign.sh" sign "$OUT"

if [ "$DMG" = 1 ]; then
  echo "做成 DMG…"
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$OUT/Contents/Info.plist")"
  DMG_OUT="$(zsh "$MAC/scripts/make-dmg.sh" "$OUT" "$MAC/build/$APP-$VERSION.dmg")"
fi

if [ "$INSTALL" = 1 ]; then
  echo "④ 安装到 /Applications…"
  sh "$KIT/install-app.sh" "$OUT"
fi
echo "完成：$OUT"
if [ "$DMG" = 1 ]; then
  echo "DMG：$DMG_OUT"
fi
