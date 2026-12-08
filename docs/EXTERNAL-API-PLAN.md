# 對外接口（External API）計劃書

狀態：已定案，尚未動工。

## 1. 目標

讓其他 App 可以直接控制 Pendant 的兩類顯示位置：

- **左／右半邊**：小膠囊的左半邊與右半邊（音樂的專輯圖與音波那兩塊），改為可由外部 App 填入內容。實體瀏海與虛擬瀏海都支援。
- **單獨的分頁**：外部 App 擁有一個自己的頁面，可以在大膠囊內、或單獨膠囊（獨立膠囊）中開啟。

不做：讓外部 App 執行任意程式碼、讀取 Pendant 內部資料（歌詞、剪貼、備忘錄等）。接口只往內「顯示」、往外「回報點擊」。

## 2. 接口形式（建議）

主要介面：**本機 HTTP + JSON**，只綁在 `127.0.0.1`。輔助：`pendant://` URL scheme。

| 方式 | 用途 | 優點 | 缺點 |
|---|---|---|---|
| 本機 HTTP（JSON，事件用 SSE） | 主要，所有功能 | 任何語言都能用（curl、Python、Node、Raycast、捷徑） | 要處理埠號與驗證 |
| `pendant://` URL scheme | 簡單的一次性指令 | 一行 `open` 就能用、捷徑可用 | 沒有回傳值、不適合頻繁更新 |
| 命令列工具 `pendant`（選配） | 腳本方便 | 包裝 HTTP，少打字 | 要另外隨 App 提供 |
| Unix domain socket | 備選 | 靠檔案權限控管，沒有埠號 | 瀏覽器、捷徑不能用 |
| XPC／AppleScript／分散式通知 | 不採用 | — | XPC 需要同一個簽署身分（我們是 ad-hoc）；分散式通知任何程式都能發送，無法驗證 |

為什麼選 HTTP：Pendant 沒有 Apple Developer 帳號，XPC 無法互相驗證身分；HTTP 搭配權杖，是不依賴簽署的做法。

### 連線與驗證

- 位址：`http://127.0.0.1:<埠>/v1/...`，預設埠 `47017`（可在設定改）。只接受回送位址的連線。
- 預設關閉。設定 › 整合 › 「允許其他 App 連線」打開後才監聽。
- **配對**：外部 App 先 `POST /v1/apps` 申請；Pendant 彈出系統層確認「某某 App 想使用左側顯示」，使用者按允許才發權杖。
- **權杖**：隨機產生、存在鑰匙圈，只在配對成功時回傳一次；之後所有請求帶 `Authorization: Bearer <權杖>`。不寫入日誌、設定檔或 repo；文件與範例一律用 `<YOUR_TOKEN>` 佔位。
- 每個 App 有獨立權杖與權限範圍（`slot.left`、`slot.right`、`page`），使用者可在設定隨時撤銷或停用。
- **網頁服務（例如 Home Assistant 的儀表板）**：預設拒絕帶 `Origin` 標頭的請求。使用者在設定 › 整合 › 「允許的網站」加入來源（例如 `https://ha.example.com`）後，才對該來源回應 CORS：
  - 只回該來源本身，不用 `*`；
  - 處理預檢請求（`OPTIONS`），並回 `Access-Control-Allow-Private-Network: true`（Chrome 從公開網站連回本機需要）；
  - 允許的標頭只有 `Authorization`、`Content-Type`；
  - 網頁仍然要帶權杖，來源允許只是讓瀏覽器放行，不取代配對。
  - 一律檢查 `Host`（只接受 `127.0.0.1`、`localhost`）防 DNS rebinding。
- **伺服器端呼叫（例如 Home Assistant 在另一台機器上推送）**：不在第一版範圍，見第 8 節「未來擴充」。
- 限流：每個 App 每秒最多 10 次更新；內容大小上限。

## 3. 資料模型

### 3.1 位置（slot）與活動

`left`、`right`：小膠囊的左半邊與右半邊。

每個外部 App 在 Pendant 內是一個**活動**（和音樂、計時器、置物架同一種），沿用「主島／副島」的規則：

- 活動排在最前面的是主島，它的 `left`／`right` 內容就顯示在小膠囊的左右半邊；其他活動變成副島，用同一份內容縮小顯示。
- 順序由使用者在設定 › **小工具** 分頁排（外部 App 和內建小工具在同一份清單）。
- 設定 › **外部 API** 分頁只管理已接入的 App：看名稱與權限、調整它的設定、刪除。不在這裡排順序。
- 內容可以設存活時間（`ttl`），逾時自動撤下，避免 App 當掉後留下過期資訊。

### 3.2 內容（slot 的 body）

```json
{
  "text": "42%",
  "symbol": "cup.and.saucer.fill",
  "image": "mascot-working",
  "tint": "#FF9F0A",
  "progress": 0.42,
  "badge": "3",
  "ttl": 30,
  "action": "open-page"
}
```

| 欄位 | 型別 | 說明 |
|---|---|---|
| `text` | 字串，≤ 12 字 | 顯示文字 |
| `symbol` | 字串 | SF Symbol 名稱 |
| `image` | 素材名稱 | 用 `PUT /v1/assets/{name}` 上傳過的圖片（PNG 或 GIF，GIF 會依原本節奏循環播放）；有 `image` 時優先於 `symbol`。像素畫用最近鄰縮放 |
| `tint` | `#RRGGBB` | 圖示與圓環顏色 |
| `progress` | 0…1，可省略 | 圓環進度；省略則不畫 |
| `badge` | 字串，≤ 3 字 | 角標 |
| `ttl` | 秒，可省略 | 逾時自動清除，省略表示常駐 |
| `action` | `open-page`／`none`／`event` | 點擊行為：開啟自己的分頁、無、或回報事件 |

### 3.3 分頁（page）

宣告式 JSON 介面，由 Pendant 繪製（不執行外部程式碼、不內嵌網頁），風格與 Pendant 一致。

```json
{
  "title": "專案進度",
  "symbol": "chart.bar.fill",
  "width": 6,
  "body": {
    "type": "vstack",
    "children": [
      { "type": "text", "text": "本週完成", "style": "caption" },
      { "type": "text", "text": "12 / 20", "style": "title" },
      { "type": "progress", "value": 0.6 },
      { "type": "button", "id": "refresh", "label": "重新整理" }
    ]
  }
}
```

元件：`vstack`、`hstack`、`text`、`symbol`、`progress`、`button`、`list`、`spacer`、`divider`。第一版不做輸入欄與圖片。

## 4. 端點

| 方法與路徑 | 說明 |
|---|---|
| `GET /v1` | 版本、能力、目前是否啟用（不需權杖） |
| `POST /v1/apps` | 申請配對，body：`{"name":"…","scopes":["slot.left","page"]}`；使用者允許後回傳 `{"id","token"}` |
| `DELETE /v1/apps/self` | App 自行解除配對 |
| `PUT /v1/assets/{name}` | 上傳圖片素材（PNG 或 GIF，尺寸與大小有上限，例如 64×64、256 KB）；上傳一次，之後在內容裡用名稱引用，換狀態只送幾個字。解除配對時一併清除 |
| `PUT /v1/slots/left`、`/right` | 設定內容（整份取代） |
| `DELETE /v1/slots/left`、`/right` | 撤下自己的內容 |
| `PUT /v1/pages/{id}` | 建立或更新分頁 |
| `DELETE /v1/pages/{id}` | 刪除分頁 |
| `POST /v1/pages/{id}/open` | 要求開啟分頁（需使用者在設定允許「App 可自行開啟分頁」，否則只亮角標） |
| `GET /v1/events` | SSE 事件流，Pendant 往 App 回報點擊與按鈕 |

事件範例：`event: tap` ／ `data: {"slot":"left"}`、`event: button` ／ `data: {"page":"demo","id":"refresh"}`。

錯誤統一格式：`{"error":{"code":"forbidden","message":"…"}}`，狀態碼 400／401／403／404／429。

### URL scheme（輔助）

```
pendant://slot/left?text=42%25&symbol=bolt.fill&tint=FF9F0A&ttl=30&token=…
```

權杖放在網址會留在歷史與日誌，因此 URL scheme 只允許「已配對 App 的短期一次性碼」，不放長期權杖。細節在階段 5 再定。

## 5. 實作分階段

每階段驗收後才進下一階段。

| 階段 | 內容 | 驗收 |
|---|---|---|
| E0 | 本文件定案；確認第 7 節的問題 | 使用者同意 |
| E1 | 內部模型：`ExternalContentStore`（位置與分頁的狀態、素材、TTL），外部 App 註冊為活動並進入主島／副島規則；左右半邊能畫文字／圖示／圓環／圖片（含動畫 GIF）；小工具分頁的順序清單包含外部 App | 用內部測試指令填入內容，兩側顯示正確，TTL 到期撤下 |
| E2 | 本機 HTTP 伺服器（`NWListener` 綁回送位址）、路由、JSON 驗證、限流 | 單元測試覆蓋路由與錯誤碼；`curl` 可更新左右半邊 |
| E3 | 配對與權杖：確認彈窗、鑰匙圈儲存、撤銷；設定 › 外部 API 分頁（總開關、埠號、已配對 App 列表與刪除、允許的網站與 CORS） | 未授權一律 401／403；撤銷後立即失效；權杖不出現在日誌；從允許的網站能呼叫、其他網站被擋 |
| E4 | 分頁：宣告式介面渲染、在大膠囊與獨立膠囊開啟、點擊與按鈕 | 範例分頁在兩種膠囊都能開，按鈕事件送達 |
| E5 | SSE 事件、URL scheme、選配命令列工具 | 範例 App 收得到點擊事件 |
| E6 | 開發者文件（`docs/EXTERNAL-API.md`）、範例（curl、Python、捷徑）、本地化、CHANGELOG | 依文件從零接上範例成功 |
| E7 | **擱置**（等 Windows 版的小膠囊與分頁就緒再做）：Windows 版同一份協定（同樣的 JSON 與端點）；規格就是 `docs/EXTERNAL-API.md` | 同一支範例腳本兩個平台都能用 |

## 6. 風險

- 外部 App 顯示的內容是使用者看得到的畫面：文字長度、顏色、符號都要限制與截斷，避免遮住系統提示（HUD、提示卡片優先於外部內容）。
- 埠號被占用：自動換埠並顯示在設定頁。
- 睡眠喚醒與裝置切換後需重新監聽。
- 向後相容：路徑帶 `/v1`，之後新增欄位不破壞舊 App；移除欄位才升 `/v2`。
- 瀏覽器相容：Chrome／Edge 允許公開網站連 `http://127.0.0.1`（需 Private Network Access 標頭）；Safari 對 https 頁面連 http 本機可能擋下（混合內容），實際行為要在 E2 驗證，必要時提供 `https` 自簽憑證選項。
- 公開 repo：文件、範例、測試中都不得出現真實權杖，一律佔位符。

## 7. 需要你決定的事

已決定：

1. 左右半邊 = 小膠囊的左右半邊，實體與虛擬瀏海都支援。
2. 多個 App 同時存在：沿用主島／副島規則，順序在設定 › 小工具排；設定 › 外部 API 只管理與刪除。
3. 分頁介面用宣告式 JSON；內嵌網頁留待之後視需求加入。
4. 圖片支援 PNG 與動畫 GIF，經素材端點上傳。
5. 第一版只做本機接口加網頁「允許的網站」清單，不做區域網路連線與 HA 連接器（見第 8 節）。

## 8. 未來擴充（不在第一版）

- **區域網路連線**：設定提供「允許區域網路連線」開關，預設關閉；打開後改綁區域網路位址，只接受使用者列出的來源 IP，一律要權杖。外網使用需搭配 Tailscale 等虛擬私網。
- **HA 連接器**：由 Pendant 主動連到 Home Assistant（WebSocket 或 REST，長期存取權杖存鑰匙圈），訂閱指定實體後顯示在左右半邊或分頁。不需要開埠號，在外網也能用，只要 HA 本身可從外面連上。
- **提示卡片**：讓外部 App 送出像藍牙那樣的彈出卡片。

## 9. 快速預覽與島嶼狀態（E8，2026-12-07 定案）

外部 App 能像音樂一樣：游標移到小膠囊上時往下膨脹並顯示一列預覽（音樂是歌名、歌手）；也能主動彈出預覽；hover 時半邊可以變成按鈕；並能查詢自己現在在島上的位置。Mockup：`docs/mockups/external-preview.html`。

### 9.1 預覽

`PUT /v1/previews/{id}`（每個 App 最多 8 份；`DELETE` 刪除）：

```json
{
  "items": [
    { "symbol": "cpu", "text": "CPU 72%" },
    { "symbol": "thermometer", "text": "溫度 64°C", "tint": "#FF9F0A" }
  ],
  "align": "center",
  "separator": "·"
}
```

| 欄位 | 說明 |
|---|---|
| `items` | 必填，1–3 項排成一列；`text` 必填（最多 40 字），`symbol`、`image`（已上傳的圖片，優先）、`tint`（符號顏色）可選 |
| `align` | `center`（預設）、`leading`、`trailing`、`spread`（分散兩端，像音樂） |
| `separator` | 項目間的分隔符號，最多 3 字，預設一個空格；`spread` 不顯示 |

### 9.2 hover

slot 內容多三個欄位：

| 欄位 | 說明 |
|---|---|
| `hover` | 游標在這半邊時，主島膨脹並顯示這份預覽；左右可同一份或不同份；不填則只膨脹不顯示預覽 |
| `hoverSymbol` | 游標在這半邊時，內容淡出換成這個 SF Symbol（像音樂的暫停／播放） |
| `hoverTint` | `hoverSymbol` 的顏色，預設白色 |

點擊仍由 `action` 決定（例如 `event` 送 `tap`）。hover 預覽與 `hoverSymbol` 只在主島生效；副島 hover 維持現在的放大。hover 不需要權限。

### 9.3 主動彈出

`POST /v1/previews/{id}/show`，需要「快速預覽」權限（scope `preview`）：

```json
{ "seconds": 4, "position": "middle" }
```

- `seconds`：1–10，預設 4。
- `position`：只在副島時使用，預覽文字插進副島的 `left`（兩個狀態左邊）、`middle`（兩個狀態中間，預設）、`right`；項目用 `separator`（`spread` 或未填時用空格）接成一行。主島時忽略、不報錯。
- 回應：`{"ok":true,"shown":"main|secondary|queued|off","island":"…","side":"left|right"}`。`queued`：使用者正在操作膠囊或系統提示顯示中，稍後顯示；`off`：使用者關掉這個 App 的快速預覽或它不在島上。
- 限頻：同一個 App 兩次彈出至少間隔數秒。

副島文字的最長寬度與「過長時自動捲動」由使用者在 設定 › 小工具 › 小膠囊 為每個外部 App 設定。

### 9.4 島嶼狀態

`GET /v1/apps/self/island` → `{"island":"secondary","side":"left"}`

| `island` | 意思 | `side` |
|---|---|---|
| `main` | 主島 | — |
| `secondary` | 副島（最多兩個，在瀏海左右） | `left` / `right` |
| `waiting` | 有內容但輪不到（三個島已滿、超過寬度上限、該側關閉或放不下、僅主島但主島被占） | — |
| `none` | 左右半都沒內容（還沒送、清掉、ttl 到期） | — |
| `off` | 使用者在 設定 › 小工具 關掉了這個 App | — |

狀態改變時推事件：`{"id":22,"type":"island","island":"secondary","side":"right","time":"…"}`。

### 9.5 權限與設定

- 配對視窗改寬版，只列出 App 要求的權限，各一個 checkbox（預設全勾）：小膠囊、分頁、快速預覽；按鈕為「全部允許」、「拒絕」、「允許」；全部取消時「允許」不能按。文字沿用原本的。
- 設定 › 外部 API：每個 App 下列出全部權限的 checkbox，可直接修改，不用重新配對。
- 設定 › 小工具 › 小膠囊：外部 App 多「預覽最長寬度」與「過長時自動捲動」。

### 9.6 實作順序

1. 配對視窗權限勾選；外部 API 分頁可改權限。
2. 島嶼狀態查詢與 `island` 事件。
3. 預覽資料與主島 hover 膨脹。
4. `hoverSymbol` 按鈕。
5. 主動彈出（主島膨脹、副島插入、最長寬度、自動捲動）。
6. 文件與接入提示（`docs/EXTERNAL-API.md`、`docs/pendant外部API接入方法.md`），並在開頭補「Pendant 是什麼」。
