#!/bin/zsh
# 对装在真机上的 Android 应用做一遍接收端回归：鉴权、准入、未授权上传不落盘、超限、未崩溃。
#   zsh android/scripts/verify-device.sh [adb 序列号]
# 前提：平板已连接并授权，应用已经装上并在前台运行，Mac 的 Tailscale 已打开。
# 令牌靠 run-as 读，所以只对调试包有效。脚本只发会被拒绝的请求，不在平板上留下消息。
set -euo pipefail
ADB="${ADB:-$HOME/Library/Android/sdk/platform-tools/adb}"
SERIAL="${1:-}"
PKG=dev.local.remotesync
PORT=57290
PASS=0
FAIL=0
FINISHED=0
WORK="$(mktemp -d /tmp/remotesync-device-verify.XXXXXX)"

say()  { printf '%s\n' "$*"; }
pass() { PASS=$((PASS + 1)); say "PASS  $*"; }
fail() { FAIL=$((FAIL + 1)); say "FAIL  $*"; say "      实际: $2"; say "      期望: $3"; }
check() { # check <说明> <实际> <期望>
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "$2" "$3"; fi
}
cleanup() {
  if [ "$FINISHED" = 1 ] && [ "$FAIL" = 0 ]; then rm -rf "$WORK"; else say "工作目录留在 $WORK"; fi
}
trap cleanup EXIT

# 在平板上执行命令
tablet() {
  if [ -n "$SERIAL" ]; then "$ADB" -s "$SERIAL" shell "$@"; else "$ADB" shell "$@"; fi
}

# zsh 不给未加引号的参数展开分词，-s 和序列号会连成一个参数，所以和 tablet() 一样分开写
host_adb() {
  if [ -n "$SERIAL" ]; then "$ADB" -s "$SERIAL" "$@"; else "$ADB" "$@"; fi
}

state="$(host_adb get-state 2>/dev/null || true)"
[ "$state" = "device" ] || { say "FAIL  没有已授权的设备（adb 状态：${state:-无}）"; exit 1; }
PID="$(tablet pidof $PKG | tr -d '\r')"
[ -n "$PID" ] || { say "FAIL  应用没有在运行，先在平板上打开 RemoteSync"; exit 1; }

TS_IP="$(tablet ip -o addr show | awk '$2 ~ /^tun/ && $3 == "inet" && $4 ~ /^100\./ {sub(/\/.*/, "", $4); print $4; exit}' | tr -d '\r')"
LAN_IP="$(tablet ip -o addr show wlan0 | awk '$3 == "inet" {sub(/\/.*/, "", $4); print $4; exit}' | tr -d '\r')"
[ -n "$TS_IP" ] || { say "FAIL  平板上没有找到 Tailscale 地址，请先在平板上打开 Tailscale"; exit 1; }
BASE="http://$TS_IP:$PORT"
TOKEN="$(tablet run-as $PKG cat shared_prefs/settings.xml | grep -o '<string name="token">[^<]*' | sed 's/.*>//')"
[ -n "$TOKEN" ] || { say "FAIL  读不到平板上的令牌。release 包不允许 run-as，要用调试包"; exit 1; }
pass "平板的 Tailscale 地址 $TS_IP，应用进程 $PID"

# 认对端用的令牌：peers.json 里第一条记录存的是对方的令牌，对方发请求时它就是 X-RemoteSync-From（SPEC §3.1）。
# 一台对端都没有时它留空，后面靠它跳过要认对端的三项检查
PEER_TOKEN="$(tablet run-as $PKG cat files/peers.json 2>/dev/null | tr -d '\r' | python3 -c '
import json, sys
try:
    peers = json.load(sys.stdin)
except Exception:
    peers = []
print(peers[0]["token"] if peers else "")' || true)"

# probe <说明> <期望状态码> <curl 参数…>
probe() {
  local what="$1" expected="$2"; shift 2
  local got; got="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$@")" || got="连接失败"
  check "$what" "$got" "$expected"
}
json() { curl -s -m 10 "$@" | python3 -c 'import json,sys; print(json.load(sys.stdin)["error"])'; }

probe "无令牌被拒" 401 "$BASE/v1/info"
probe "错令牌被拒" 401 -H 'Authorization: Bearer wrong-token-0123456789-abcdefghijklmnop' "$BASE/v1/info"
check "无令牌的错误码" "$(json "$BASE/v1/info")" "unauthorized"
if [ -n "$PEER_TOKEN" ]; then
  check "带令牌的本机信息" \
    "$(curl -s -m 10 -H "Authorization: Bearer $TOKEN" -H "X-RemoteSync-From: $PEER_TOKEN" "$BASE/v1/info" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["app"], d["protocol"], d["port"])')" \
    "remotesync 1 $PORT"
  check "信息接口的内容类型" \
    "$(curl -s -m 10 -D - -o /dev/null -H "Authorization: Bearer $TOKEN" -H "X-RemoteSync-From: $PEER_TOKEN" "$BASE/v1/info" | tr -d '\r' | awk 'tolower($1) == "content-type:" {sub(/^[^:]*: */, ""); print; exit}')" \
    "application/json; charset=utf-8"
else
  say "SKIP  平板上没有已配对的对端，「带令牌的本机信息」「信息接口的内容类型」和后面的「被拒之后仍能读信息」跳过：/v1/info 现在还要认对端"
fi
probe "未知接口" 404 -H "Authorization: Bearer $TOKEN" "$BASE/v1/nope"
check "未知接口的错误码" "$(json -H "Authorization: Bearer $TOKEN" "$BASE/v1/nope")" "not_found"

# 这台 Mac 已和平板配对时，它带着令牌发来的消息就是合法的，「未配对的来源」无从验起，真发还会在平板上留下一条消息
MAC_TS_IPS="$(ifconfig 2>/dev/null | awk '$1 ~ /^utun/ { iface=$1 } $1 == "inet" && iface ~ /^utun/ && $2 ~ /^100\./ { sub(/\/.*/, "", $2); print $2 }' | tr '\n' ' ')"
PAIRED="$(tablet run-as $PKG cat files/peers.json 2>/dev/null | tr -d '\r' | MAC_TS_IPS="$MAC_TS_IPS" python3 -c '
import json, os, sys
macs = set(os.environ["MAC_TS_IPS"].split())
paired = any(p.get("host") in macs or macs.intersection(p.get("addresses") or []) for p in json.load(sys.stdin))
print("yes" if paired else "no")' 2>/dev/null || echo no)"
if [ "$PAIRED" = "yes" ]; then
  say "SKIP  这台 Mac 已和平板配对，未配对来源的检查要换一台没配对的 Mac 来跑"
else
  STRANGER_ID="$(uuidgen | tr 'A-Z' 'a-z')"
  STRANGER_BODY="$(python3 -c "import json; print(json.dumps({'id':'$STRANGER_ID','kind':'text','text':'没配对的来源','createdAt':1733300000000}, ensure_ascii=False))")"
  probe "未配对的来源发消息被拒" 401 -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$STRANGER_BODY" "$BASE/v1/messages"
fi

python3 -c "print('x' * (1024 * 1024 + 1))" > "$WORK/big.txt"
probe "超限文字被拒" 413 -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' --data-binary "@$WORK/big.txt" "$BASE/v1/messages"

head -c 1048576 /dev/urandom > "$WORK/upload.bin"
FILE_ID="$(uuidgen | tr 'A-Z' 'a-z')"
META="$(python3 -c "import json,base64; print(base64.b64encode(json.dumps({'id':'$FILE_ID','kind':'file','fileName':'未授权.bin','mimeType':'application/octet-stream','fileSize':1048576,'createdAt':1733300001000}, ensure_ascii=False).encode()).decode())")"
probe "错令牌传文件被拒" 401 -X POST -H 'Authorization: Bearer wrong-token-0123456789-abcdefghijklmnop' -H "X-RemoteSync-Meta: $META" --data-binary "@$WORK/upload.bin" "$BASE/v1/files"
probe "无令牌传文件被拒" 401 -X POST -H "X-RemoteSync-Meta: $META" --data-binary "@$WORK/upload.bin" "$BASE/v1/files"
check "Incoming 没有残留" "$(tablet run-as $PKG ls -A files/incoming | tr -d '\r' | wc -l | tr -d ' ')" "0"
if [ -n "$PEER_TOKEN" ]; then
  probe "被拒之后仍能读信息" 200 -H "Authorization: Bearer $TOKEN" -H "X-RemoteSync-From: $PEER_TOKEN" "$BASE/v1/info"
fi

# Mac 与平板在同一个局域网时，从局域网地址过去应当被准入挡住
if [ -n "$LAN_IP" ] && curl -s -o /dev/null -m 4 "http://$LAN_IP:$PORT/v1/info" 2>/dev/null; then
  probe "局域网来源被拒" 403 -H "Authorization: Bearer $TOKEN" "http://$LAN_IP:$PORT/v1/info"
  check "局域网来源的错误码" "$(json -H "Authorization: Bearer $TOKEN" "http://$LAN_IP:$PORT/v1/info")" "forbidden_network"
else
  say "SKIP  Mac 不在平板所在的局域网，跳过局域网来源检查"
fi

# crash 缓冲区里每崩溃一次记一行「Process: 包名」
check "没有崩溃记录" "$(host_adb logcat -d -b crash 2>/dev/null | grep -c "Process: $PKG" | tr -d ' ')" "0"

say "通过 $PASS 项，失败 $FAIL 项"
FINISHED=1
[ "$FAIL" = 0 ]
