# Gemini 貓娘額度桌寵｜Antigravity & Codex 雙生版

> **社群衍生版 v1.1.0（Windows）**：本專案為基於 [`T7moris/GPT-Niang`](https://github.com/T7moris/GPT-Niang)（已整合上游 `v1.3.6` 穩定性修補）的**非官方 Windows 社群衍生版**，聚焦 Windows 雙宿主（Antigravity ⇄ Codex）擴充與可攜免安裝啟動。本衍生版的 CI 與發行包以 Windows 為範圍，儲存庫保留上游 macOS 原始碼供參考。

讓藍紫髮異色瞳的 Gemini 貓娘與白髮龍娘，一起在桌面陪你看 Antigravity 與 Codex 的剩餘額度。

**Windows 桌寵 · Antigravity ⇄ Codex 雙角色／雙開 · 多模型池額度循環 · 回覆完成提醒**

[**前往發行頁**](https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget/releases) · [能做什麼](#能做什麼) · [啟動與環境](#啟動與環境) · [操作一覽](#操作一覽) · [資料與隱私](#資料與隱私) · [測試與限制](#測試與限制) · [授權與致謝](#授權與致謝)

<p align="left">
  <img src="gpt-niang-usage/assets/gemini-cat-niang-bust.png" alt="Gemini 貓娘半身形象" width="210">
  <img src="gpt-niang-usage/assets/gpt-dragon-niang-bust.png" alt="Codex 龍娘半身形象" width="210">
</p>

## 儲存庫結構

Windows 雙生桌寵程式位於 [`gpt-niang-usage/`](gpt-niang-usage/)。下文的 `runtime/`、`assets/`、`tests/`、`state/` 與安裝腳本路徑，除另有註明，均相對於該子目錄。

## 本版重點

- **雙角色切換與雙開同伴**：保留原版「龍娘 (Codex)」，新增「貓娘 (Gemini)」（對應 Antigravity）。按 `Alt+Q` 或點左上角 `✦` 可切換角色；按 `Alt+W` 可開啟雙生同伴副視窗，兩個角色同時停駐桌面、高 DPI 自動避讓並各自保存狀態；雙開期間自動鎖定主角色避免被前景切換互相覆蓋，關閉主視窗時一併優雅清理副視窗。
- **依前景宿主自動跟隨變身**：支援依目前前景視窗自動切換龍娘／貓娘，只認經過程序身分、同 Session 與執行檔路徑白名單確認的 Codex 與 Antigravity（含 `2.35+` 無 `WS_EX_APPWINDOW` 主視窗）頂層視窗，不會被同名瀏覽器分頁或偽造程序誤觸。
- **Antigravity 本機即時額度與點擊循環**：優先透過 Antigravity 官方 CLI `/quota`（失敗時自動退回語言伺服器本機介面）讀取實際模型群組與方案資訊；展開後連點貓娘本體依固定順位循環「`Gemini Models` → `Claude & GPT` → 一句隨機語錄 → `Gemini Models`……」。
- **後台穩定性與無閃窗改進**：Codex 額度查詢改採常駐 `codex app-server` 連線重用並具備傳輸斷線自動重試與原子寫檔重試，消除背景定時查詢造成的隱藏主控台閃爍；一併整合上游 `v1.3.6` 穩定性修補（含工作區發現超時直讀備援、桌面冷啟動定位、自訂音效備份保護與本機版本復原）。
- **對話完成提醒與鏡像隔離**：增量解析本機 Antigravity `transcript.jsonl` 與 Codex 完成事件，保留雙引擎通知順序。可攜版使用解壓資料夾內的獨立狀態目錄。

## 能做什麼

- **點角色看額度**：收起時點貓娘會展開氣泡並回到第 1 順位（`Gemini Models`）；展開後連點貓娘本體，會保留按壓彈跳動畫與音效，優先從快取依序循環「`Gemini Models` → `Claude & GPT` → 一句隨機語錄 → `Gemini Models`……」（不自動收起）。
- **多群組與真實數值顯示**：按服務實際回傳的模型群組與週期顯示（區分 `5 小時`、`每週`、`每日`，未知週期保留原標籤不偽裝成每週）；認得真實 `0%` 剩餘額度，缺少或異常數值則顯示無法取得。
- **點氣泡與手動刷新**：點擊氣泡本體或尾巴會依「額度 → 隨機語錄 → 收起」切換；點擊右上角 `↻` 或右鍵「更新額度 / 切換模型視角」可強制重新抓一次最新額度。懸停氣泡可預覽其餘模型池、3 個以上視窗明細、已過期舊值提示與標明為「（非額度）」的近期對話統計。
- **桌面自由拖曳與外觀自訂**：支援靠左右邊緣自動轉向、人物與氣泡獨立縮放、桌面置頂、角色圖庫、配色效果與點擊音效音量調整（沿用原版 `v1.3.6` Windows UI 能力）。

這是獨立的非官方桌面小工具。它讀取目前本機登入的 Codex 與 Antigravity 狀態，**不會替你發起對話、呼叫模型或增加／繞過使用額度**，也不是 Google 或 OpenAI 的官方產品。

## 操作一覽

| 操作 | 行為 |
|---|---|
| 點擊貓娘本體（收起時） | 展開氣泡並回到第 1 順位（`Gemini Models`） |
| 點擊貓娘本體（展開時） | 循環：`Gemini Models` → `Claude & GPT` → 隨機語錄 → `Gemini Models`… |
| 點擊龍娘本體（展開時） | 依原版設定看額度、切換語錄或重新計時 |
| 點擊氣泡本體或尾巴 | 額度 → 隨機語錄 → 收起 |
| 拖曳角色 | 移動位置（貼近螢幕左右邊緣自動切換朝向） |
| `Alt+Q` 或點擊 `✦` | 即時切換「龍娘 (Codex)」與「貓娘 (Gemini)」 |
| `Alt+W` | 開啟／關閉雙開同伴視窗 |
| 點擊 `↻` | 強制更新額度並切換檢視模型群組 |
| 右鍵角色 | 開啟設定選單（含雙開、前景自動變身、提示定點、顯示位置、圖庫與音效） |

## 啟動與環境

### 環境需求

- **作業系統**：Windows（需支援 WPF 與 Windows PowerShell 5.1 STA）
- **Node.js**：20 以上版本
- **本機軟體**：已安裝並登入的 Antigravity IDE 與／或 Codex 桌面端
- **不需額外門檻**：不需要自架後端伺服器，一般使用者也不需準備 SSH Key 或 GitHub PAT。

### 推薦方式：可攜式啟動

1. 從 [GitHub Releases](https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget/releases) 下載 `*-windows-portable.zip` 與 `SHA256SUMS.txt`。用 PowerShell 的 `Get-FileHash -Algorithm SHA256` 比對 ZIP 校驗值，再完整解壓到長期保留的位置。
2. 進入 `gpt-niang-usage` 目錄，雙擊 **`打開雙生桌寵(鏡像版).cmd`**。若從儲存庫根目錄開啟終端機，請執行：
   ```powershell
   Set-Location -LiteralPath ".\gpt-niang-usage"
   powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\runtime\start-mirror.ps1"
   ```
   *(日常啟動不建議預設加上 `-Restart`；僅在需要重新啟動既有實例時再加 `-Restart`。啟動器會嘗試沿用有效設定或偵測可用 `node.exe`，但若電腦未設定 `PATH`，無法保證一定能自動找到任意自訂位置的 Node.js。)*
3. 打開 Antigravity 或 Codex 視窗，即可在桌面看到對應角色與額度。

> **與原版註冊式安裝的區別**：目錄內仍保留上游的 `Install.ps1`（`安装GPT娘.cmd`）與 `Uninstall.ps1`（`停用GPT娘.cmd`），但為避免覆寫已存在的原版 `GPT-Niang` 排程或捷徑，安裝器偵測到既有安裝時會安全拒絕覆寫（**安全拒絕不等於可與原版排程無條件並存**）。若你本機已有原版，請直接使用上方可攜啟動入口。

### 手動更新

在桌寵右鍵選單選擇「更新 → 開啟 GitHub Releases」。先關閉舊版桌寵並備份自訂內容，再將新版解壓到新資料夾，以可攜入口啟動。保留舊資料夾供日後取回設定。可攜式與註冊式啟動都採手動更新。

介面與套件顯示衍生版版號。發行包的 `local-build.json` 記錄上游 `v1.3.6` 及其標籤提交，供追溯穩定性修補的來源。

## 資料與隱私

- **無自架伺服器與本機查詢邊界**：雖不需使用者架設額外後端，但仍依賴本機已安裝登入的 Codex 與 Antigravity 服務及其對應的服務端連線。Antigravity 額度整合依賴目前版本的本機 CLI／內部介面（非 Google 承諾穩定的公開 API），日後客戶端更新可能需要配合調整。
- **不保存權杖與完整帳號回應**：Codex 透過唯讀 `account/read` 與 `account/rateLimits/read` 查詢，不保存登入憑證、電子郵件或對話正文，帳號指紋僅用於隔離快照；若遇工作區發現超時而直讀官方額度，則標示「帳戶待確認」且不沿用無法驗證歸屬的舊快照。`agy-quota.mjs` 退回本機語言伺服器時僅於記憶體使用執行中行程的 CSRF Token，不寫入快取檔。
- **獨立狀態與更新防護**：可攜啟動會動態產生本機設定，將資料存在本目錄 `state/`（雙開副視窗獨立使用 `state/companion-state/`），更新代理路徑獨立設為 `%LOCALAPPDATA%\GPTNiangMirror\update-agent`。註冊式安裝保留舊更新交易的本機復原與清理功能。
- **排除清單**：`.gitignore` 已排除 `state/`、`logs/`、`update-agent/`、`installation.json`、`.mcp.json`、`preview.png`、`*.tmp`／`*.bak`、測試角色夾具、`.env*` 與常見金鑰／憑證檔。

<details>
<summary>展開查看技術實作要點（供進階使用者與審查參考）</summary>

- **Antigravity 額度與方案查詢**：主走官方 Antigravity CLI `/quota` 查詢，不可用時退回語言伺服器 `RetrieveUserQuotaSummary` / `GetUserStatus`；僅接受合法有限數字或純數字字串，拒絕 `null`、空字串、布林值等不合法數值；`5 小時` 對應 `300m`、`每週` 對應 `10080m`、`每日` 對應 `1440m`，未知週期維持 `minutes: null` 與原標籤；失敗刷新時保留既有可驗證快照並縮短重試間隔。
- **固定群組順位與雙來源隔離**：群組排序固定為 `Gemini Models` → `Claude and GPT models` → 其餘動態群組；切換 Codex／Antigravity 來源時會清理另一來源狀態，避免百分比混用。
- **宿主視窗辨識與防偽**：Codex 與 Antigravity 共用嚴格程序身分與安裝路徑白名單檢查（同登入 Session、`Chrome_WidgetWin_1`、排除工具視窗／不可啟動／子視窗／瀏覽器與終端機程序），並支援 Antigravity `2.35+` 未設置 `WS_EX_APPWINDOW` 的無主頂層主視窗；影像路徑優先採 `QueryFullProcessImageName` 並以 `MainModule` 為備援。
- **完成提醒與程序安全**：以區塊雜湊增量驗證解析本機 Antigravity `transcript.jsonl`，檢查頂層型別為 `PLANNER_RESPONSE`、狀態為 `DONE` 且無非空 `tool_calls` 的紀錄，排除子代理紀錄並支援雙引擎佇列共存；停止程序須核對啟動時間與完整 `-File` 路徑。

</details>

## 常見問題

- **為什麼某些模型池或額度顯示「無法取得」或「—」？**
  請確認 Antigravity IDE 或 Codex 已啟動並登入。本工具不會把缺值或讀取錯誤假裝成 `0%` 或舊對話輪數；只有真的用完剩 `0%` 時才會顯示 `0%`。
- **懸停氣泡裡的「近期對話統計」是我的額度嗎？**
  不是。該行已標示「（非額度）」，僅供查看本機近期對話輪數參考；若其他模型池已過重置時間，也會在提示中標示舊值待重置。
- **為什麼不能在沒有網路或完全沒開 IDE 的情況下查 Antigravity 額度？**
  額度必須由本機 Antigravity CLI 或執行中的語言伺服器向服務端查詢後回傳；未啟動時僅能顯示先前已整理好的快取或提示無法連線。

## 測試與限制

Windows CI 執行 Node 執行期、PowerShell 安裝與 WPF 回歸測試，並驗證可攜 ZIP。從儲存庫的 `gpt-niang-usage` 目錄可執行：

```powershell
npm test
npm run test:windows
```

**請注意自動化測試不等於所有 Windows 版本、長時間掛機效能或所有多螢幕組態的端到端證明；發布乾淨發行包前仍須執行實機啟動與雙宿主切換確認。**

## 授權與致謝

- **維護者**：歐洲的羊｜European_sheep（GitHub：`Europeansheep` · 儲存庫：[`https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget`](https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget)）。
- **致謝**：感謝 [`T7moris/GPT-Niang`](https://github.com/T7moris/GPT-Niang) 建立的原版架構、龍娘設計與 `v1.3.6` 穩定性修復；感謝 [`MeteorNOX/DeepSeek-Balance-Whale-Widget`](https://github.com/MeteorNOX/DeepSeek-Balance-Whale-Widget) 提供部分上游內建語錄來源；感謝原角色／原圖作者 **ZipZipPipe**（UID `4168597`，作品 [《「億萬」身家的她們》](https://www.bilibili.com/video/BV1bARXBYEZz/)）公開分享與歡迎再創作之說明；感謝 [`lmy414/ai-chan-sheets`](https://github.com/lmy414/ai-chan-sheets) 提供的角色設計參考整理。

### 程式碼與素材分開授權

| 內容 | 授權與使用邊界 |
|---|---|
| 程式碼與一般文件 | 沿用上游 [MIT License](gpt-niang-usage/LICENSE)（保留 `Copyright (c) 2026 T7moris` 與 `Copyright (c) 2026 GPT-Niang contributors`）；圖片限制不影響程式碼本身的 MIT 許可範圍 |
| 龍娘與 V9 貓娘圖像、派生圖示與副本 | 排除於 MIT 之外；原版龍娘條款見 [CHARACTER-NOTICE.txt](gpt-niang-usage/assets/CHARACTER-NOTICE.txt)，V9 貓娘來源與使用範圍另見 [V9-NOTICE.txt](gpt-niang-usage/assets/V9-NOTICE.txt)。本版 V9 SHA-256 為 `D498653CABA56C9B735B851940DD748593E819DA7A9851C0A0BA8A4F91AEDD4F`，供核對下載內容 |
| 內建語錄中的 7 句上游文本 | 維持 [quotes-LICENSE.txt](gpt-niang-usage/assets/quotes-LICENSE.txt) 原授權不變 |

本專案的 V9 貓娘圖像係參考角色設計後，依多輪具體調整需求以生成式 AI 生成與編修而成的 Q 版桌寵圖（並非直接搬運原圖，亦非無參考原創）；作者 ZipZipPipe 原文另有針對鯨魚娘／DeepSeek 的 `CC BY-NC-SA 4.0` 說明，不應自動套用或擴張解釋為 Gemini 的授權條款。Gemini、Codex、Antigravity 等名稱與商標及第三方角色權利歸各自權利人所有，本專案無 Google、OpenAI 或原作者之官方合作與背書。
