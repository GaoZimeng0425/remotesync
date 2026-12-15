#!/bin/zsh
# 把组好的 .app 做成 DMG：
#   zsh mac/scripts/make-dmg.sh <RemoteSync.app> <输出.dmg>
# 镜像里只有应用和一个指向 /Applications 的快捷方式，打开后把应用拖过去就装好。
# 做完校验一遍镜像，输入有问题一律非零退出。
set -euo pipefail
[ $# -eq 2 ] || { echo "用法: zsh mac/scripts/make-dmg.sh <.app> <输出.dmg>" >&2; exit 2 }
app="${1%/}" out=$2
refuse() { echo "做 DMG 失败：$1" >&2; exit 1 }
[ -d "$app/Contents" ] && [ -f "$app/Contents/Info.plist" ] || refuse "找不到应用包 $app"
name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$app/Contents/Info.plist" 2>/dev/null) \
  || refuse "Info.plist 缺 CFBundleName：$app/Contents/Info.plist"

stage=$(mktemp -d "${TMPDIR:-/tmp}/remotesync-dmg.XXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/${app:t}"
ln -s /Applications "$stage/Applications"

mkdir -p "$(dirname -- "$out")"
hdiutil create -volname "$name" -srcfolder "$stage" -ov -format UDZO -quiet "$out"
hdiutil verify -quiet "$out"
echo "$out"
