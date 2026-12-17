<div align="center">
  <img src="docs/assets/clipo-icon.png" width="112" height="112" alt="Clipo 應用程式圖示" />

  <h1>Clipo</h1>

  <p>
    <strong>極致輕量的純原生 Swift macOS 剪貼簿歷史管理工具。</strong><br />
    零冗餘功能、零第三方依賴、微秒級模糊搜尋與 Raycast 等級的全鍵盤操作體驗。
  </p>

  <p>
    <a href="README.md">English</a> &nbsp;|&nbsp;
    <a href="README.zh-CN.md">简体中文</a> &nbsp;|&nbsp;
    <strong>繁體中文</strong> &nbsp;|&nbsp;
    <a href="README.ja.md">日本語</a>
  </p>

  <p>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-111111?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+" />
    <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9+" />
    <img src="https://img.shields.io/badge/應用體積-~4%20MB-2ea44f?style=flat-square" alt="應用體積 ~4 MB" />
    <img src="https://img.shields.io/badge/外部依賴-0-007ACC?style=flat-square" alt="零外部依賴" />
    <img src="https://img.shields.io/badge/多語言-EN%20%7C%20简%20%7C%20繁%20%7C%20日本語-6f42c1?style=flat-square" alt="四語言支援" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" /></a>
  </p>
</div>

---

## 介面預覽

<p align="center">
  <img src="docs/assets/screenshot-light.png" width="760" alt="Clipo 淺色模式 — 左右分欄與色碼預覽" />
</p>

<p align="center">
  <img src="docs/assets/screenshot-dark-actions.png" width="760" alt="Clipo 深色模式 — ⌘K 快捷動作選單與 JSON 格式化" />
</p>

<p align="center">
  <img src="docs/assets/screenshot-settings.png" width="560" alt="Clipo 偏好設定 — 快捷鍵預設、貼上行為與四語言切換" />
</p>

---

## 為什麼選擇 Clipo？

如果你喜歡 Raycast 的剪貼簿歷史功能，卻不想為了這項需求在背景常駐一個數百 MB 的龐大啟動器，**Clipo** 就是為你打造的輕量原生平替。

Clipo 只專注把**剪貼簿歷史**做到極致：靜默常駐選單列、閒置 **0.0% CPU**、喚出浮窗時**原應用程式輸入框完全不失焦**，搜尋、預覽、按 Enter 自動貼上一氣呵成。

---

## 實測效能基準

於 Apple Silicon（`Release` 建置、1,000 筆歷史紀錄實測）：

| 效能指標 | 實測數據 | 技術實現 |
| :--- | :---: | :--- |
| **應用程式體積** | **~4.0 MB** | 100% 原生 Swift + SwiftUI + AppKit + 系統 SQLite，**零第三方依賴** |
| **1,000 筆模糊搜尋** | **0.005 ms**（5 微秒） | 零拷貝 ARM64 SIMD `memchr` + 輕量排序鍵（**比 SQLite 快 48 倍**） |
| **漸進輸入檢索延遲** | **44.7 µs** | 漸進式結果集剪枝，每次按鍵僅掃描前次命中項目 |
| **新複製增量入庫** | **0.003 ms**（3 微秒） | 全背景硬體 `ImageIO` 轉碼（主執行緒 `< 0.3 ms`）+ O(1) 記憶體增量直推 |
| **背景閒置 CPU** | **0.0%** | 自適應輪詢（連續複製 `0.2s` 快速捕捉 → 閒置自動降為 `0.5s` 省電） |
| **截圖預覽與縮放** | **~0 ms / 120Hz** | `ImageIO` 960px 降採樣 + 幀級合併更新 LRU + 單次 GPU Path 棋盤格 |

---

## 核心特色

- **Raycast 風格無焦點搶佔浮窗（`740 × 470`）**
  - 可於任何視窗與全螢幕空間上方直接喚出，**原輸入框不失焦**，選取後立刻自動貼回游標位置。
  - 清透淺色 / 深邃暗黑雙主題毛玻璃介面，隱藏舊式粗捲軸，搭配 `Equatable` 局部重繪實現流暢捲動。
- **毫秒級多模式搜尋**
  - 即時模糊比對與關鍵字高亮標記。
  - **`@應用程式` 來源篩選**：輸入 `@chrome`、`@wechat` 或 `@xcode swift` 精準依來源 App 過濾。
  - **免切輸入法拼音 / 首字母直搜**：英文輸入狀態下直接輸入 `lsjtb` 或 `jiantieban` 即可找到中文項目。
- **完整多格式支援**
  - **文字與程式碼**：自動識別程式碼並以等寬卡片呈現，即時顯示字元數與行數。
  - **十六進位色碼**：自動識別 `#38BDF8` / `#RRGGBBAA` 並顯示色塊，支援一鍵複製 **RGB / HSL**。
  - **網頁連結**：網域卡片預覽、`⌘O` 瀏覽器開啟與 **一鍵清除追蹤參數**（`utm_*`、`fbclid`、`spm`、`vd_source` 等）。
  - **圖片截圖**：自動去重與縮圖快取、透明棋盤格預覽，同時寫入 `public.png` + `public.file-url` + 懶載入 `public.tiff`（完整相容 WeChat / Chrome / Electron / Slack / Notion），支援 `⌘S` 另存 PNG。
  - **多檔案**：支援多檔案複製、`⌘O` 於 Finder 顯示或複製純路徑。
- **桌面自由懸浮置頂卡片、精選配色、直排吸附 & 懸浮收納圓球（`⌘T`）**
  - 支援將剪貼簿歷史中的**單筆或多筆**項目（文字、連結、色碼、截圖、檔案）彈出為**最上層懸浮便條**，自由漂浮於所有應用程式與全螢幕視窗之上。
  - **5 套精選標題欄配色組合**：於偏好設定 →「懸浮卡片」內建 **莫蘭迪柔調 / 職場高級商務 / 校園美學·鮮活 / 校園美學·柔光便條 / 極簡原生** 即時切換；每彈出一張自動順延配色，點擊頂欄調色盤圖示可隨時單獨換色。
  - **自由縮放 & 一鍵統一大小直排吸附**：拖動右下角手柄自由調整尺寸，頂欄支援一鍵切換 **小 / 中 / 大** 尺寸，點擊 **統一大小按鈕** 即可將所有卡片統一尺寸並沿單一縱列緊密貼合對齊。
  - **一鍵收納懸浮圓球（`−`）**：點擊 `−` 將所有懸浮卡片收起成一顆**可自由拖動的毛玻璃飛燕圓球**（附數量角標），點擊即可平滑還原全部卡片。
  - **全軟體跨應用拖曳**：按住卡片內容區即可拖放至 WeChat、Chrome、Antigravity / Electron / VS Code、Figma、終端機、Finder 等任意輸入框（內建 `AXDropVerifier` 智慧兜底支援自訂 Electron 聊天框），雙擊卡片亦可直接貼上。
- **`⌘K` 快捷動作選單 & `⌘Z` 誤刪復原**
  - 按 `⌘K` 開啟動作選單：**JSON 美化格式化**、**壓縮為單行**、**轉大寫 / 轉小寫**、**清除 URL 追蹤參數**、**複製但不關閉（`⇧⌘C`）**、**另存圖片（`⌘S`）**。
  - 誤刪文字或圖片時，按 **`⌘Z`** 立即無損復原（連同本機圖片檔案一併還原）。
- **隱私優先，100% 本機儲存**
  - 自動忽略 1Password、Bitwarden、鑰匙圈、KeePassXC 等標記為 `Concealed` / `Transient` 的敏感內容。
  - 支援自訂忽略應用程式清單；零聯網、零追蹤，所有資料僅儲存在 `~/Library/Application Support/Clipo`。
- **四語言即時熱切換**
  - 原生支援 **English / 简体中文 / 繁體中文 / 日本語**，預設跟隨系統語言，也可於偏好設定中即時切換（無需重啟）。
- **雙模式建置（直裝增強版 & App Store 沙盒版）**
  - **直裝增強版（預設）**：支援按 Enter 自動貼上，可於設定切換「直接貼上 / 僅複製」及「滑鼠單擊直接貼上」。
  - **App Store 沙盒版（`-DAPP_STORE`）**：啟用 `com.apple.security.app-sandbox`，自動排除輔助使用模擬按鍵程式碼。

---

## 鍵盤快捷鍵

| 快捷鍵 | 功能說明 |
| :--- | :--- |
| `⌥ V` | 喚出 / 隱藏 Clipo 浮窗 *（偏好設定可自訂與套用預設）* |
| `↑` / `↓` 或 `⌃P` / `⌃N` | 上下移動選取項目 |
| `⌘↑` / `⌘↓` | 跳至列表頂部 / 底部 |
| `PageUp` / `PageDown` | 快速翻頁 |
| `Enter` | 貼上選取項目 *（可於設定改為僅複製）* |
| `⇧ Enter` | 以純文字貼上 / 複製檔案路徑 |
| `⌘ 1` – `⌘ 9` | 快速貼上前 9 筆紀錄 |
| `⌘ K` | 開啟快捷動作選單 *（JSON 格式化、清除 URL 追蹤參數等）* |
| `⌘ C` | 僅複製到剪貼簿並關閉 |
| `⇧ ⌘ C` | 複製到剪貼簿 *（保持浮窗開啟）* |
| `⌘ T` | 將選取項目懸浮至桌面置頂 *（支援多張卡片同時懸浮 + 跨應用拖曳投放）* |
| `⌘ P` | 置頂收藏 / 取消收藏 *（收藏項目永不自動清理）* |
| `⌘ ⌫` | 刪除選取項目 |
| `⌘ Z` | 復原上一筆刪除 *（含圖片原圖）* |
| `⌘ O` | 在瀏覽器開啟連結 / 預覽程式開啟圖片 / Finder 顯示檔案 |
| `⌘ S` | 將選取圖片另存為 PNG |
| `Tab` / `⇧ Tab` | 切換分類 *（全部 / 文字 / 連結 / 圖片 / 檔案 / 收藏）* |
| `⌘ F` / `⌘ L` | 重新聚焦搜尋列 |
| `⌘ ,` | 開啟偏好設定 |
| `Esc` | 清除搜尋字詞，或隱藏浮窗 |

---

## 下載與安裝

### 直接下載安裝檔（推薦）

前往 [**GitHub Releases**](https://github.com/aluoapp/tiny-clipboard/releases/latest) 下載最新的 **`Clipo-v*-arm64.dmg`**（或 `.zip`），開啟後將 **Clipo.app** 拖入 **Applications** 即可使用。

> **首次開啟提示**：開源版本採用臨時簽章，若 macOS 提示無法驗證開發者，請右鍵點擊 `Clipo.app → 打開`，或在終端機執行一次：
> ```bash
> xattr -cr /Applications/Clipo.app
> ```

### 從原始碼本機建置

需 **macOS 13+** 與 Xcode Command Line Tools（Swift 5.9+，無需安裝完整 Xcode）。

```bash
git clone https://github.com/aluoapp/tiny-clipboard.git
cd tiny-clipboard

# 執行全部 15 項單元測試與效能基準測試
make test

# 編譯直裝增強版並安裝至 /Applications/Clipo.app 且啟動
make install

# 僅於本機編譯啟動
make run

# 編譯 Mac App Store 沙盒版（輸出至 dist/appstore/Clipo.app）
make build-appstore
```

---

## 權限說明

- **剪貼簿監聽與全域快捷鍵**：開箱即用，無需額外權限。
- **Enter 自動貼上（僅直裝版）**：前往 **系統設定 → 隱私權與安全性 → 輔助使用** 勾選 **Clipo** 即可；未授權時自動降級為「僅複製到剪貼簿」。
  - *本機重編提示*：本機建置預設採用臨時簽章（ad-hoc），覆蓋重裝後若自動貼上未觸發，請在輔助使用中以 `−` 移除舊 `Clipo` 再重新加入（或執行 `tccutil reset Accessibility com.clipo.app` 後重新勾選）。

---

## 開源授權

本專案採用 [MIT License](LICENSE) 授權。
