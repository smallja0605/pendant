import json, os, urllib.request

BASE = "http://127.0.0.1:47017/v1"
TOKEN = os.environ["PENDANT_TOKEN"]  # 設定 › 外部 API › 顯示 Token

def call(method, path, body=None):
    req = urllib.request.Request(
        BASE + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Bearer {TOKEN}"},
    )
    with urllib.request.urlopen(req) as r:
        return json.load(r)

call("PUT", "/slots/right", {"text": "42", "symbol": "bolt.fill", "tint": "#FFD60A", "ttl": 30})

# 即時聽事件
req = urllib.request.Request(BASE + "/events", headers={
    "Authorization": f"Bearer {TOKEN}", "Accept": "text/event-stream"})
with urllib.request.urlopen(req) as stream:
    for line in stream:
        if line.startswith(b"data:"):
            print(json.loads(line[5:]))
