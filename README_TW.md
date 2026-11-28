<div align="center">

<img src="assets/app-icon/windowshade-app-icon.png" alt="WindowShade" width="112">

# WindowShade

**收起視窗，留下位置。**<br>
按兩下標題列，視窗收成一條捲簾條，停在原處；再按兩下，它原樣回來。<br>
指標停在捲簾條上，不用展開就能看一眼。<br>
免費開源的 Mac 視窗小工具。

<!-- status:start -->

**目前版本：1.0.22** · build 20261115.01 · 2026-11-16 · [釋出說明](https://github.com/surfine/WindowShade/releases/tag/v1.0.22)

<!-- status:end -->

[![版本](https://img.shields.io/github/v/release/surfine/WindowShade?style=flat-square&color=303b49)](https://github.com/surfine/WindowShade/releases/latest)
[![macOS](https://img.shields.io/badge/macOS-15%2B-303b49?style=flat-square)](#下載)
[![Apple Silicon](https://img.shields.io/badge/download-Apple%20Silicon-303b49?style=flat-square)](#下載)
[![許可](https://img.shields.io/badge/license-MIT-303b49?style=flat-square)](LICENSE)

[**下載 Mac 版**](https://github.com/surfine/WindowShade/releases/latest) · [**官網**](https://windowshade.aaronlau.me/) · [**介紹影片**](https://www.bilibili.com/video/BV1K7ag6WEdH/) · [**視窗往事**](https://windowshade.aaronlau.me/history/) · [简体中文](README_CN.md) · [English](README.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme-desk-dark.png">
  <img src="assets/readme-desk.png" alt="「參考資料」視窗收成一條捲簾條，停在原處，露出後面的文章草稿" width="720">
</picture>

<sub>官網首頁的互動示意：「參考資料」收起後，後面的草稿露了出來。<a href="https://windowshade.aaronlau.me/">去官網親手試一試 →</a></sub>

</div>

## 讓開的辦法有三種，只有一種不用回頭找

視窗擋住了後面的東西，你多半會關掉它，或者最小化。兩種都管用，只是回來的時候要費點工夫。

| | 視窗去了哪兒 | 回來的時候 |
| --- | --- | --- |
| **關掉** | 沒了 | 重新開啟，再翻回剛才那一頁 |
| **最小化** | 進了 Dock | 先在 Dock 裡認出它 |
| **收起** | 收成一條捲簾條，還在原處 | 按兩下捲簾條，它就回來 |

收起和最小化不一樣：視窗不離開這張桌面。把捲簾條拖到別處，視窗就在新位置展開。

## 下載

到 [Releases](https://github.com/surfine/WindowShade/releases/latest) 下載最新的 DMG，開啟後把 `WindowShade.app` 拖進“應用程式”，再開啟它，按提示給權限。（ZIP 是同一個 App，應用程式內更新用的就是它。）它住在選單列裡，不佔 Dock 位置。

- **要 macOS 15 以上。** 主力是 Apple Silicon 版。
- **Intel Mac（實驗，1.0.21 起）。** Releases 裡另有 `-intel.zip` 安裝包。從 1.0.23 起，它在 2017 年款 MacBook（MacBook10,1）上做過實測與調校：「看一眼」已達到 Apple 的流暢標準（卡頓預算）；收起與展開比 1.0.22 快 3.5–5 倍，視窗瀏覽關閉快約 3 倍、開啟省約 15%；這四項仍未達標，所以繼續標為實驗版。刷臉解鎖、聲紋和合蓋桌面效果在 Intel 上關閉且不顯示；置頂預覽、子母畫面和其餘功能照常。Intel 版從自己的更新清單取更新，不會與 Apple Silicon 版混用。遇到問題，請[提一個 issue](https://github.com/surfine/WindowShade/issues/new)。
- **下載包大小：** [最新 Releases](https://github.com/surfine/WindowShade/releases/latest) 會列出 ZIP、DMG 和單獨的 Intel ZIP，各帶一份 SHA-256。
- **已通過 Apple 公證。** 第一次開啟時系統會自己檢查，不用再手動放行。
- **從 1.0.16 及以前升級：** 這一版要手動下載一次，裝好後在“系統設定 → 隱私權與安全性”裡重新開啟輔助使用（開過螢幕錄製的，也重新開啟）。之後就能在選單裡更新。
- **用 Homebrew：** `brew install --cask surfine/tap/windowshade`。
- 每次發布都附 SHA-256 校驗檔。每個版本改了什麼，見 [更新記錄](https://github.com/surfine/WindowShade/releases)。

## 它能做什麼

**收起視窗。** 按兩下標題列或按 `⌃⌘C`，視窗收成一條捲簾條；按兩下捲簾條展開。收起後的樣子可以選“跟原來一樣”，也可以選“統一標題列”。捲簾條在最前面時按 `⌘W`、`⌘M`、`⌘H`、`⌘Q`、`⌘N`，作用在它背後的視窗和 App 上；按 `⌘Q` 會先把視窗放下來，要問“是否儲存”時你看得見。

**在標題列上滑一下。** 把指標放在標題列上，用兩根手指滑動：
- 往上推收起，往下拉鋪滿選單列和 Dock 之間的螢幕，再往上推回到原大小。鬆手才生效，滑到一半往回拉就取消；滑動時旁邊會浮出小視窗（樣式同系統音量提示），顯示鬆手後的動作。
- 左右滑佔半螢幕；朝同一邊再滑依序變成三分之二、三分之一，再滑則移到相鄰螢幕。左右滑到位後再往下或往上拐，視窗佔那一角。兩指張開鋪滿，捏合還原上次排布。
- 拖移標題列快速甩出再鬆手，視窗順著方向滑過去：往上收起，往下鋪滿，左右同上，朝角落甩就佔那一角。普通滑鼠在標題列上捲動三格算一次滑動；巧控滑鼠的支援還在真機上驗證。細節見 [標題列手勢說明](docs/gestures.md)。

**看一眼。** 指標在捲簾條上停一下，捲簾條下面就掛出一張卡片，按原來的大小顯示視窗裡的內容；移開，它自己收回去。按一下卡片才真正展開；在支援力度觸控的觸控式軌跡板上用力按住捲簾條也能看一眼，鬆手收回。捲簾條留在原處，卡片和它隔著一道縫，一看就知道這是預覽，不是視窗本身。它不會切換當前的 App，也不會動任何視窗。收起時被最小化的視窗拿不到即時畫面，這時看到的是收起時的畫面，角落會寫明。細節見 [看一眼說明](docs/glance.md)。

**帶到每張桌面、置頂。** 按 `⌃⌘G` 把當前視窗帶到每張桌面：視窗留在原處，別的桌面右上角出現它的捲簾條；停在上面看一眼（視窗被隱藏或最小化時改顯示帶提示的截圖），按一下畫面就回到它，再按一次放下。按 `⌃⌘P` 把那扇視窗置頂，你切到別的視窗，它也不會被蓋住；選單列裡能看到所有置頂的視窗，也能一次全部取消。

**視窗瀏覽。** 把指標停在 Dock 裡的應用圖示上，這個應用開著的視窗會一起列出來，每扇都帶畫面和標題。面板只用來看，按下卡片上的按鈕才會動那扇視窗；選中一扇按空白鍵開啟大圖預覽，視窗不會被切到前面。左右、四角、置中、填滿或移到別的螢幕，都先畫出視窗要去的位置，你同意了才移動，移好了還能還原。

也可以從選單列的「選擇視窗…」開啟，或按你自己設的快速鍵（Dock 入口預設開啟，可以在設定裡關掉）。面板是臨時的，不取代系統 Dock，也不接管 Command-Tab。細節見 [視窗瀏覽說明](docs/window-browser.md)。

**啟動台。** 錄一個快速鍵（例如 `⌃⌘L`）開啟主螢幕，列出所有 App，末頁是 App 資料庫；把圖示拖到螢幕邊就側拉，帶分割畫面把手。瀏海關著時也能開啟。細節見 [啟動台說明](docs/launchpad.md)。

**更多排布與動作。** 魔法並排、卷軸、子母畫面（視窗縮成一張即時畫面，浮在螢幕角落）、`⌥`+Tab 按視窗切換，以及點 Dock 圖示讓開這個 App（預設開；歡迎視窗選「之前常用 Windows 或 iPad」的預設關，設定裡有開關）。設定 → 快速鍵裡能一鍵換上 Rectangle 那一套。

**瀏海（預設開，可以在設定裡關掉）。** 瀏海裡有即時活動、檔案架、配件電量提醒、音量亮度提示和“讓開這個 App”，這幾項也各自在設定裡開關。關掉自動檢查更新這類要小心的操作，瀏海會展開系統的指紋提示，用 Touch ID 確認；它不解鎖 macOS。[說明](docs/touch-id-island.md)

**介面語言。** 設定 → 高階 → 介面語言可選跟隨系統、簡體中文、繁體中文、English，切換立即生效，不用重啟。繁體用台灣用語；英文覆蓋整個設定視窗和瀏海上的短句，選單、視窗瀏覽、隱私權等還在逐批補齊。

**彩蛋：合上蓋子，桌面留在原處。**

<img src="assets/windowshade-lid.gif" alt="MacBook 合蓋時，桌面像留在原處，越往上越暗、越模糊" width="620">

在帶鉸鏈感測器的 Apple Silicon MacBook 上，合蓋時，螢幕合下來，桌面卻像一頁紙留在原處，越往上越暗、越模糊；開蓋就復原。質感有輕柔、標準、磨砂三種。它只是個彩蛋，收起視窗和置頂都用不著它。

## 這個按兩下，比你的 Mac 還老

三十年前的 Mac 使用者，大多會這一招。後來系統換了思路，把視窗送進 Dock，它就慢慢被人忘了。我們把這段往事寫成了一篇可以動手的長文 **[視窗往事](https://windowshade.aaronlau.me/history/)**：七章，四個動手實驗，14 條原始史料。結尾還能 [啟動一台舊 Mac](https://windowshade.aaronlau.me/history/#lab)（System 7.5、Mac OS 8、Mac OS X 10.1，由 [Infinite Mac](https://infinitemac.org/) 執行），沿著當年的選單自己找到這個設定。

今天的 WindowShade 是獨立的 Swift / AppKit 實現，借用了老名字和老想法，程式碼從頭寫起。它不是 Apple 的產品，也沒有用 Rob Johnston、Apple 或 Unsanity WindowShade X 的程式碼。

## 快速鍵

自己在“設定 → 快速鍵”裡錄，也可以一鍵換上 Rectangle 那一套。1.0.22 起新裝的帶下面這幾組，從 1.0.15 及以前升級上來的也保留。1.0.16 到 1.0.21 之間裝上的一項都沒有，要用就在設定裡錄。快速鍵都能改鍵或關掉；某個組合被別的應用佔用時，會提示你一次。

| 快速鍵 | 做什麼 |
| --- | --- |
| `⌃⌘C` | 收起或展開當前視窗 |
| `⌃⌘P` | 置頂或取消置頂當前視窗 |
| `⌃⌘G` | 把當前視窗帶到每張桌面，再按一次放下 |
| `⌃⌘1…9` | 按選單裡的順序展開收起的視窗 |
| `⌃⌘0` | 排好捲簾條，或進入專注佈局 |
| `⌃⌘←` `⌃⌘→` `⌃⌘↑` `⌃⌘↓` | 排布當前視窗：左右排布，變小一級，變大一級 |

按兩下標題列收起，按兩下捲簾條展開。

## 你的視窗，只留在你的 Mac 上

WindowShade 要兩項權限，一項必需、一項可選。**輔助使用**（必需；macOS 27 起在系統設定裡叫「裝置控制與資料存取」）用來找到、移動和回復視窗。**螢幕錄製**（可選）開啟後，「看一眼」、視窗瀏覽和置頂預覽能顯示視窗的即時畫面；不開也能用，預覽會改成圖示和標題。「螢幕錄製」只是系統給這個權限起的名字，畫面只在你的電腦上處理，不會傳到別處。

應用萬一意外退出，視窗會自動回復原樣。WindowShade 不收集使用資料，也不做任何統計或上報；只有檢查更新時會連網。它讀到的每一樣都列在設定裡的「隱私權」一欄和[官網隱私權頁](https://windowshade.aaronlau.me/privacy/)。

普通視窗都能收起。便箋用系統自己的收起方式；Adobe 這類自己畫標題列的應用會單獨處理。全螢幕、分割顯示、幕前調度和多顯示器還有少數情況沒覆蓋，建議先在你常用的應用裡試一次。碰到問題歡迎[回饋](https://github.com/surfine/WindowShade/issues)，寫上 macOS 版本、應用名和操作步驟。

### 怎麼徹底刪掉

WindowShade 只改過一項系統設定：Dock 的「最小化效果」。用到時改成「縮放」，改之前記下原值；正常退出時還原，意外退出後下次啟動先還原。刪掉之前先在選單裡退出 WindowShade，這一項就已經回到原樣。其餘要刪的：

1. 把 `WindowShade.app` 拖到垃圾桶；如果開過「登入時自動啟動」，到「系統設定 → 一般 → 登入項目」裡把它移除。
2. 刪掉它在你帳戶裡建立的檔案：
   - `~/Library/Application Support/WindowShade/`（恢復記錄、檔案架、裝置密鑰）
   - `~/Library/Logs/WindowShade/`（執行記錄）
   - `~/Library/Caches/com.windowshade.prototype/`、`~/Library/HTTPStorages/com.windowshade.prototype/`
   - `~/Library/Preferences/com.windowshade.prototype.plist`、`~/Library/Preferences/com.windowshade.prototype.update-guard.plist`
3. 如果用過刷臉解鎖或 iPhone 遙控器，在「鑰匙串存取」裡搜 `WindowShade`，刪掉 `WindowShade.FaceScan.templates` 和 `WindowShade.Remote.peers` 兩類項目。
4. 想連授權一起清掉：「系統設定 → 隱私權與安全性」的「輔助使用」（macOS 27 起叫「裝置控制與資料存取」）和「螢幕錄製」裡把 WindowShade 移除。

## 開發中

目前程式碼版本是 **1.0.23**（最新已釋出下載版為 **1.0.22**），上面寫的都在裡面。這一版在 2017 年款 MacBook 上收尾了 Intel 實驗版的效能調校：「看一眼」已達到 Apple 的流暢標準（卡頓預算），收起與展開快了 3.5–5 倍，視窗瀏覽關閉快約 3 倍、開啟省約 15%，但仍未達標，所以 Intel 版繼續標為實驗版；同一批修正也讓 Apple Silicon 的展開從約 40 降到 20–24 ms/s。另外修好視窗瀏覽在「永遠顯示捲動軸」時裁掉文件最後一行的問題。[釋出說明](docs/releases/v1.0.23.md)

接下來的方向是 **WindowShade 2**：讓 Mac 的視窗聽你指揮，也能被手邊的裝置遙控。瀏海的新樣子和新手勢已在 1.0.19 裡；指揮模式、遙控和程式設計工作階段仍在預覽開關後面，設定裡看不到，也不會執行：

- **指揮模式、程式設計工作階段**：把多個程式設計工作階段的狀態和審批集中到一處。
- **遙控器**：用 iPhone 等裝置控制這台 Mac，含靜音操作。
- **CarPlay 接收**：把 iPhone 的畫面放到整塊螢幕。
- **滑鼠與觸控式軌跡板**：側鍵等更細的設定。

另有幾項仍在實驗、有裝置限制：刷臉、離開就鎖、遙控和 CarPlay。現在不能據此聲稱支援系統刷臉解鎖或完整 CarPlay 接收。

## 構建與參與

需要 macOS 15+、完整的 Xcode（帶 Metal 工具鏈；只有 command line tools 編不了），以及 Apple Development 簽名證書。

```sh
git clone https://github.com/surfine/WindowShade.git
cd WindowShade/prototype
./build.sh --check   # 最佳化編譯加連結，再查本地化、隱私登記與文案
./build.sh           # 使用本機設定的身份構建、簽名
open WindowShade.app
```

透過 `WINDOWSHADE_CODESIGN_IDENTITY` 或未追蹤的 `prototype/local-codesign.env` 設定簽名。簽名、隔離構建與釋出步驟見 [DEVELOPMENT.md](docs/DEVELOPMENT.md)；介面和官網文案按 [文案規則](docs/copy-guide.md) 寫。

| 倉庫入口 | 內容 |
| --- | --- |
| [`prototype/`](prototype/) | 原生應用：視窗策略、捕獲、覆蓋層、效果與恢復 |
| [`tests/`](tests/) | 狀態、恢復、幀、Metal 與紙面元件檢查 |
| [`site/`](site/) | 部署在 Cloudflare Pages 的中英文官網與視窗往事 |
| [`docs/performance.md`](docs/performance.md) | 實測結果，以及嘗試過但沒有奏效的辦法 |
| [`docs/releases/`](docs/releases/) | 歷次釋出說明 |
| [`WindowShade.md`](docs/WindowShade.md) | 最初的設計理由與研究筆記 |

修改視窗行為時，請寫明視窗類型、修改前後的表現，以及做過的檢查。完整規則見 [CONTRIBUTING.md](.github/CONTRIBUTING.md)；用法問題和想法請到 [Discussions](https://github.com/surfine/WindowShade/discussions)。

覺得好用的話，在 GitHub 按個 ⭐，能讓更多人找到它。

## 致謝與許可

本專案程式碼採用 [MIT](LICENSE)。歷史軟體和名稱屬於各自作者。視窗往事感謝 [Infinite Mac](https://infinitemac.org/)、Marcin Wichary 的 [《偏好之形》](https://aresluna.org/frame-of-preference/)，以及提供時代外觀實現參考的 [AI System 6](https://github.com/surfine/AI-System-6)。隨站點分發的字型和參考資源許可保留在 [`site/public/fonts/`](site/public/fonts/)。

貢獻者：[@Maimai-l](https://github.com/Maimai-l)——倉庫審計與 macOS 視窗行為修復（PR #1）。
