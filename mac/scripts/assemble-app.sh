#!/bin/zsh
# 把 SwiftPM 产出的裸可执行文件组进 .app 包：
#   zsh mac/scripts/assemble-app.sh <可执行文件> <Info.plist> <输出.app>
# 可执行文件在包内的名字取 Info.plist 的 CFBundleExecutable。输入有问题一律非零退出，且不动已有的输出包。
# 流程沿用 herdr-agent-adapters/mac/scripts/assemble-app.sh（更早源自 NemoNotch）。
set -euo pipefail
[ $# -eq 3 ] || { echo "用法: zsh mac/scripts/assemble-app.sh <可执行文件> <Info.plist> <输出.app>" >&2; exit 2 }
exe=$1 plist=$2
app="${3%/}"  # 去掉尾斜杠，否则临时目录会建到包里面
refuse() { echo "组包失败：$1" >&2; exit 1 }
[ -f "$exe" ] || refuse "找不到可执行文件 $exe"
[ -f "$plist" ] || refuse "找不到 Info.plist $plist"
plutil -lint "$plist" >/dev/null 2>&1 || refuse "Info.plist 不是合法 plist：$plist"
grep -q -F '$(' "$plist" && refuse "Info.plist 残留构建占位符 \$(…)：$plist"
name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist" 2>/dev/null) \
  || refuse "Info.plist 缺 CFBundleExecutable：$plist"

stage="$app.tmp.$$"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
cp "$exe" "$stage/Contents/MacOS/$name"
cp "$plist" "$stage/Contents/Info.plist"
printf 'APPL????' > "$stage/Contents/PkgInfo"
icns="${plist:h}/AppIcon.icns"
[ -f "$icns" ] && cp "$icns" "$stage/Contents/Resources/AppIcon.icns"

# 二进制若依赖 Swift 向后兼容库，必须一并嵌入，否则没有该库的旧系统上启动即崩
bin="$stage/Contents/MacOS/$name"
compat=$(otool -L "$bin" | awk '/^[[:space:]]*@rpath\/libswiftCompatibility/ {sub(/^@rpath\//, "", $1); print $1}')
if [ -n "$compat" ]; then
  rpaths=$(otool -l "$bin" | grep -A2 LC_RPATH | grep path || true)
  case "$rpaths" in
    *@executable_path/../Frameworks*) ;;
    *) refuse "可执行文件缺 @executable_path/../Frameworks 搜索路径，嵌入的兼容库加载不到" ;;
  esac
  mkdir -p "$stage/Contents/Frameworks"
  libdirs=("${exe:h}")
  swift_bin=$(xcrun --find swift 2>/dev/null || true)
  [ -n "$swift_bin" ] && libdirs+=("${swift_bin:h:h}"/lib/swift*/macosx(N))
  for lib in ${=compat}; do
    for dir in "${libdirs[@]}"; do
      if [ -f "$dir/$lib" ]; then
        cp "$dir/$lib" "$stage/Contents/Frameworks/$lib"
        break
      fi
    done
    [ -f "$stage/Contents/Frameworks/$lib" ] || refuse "可执行文件依赖 $lib，但找不到可嵌入的副本"
  done
fi

rm -rf "$app"
mv "$stage" "$app"
echo "$app"
