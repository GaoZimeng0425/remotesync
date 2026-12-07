#!/usr/bin/env python3
"""假对端：记录收到的每个请求，并按 RemoteSync 协议回执。用来验证发送端。

    python3 mac/scripts/mock-peer.py <端口> <记录文件> [--fail]

不带 --fail 时，GET /v1/info 回本机信息，POST /v1/messages 与 /v1/files 回 Receipt。
带 --fail 时一律回 500，用来验证发送端的失败与重试。
每个请求往记录文件追加一行 JSON：method、path、auth、meta、length、sha256、text。
"""
import base64
import hashlib
import http.server
import json
import sys
import time

port = int(sys.argv[1])
log_path = sys.argv[2]
always_fail = "--fail" in sys.argv[3:]


def message_id(path, headers, body):
    try:
        if path == "/v1/messages":
            return json.loads(body)["id"]
        if path == "/v1/files":
            return json.loads(base64.b64decode(headers.get("X-RemoteSync-Meta", "")))["id"]
    except (ValueError, KeyError):
        pass
    return None


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, payload):
        body = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        with open(log_path, "a") as log:
            log.write(json.dumps({"method": "GET", "path": self.path, "auth": self.headers.get("Authorization")}) + "\n")
        if always_fail:
            self.reply(500, {"error": "internal", "message": "假对端被设成一律失败"})
        elif self.path == "/v1/info":
            self.reply(200, {"app": "remotesync", "protocol": 1, "deviceName": "假对端", "port": port})
        else:
            self.reply(404, {"error": "not_found", "message": "接口不存在"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        record = {
            "method": "POST",
            "path": self.path,
            "auth": self.headers.get("Authorization"),
            "meta": self.headers.get("X-RemoteSync-Meta"),
            "length": len(body),
            "sha256": hashlib.sha256(body).hexdigest(),
            "text": body.decode("utf-8", "replace") if self.path == "/v1/messages" else None,
        }
        with open(log_path, "a") as log:
            log.write(json.dumps(record, ensure_ascii=False) + "\n")
        if always_fail:
            self.reply(500, {"error": "internal", "message": "假对端被设成一律失败"})
            return
        message = message_id(self.path, self.headers, body)
        if message:
            self.reply(200, {"id": message, "receivedAt": int(time.time() * 1000)})
        else:
            self.reply(400, {"error": "bad_request", "message": "认不出消息"})


http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
