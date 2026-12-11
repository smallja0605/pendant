# Pendant 外部 API

其他 App（腳本、捷徑、瀏覽器分頁、你自己寫的程式）可以透過本機 HTTP 控制 Pendant：

- **小膠囊**：左半、右半各自顯示文字、SF Symbol、圖片、進度環、角標。
- **預覽**：滑到半邊時膨脹的膠囊下方多一行資訊（像音樂的歌名、歌手），也可以主動彈出。
- **分頁**：用 JSON 描述一個頁面，Pendant 自己畫在展開的膠囊裡。
- **事件**：按下分頁的按鈕、點小膠囊的半邊、島嶼位置改變，App 都收得到。

## Pendant 是什麼

Pendant 是 macOS 的瀏海 App，所有東西都長在螢幕上方的瀏海周圍：

- **小膠囊**：平常收起來、包住瀏海的黑色膠囊。瀏海左邊是**左半**、右邊是**右半**（例如音樂是專輯封面與音波圖）。
- **主島與副島**：同時有好幾個活動（音樂、計時器、外部 App…）時，排最前面的佔據瀏海成為**主島**；其他最多兩個變成瀏海左右兩側的小**副島**。副島就是把左右半併成一顆小藥丸。總共最多三個島，其餘的排隊等待。順序在 設定 › 小工具 › 小膠囊 由使用者調整。
- **膨脹**：滑鼠移到主島的半邊上，膠囊會微微脹大；滑到左半時下方會多出一行資訊（音樂顯示歌名與歌手），右半則常換成操作按鈕（音樂的播放／暫停）。換歌時也會自己脹大幾秒顯示歌名。
- **大膠囊**：點小膠囊會展開成大膠囊，裡面有好幾個**分頁**（音樂、計時器、檔案中轉站…，以及外部 App 自己的分頁）。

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
curl -s -X POST $BASE/apps -d '{"name":"我的 App","scopes":["slot.left","slot.right","page","preview"]}'
```

Pendant 會跳出確認視窗，每個要求的權限一個勾選框（左右半合為一個「小膠囊」），預設全勾。使用者可以取消部分權限再按「允許」，或按「全部允許」「拒絕」；全部取消時「允許」不能按。60 秒內沒回應視為拒絕；拒絕後 10 秒內不會再問。允許後回應：

```json
{"id":"<APP_ID>","name":"我的 App","token":"pnd_…","scopes":["slot.left","slot.right","page"]}
```

回應的 `scopes` 是**實際給的**權限，可能比要求的少（較舊的 Pendant 不認得的權限也會被略過，不會擋下配對）。使用者之後也能在 設定 › 外部 API 的勾選框隨時增減；被拿掉的權限，對應的內容（半邊、分頁）會一併清除，之後的請求回 `403 scope_denied`。

權限（`scopes`）：

| scope | 能做什麼 |
|---|---|
| `slot.left` | 小膠囊左半 |
| `slot.right` | 小膠囊右半 |
| `page` | 分頁 |
| `preview` | 主動彈出預覽（`POST /v1/previews/{id}/show`）；滑過時的預覽不需要 |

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
| `hover` | 滑到這半邊時顯示的預覽 id（見〈預覽〉） |
| `hoverSymbol` | 滑到這半邊時，內容換成這個 SF Symbol（像音樂的播放／暫停） |
| `hoverTint` | `hoverSymbol` 的顏色 `#RRGGBB`，預設白色 |
| `timer` | 正數計時 `{"elapsed":秒數,"running":true\|false}`，取代 `text`（見下方） |

```bash
curl -s -X PUT $BASE/slots/right -H "Authorization: Bearer $T" \
  -d '{"text":"8,420","symbol":"flame.fill","tint":"#FF9F0A","progress":0.6,"action":"event"}'
```

清除：`DELETE $BASE/slots/right`。

左右半合起來就是一顆小膠囊；多個 App 同時有內容時，沿用主島／副島的順序，排序在 設定 › 小工具 調整。**`action`、`hover`、`hoverSymbol` 只在主島上生效。** `action` 只管點到該半邊（瀏海左右兩側）的點擊；點瀏海中間一律照常展開膠囊。

`hoverSymbol` 只在游標停在圖示上時出現。搭配 `action:"event"` 就是一顆按鈕：滑過去顯示 ⏸，點下去你收到 `tap` 事件。

```bash
curl -s -X PUT $BASE/slots/right -H "Authorization: Bearer $T" \
  -d '{"text":"72%","action":"event","hoverSymbol":"pause.fill"}'
```

### 計時

只在開始、暫停、繼續、結束時送，Pendant 自己每秒加一，以滾動數字顯示（不到一小時 `m:ss`，之後 `h:mm:ss`）：

```bash
curl -s -X PUT $BASE/slots/right -H "Authorization: Bearer $T" -d '{"symbol":"stopwatch","timer":{"elapsed":0,"running":true}}'
# 暫停或結束：停在 754 秒，數字變暗
curl -s -X PUT $BASE/slots/right -H "Authorization: Bearer $T" -d '{"symbol":"stopwatch","timer":{"elapsed":754,"running":false}}'
```

`elapsed` 必填，0…359999（超出會被夾住）；`running` 預設 `true`。型別不對回 `400 invalid_json`。每次 `PUT` 是整個半邊的內容，改其他欄位時要連 `timer` 一起送。

### 圖片

`PUT /v1/assets/{name}`，`Content-Type` 為 `image/png` 或 `image/gif`，body 是檔案。限制：256 KB、單邊最多 64 px、GIF 最多 120 格、每個 App 最多 32 張。名稱用英數、`.`、`-`、`_`，最長 64。

```bash
curl -s -X PUT $BASE/assets/pet -H "Authorization: Bearer $T" -H "Content-Type: image/png" --data-binary @pet.png
curl -s -X PUT $BASE/slots/left -H "Authorization: Bearer $T" -d '{"image":"pet"}'
```

## 預覽

預覽是膨脹的膠囊下方那一行，像音樂的「歌名 · 歌手」。先送預覽，再用半邊的 `hover` 指到它；兩半可以指同一個或不同的預覽。

`PUT /v1/previews/{id}`（不需要額外權限；每個 App 最多 8 個；`{id}` 規則同圖片名稱）：

```bash
curl -s -X PUT $BASE/previews/cpu -H "Authorization: Bearer $T" \
  -d '{"items":[{"text":"CPU 72%","symbol":"cpu"},{"text":"64°C","symbol":"thermometer.medium","tint":"#FF9F0A"}],"separator":"·"}'
curl -s -X PUT $BASE/slots/left -H "Authorization: Bearer $T" -d '{"symbol":"cpu","tint":"#30D158","hover":"cpu"}'
```

| 欄位 | 說明 |
|---|---|
| `items` | 1…3 項；每項 `text`（必填，最多 40 字）、`symbol` 或 `image`（先上傳的圖片）、`tint` |
| `align` | `center`（預設）、`leading`、`trailing`、`spread`（各項分散到兩端） |
| `separator` | 項目之間的分隔符號，最多 3 字，預設一個空格；`spread` 時不顯示 |

刪除：`DELETE /v1/previews/{id}`（指到它的 `hover` 就不再有預覽）。錯誤：`422 invalid_preview`、`422 preview_limit`、`400 unknown_image`。

### 主動彈出

```bash
curl -s -X POST $BASE/previews/cpu/show -H "Authorization: Bearer $T" -d '{"seconds":4,"position":"middle"}'
# {"ok":true,"shown":"secondary","island":"secondary","side":"right"}
```

需要 `preview` 權限。`seconds` 1…10（預設 4）。

- 你在**主島**：膠囊像換歌一樣脹大，下方顯示預覽。`position` 會被忽略。
- 你在**副島**：預覽的文字（各項用 `separator` 串起來，沒有或 `spread` 時用空格）插進副島裡：`left` 在兩半左邊、`middle`（預設）在兩半之間、`right` 在右邊。最寬多少、太長時要不要自動捲動，由使用者在 設定 › 小工具 › 小膠囊 對每個 App 設定（預設 160 pt、捲動）。

`shown` 的值：

| shown | 意思 |
|---|---|
| `main`、`secondary` | 已顯示 |
| `queued` | 膠囊正忙（展開中、音量提示等），空下來後才顯示（最多等 30 秒） |
| `off` | 你現在不在任何島上（見〈島嶼狀態〉），什麼都不會發生 |

同一個 App 兩次彈出至少間隔 3 秒，否則回 `429 too_soon` 與 `Retry-After`。預覽不存在回 `404`。

## 島嶼狀態

```bash
curl -s $BASE/apps/self/island -H "Authorization: Bearer $T"
# {"island":"secondary","side":"right"}
```

| island | 意思 |
|---|---|
| `main` | 主島 |
| `secondary` | 副島，`side` 是 `left` 或 `right`（在瀏海哪一側） |
| `waiting` | 有內容，但島嶼已滿，排隊中 |
| `none` | 你沒有任何內容（兩半都空） |
| `off` | 使用者在 設定 › 小工具 把你關掉了 |

狀態改變時會送 `island` 事件（見〈事件〉），可以依此換顯示方式，例如在副島只放數字、在主島才放圖示與文字。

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

按下分頁的按鈕、點到 `action:"event"` 的半邊、島嶼狀態改變，都會產生事件。Pendant 每個 App 保留最近 100 筆。

事件格式：

```json
{"id":12,"type":"button","page":"today","button":"refresh","time":"2026-12-06T06:14:17Z"}
{"id":13,"type":"tap","slot":"right","time":"2026-12-06T06:14:18Z"}
{"id":14,"type":"island","island":"secondary","side":"left","time":"2026-12-06T06:14:20Z"}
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
| 400 | `invalid_json` `invalid_name` `unknown_image` `invalid_image` `invalid_position` | 內容或名稱不對 |
| 401 | `unauthorized` | 沒帶或帶錯 token（也包含 App 已被刪除） |
| 403 | `scope_denied`、跨來源 | 沒有該權限；或網頁來源不在允許清單 |
| 404 | `not_found` | 路徑錯誤，或頁面、預覽還沒送過 |
| 413 | `page_too_large` `image_too_large` | 太大 |
| 415 | `unsupported_type` | 圖片不是 PNG／GIF |
| 422 | `invalid_page` `image_too_big` `image_limit` `page_limit` `invalid_preview` `preview_limit` | 超過頁面、圖片或預覽的限制 |
| 429 | `rate_limited` `too_soon` | 更新太頻繁，或彈出太密；依 `Retry-After` 等待 |

## 安全

- 只接受來自本機的連線，且 `Host` 必須是 `127.0.0.1` 或 `localhost`（擋 DNS rebinding）。
- 網頁請求只有在來源列入「允許的網站」時才會通過，且只回應該來源。
- Token 是 256 位隨機值；Pendant 驗證時只比對雜湊，並另存一份在鑰匙圈供「顯示 Token」使用。刪除 App 後立即失效。
- 配對一定要使用者在 Pendant 的視窗按「允許」；App 自己取的名字只是標籤，確認視窗會列出它要的每個權限，使用者可以只給一部分。
- 外部內容不會執行任何程式碼，頁面只是 Pendant 自己繪製的資料。
