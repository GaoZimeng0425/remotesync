#!/bin/zsh
# 对组好的 Mac 应用做一遍接收端回归：启动、鉴权、文字、去重、文件落盘、超限、未配对来源、到达提示条、给 AI 用的 MCP 入口。
#   zsh mac/scripts/verify-app.sh [RemoteSync.app]
# 用隔离的数据目录，不碰 ~/Library/Application Support 里的真实数据。
# 配对需要人在窗口上点同意，不在这个脚本里；脚本预置一条已配对的对端记录来绕过它。
set -euo pipefail
MAC="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$MAC/build/RemoteSync.app}"
BIN="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
DATA="$(mktemp -d /tmp/remotesync-verify.XXXXXX)"
PORT=57290
BASE="http://127.0.0.1:$PORT"
PEER_TOKEN="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
PASS=0
FAIL=0
FINISHED=0

say()  { printf '%s\n' "$*"; }
pass() { PASS=$((PASS + 1)); say "PASS  $*"; }
fail() { FAIL=$((FAIL + 1)); say "FAIL  $*"; }
check() { # check <说明> <实际> <期望>
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; say "      实际: $2"; say "      期望: $3"; fi
}
# 全部通过才删数据目录；中途失败就留着现场
cleanup() {
  [ -n "${APP_PID:-}" ] && kill "$APP_PID" 2>/dev/null || true
  if [ "$FINISHED" = 1 ] && [ "$FAIL" = 0 ]; then rm -rf "$DATA"; else say "数据目录留在 $DATA"; fi
}
trap cleanup EXIT

# 一条已配对的对端，来源是回环
cat > "$DATA/peers.json" <<EOF
[{"id":"11111111-2222-3333-4444-555555555555","name":"回归脚本","host":"127.0.0.1","port":$PORT,"token":"$PEER_TOKEN","addresses":["127.0.0.1"],"createdAt":0}]
EOF
mkdir -p "$DATA/Received" "$DATA/Incoming"

REMOTESYNC_DATA_DIR="$DATA" "$BIN" &
APP_PID=$!
# 必须是刚启动的这个进程在监听：端口被别的 RemoteSync 占着时，不能拿别人的服务当验证结果
listener() { lsof -nP -t -iTCP:$PORT -sTCP:LISTEN 2>/dev/null | head -n 1; }
for i in $(seq 1 80); do [ "$(listener)" = "$APP_PID" ] && break; /bin/sleep 0.25; done
if [ "$(listener)" != "$APP_PID" ]; then
  say "FAIL  端口 $PORT 上监听的不是刚启动的应用（监听进程 $(listener | tr -d '\n' | sed 's/^$/无/')，应用进程 $APP_PID）"
  exit 1
fi
pass "应用开始监听 $PORT"
TOKEN="$(python3 -c "import json; print(json.load(open('$DATA/config.json'))['token'])")"

check "无令牌被拒" "$(curl -s -o /dev/null -w '%{http_code}' $BASE/v1/info)" "401"
check "错令牌被拒" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer wrong-token-0123456789-abcdefghijklmnop' $BASE/v1/info)" "401"
check "无令牌的错误码" "$(curl -s $BASE/v1/info | python3 -c 'import json,sys; print(json.load(sys.stdin)["error"])')" "unauthorized"
check "带令牌的本机信息" \
  "$(curl -s -H "Authorization: Bearer $TOKEN" $BASE/v1/info | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["app"], d["protocol"], d["port"])')" \
  "remotesync 1 $PORT"

TEXT_ID="$(uuidgen | tr 'A-Z' 'a-z')"
BODY="$(python3 -c "import json; print(json.dumps({'id':'$TEXT_ID','kind':'text','text':'回归脚本的消息','createdAt':1733300000000}, ensure_ascii=False))")"
FIRST="$(curl -s -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$BODY" $BASE/v1/messages)"
SECOND="$(curl -s -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$BODY" $BASE/v1/messages)"
check "文字消息回执" "$(python3 -c "import json; print(json.loads('''$FIRST''')['id'])")" "$(echo "$TEXT_ID" | tr 'a-z' 'A-Z')"
check "重复发送回同一个回执" "$FIRST" "$SECOND"

# 提示条是窗口。锁屏时窗口服务器不反映它的出现与收起，只能跳过。
# 脚本直接执行二进制，应用不会成为前台应用，所以每条消息都会弹提示条。
# 检测脚本自己跑不起来时输出 error，记失败，不混进锁屏跳过里。
notice_state() {
  local state
  state="$(PID=$APP_PID swift "$MAC/scripts/notice-state.swift" 2>/dev/null)" || state=error
  echo "${state:-error}"
}
# 提示条上屏比消息入库晚零点几秒，机器忙时更晚。只看一眼是在和它赛跑，等到为止
notice_wait() { # notice_wait <期望> <最多等几秒>
  local deadline=$((SECONDS + $2))
  NOTICE="$(notice_state)"
  while [[ "$NOTICE" != "$1" && "$NOTICE" != locked && "$NOTICE" != error && $SECONDS -lt $deadline ]]; do
    /bin/sleep 0.2
    NOTICE="$(notice_state)"
  done
}
notice_check() { # notice_check <说明> <期望>
  case "$NOTICE" in
    locked) say "SKIP  屏幕锁着，跳过「$1」" ;;
    error) fail "$1（notice-state.swift 没能运行）" ;;
    *) check "$1" "$NOTICE" "$2" ;;
  esac
}
notice_wait shown 5
notice_check "收到文字后弹出提示条" "shown"

FILE_ID="$(uuidgen | tr 'A-Z' 'a-z')"
head -c 1048576 /dev/urandom > "$DATA/upload.bin"
META="$(python3 -c "import json,base64; print(base64.b64encode(json.dumps({'id':'$FILE_ID','kind':'file','fileName':'回归 文件.bin','mimeType':'application/octet-stream','fileSize':1048576,'createdAt':1733300001000}, ensure_ascii=False).encode()).decode())")"
check "文件上传回执" \
  "$(curl -s -X POST -H "Authorization: Bearer $TOKEN" -H "X-RemoteSync-Meta: $META" --data-binary "@$DATA/upload.bin" -w ' %{http_code}' $BASE/v1/files | python3 -c "import sys; body, code = sys.stdin.read().rsplit(' ', 1); import json; print(code, json.loads(body)['id'].lower())")" \
  "200 $FILE_ID"
if cmp -s "$DATA/Received/$FILE_ID/回归 文件.bin" "$DATA/upload.bin"; then pass "收到的文件与发出的一致"; else fail "收到的文件与发出的不一致"; fi
check "未授权的文件上传被拒" "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Authorization: Bearer wrong-token-0123456789-abcdefghijklmnop' -H "X-RemoteSync-Meta: $META" --data-binary "@$DATA/upload.bin" $BASE/v1/files)" "401"
check "临时目录没有残留" "$(ls -A "$DATA/Incoming" | wc -l | tr -d ' ')" "0"
notice_wait shown 5
notice_check "文件到达后提示条换成了这条" "shown"
NOTICE_SHOWN_AT="$(python3 -c 'import time; print(time.time())')"

python3 -c "print('x' * (1024 * 1024 + 1))" > "$DATA/big.txt"
check "超限文字被拒" "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' --data-binary "@$DATA/big.txt" $BASE/v1/messages)" "413"
check "未知接口" "$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" $BASE/v1/nope)" "404"
check "未知接口的错误码" "$(curl -s -H "Authorization: Bearer $TOKEN" $BASE/v1/nope | python3 -c 'import json,sys; print(json.load(sys.stdin)["error"])')" "not_found"

TS_IP="$(tailscale ip -4 2>/dev/null || true)"
if [ -n "$TS_IP" ]; then
  TS_BASE="http://$TS_IP:$PORT"
  STRANGER_ID="$(uuidgen | tr 'A-Z' 'a-z')"
  STRANGER_BODY="$(python3 -c "import json; print(json.dumps({'id':'$STRANGER_ID','kind':'text','text':'没配对的来源','createdAt':1733300000000}, ensure_ascii=False))")"
  check "未配对的来源发消息被拒" \
    "$(curl -s -o /dev/null -m 5 -w '%{http_code}' -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$STRANGER_BODY" $TS_BASE/v1/messages)" "401"
  # /v1/info 也要认对端（SPEC §3.1）：带着发送方令牌头来，来源地址是新的，对端记录跟着挪过去
  check "经本机 Tailscale 地址读取信息" \
    "$(curl -s -o /dev/null -m 5 -w '%{http_code}' -H "Authorization: Bearer $TOKEN" -H "X-RemoteSync-From: $PEER_TOKEN" $TS_BASE/v1/info)" "200"
  check "对端记录跟到了新的地址" \
    "$(python3 -c "import json; print(json.load(open('$DATA/peers.json'))[0]['host'])")" "$TS_IP"
  # 再打一次回环的招呼把记录挪回来，后面的检查还按回环地址认这条对端
  curl -s -m 5 -H "Authorization: Bearer $TOKEN" -H "X-RemoteSync-From: $PEER_TOKEN" "$BASE/v1/info" > /dev/null
  check "对端记录又跟了回来" \
    "$(python3 -c "import json; print(json.load(open('$DATA/peers.json'))[0]['host'])")" "127.0.0.1"
else
  say "SKIP  本机没有 Tailscale 地址，跳过 Tailscale 来源检查"
fi

LAN_IP="$(ipconfig getifaddr en0 2>/dev/null || true)"
if [ -n "$LAN_IP" ] && [ "$LAN_IP" != "$TS_IP" ]; then
  check "认不出是谁的局域网来源被拒" "$(curl -s -o /dev/null -m 5 -w '%{http_code}' -H "Authorization: Bearer $TOKEN" "http://$LAN_IP:$PORT/v1/info")" "401"
  check "局域网来源的错误码" "$(curl -s -m 5 -H "Authorization: Bearer $TOKEN" "http://$LAN_IP:$PORT/v1/info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["error"])')" "unauthorized"
  check "配对过的设备从局域网进得来" "$(curl -s -o /dev/null -m 5 -w '%{http_code}' -H "Authorization: Bearer $TOKEN" -H "X-RemoteSync-From: $PEER_TOKEN" "http://$LAN_IP:$PORT/v1/info")" "200"
  # 记录跟到了局域网地址，挪回回环，后面的检查还按它认这条对端
  curl -s -m 5 -H "Authorization: Bearer $TOKEN" -H "X-RemoteSync-From: $PEER_TOKEN" "$BASE/v1/info" > /dev/null
else
  say "SKIP  本机没有 en0 局域网地址，跳过局域网来源检查"
fi

check "消息库里的条数" "$(python3 -c "import json; print(len(json.load(open('$DATA/messages.json'))))")" "2"
check "消息顺序与方向" "$(python3 -c "import json; print([(m['direction'], m['kind']) for m in json.load(open('$DATA/messages.json'))])")" "[('received', 'text'), ('received', 'file')]"

# 给 AI 用的 MCP 入口（SPEC §4.4）：应用里的回环端点，和 `RemoteSync --mcp` 转发进程
check "端点文件的权限" "$(stat -f '%Lp' "$DATA/control.json")" "600"
check "端点文件记着应用的进程号" "$(python3 -c "import json; print(json.load(open('$DATA/control.json'))['pid'])")" "$APP_PID"
CONTROL_PORT="$(python3 -c "import json; print(json.load(open('$DATA/control.json'))['port'])")"
CONTROL_TOKEN="$(python3 -c "import json; print(json.load(open('$DATA/control.json'))['token'])")"
MCP="http://127.0.0.1:$CONTROL_PORT/mcp"
check "AI 入口不带令牌被拒" "$(curl -s -o /dev/null -w '%{http_code}' -X POST -d '{}' $MCP)" "401"
check "AI 入口错令牌被拒" "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'X-RemoteSync-Token: wrong-token-0123456789-abcdefghijklmnop' -d '{}' $MCP)" "401"
check "AI 入口的请求体超限被拒" "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-RemoteSync-Token: $CONTROL_TOKEN" --data-binary "@$DATA/big.txt" $MCP 2>/dev/null)" "413"
check "AI 入口不带令牌的超大请求回 401 而不是 413" "$(curl -s -o /dev/null -w '%{http_code}' -X POST --data-binary "@$DATA/big.txt" $MCP 2>/dev/null)" "401"

# mcp_call <输入文件> 把 JSON-RPC 逐行喂给 `--mcp` 转发进程，输出落进 $MCP_OUT。十秒没退出就强杀。
# stdin 是文件，读完即关，转发进程应当自己退出，MCP_STATUS 是它的退出码。
# 十秒是按「每次调用都立刻返回」定的；往输入里加真的要传文件的调用时，先把这个上限放大。
mcp_call() {
  REMOTESYNC_DATA_DIR="$DATA" "$BIN" --mcp < "$1" > "$MCP_OUT" 2> "$MCP_OUT.err" &
  MCP_PID=$!
  ( /bin/sleep 10; kill -9 $MCP_PID 2>/dev/null ) &
  WATCHDOG=$!
  MCP_STATUS=0
  wait $MCP_PID || MCP_STATUS=$?
  kill $WATCHDOG 2>/dev/null
  wait $WATCHDOG 2>/dev/null || true
  # stderr 不进协议，不影响结果；打出来是为了排错时看得见
  if [ -s "$MCP_OUT.err" ]; then say "      转发进程的 stderr：$(head -c 300 "$MCP_OUT.err")"; fi
}
# mcp_json <id> <表达式> 从输出里取这条 id 的应答，表达式里的变量是 message。哪一行不是 JSON 就取不到
mcp_json() {
  python3 -c "
import json, sys
for line in open(sys.argv[1], encoding='utf-8'):
    message = json.loads(line)
    if message.get('id') == int(sys.argv[2]):
        print($2)
        break
else:
    print('<输出里没有这条 id>')
" "$MCP_OUT" "$1" "$2"
}
# 「回归脚本」这条对端就是应用自己，带的令牌不对，发过去会被自己的鉴权拒掉
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"server/discover"}' \
  '{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2026-07-28"}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_devices"}}' \
  '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"send_text","arguments":{"text":"来自回归脚本"}}}' \
  > "$DATA/mcp.in"
MCP_OUT="$DATA/mcp-on.out"
mcp_call "$DATA/mcp.in"
check "转发进程读完 stdin 就退出" "$MCP_STATUS" "0"
check "转发进程应答 server/discover 为方法不存在" "$(mcp_json 1 "message['error']['code']")" "-32601"
check "转发进程应答握手" "$(mcp_json 2 "(message['result']['serverInfo']['name'], message['result']['protocolVersion'], 'instructions' in message['result'])")" "('remotesync', '2025-11-25', True)"
check "转发进程列出三个工具" "$(mcp_json 3 "[tool['name'] for tool in message['result']['tools']]")" "['list_devices', 'send_file', 'send_text']"
check "应用运行时 list_devices 列出已配对的设备" "$(mcp_json 4 "(message['result']['isError'], message['result']['content'][0]['text'])")" "(False, '回归脚本 127.0.0.1:57290')"
check "send_text 发不出去时回报原因" "$(mcp_json 5 "(message['result']['isError'], message['result']['content'][0]['text'])")" "(True, '没发到「回归脚本」：配对已失效，请重新配对')"
check "通知没有回包" "$(wc -l < "$MCP_OUT" | tr -d ' ')" "5"
check "发送失败的消息留在会话里" "$(python3 -c "import json; m = json.load(open('$DATA/messages.json'))[-1]; print(m['direction'], m['kind'], m['text'], m['state']['failed']['message'])")" "sent text 来自回归脚本 配对已失效，请重新配对"

[[ "$NOTICE" == "locked" || "$NOTICE" == "error" ]] || python3 -c "import time; time.sleep(max(0, $NOTICE_SHOWN_AT + 12.5 - time.time()))"
NOTICE="$(notice_state)"
notice_check "提示条在十秒后自动收起" "hidden"

# 应用被直接杀掉时端点文件还在。转发进程按进程号判存活，照样回报应用没运行。
# 前面的检查都要应用活着，所以放在最后。
kill "$APP_PID" 2>/dev/null
wait "$APP_PID" 2>/dev/null || true
APP_PID=
check "应用被直接杀掉时端点文件还在" "$([ -f "$DATA/control.json" ] && echo 在 || echo 没了)" "在"
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"send_file","arguments":{"path":"/tmp/app-debug.apk"}}}' \
  > "$DATA/mcp.in"
MCP_OUT="$DATA/mcp-off.out"
mcp_call "$DATA/mcp.in"
check "应用没运行时握手照常" "$(mcp_json 1 "(message['result']['serverInfo']['name'], message['result']['protocolVersion'])")" "('remotesync', '2025-11-25')"
check "应用没运行时工具清单照常" "$(mcp_json 2 "[tool['name'] for tool in message['result']['tools']]")" "['list_devices', 'send_file', 'send_text']"
check "应用没运行时工具调用如实回报" "$(mcp_json 3 "(message['result']['isError'], message['result']['content'][0]['text'])")" "(True, 'RemoteSync 没有运行。发消息由 RemoteSync 应用完成，请先打开 RemoteSync 再重试。')"

say "通过 $PASS 项，失败 $FAIL 项"
FINISHED=1
[ "$FAIL" = 0 ]
