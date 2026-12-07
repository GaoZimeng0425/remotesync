#!/bin/zsh
# 构建 Mac 端并组包：
#   zsh mac/build.sh             Debug 构建，产物在 mac/build/RemoteSync.app
#   zsh mac/build.sh --release   Release 构建
#   zsh mac/build.sh --install   构建并装进 /Applications，然后拉起
#   zsh mac/build.sh --release --install   两个参数可以同时给
# 签名默认 ad-hoc，每次重建系统都会把它当新应用，「文稿」等文件夹的访问授权要重新点。
# 想跨构建保留授权，先建一个稳定的自签身份，再用 REMOTESYNC_SIGNING_IDENTITY=<身份名> 调用；
# 指定的身份解析不到时直接失败，不悄悄回退 ad-hoc。
set -euo pipefail
MAC="$(cd "$(dirname "$0")" && pwd)"
APP=RemoteSync
CONFIG=debug
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --release) CONFIG=release ;;
    --install) INSTALL=1 ;;
    *) echo "用法: zsh mac/build.sh [--release] [--install]" >&2; exit 2 ;;
    esac
done
IDENTITY="${REMOTESYNC_SIGNING_IDENTITY:--}"

if [ "$IDENTITY" != "-" ]; then
  probe=$(mktemp) && printf 'probe' > "$probe"
  codesign -f -s "$IDENTITY" "$probe" >/dev/null 2>&1 || { echo "签名身份 '$IDENTITY' 解析不到" >&2; rm -f "$probe"; exit 1 }
  rm -f "$probe"
fi

echo "① swift build（$CONFIG）…"
swift build --package-path "$MAC" -c "$CONFIG" --product "$APP" \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks
BIN="$(swift build --package-path "$MAC" -c "$CONFIG" --show-bin-path)/$APP"
[ -x "$BIN" ] || { echo "找不到产物 $BIN" >&2; exit 1 }

echo "② 组包…"
mkdir -p "$MAC/build"
OUT="$(zsh "$MAC/scripts/assemble-app.sh" "$BIN" "$MAC/Resources/Info.plist" "$MAC/build/$APP.app")"

echo "③ 签名（$IDENTITY）…"
codesign --force --sign "$IDENTITY" "$OUT"
codesign --verify --strict "$OUT"

if [ "$INSTALL" = 1 ]; then
  echo "④ 安装到 /Applications…"
  osascript -e "tell application id \"dev.local.remotesync\" to quit" 2>/dev/null || true
  sleep 1
  rm -rf "/Applications/$APP.app"
  cp -R "$OUT" "/Applications/$APP.app"
  open "/Applications/$APP.app"
fi
echo "完成：$OUT"
