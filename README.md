# Gemini 貓娘額度桌寵｜Antigravity & Codex 雙生版

> **V1.0 首版預覽（Pre-release）**：本分支為基於 [`T7moris/GPT-Niang`](https://github.com/T7moris/GPT-Niang)（Windows `v1.3.5`）的**非官方 Windows 社群衍生版**，目前僅驗證 Windows 雙宿主擴充，主推可攜免安裝啟動；完整 Fork 保留的上游其他平台檔案不代表本版新增功能支援 macOS 或 Linux。

讓藍紫髮異色瞳的 Gemini 貓娘與白髮龍娘，一起在桌面陪你看 Antigravity 與 Codex 的剩餘額度。

**Windows 桌寵 · Antigravity ⇄ Codex 雙角色／雙開 · 多模型池額度循環 · 回覆完成提醒**

[**前往預覽發行頁**](https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget/releases/tag/v1.0.0-ani-catgirl) · [能做什麼](#能做什麼) · [啟動與環境](#啟動與環境) · [操作一覽](#操作一覽) · [資料與隱私](#資料與隱私) · [測試與限制](#測試與限制) · [授權與致謝](#授權與致謝)

<p align="left">
  <img src="gpt-niang-usage/assets/gemini-cat-niang-bust.png" alt="Gemini 貓娘半身形象" width="210">
  <img src="gpt-niang-usage/assets/gpt-dragon-niang-bust.png" alt="Codex 龍娘半身形象" width="210">
</p>

## 儲存庫結構

Windows 雙生桌寵程式位於 [`gpt-niang-usage/`](gpt-niang-usage/)。下文的 `runtime/`、`assets/`、`tests/`、`state/` 與安裝腳本路徑，除另有註明，均相對於該子目錄。

## 本版重點（V1.0 首版預覽）

- **雙角色切換與雙開同伴**：保留原版「龍娘 (Codex)」，新增「貓娘 (Gemini)」（對應 Antigravity）。按 `Alt+Q` 或點左上角 `✦` 可切換角色；按 `Alt+W` 可開啟雙生同伴副視窗，兩個角色同時停駐桌面並各自保存狀態。
- **依前景宿主自動跟隨變身**：支援依目前前景視窗自動切換龍娘／貓娘，只認經過程序身分與執行檔路徑確認的 Codex 與 Antigravity 主視窗，不會被同名瀏覽器分頁誤觸。
- **Antigravity 本機即時額度與點擊循環**：讀取目前本機 Antigravity 語言伺服器回傳的實際模型群組與方案資訊；展開後連點貓娘本體可依序循環多組額度與語錄，右鍵選單支援自訂模型池排序。
- **對話完成提醒與鏡像隔離**：解析本機對話紀錄以提醒回覆完成；鏡像版使用獨立狀態目錄與更新代理路徑，不會複製原版 `LocalCache` 快照，也不會啟用原版自動覆寫更新。

## 能做什麼

- **點角色看額度**：收起時點貓娘會展開氣泡並回到第 1 順位；展開後連點貓娘本體，會保留按壓彈跳動畫與音效，優先從快取依選定排序循環「第 1 組額度 → 第 2 組額度 → 第 3 組額度 → 一句隨機語錄 → 第 1 組……」（不自動收起）。
- **多群組與真實數值顯示**：按服務實際回傳的模型群組與週期顯示（區分 `5 小時`、`每週`、`每日`，未知週期保留原標籤不偽裝成每週）；認得真實 `0%` 剩餘額度，缺少或異常數值則顯示無法取得。
- **點氣泡與手動刷新**：點擊氣泡本體或尾巴會依「額度 → 隨機語錄 → 收起」切換；點擊右上角 `↻` 或右鍵「更新額度 / 切換模型視角」可強制重新抓一次最新額度。懸停氣泡可預覽其餘模型池、已過期舊值提示與標明為「（非額度）」的近期對話統計。
- **桌面自由拖曳與外觀自訂**：支援靠左右邊緣自動轉向、人物與氣泡獨立縮放、桌面置頂、角色圖庫、配色效果與點擊音效音量調整（沿用原版 `v1.3.5` Windows UI 能力）。

這是獨立的非官方桌面小工具。它讀取目前本機登入的 Codex 與 Antigravity 狀態，**不會替你發起對話、呼叫模型或增加／繞過使用額度**，也不是 Google 或 OpenAI 的官方產品。

## 操作一覽

| 操作 | 行為 |
|---|---|
| 點擊貓娘本體（收起時） | 展開氣泡並回到排序第 1 順位 |
| 點擊貓娘本體（展開時） | 依排序循環：第 1 組 → 第 2 組 → 第 3 組 → 隨機語錄 → 第 1 組… |
| 點擊龍娘本體（展開時） | 依原版設定看額度、切換語錄或重新計時 |
| 點擊氣泡本體或尾巴 | 額度 → 隨機語錄 → 收起 |
| 拖曳角色 | 移動位置（貼近螢幕左右邊緣自動切換朝向） |
| `Alt+Q` 或點擊 `✦` | 即時切換「龍娘 (Codex)」與「貓娘 (Gemini)」 |
| `Alt+W` | 開啟／關閉雙開同伴視窗 |
| 點擊 `↻` | 強制更新額度並切換檢視模型群組 |
| 右鍵角色 | 開啟設定選單（含 `✦ 貓娘額度排序`：可選「Gemini 4 (Argon) 優先」或「Gemini 標準優先」） |

## 啟動與環境

### 環境需求

- **作業系統**：Windows（需支援 WPF 與 Windows PowerShell 5.1 STA）
- **Node.js**：20 以上版本（本輪實測環境為 `v24.22.1`）
- **本機軟體**：已安裝並登入的 Antigravity IDE 與／或 Codex 桌面端
- **不需額外門檻**：不需要自架後端伺服器，一般使用者也不需準備 SSH Key 或 GitHub PAT。

### 推薦方式：可攜式啟動（首版主推）

1. 從 [預覽發行頁](https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget/releases/tag/v1.0.0-ani-catgirl) 取得對應檔案並完整解壓到長期保留的位置（或同步完整儲存庫）。
2. 進入 `gpt-niang-usage` 目錄，雙擊 **`打開雙生桌寵(鏡像版).cmd`**。若從儲存庫根目錄開啟終端機，請執行：
   ```powershell
   Set-Location -LiteralPath ".\gpt-niang-usage"
   powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\runtime\start-mirror.ps1"
   ```
   *(日常啟動不建議預設加上 `-Restart`；僅在需要重新啟動既有實例時再加 `-Restart`。啟動器會嘗試沿用有效設定或偵測可用 `node.exe`，但若電腦未設定 `PATH`，無法保證一定能自動找到任意自訂位置的 Node.js。)*
3. 打開 Antigravity 或 Codex 視窗，即可在桌面看到對應角色與額度。

> **與原版註冊式安裝的區別**：目錄內仍保留上游的 `Install.ps1`（`安装GPT娘.cmd`）與 `Uninstall.ps1`（`停用GPT娘.cmd`），但為避免覆寫已存在的原版 `GPT-Niang` 排程或捷徑，安裝器偵測到既有安裝時會安全拒絕覆寫（**安全拒絕不等於可與原版排程無條件並存**）。若你本機已有原版，請直接使用上方可攜啟動入口。

## 資料與隱私

- **無自架伺服器與本機查詢邊界**：雖不需使用者架設額外後端，但仍依賴本機已安裝登入的 Codex 與 Antigravity 服務及其對應的服務端連線。Antigravity 額度整合依賴目前版本的內部本機介面（非 Google 承諾穩定的公開 API），日後客戶端更新可能需要配合調整。
- **不保存權杖與完整帳號回應**：`agy-quota.mjs` 僅將執行中語言伺服器命令列上的既有 CSRF Token 用於本機 HTTP 請求 Header，快取檔僅保存選定欄位，不會儲存該 CSRF Token 或完整帳號回應。
- **獨立狀態與更新防護**：可攜啟動會動態產生本機設定，將資料存在本目錄 `state/`（雙開副視窗獨立使用 `state/companion-state/`），更新代理路徑獨立設為 `%LOCALAPPDATA%\GPTNiangMirror\update-agent`。未綁定更新代理的源碼／鏡像目錄與雙開副視窗會停用原版自動更新。
- **排除清單**：`.gitignore` 已排除 `state/`、`logs/`、`update-agent/`、`installation.json`、`.mcp.json`、`preview.png`、`*.tmp`／`*.bak`、測試角色夾具、`.env*` 與常見金鑰／憑證檔。

<details>
<summary>展開查看技術實作要點（供進階使用者與審查參考）</summary>

- **Antigravity 額度與方案查詢**：群組額度主讀 `RetrieveUserQuotaSummary`，`GetUserStatus` 用於讀取方案資訊（未實作以 `GetUserStatus` 作為群組額度的備援機制）；僅接受合法有限數字或純數字字串，拒絕 `null`、空字串、布林值等不合法數值；`5 小時` 對應 `300m`、`每週` 對應 `10080m`、`每日` 對應 `1440m`，未知週期維持 `minutes: null` 與原標籤。
- **排序與雙來源隔離**：右鍵選單 `✦ 貓娘額度排序` 設定存於 `agyQuotaOrder`（預設 `argon-first`：`Gemini 4 Argon` → `Gemini Models` → `Claude & GPT`；另一選項 `gemini-first`：`Gemini Models` → `Gemini 4 Argon` → `Claude & GPT`）。切換 Codex／Antigravity 來源時會清理另一來源狀態，避免百分比混用。
- **完成提醒與程序安全**：以結構化 JSON 解析本機 Antigravity `transcript.jsonl`，檢查頂層型別為 `PLANNER_RESPONSE`、狀態為 `DONE` 且沒有非空 `tool_calls` 的紀錄，搭配啟動基準、per-step 去重與單次輪詢多回合累計（使用檔案修改時間／長度快取，異動時重新讀取解析該檔）；宿主偵測排除僅憑視窗標題符合的程式；停止程序須核對啟動時間與 `-File` 路徑並在強制停止前再次核對啟動身分。

</details>

## 常見問題

- **為什麼某些模型池或額度顯示「無法取得」或「—」？**
  請確認 Antigravity IDE 已啟動並登入。本工具不會把缺值或讀取錯誤假裝成 `0%` 或舊對話輪數；只有真的用完剩 `0%` 時才會顯示 `0%`。
- **懸停氣泡裡的「近期對話統計」是我的額度嗎？**
  不是。該行已標示「（非額度）」，僅供查看本機近期對話輪數參考；若其他模型池已過重置時間，也會在提示中標示舊值待重置。
- **為什麼不能在沒有網路或完全沒開 IDE 的情況下查 Antigravity 額度？**
  額度必須由執行中的本機語言伺服器向服務端查詢後回傳；未啟動時僅能顯示先前已整理好的快取或提示無法連線。

## 測試與限制

本版於 Windows（PowerShell 5.1 STA、Node.js `v24.22.1`）及隔離目錄完成自動化測試與人工資料探針驗證。**請注意以下測試不等於所有 Windows 版本、長時間掛機效能、完整真實對話通知或所有點擊手感的端到端證明；發布乾淨發行包前仍須執行一次實機啟動與短暫目視確認。**

<details>
<summary>展開查看 2026-11-14 實測與候選掃描明細（各測試單位分列不加總）</summary>

| 測試項目 | 實測結果 |
|---|---|
| `node --test tests/*.test.mjs` | 141 total / 140 pass / 0 fail / 1 skip（skip 為 macOS 專用案例） |
| `tests/ani-bridge.test.ps1` | Cases 1–8 通過 |
| `tests/host-identity.test.ps1` | 本次 36 checks 通過（`real-host checked=True`；數量受當時實機宿主條件影響） |
| `tests/completion-notifications.test.ps1` | 50 checks 通過 |
| `tests/update.test.ps1` | 48 isolated assertions 通過 |
| `tests/installation.test.ps1` | 42 isolated assertions 通過 |
| `tests/character-startup.test.ps1` | 18 情境通過 |
| `tests/quota-selection.test.ps1` | 8 情境及 1,000 次循環不變性通過 |
| `characters`、`entrypoint`、`settings-menu`、`widget` 套件 | 均 Exit Code 0（部分腳本未輸出斷言總數） |
| `widget.ps1 -CheckOnly`（隔離 AppDir） | Exit Code 0 |

- **獨立人工資料探針**：確認非法 JSON／巢狀欄位不誤報、單次輪詢間同對話兩筆完成計為 2、不合法額度不假裝 `0%`、`daily` 不被誤標為每週、僅改視窗標題不構成宿主、缺少時間戳與期間 PID 更換不會被模擬強制終止。
- **公開候選檔掃描**：針對 154 個公開候選檔案執行只讀掃描時，未命中硬編碼私人路徑或已知格式之 Key／私鑰／JWT（Email 形式命中為既有測試語境）；該結果仍不取代建庫時的實際 Git 暫存區與發行包檢查。

</details>

## 授權與致謝

- **維護者**：歐洲的羊｜European_sheep（GitHub：`Europeansheep` · Fork：[`https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget`](https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget) · 分支：[`https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget/tree/feat/antigravity-catgirl-v1`](https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget/tree/feat/antigravity-catgirl-v1)）。目前為獨立維護的首版預覽，尚無外部貢獻者清單。
- **致謝**：感謝 [`T7moris/GPT-Niang`](https://github.com/T7moris/GPT-Niang) 建立的原版架構與龍娘設計；感謝 [`MeteorNOX/DeepSeek-Balance-Whale-Widget`](https://github.com/MeteorNOX/DeepSeek-Balance-Whale-Widget) 提供部分上游內建語錄來源；感謝原角色／原圖作者 **ZipZipPipe**（UID `4168597`，作品 [《「億萬」身家的她們》](https://www.bilibili.com/video/BV1bARXBYEZz/)）公開分享與歡迎再創作之說明；感謝 [`lmy414/ai-chan-sheets`](https://github.com/lmy414/ai-chan-sheets) 提供的角色設計參考整理。

### 程式碼與素材分開授權

| 內容 | 授權與使用邊界 |
|---|---|
| 程式碼與一般文件 | 沿用上游 [MIT License](gpt-niang-usage/LICENSE)（保留 `Copyright (c) 2026 T7moris` 與 `Copyright (c) 2026 GPT-Niang contributors`）；圖片限制不影響程式碼本身的 MIT 許可範圍 |
| 龍娘與 V9 貓娘圖像、派生圖示與副本 | 排除於 MIT 之外；原版龍娘條款見 [CHARACTER-NOTICE.txt](gpt-niang-usage/assets/CHARACTER-NOTICE.txt)，V9 貓娘來源與使用範圍另見 [V9-NOTICE.txt](gpt-niang-usage/assets/V9-NOTICE.txt)。本版 V9 SHA-256 為 `D498653CABA56C9B735B851940DD748593E819DA7A9851C0A0BA8A4F91AEDD4F`，供核對下載內容 |
| 內建語錄中的 7 句上游文本 | 維持 [quotes-LICENSE.txt](gpt-niang-usage/assets/quotes-LICENSE.txt) 原授權不變 |

本專案的 V9 貓娘圖像係參考角色設計後，依多輪具體調整需求以生成式 AI 生成與編修而成的 Q 版桌寵圖（並非直接搬運原圖，亦非無參考原創）；作者 ZipZipPipe 原文另有針對鯨魚娘／DeepSeek 的 `CC BY-NC-SA 4.0` 說明，不應自動套用或擴張解釋為 Gemini 的授權條款。Gemini、Codex、Antigravity 等名稱與商標及第三方角色權利歸各自權利人所有，本專案無 Google、OpenAI 或原作者之官方合作與背書。
