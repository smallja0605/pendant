# Pendant 外部 API

其他 App（腳本、捷徑、瀏覽器分頁、你自己寫的程式）可以透過本機 HTTP 控制 Pendant：

- **小膠囊**：左半、右半各自顯示文字、SF Symbol、圖片、進度環、角標。
- **分頁**：用 JSON 描述一個頁面，Pendant 自己畫在展開的膠囊裡。
- **事件**：按下分頁的按鈕、點小膠囊的半邊，App 都收得到。

介面版本是 `v1`；新增欄位不會破壞舊 App，移除欄位才會升 `v2`。

## 基本觀念

- 只在 `127.0.0.1` 監聽（預設連接埠 `47017`，可在 設定 › 外部 API 改）。不會開放區域網路。
- 需要先在 設定 › 外部 API 打開「啟用外部 API」。
- 每個 App 要先**配對**，使用者按「允許」後拿到一組 token；之後的請求都帶 `Authorization: Bearer <YOUR_TOKEN>`。
- Token 只在 設定 › 外部 API › 已配對的 App 按「顯示 Token」時才能看到。**不要把 token 寫進程式碼、截圖或 commit。**
- 本文的 `<YOUR_TOKEN>` 與 `<APP_ID>` 都是佔位符，請換成你自己的值。
- 同一個 App 每秒最多約 10 次更新，超過會回 `429` 與 `Retry-After`。

```bash
export T=<YOUR_TOKEN>
export BASE=http://127.0.0.1:47017/v1
```

## 配對

```bash
curl -s -X POST $BASE/apps -d '{"name":"我的 App","scopes":["slot.left","slot.right","page"]}'
```

Pendant 會跳出確認視窗（60 秒內沒回應視為拒絕；拒絕後 10 秒內不會再問）。允許後回應：

```json
{"id":"<APP_ID>","name":"我的 App","token":"pnd_…","scopes":["slot.left","slot.right","page"]}
```

權限（`scopes`）：

| scope | 能做什麼 |
|---|---|
| `slot.left` | 小膠囊左半 |
| `slot.right` | 小膠囊右半 |
| `page` | 分頁 |

沒帶 `scopes` 時是左右半（沒有分頁）。這個請求不用 token，且帶 `Origin` 標頭的（瀏覽器）請求一律拒絕。

查自己的 id：

```bash
curl -s $BASE/apps/self -H "Authorization: Bearer $T"
```

### App 圖示

設定 › 外部 API 的 App 名稱左邊，與 設定 › 小工具 › 小膠囊 清單裡，會顯示 App 的圖示（預設是藍底的方格）。可以用 SF Symbol 加底色：

```bash
curl -s -X PUT $BASE/apps/self/icon -H "Authorization: Bearer $T" -d '{"symbol":"flame.fill","tint":"#FF9F0A"}'
```

或上傳一張 PNG（單張、單邊最多 64 px、64 KB 以內；會裁成圓角方形）：

```bash
curl -s -X PUT $BASE/apps/self/icon -H "Authorization: Bearer $T" -H "Content-Type: image/png" --data-binary @icon.png
```

`DELETE $BASE/apps/self/icon` 恢復預設。圖示會保存，Pendant 重開後仍在；重新配對同一個 App 也會保留。

不再使用時可自行移除：`DELETE $BASE/apps/self`。使用者也可以在設定裡刪除，token 立刻失效。

## 小膠囊

`PUT /v1/slots/left` 或 `/v1/slots/right`，body 是 JSON，欄位都可省略：

| 欄位 | 說明 |
|---|---|
| `text` | 文字，最多 12 字 |
| `symbol` | SF Symbol 名稱 |
| `image` | 先上傳的圖片名稱（優先於 `symbol`） |
| `tint` | `#RRGGBB` |
| `progress` | 0…1，圖示外圍的進度環 |
| `badge` | 角標，最多 3 字 |
| `ttl` | 幾秒後自動清除（不填就一直留著） |
| `action` | 點這半邊會怎樣：`open-page`、`event`、`none`；不填則展開膠囊 |

```bash
curl -s -X PUT $BASE/slots/right -H "Authorization: Bearer $T" \
  -d '{"text":"8,420","symbol":"flame.fill","tint":"#FF9F0A","progress":0.6,"action":"event"}'
```

清除：`DELETE $BASE/slots/right`。

左右半合起來就是一顆小膠囊；多個 App 同時有內容時，沿用主島／副島的順序，排序在 設定 › 小工具 調整。**`action` 只在排在最前面的主島上生效。**

### 圖片

`PUT /v1/assets/{name}`，`Content-Type` 為 `image/png` 或 `image/gif`，body 是檔案。限制：256 KB、單邊最多 64 px、GIF 最多 120 格、每個 App 最多 32 張。名稱用英數、`.`、`-`、`_`，最長 64。

```bash
curl -s -X PUT $BASE/assets/pet -H "Authorization: Bearer $T" -H "Content-Type: image/png" --data-binary @pet.png
curl -s -X PUT $BASE/slots/left -H "Authorization: Bearer $T" -d '{"image":"pet"}'
```

## 分頁

`PUT /v1/pages/{id}`（需要 `page` 權限；每個 App 最多 8 頁）。下面的範例也放在 `docs/examples/page.json`，可以直接送出：

```bash
curl -s -X PUT $BASE/pages/today -H "Authorization: Bearer $T" -d @docs/examples/page.json
```

內容如下：

```json
{
  "title": "今日",
  "symbol": "sun.max",
  "width": 5,
  "body": {
    "type": "vstack",
    "children": [
      {"type": "text", "text": "步數", "style": "caption"},
      {"type": "progress", "value": 0.7, "tint": "#30D158"},
      {"type": "list", "items": [{"text": "早餐", "detail": "320 kcal", "symbol": "fork.knife"}]},
      {"type": "button", "id": "refresh", "label": "更新", "symbol": "arrow.clockwise"}
    ]
  }
}
```

`width` 是格數（3…10，預設 5）。元素種類：

| type | 用到的欄位 |
|---|---|
| `vstack`、`hstack` | `children`、`spacing` |
| `text` | `text`、`style`（`title` `headline` `body` `caption`）、`tint` |
| `symbol` | `symbol`、`tint` |
| `progress` | `value`（0…1）、`tint` |
| `button` | `id`（必填）、`label`、`symbol`、`tint` |
| `list` | `items`（`text`、`detail`、`symbol`） |
| `spacer`、`divider` | 無 |

限制：巢狀最多 6 層、全頁 120 個元素、每個堆疊 30 個子元素、清單 50 列、文字 200 字、整個請求 64 KB。超過會回 `422`，訊息說明原因。

頁面會出現在展開膠囊的一個「App 名稱」分頁裡。刪除：`DELETE /v1/pages/{id}`。

### 請 Pendant 打開頁面

```bash
curl -s -X POST $BASE/pages/today/open -H "Authorization: Bearer $T"
# {"ok":true,"opened":false}
```

只有在使用者於 設定 › 外部 API 打開「允許 App 自行開啟分頁」時 `opened` 才會是 `true`，否則什麼都不會發生。

### 網址

`pendant://page/<APP_ID>/<頁面 id>` 同樣只會打開該頁（一樣受上面那個設定限制）。網址不帶 token，也不能做其他事，所以可以放在捷徑、網頁或書籤裡。

## 事件

按下分頁的按鈕、點到 `action:"event"` 的半邊，都會產生事件。Pendant 每個 App 保留最近 100 筆。

事件格式：

```json
{"id":12,"type":"button","page":"today","button":"refresh","time":"2026-12-06T06:14:17Z"}
{"id":13,"type":"tap","slot":"right","time":"2026-12-06T06:14:18Z"}
```

### 輪詢

```bash
curl -s "$BASE/events?after=0" -H "Authorization: Bearer $T"
# {"events":[…],"next":13}
```

下次用 `after=<next>`，只會拿到新的。

### 即時（Server-Sent Events）

```bash
curl -N $BASE/events -H "Authorization: Bearer $T" -H "Accept: text/event-stream"
```

連線保持開啟，事件一發生就送來；每 20 秒有一行 `: ping` 保持連線。斷線重連時帶 `Last-Event-ID: <最後收到的 id>`（或 `?after=`），會補送漏掉的事件。每個 App 同時最多 4 條連線，超過時最舊的會被關掉。

## 範例

### Python（只用標準函式庫）

存成 `docs/examples/example.py`，執行：`PENDANT_TOKEN=$T python3 docs/examples/example.py`。

```python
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
```

### 瀏覽器（例如儀表板網頁）

網頁來自不同來源，需要先到 設定 › 外部 API › 允許的網站 加入它的網址（例如 `https://dashboard.example`），Pendant 才會回應。瀏覽器的 `EventSource` 無法帶 Authorization 標頭，所以聽事件請用 `fetch` 讀串流：

```js
const res = await fetch("http://127.0.0.1:47017/v1/events", {
  headers: { Authorization: `Bearer ${token}`, Accept: "text/event-stream" },
});
const reader = res.body.pipeThrough(new TextDecoderStream()).getReader();
for (;;) {
  const { value, done } = await reader.read();
  if (done) break;
  console.log(value); // 一或多個 SSE 訊息
}
```

Token 不要寫在網頁原始碼裡；讓使用者貼上，或放在只有自己能讀的地方。

### 捷徑（Shortcuts）

1. 新增捷徑，加入「取得 URL 內容」。
2. URL：`http://127.0.0.1:47017/v1/slots/left`，方法 `PUT`。
3. 標頭：`Authorization` = `Bearer <YOUR_TOKEN>`。
4. 要求本文選 JSON，加入欄位 `text`（文字）、`symbol` 等。

要打開某一頁，用「打開 URL」動作，網址是 `pendant://page/<APP_ID>/<頁面 id>`。

## 錯誤

錯誤一律是：

```json
{"error":{"code":"unauthorized","message":"The token is not valid."}}
```

| 狀態 | code | 原因 |
|---|---|---|
| 400 | `invalid_json` `invalid_name` `unknown_image` `invalid_image` | 內容或名稱不對 |
| 401 | `unauthorized` | 沒帶或帶錯 token（也包含 App 已被刪除） |
| 403 | `scope_denied`、跨來源 | 沒有該權限；或網頁來源不在允許清單 |
| 404 | `not_found` | 路徑錯誤，或頁面還沒送過 |
| 413 | `page_too_large` `image_too_large` | 太大 |
| 415 | `unsupported_type` | 圖片不是 PNG／GIF |
| 422 | `invalid_page` `image_too_big` `image_limit` `page_limit` | 超過頁面或圖片的限制 |
| 429 | — | 太頻繁，依 `Retry-After` 等待 |

## 安全

- 只接受來自本機的連線，且 `Host` 必須是 `127.0.0.1` 或 `localhost`（擋 DNS rebinding）。
- 網頁請求只有在來源列入「允許的網站」時才會通過，且只回應該來源。
- Token 是 256 位隨機值；Pendant 驗證時只比對雜湊，並另存一份在鑰匙圈供「顯示 Token」使用。刪除 App 後立即失效。
- 配對一定要使用者在 Pendant 的視窗按「允許」；App 自己取的名字只是標籤，確認視窗會同時列出它要的權限。
- 外部內容不會執行任何程式碼，頁面只是 Pendant 自己繪製的資料。
