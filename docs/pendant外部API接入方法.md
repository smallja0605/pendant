## 提示本文

你要寫一個外部 App，透過本機 HTTP 控制 macOS 上的 **Pendant**（瀏海互動 App）。以下是完整的介面規格，請嚴格照做，不要臆測沒寫的欄位。

### 0. Pendant 是什麼（先理解畫面，再設計你的 App）

Pendant 把 MacBook 螢幕上方的瀏海變成可互動的區域：

- **小膠囊**：平常收起、包住瀏海的黑色膠囊。瀏海**左邊是左半、右邊是右半**，各放一小塊內容（音樂是左半專輯封面、右半音波圖）。每半邊空間很小：一個圖示或幾個字。
- **主島與副島**：同時有多個活動（音樂、計時器、你的 App…）時，使用者排最前面的佔據瀏海成為**主島**；其他最多兩個在瀏海左右兩側成為**副島**（把左右半併成一顆小藥丸）。全部最多三個島，其他的排隊。你不能決定自己的位置，但可以查詢與接收變化（第 5 節）。
- **膨脹與預覽**：滑鼠移到主島的半邊，膠囊會微微脹大；可在下方多顯示一行資訊（像音樂的「歌名 · 歌手」），也可以讓半邊換成一個操作圖示（像播放／暫停）。換歌時音樂會自己脹大幾秒顯示歌名；你也能主動這樣彈出（第 4 節）。
- **大膠囊與分頁**：點小膠囊會展開成大膠囊，裡面有多個分頁；你可以有自己的分頁（第 6 節）。

設計原則：半邊放「一眼看懂的現況」，預覽放「多一句說明」，分頁放「細節與按鈕」。

### 1. 連線

- 基底網址：`http://127.0.0.1:47017/v1`（連接埠使用者可改，請做成可設定，預設 47017）。
- 只接受本機連線，`Host` 必須是 `127.0.0.1` 或 `localhost`。不能用區域網路位址。
- 所有請求與回應都是 JSON（圖片除外），`Content-Type` 不必特別設定（請求內文就是 JSON 文字）。
- 每個連線一個請求（回應後關閉），串流除外。
- 同一個 App 的更新限速約每秒 10 次（短時間可突發），超過回 `429` 並帶 `Retry-After`（秒）。請在客戶端合併更新、不要逐次狂送。
- `GET /v1` 不需要 token，回 `{"name":"Pendant","version":"1","slots":["left","right"]}`，可用來偵測 Pendant 是否在執行、API 是否開啟（連不上就代表沒開）。

### 2. 配對與 token

第一次使用要配對，一定要使用者在 Pendant 的視窗按「允許」：

```
POST /v1/apps
{"name":"我的 App","scopes":["slot.left","slot.right","page","preview"]}
```

- `name`：App 的名字，最多 32 字，單行。
- `scopes`（可省略，預設只有左右半）：`slot.left`、`slot.right`、`page`（分頁）、`preview`（主動彈出預覽）。只要你需要的。
- 確認視窗對每個權限各有一個勾選框（左右半合成一個「小膠囊」），使用者可以只給一部分。**回應裡的 `scopes` 才是實際拿到的**；少了某個權限就不要用那個功能。使用者之後也能在設定裡增減權限，被拿掉時那部分的請求會回 `403 scope_denied`，內容被清掉。
- 這個請求不需要 token；帶 `Origin` 標頭（瀏覽器請求）會被拒絕。
- 成功（200）：`{"id":"<APP_ID>","name":"我的 App","token":"pnd_…","scopes":[…]}`。**token 只會在這一刻回傳**（使用者之後可以在 設定 › 外部 API 按「顯示 Token」複製）。
- 失敗：`403 pairing_denied`（使用者按拒絕或 60 秒沒回應；拒絕後 10 秒內不會再問）、`409 pairing_busy`（有別的配對視窗在等）、`400 invalid_json` / `invalid_name` / `invalid_scopes`（一個認得的權限都沒有）。
- 這個版本的 Pendant 不認得的權限會直接略過，照常跳出確認視窗，不會因此回 `400 invalid_scopes`；以回應的 `scopes`（實際給的權限）為準。

之後所有請求都要帶：`Authorization: Bearer <YOUR_TOKEN>`。

- token 從環境變數（例如 `PENDANT_TOKEN`）或使用者自己的設定檔讀取；**不要寫死、不要印出、不要記錄**。
- 收到 `401 unauthorized`（token 錯、或使用者已在 Pendant 刪除這個 App）時，停止重試，告訴使用者需要重新配對，不要無限重試。
- 查自己：`GET /v1/apps/self` → `{"id":"<APP_ID>","name":"…","scopes":[…]}`（目前的權限，以這個為準）。移除自己：`DELETE /v1/apps/self`。

**App 圖示**（建議配對後設定一次；顯示在 Pendant 設定裡 App 名稱旁，不需要額外權限）：

```
PUT /v1/apps/self/icon
{"symbol":"flame.fill","tint":"#FF9F0A"}
```
- `symbol`：SF Symbol 名稱，白色畫在 `tint` 底色上；`tint` 省略為藍色。
- 或改送 PNG：`Content-Type: image/png`，內文是檔案；單張、單邊最多 64 px、最大 64 KB（PNG 優先於 symbol）。
- `DELETE /v1/apps/self/icon` 恢復預設圖示。圖示會被保存，不必每次啟動都送。
- 成功 `{"ok":true}`；錯誤：`400 invalid_json`（JSON 不對）、`400 invalid_image`（不是 PNG 或是動畫）、`413 image_too_large`、`422 image_too_big`、`405`。

### 3. 小膠囊（左半、右半）

小膠囊是瀏海旁收起來的那顆膠囊，左右半各自可顯示內容。

```
PUT /v1/slots/left      （需要 slot.left）
PUT /v1/slots/right     （需要 slot.right）
DELETE /v1/slots/left   清除；right 同
```

請求內文（所有欄位都可省略，這次送的就是這半邊的**完整內容**，沒送的欄位會被清掉）：

| 欄位 | 型別 | 說明 |
|---|---|---|
| `text` | string | 文字，最多 12 字（超過會被截斷） |
| `symbol` | string | SF Symbol 名稱，例如 `flame.fill` |
| `image` | string | 先上傳的圖片名稱（見第 7 節）；優先於 `symbol` |
| `tint` | string | 顏色 `#RRGGBB`；格式不對會被忽略 |
| `progress` | number | 0…1，圖示外圍的進度環（超出範圍會被夾住） |
| `badge` | string | 角標，最多 3 字 |
| `ttl` | number | 幾秒後自動清除；不填就一直留著；≤0 當作沒填 |
| `action` | string | 使用者點這半邊的行為：`open-page`（打開你的第一個分頁）、`event`（不展開，送一個 `tap` 事件給你）、`none`（什麼都不做）；不填＝展開膠囊；其他值被忽略 |
| `hover` | string | 滑鼠移到這半邊時，膠囊下方顯示的預覽 id（第 4 節）；最長 64 字 |
| `hoverSymbol` | string | 滑鼠移到這半邊時，內容淡換成這個 SF Symbol（例如 `pause.fill`） |
| `hoverTint` | string | `hoverSymbol` 的顏色 `#RRGGBB`，預設白色 |
| `timer` | object | 正數計時 `{"elapsed":秒數,"running":true}`，取代 `text`；見下方〈計時〉 |

成功回 `{"ok":true}`。錯誤：`400 invalid_json`（欄位型別不對）、`400 unknown_image`（`image` 還沒上傳）、`403 scope_denied`、`404`（半邊名稱不是 left/right）、`405`。

行為提醒：
- 左右半合起來是一顆小膠囊，同時有多個 App 時，Pendant 依使用者在 設定 › 小工具 的順序決定誰是主島；**`action`、`hover`、`hoverSymbol` 只在你是主島時生效**。`action` 只管點到該半邊（瀏海左右兩側）的點擊；點瀏海中間一律展開膠囊，你攔不到。
- `hoverSymbol` 只在游標真的停在圖示上時出現，離開圖示（即使還在瀏海範圍內）就換回來。
- 想做「滑過去變按鈕」：`{"text":"72%","action":"event","hoverSymbol":"pause.fill"}`，使用者點下去你會收到 `tap` 事件。
- 內容是「現況」而不是「通知」：用 `ttl` 讓過時的資訊自己消失，不要靠你記得去清。
- 使用者看得到這些畫面：不要放敏感資訊。

**計時（`timer`，正數計時）**

```json
{"symbol":"stopwatch","tint":"#FF9F0A","timer":{"elapsed":0,"running":true}}
```

| 欄位 | 型別 | 說明 |
|---|---|---|
| `timer.elapsed` | number（必填） | 已經過的秒數，0…359999；超出範圍會被夾住 |
| `timer.running` | bool | `true`：Pendant 從 `elapsed` 起每秒自己加一；`false`：停在 `elapsed`，數字變暗。預設 `true` |

- 只在**開始、暫停、繼續、結束**時送，中間不要每秒送。
  - 開始：`{"elapsed":0,"running":true}`
  - 暫停或結束：`{"elapsed":754,"running":false}`
  - 繼續：`{"elapsed":754,"running":true}`
  - 收掉：`DELETE /v1/slots/{left|right}`，或在暫停或結束時加 `ttl`。
- 顯示時用滾動數字（`.numericText()`），格式自動：不到一小時是 `m:ss`，滿一小時是 `h:mm:ss`。
- 有 `timer` 時會取代 `text`（同時送 `text` 會被忽略）。`symbol`／`image`、`tint`、`hover`、`hoverSymbol`、`action`、`ttl` 照常可用。
- 每次 `PUT` 仍然是該半邊的**完整內容**：之後改別的欄位時要把 `timer` 一起帶上，否則計時會被清掉。
- Pendant 重開後內容不會保留。重新連上時，請用你自己記錄的目前秒數再送一次。
- 回傳：成功 `200 {"ok":true}`；`timer` 不是物件、`elapsed` 沒給或不是數字、`running` 不是 bool：`400 invalid_json`；其他錯誤同上（`401`、`403 scope_denied`、`429 rate_limited` 帶 `Retry-After`）。

### 4. 預覽（膨脹時下方那一行）

```
PUT /v1/previews/{id}          建立或取代（不需要額外權限）
DELETE /v1/previews/{id}       刪除
POST /v1/previews/{id}/show    主動彈出（需要 preview）
```

`{id}`：英數、`.`、`-`、`_`，最長 64 字。每個 App 最多 8 個預覽。

```json
{"items":[{"text":"CPU 72%","symbol":"cpu"},{"text":"64°C","symbol":"thermometer.medium","tint":"#FF9F0A"}],
 "align":"center","separator":"·"}
```

| 欄位 | 說明 |
|---|---|
| `items` | 必填，1…3 項。每項：`text`（必填，1…40 字）、`symbol`（SF Symbol）或 `image`（已上傳的圖片名稱）、`tint`（`#RRGGBB`） |
| `align` | `center`（預設）、`leading`、`trailing`、`spread`（項目分散到兩端） |
| `separator` | 項目之間的符號，最多 3 字；預設空格；`spread` 時不顯示 |

回應 `{"ok":true}`；錯誤 `400 invalid_json`、`400 unknown_image`、`400 invalid_name`、`422 invalid_preview`、`422 preview_limit`。

**滑過顯示**：半邊的 `hover` 填預覽 id。左右半可以指同一個或不同預覽。只在主島有效。

**主動彈出**：`POST /v1/previews/{id}/show`，內文可省略：`{"seconds":4,"position":"middle"}`
- `seconds`：1…10，預設 4（超出會被夾住）。
- `position`：只影響副島；`left`（兩半的左邊）、`middle`（兩半之間，預設）、`right`（右邊）。其他值回 `400 invalid_position`。
- 在**主島**：膠囊脹大、下方顯示預覽，像換歌時一樣。
- 在**副島**：預覽各項的文字用 `separator`（沒有或 `spread` 時用空格）串成一行插進副島；圖示不顯示。最大寬度與太長時是否捲動由使用者設定（預設 160 pt、捲動），所以重點放前面。
- 回應：`{"ok":true,"shown":"main|secondary|queued|off","island":"…","side":"…"}`
  - `main` / `secondary`：已顯示。
  - `queued`：膠囊正忙（展開或有提示），空下來才顯示，最多等 30 秒。
  - `off`：你目前不在任何島上，什麼都不會發生；不要重試。
- 同一個 App 兩次彈出至少間隔 3 秒，否則 `429 too_soon` 帶 `Retry-After`。預覽不存在 `404`。沒有 `preview` 權限 `403 scope_denied`。
- 只在真的值得注意時彈出（例如狀態改變），不要定時彈。

### 5. 島嶼狀態

`GET /v1/apps/self/island` → `{"island":"main"}` 或 `{"island":"secondary","side":"left"}`

| island | 意思 |
|---|---|
| `main` | 主島（瀏海上，半邊空間較大，hover 與 action 有效） |
| `secondary` | 副島；`side` 是 `left` / `right`，表示在瀏海哪一側 |
| `waiting` | 有內容，但島嶼已滿，排隊中（看不到） |
| `none` | 兩半都沒內容 |
| `off` | 使用者在設定裡關掉了你 |

狀態改變時會收到 `island` 事件（第 8 節）。可以依此調整內容，例如副島只放精簡數字、主島才加圖示與預覽。

### 6. 分頁（需要 page 權限）

分頁是展開的膠囊裡你自己的一頁。你送一份宣告式 JSON，Pendant 自己畫，**不會執行任何程式碼或網頁**。每個 App 最多 8 頁。

```
PUT /v1/pages/{id}        建立或整頁取代
DELETE /v1/pages/{id}     刪除
POST /v1/pages/{id}/open  請 Pendant 打開這一頁
```

`{id}`：英數、`.`、`-`、`_`，最長 64 字。

頁面格式：

```json
{
  "title": "今日",
  "symbol": "sun.max",
  "width": 5,
  "body": { "type": "vstack", "children": [ … ] }
}
```

- `title`（必填，非空）、`symbol`（分頁圖示，SF Symbol）、`width`（3…10，格數，預設 5）、`body`（必填，一個元素）。

元素（每個元素都有 `type`，其他欄位依種類而定）：

| type | 欄位 |
|---|---|
| `vstack` / `hstack` | `children`（元素陣列）、`spacing`（數字） |
| `text` | `text`、`style`（`title` `headline` `body` `caption`）、`tint` |
| `symbol` | `symbol`、`tint` |
| `progress` | `value`（0…1）、`tint` |
| `button` | `id`（**必填**，事件會帶回）、`label`、`symbol`、`tint` |
| `list` | `items`：`[{"text":"…","detail":"…","symbol":"…"}]` |
| `spacer`、`divider` | 無 |

限制：巢狀最多 6 層、全頁最多 120 個元素、每個堆疊最多 30 個子元素、清單最多 50 列、任何文字最多 200 字、請求內文最多 64 KB。未知的 `type`、`style`、不是 `#RRGGBB` 的 `tint`、沒有 `id` 的 `button` 都會被拒絕。

回應：成功 `{"ok":true}`。錯誤：`400 invalid_json`、`400 invalid_name`、`403 scope_denied`、`413 page_too_large`、`422 invalid_page`（`message` 說明哪裡不合）、`422 page_limit`。

`POST /v1/pages/{id}/open` 回 `{"ok":true,"opened":true|false}`。**只有使用者在 Pendant 打開「允許 App 自行開啟分頁」時 `opened` 才是 `true`**；是 `false` 時什麼都不會發生，你不應該重試，也不應該假設頁面有被看到。頁面不存在回 `404`（要先 PUT）。

也可以用網址打開：`pendant://page/<APP_ID>/<頁面 id>`（同樣受那個設定限制；網址不帶 token，只能打開頁面）。

### 7. 圖片

```
PUT /v1/assets/{name}      Content-Type: image/png 或 image/gif，內文是檔案
DELETE /v1/assets/{name}
```

限制：256 KB、單邊最多 64 px、GIF 最多 120 格、每個 App 最多 32 張。`{name}` 規則同頁面 id。上傳後在小膠囊或預覽的 `image` 欄位用名稱引用。

錯誤：`415 unsupported_type`、`413 image_too_large`、`400 invalid_image`、`422 image_too_big`、`422 image_limit`、`400 invalid_name`。

### 8. 事件（使用者的操作回到你這裡）

事件有三種：
```json
{"id":12,"type":"button","page":"today","button":"refresh","time":"2026-12-06T06:14:17Z"}
{"id":13,"type":"tap","slot":"right","time":"2026-12-06T06:14:18Z"}
{"id":14,"type":"island","island":"secondary","side":"left","time":"2026-12-06T06:14:20Z"}
```
- `button`：使用者按了你頁面上的按鈕（`button` 是你設的 `id`）。
- `tap`：使用者點了 `action:"event"` 的那半邊（`slot` 是 `left` 或 `right`）。
- `island`：你的島嶼狀態變了（值同第 5 節；只在改變時送，啟動時請自己 `GET` 一次）。
- `id` 是遞增的整數，每個 App 保留最近 100 筆。

**輪詢**：`GET /v1/events?after=<上次的 next>` → `{"events":[…],"next":13}`。第一次用 `after=0`，之後用回應的 `next`。

**即時串流（Server-Sent Events）**：
```
GET /v1/events
Accept: text/event-stream
Authorization: Bearer <YOUR_TOKEN>
```
連線保持開啟，每筆事件是：
```
id: 13
event: tap
data: {"id":13,"type":"tap","slot":"right","time":"…"}

```
每 20 秒有一行 `: ping` 保持連線。斷線重連時帶 `Last-Event-ID: <最後收到的 id>`（或 `?after=`）會補送漏掉的事件。每個 App 同時最多 4 條連線，超過時最舊的被關掉。**瀏覽器的 `EventSource` 不能帶 Authorization 標頭，請改用 `fetch` 讀串流。**

### 9. 瀏覽器（網頁）呼叫

網頁來源不同，使用者必須先在 Pendant：設定 › 外部 API › 允許的網站，加入該網頁的來源（例如 `https://dashboard.example`），否則一律 `403`。允許後 Pendant 會正確回應預檢（`OPTIONS`）與 CORS 標頭。網頁**不能**配對（沒有 token 就不能用）：請讓使用者在別處配對後，貼上 token（不要寫進網頁原始碼）。

### 10. 錯誤格式與狀態碼

所有錯誤都是：
```json
{"error":{"code":"unauthorized","message":"The token is not valid."}}
```

| 狀態 | code | 意義與你該怎麼做 |
|---|---|---|
| 400 | `invalid_json` `invalid_name` `invalid_scopes` `unknown_image` `invalid_image` `invalid_position` | 請求有問題，修正後再送，不要重試同一份 |
| 401 | `unauthorized` | token 錯或 App 已被刪除；停止並請使用者重新配對 |
| 403 | `scope_denied` | 沒有這個權限（配對時沒要、使用者沒勾或之後拿掉）；請使用者到 設定 › 外部 API 勾選 |
| 403 | `origin_not_allowed` `host_not_allowed` | 網頁來源不在允許清單，或 Host 不是本機 |
| 403 | `pairing_denied` | 使用者拒絕配對 |
| 404 | `not_found` | 路徑錯、版本不是 `/v1`、頁面或預覽還沒 PUT |
| 405 | `method_not_allowed` | 方法不對 |
| 409 | `pairing_busy` | 有另一個配對視窗在等，稍後再試 |
| 413 | `page_too_large` `image_too_large` | 內容太大 |
| 415 | `unsupported_type` | 圖片不是 PNG／GIF |
| 422 | `invalid_page` `page_limit` `image_too_big` `image_limit` `invalid_preview` `preview_limit` | 超過頁面、圖片或預覽限制，看 `message` |
| 429 | `rate_limited` `too_soon` | 太頻繁（`too_soon`：彈出間隔不到 3 秒），依 `Retry-After` 秒數等待 |

連不上（connection refused）＝ Pendant 沒在執行或 API 沒開：安靜地重試（指數退避，上限幾十秒），不要彈錯誤轟炸使用者。

### 11. 你寫的 App 應該遵守

1. 啟動時 `GET /v1` 偵測；沒有 token 就引導使用者配對（說明會跳出確認視窗），有 token 才開始更新；配對後設定一次 App 圖示。用 `GET /v1/apps/self` 確認實際有哪些權限、`GET /v1/apps/self/island` 確認位置。
2. token 只放環境變數或使用者自己的設定檔，不寫進程式碼、日誌、錯誤訊息、版本控制。
3. 更新要節流（合併短時間內的變化，約 1 秒一次就夠），並用 `ttl` 讓過時內容自己消失。
4. 結束時清掉自己的內容（`DELETE /v1/slots/…`）；不再使用時可 `DELETE /v1/apps/self`。
5. 處理 `401`（停止）、`429`（依 `Retry-After`）、連不上（退避重試）、`opened:false` 與 `shown:"off"`（不假設已顯示）。
6. 不要送使用者不想在螢幕上被看到的資訊；顏色與文字長度遵守上面的限制。

### 12. 最小可用範例（Python，只用標準函式庫）

```python
import json, os, urllib.request

BASE = "http://127.0.0.1:47017/v1"
TOKEN = os.environ["PENDANT_TOKEN"]  # 使用者在 設定 › 外部 API › 顯示 Token 複製，不要寫進程式碼

def call(method, path, body=None):
    req = urllib.request.Request(
        BASE + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Bearer {TOKEN}"},
    )
    with urllib.request.urlopen(req) as r:
        return json.load(r)

call("PUT", "/previews/now", {"items": [{"text": "已完成 42 項"}, {"text": "剩 3 項"}], "separator": "·"})
call("PUT", "/slots/right", {"text": "42", "symbol": "bolt.fill", "tint": "#FFD60A", "ttl": 30,
                             "action": "event", "hover": "now", "hoverSymbol": "checkmark"})
print(call("GET", "/apps/self/island"))
# 需要 preview 權限：
# print(call("POST", "/previews/now/show", {"seconds": 4, "position": "middle"}))
```

### 13. 你的任務

（在這裡接著寫你要做的 App，例如：「做一個每分鐘讀取 CPU 使用率，顯示在右半、超過 80% 變紅的 Python 腳本」。完成後請說明使用者需要在 Pendant 設定裡做哪些事。）
