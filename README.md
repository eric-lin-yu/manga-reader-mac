# Manga Reader Mac｜漫畫瀏覽器 v0.2.2

一款讀取本機與外接硬碟漫畫的 macOS App。把圖片放在自己的資料夾，再用書櫃搜尋作者、整理作品與集數，或在單頁閱讀和條漫模式之間切換。書櫃內的編輯與排序獨立儲存，硬碟上的原始圖片保留原樣。

目前 Xcode 專案的建置目標為 **Intel Mac（x86_64）、macOS 26 Tahoe**，需要 **Xcode 26** 從原始碼建置。

## 主要功能

| 功能 | 操作方式 |
| --- | --- |
| 多來源書櫃 | 連結單一作者或多作者收藏根目錄。App 開啟時會重新掃描可用來源。 |
| 快速找作者 | 在可收合的兩欄清單輸入部分名稱，或按 Enter 選取第一筆結果。 |
| 整理漫畫 | 用漫畫卡片的「⋯」編輯名稱、作者、作品群組、集數與標籤。 |
| 管理書櫃 | 從書櫃的「編輯」管理作者與標籤、重新命名或移除作品群組，並拖曳調整群組順序。 |
| 更新來源 | 在「設定 → 資料與匯出 → 書櫃來源」對指定資料夾按「更新」，預覽新作者與漫畫，確認後加入。 |
| 完整備份 | 匯出所有已連結來源的原始圖片和書櫃設定，可用於換硬碟後還原。 |

## 從原始碼開始

```bash
git clone https://github.com/eric-lin-yu/manga-reader-mac.git
cd manga-reader-mac
bash scripts/build-app.sh
```

建置完成後，在 Finder 雙擊專案根目錄的 `MangaReaderMac.app`，也可以拖到 Dock。腳本使用本機臨時簽署。開發時可開啟 `MangaReaderMac.xcodeproj`，選擇 `MangaReaderMac` scheme 與 `My Mac` 執行。

## 加入漫畫

1. 打開「新增漫畫」，依目錄結構選擇單一作者或多作者掃描模式。
2. 單一作者模式選取 `作者/`。多作者模式選取 `漫畫收藏/`，由第一層子資料夾辨識作者。
3. 之後把新漫畫放入收藏。重開 App 會重新掃描，也可以在 App 使用指定來源的「更新」。

```text
漫畫收藏/
└── 作者/
    └── 作品/
        └── 第01集/
            ├── 001.jpg
            └── 002.jpg
```

圖片掃描支援 JPG、JPEG、PNG、WebP 與 GIF。未接上的硬碟仍會留在來源清單。可在「書櫃來源」調整掃描模式或解除連結。漫畫目前以資料夾路徑識別，直接在 Finder 搬移或更名可能讓既有編輯紀錄對不上。

## 備份與還原

在「設定 → 資料與匯出」選擇「匯出完整備份」。接上所有來源，將備份存到另一顆硬碟或獨立位置，並保留完整備份資料夾及其中的隱藏 JSON 檔。

還原時，先把完整備份複製到新的收藏位置，再選「從完整備份還原」並指定副本。App 會切換到備份來源，並套用其中的漫畫資訊、群組、排序、標籤和隱藏紀錄。

## 開發與驗證

- SwiftUI 與 AppKit 負責視窗、資料夾權限和本機掃描；WKWebView 負責書櫃與閱讀介面。
- [reader.html](MangaReaderMac/Resources/reader.html) 包含 Web UI；[native-bridge.js](MangaReaderMac/Resources/native-bridge.js) 串接原生書櫃與圖片。更新 HTML 時需一起檢查介接函式與資料格式。
- 跑 `node tests/native-bridge.test.js` 檢查 Bridge 行為。跑 `bash scripts/verify-on-mac.sh` 執行 Debug 建置並產生驗證記錄。

目前以圖片資料夾為原生匯入方式。ZIP／CBZ 原生匯入、Brave IndexedDB 遷移與即時目錄監控尚未實作。Web UI 仍引用 JSZip 的 CDN 資源。
