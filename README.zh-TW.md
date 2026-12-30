# Audio Matrix Router

[English](README.md) | **繁體中文（台灣）**

<p align="center">
  <img src="AppBundle/AppIconBase.png" alt="Audio Matrix Router 圖示" width="128" height="128" />
</p>

專為 macOS 15+ 打造的 Core Audio 動態音訊路由矩陣與空間聲學校正工作站，結合 SwiftUI 原生介面、C11 即時數位訊號處理（DSP）與 Apple Accelerate / `vDSP` 向量運算——並內建本機 **Model Context Protocol（MCP）** 伺服器，讓你直接用自然語言與 AI 對話就能完成複雜的路由設定與空間聲學校準。

---

## ⚡ 最無腦上手教學：打開 MCP，直接用 AI 對話幫你設定與校準！

> [!TIP]
> **不想自己研究交叉點增益、FIR tap 數量、餘裕計算或分頻相位？**
> Audio Matrix Router 在 `.app` 內建了具備嚴格音量保護的本機 MCP 橋接器（`amrctl mcp`）。只要點兩下連上你常用的 AI 工具（**Claude Desktop、Cursor、Windsurf、Codex 或 Antigravity**），就能直接用白話文請 AI 幫你檢查裝置、配好路由、甚至跑完空間聲學校正！

![透過本機 MCP 讓 AI 自動協助設定與校準](docs/images/mcp-ai-setup.png)

### 無腦三步驟（完全不需手調 DSP 參數）

1. **一鍵複製 MCP 設定（預設純唯讀、絕不自動發聲）**
   開啟 **Audio Matrix Router** → 切換至頂端 **`MCP`** 分頁 → 開啟 **`本機模型連線`**（`Local Model Connection`）→ 點擊右上角 **`複製 MCP 設定`**（`Copy MCP Config`），將複製好的 JSON 貼進你的 AI 用戶端 MCP 設定檔即可。
   *在未開啟下一步的發聲權限前，AI 處於 100% 靜音唯讀保護模式，可放心讓它幫你檢查設備與狀態。*
2. **開啟限時安全發聲授權（需要讓 AI 幫你改路由或跑量測時才開）**
   將量測麥克風（如 UMIK-1）架設於座位並確認硬體音量安全後，在 **`MCP`** 分頁確認安全上限（例如測試訊號上限 `-30 dBFS`、單次授權 `15 分鐘`），點擊 **`允許模型操作播放與量測`**。過程中你隨時可以一鍵按 **`撤回後續操作權限`** 或 **`停止`**。
3. **直接用自然語言對 AI 下達需求（可直接複製以下對話範例）**
   - **請 AI 幫你配好日常音訊路由**：
     > 「幫我讀取目前 Audio Matrix Router 偵測到的音訊裝置，把系統或音樂程式的聲音透過 BlackHole 路由到我的喇叭輸出，開啟 Safe Sum 防削波保護，並幫我存成一組路由設定檔。」
   - **請 AI 一條龍跑完單點 DRC 空間校正**：
     > 「幫我檢查目前 Audio Matrix Router 的校準 Profile 與 UMIK-1 校正檔設定。確認無誤後，在安全音量上限內幫我執行 DRC Before 掃頻量測、自動最佳化設計不硬補深谷的最小相位 FIR 濾波器、完成硬體播放准入驗證，最後告訴我怎麼打開頻譜總覽檢視結果。」
   - **請 AI 設定超低音分頻與相位對齊**：
     > 「幫我檢查主聲道與超低音聲道，設定 80 Hz LR4 低頻管理分頻，並執行 Bass 合流量測與交越相位最佳化。」

---

## 應用程式畫面導覽

### 1. Core Audio 動態路由矩陣與路由設定檔（Matrix & Routing Profiles）
支援多音訊介面混音路由、單一應用程式音訊擷取（Process Tap）、非同步取樣率轉換（ASRC）、**Safe Sum** 防削波線性保護、即時峰值電平表與一鍵切換的**路由設定檔**。

![Core Audio 動態路由矩陣與路由設定檔](docs/images/matrix-routing.png)

### 2. 即時 8 階段音訊流程與增益歸屬檢視（Audio Flow）
以唯讀方式完整攤開底層 C11 DSP 的 8 階段實際執行順序、分支／合流數學公式、5 組即時取樣峰值量測點（Peak Taps ①–⑤）與增益帳本，檢視時絕不影響播放。

![即時 8 階段音訊流程檢視](docs/images/audio-flow.png)

### 3. 單點 DRC 與離線互動式頻譜總覽（Spectrum Explorer）
零外部 CDN 依賴的獨立互動式 HTML 頻譜報告，直接於瀏覽器檢視低頻交越複數相位合流模擬、LFE `20–120 Hz` FIR 校正前後對照、全聲道 FIR Bank 曲線與 `500–2,000 Hz` 寬頻電平配平。

![離線互動式頻譜總覽](docs/images/spectrum-explorer.png)

### 4. 低頻管理與主聲道分頻工作站（Bass Management）
支援最多 32 個主聲道各自設定 `LR2`／`LR4` 分頻轉送至實體 `SUB`、獨立 `.1` LFE 低通與 Dolby LFE `+10 dB` 支路增益、保守／整合餘裕策略，以及音量對齊的 A/B 比較模式。

![低頻管理與分頻工作站](docs/images/bass-management.png)

### 5. 區域網路遠端控制網頁與 `/mcp` 即時監看（LAN & MCP Monitor）
透過隨機權杖（Token）保護的區域網路網頁，直接從手機、平板或另一台電腦調整主音量、SUB 安全衰減、路由設定檔與動態等響度，並同步監看或隨時中斷 MCP 任務。

![區域網路遠端控制與 MCP 監看網頁](docs/images/lan-remote-control.png)

---

## 核心功能亮點

- **Core Audio 動態路由矩陣（Matrix）**：支援多台音訊介面輸入／輸出混音路由、單一應用程式音訊擷取（`AudioHardwareCreateProcessTap`）、非同步取樣率轉換（ASRC）、具備 Safe Sum 防削波保護的線性交叉點增益，以及可一鍵原子切換的**路由設定檔（Routing Profiles）**。
- **單點 DRC 空間校正與播放准入驗證**：內建 ESS 掃頻量測、UMIK-1 麥克風校正檔載入、時鐘漂移補償與幅頻重複性檢核；支援有界最小相位 FIR 濾波器設計（透過 `vDSP` 分割摺積最高支援 `131,072` taps）、Dry/Wet 音量對齊 A/B 比較，以及即時音訊 callback 硬體准入與長時間 Soak 穩定度測試。
- **低頻管理（Bass Management）**：支援各主聲道獨立設定 Linkwitz-Riley（`LR2`／`LR4`）分頻轉送至實體超低音（`SUB`）、獨立 `.1` LFE 低通與 Dolby LFE `+10 dB` 餘裕策略，並提供交越合流實測驗收與離線複數相位／延遲最佳化搜尋。
- **ISO 226:2023 動態等響度補償（Dynamic Loudness）**：依據目前生效的 Router Master 衰減量，即時以 Accelerate FIR 或串聯雙二階（SOS）濾波器動態補償低音量下的等響度聽感曲線。
- **即時音訊流程檢視（Audio Flow）**：唯讀呈現完整 8 階段 DSP 實際執行順序、分支與合流公式、各階段即時峰值量測點（Peak Taps）、增益歸屬帳本與 callback 時間統計，檢視過程絕不更動播放狀態。
- **離線互動式頻譜總覽（Spectrum Explorer）**：零外部 CDN 依賴的獨立 HTML 頻譜報告，直接於系統瀏覽器檢視分頻相位合流模擬、LFE FIR 前後對照、各聲道 FIR Bank 曲線、500–2,000 Hz 寬頻粉紅噪音配平與 C/LFE 帶內校準診斷。
- **區域網路遠端控制（LAN）與本機 MCP 模型整合**：內建隨機權杖（Token）保護的區域網路網頁控制器（含選用電平表與 `/mcp` 監看頁），並於 `.app` 內附帶本機 stdio MCP 橋接工具（`amrctl mcp`，透過 macOS `CFMessagePort` 通訊），具備單次授權時限與嚴格測試音量上限保護。
- **繁體中文／美式英文即時切換（`zh-Hant` ↔ `en-US`）**：主視窗工具列、系統選單列、Menu Bar 常駐控制面板、LAN／MCP 網頁與頻譜總覽 HTML 皆支援即時切換語言，不重啟 Core Audio、亦不中斷音訊播放。

## 系統與硬體需求

- **作業系統**：macOS 15.0 或更新版本（支援 Apple Silicon 與 Intel；從原始碼編譯需安裝 Xcode 或具備 macOS 15+ SDK 的 Command Line Tools）
- **量測設備**（進行聲學掃頻時需要）：UMIK-1 或其他附有頻率響應校正檔（`.txt`）的量測麥克風

## 下載預編譯應用程式（GitHub Releases）

若不想自行從原始碼編譯，可直接至本專案的 **GitHub Releases** 下載針對 macOS Apple Silicon（`arm64`）打包好的預編譯版本：

- **壓縮檔名稱**：`AudioMatrixRouter-v0.14.0-macos-arm64.zip`（可搭配 `AudioMatrixRouter-v0.14.0-macos-arm64.zip.sha256` 透過 `shasum -a 256 -c AudioMatrixRouter-v0.14.0-macos-arm64.zip.sha256` 驗證檔案完整性）
- **適用架構**：macOS 15.0+ Apple Silicon（`arm64`）。若使用 Intel Mac，請複製儲存庫後執行 `./scripts/build-app.sh` 於本機編譯。
- **簽章與首次開啟說明**：預編譯 `.app` 採用免費的本機 ad-hoc 簽章（`codesign --sign -`，未經付費 Apple Developer ID 公證）。透過瀏覽器下載後，macOS Gatekeeper 會自動加上隔離屬性（Quarantine）；首次開啟前請先於終端機解除隔離屬性：

```sh
unzip AudioMatrixRouter-v0.14.0-macos-arm64.zip
xattr -dr com.apple.quarantine AudioMatrixRouter.app
open AudioMatrixRouter.app
```

或者，你也可以直接複製本儲存庫並執行 `./scripts/build-app.sh`，在自己的 Mac 上本機編譯並簽章產生全新的應用程式套件。

## 從原始碼編譯與自動化驗證

執行完整驗證套件（涵蓋 C11 即時 DSP、Core Audio 控制平面、離線聲學演算法、區域網路控制與 MCP 協定測試，測試過程不會驅動實體音訊裝置發聲）：

```sh
./scripts/check.sh
```

編譯並封裝獨立簽章的 `.app` 應用程式、`AudioMatrixProbe` 診斷工具與內嵌的 `amrctl` 命令列輔助程式：

```sh
./scripts/build-app.sh
```

編譯產物會輸出至 `dist/AudioMatrixRouter.app`、`dist/AudioMatrixProbe` 以及 `Releases/AudioMatrixRouter-<版本>-build<建置號>.app`。

## 手動操作流程與命令列參考

### 桌面應用程式手動操作

1. **Matrix 路由與音量控制**：選擇 Core Audio 輸入／輸出音訊裝置（或「App 輸出」擷取單一應用程式音訊），設定交叉點路由增益與 Safe Sum 保護後點擊「啟動」。可從主視窗、系統選單列常駐圖示或區域網路控制網頁安全調整 Router Master 主衰減量。
2. **Audio Flow 音訊流程檢視**：切換至 **Audio Flow** 分頁並選擇任一輸出聲道，即可即時查看 8 階段 DSP 運算路徑、5 個即時峰值量測點（`Raw Matrix`、`Bass / Timing`、`FIR + Loudness`、`Final Gain / Protected`、`AUHAL Buffer`）與各層線性／dB 增益計算。
3. **Calibration／校準（單點 DRC 與低頻管理）**：
   - 前往 **Calibration／校準 → 設定與設備**：指派各聲道實體喇叭角色、Core Audio 輸出端點、主聆聽位置（MLP）與麥克風校正檔（`0°` 或 `90°`）。
   - 前往 **量測工作台** 執行聲學量測（`DRC Before`、`Timing／交越`、`SPL／電平`、`LFE 帶內校準`、`Bass 合流`、`響度基準`、`FIR After`）。
   - 於 **單點 DRC** 設計有界最小相位 FIR 濾波器，完成硬體播放准入與 Soak 驗證後接入播放，並隨時點擊右上角 **頻譜總覽** 在瀏覽器檢視所有量測與濾波曲線。
4. **即時語言切換**：點擊右上角工具列的地球圖示、系統選單 **View → Language**，或選單列小視窗內的 `繁中 / EN`，即可隨時切換介面語言而不中斷聲音。

### 終端機直接呼叫 `amrctl`

```sh
/path/to/AudioMatrixRouter.app/Contents/Helpers/amrctl list
/path/to/AudioMatrixRouter.app/Contents/Helpers/amrctl amr_calibration_read '{"section":"overview"}'
/path/to/AudioMatrixRouter.app/Contents/Helpers/amrctl amr_status
```

## 架構安全與隱私保證

- **零外部遙測、零雲端或 CDN 依賴**：所有即時 DSP、量測錄音、FIR 濾波器求解、區域網路控制網頁與 HTML 互動頻譜圖表皆 100% 於本機離線運作，不會向外傳送任何音訊或環境資料。
- **明確發聲授權機制**：切換分頁、檢視 Audio Flow、讀取 MCP 狀態或開啟頻譜總覽皆為純唯讀操作，絕不自動發出測試音或改變 DSP 狀態；所有聲學掃頻與即時增益變更皆須由使用者明確觸發，或在已設定音量上限與時限的本機 MCP 授權期間內執行。

## 功能使用指南（`docs/`）

完整的各項功能操作與技術說明位於 `docs/` 資料夾（另於 `docs/en/` 提供英文對照版）：

| 指南文件 | 主題內容 | 英文版 |
| --- | --- | --- |
| [docs/AUDIO_FLOW.md](docs/AUDIO_FLOW.md) | 8 階段即時訊號鏈圖解、5 組峰值量測點、增益歸屬帳本與診斷說明 | [English](docs/en/AUDIO_FLOW.md) |
| [docs/SINGLE_POINT_DRC.md](docs/SINGLE_POINT_DRC.md) | 單點 DRC 校正流程、重複性門檻、FIR 播放准入、時間對齊、電平／LFE 與頻譜總覽 | [English](docs/en/SINGLE_POINT_DRC.md) |
| [docs/BASS_MANAGEMENT.md](docs/BASS_MANAGEMENT.md) | LR2/LR4 低頻分頻、保守／整合餘裕策略、Dolby LFE +10 dB 與聲學合流相位最佳化 | [English](docs/en/BASS_MANAGEMENT.md) |
| [docs/AUTOMATIC_CALIBRATION_AND_MCP.md](docs/AUTOMATIC_CALIBRATION_AND_MCP.md) | 中置與 LFE 自動校準、本機 MCP 伺服器安全機制與完整工具指令表 | [English](docs/en/AUTOMATIC_CALIBRATION_AND_MCP.md) |
| [docs/LAN_CONTROL.md](docs/LAN_CONTROL.md) | 權杖保護之區域網路遠端控制網頁、矩陣編輯、即時電平表與 `/mcp` 監看頁 | [English](docs/en/LAN_CONTROL.md) |
| [docs/PROGRAM_RECORDING.md](docs/PROGRAM_RECORDING.md) | 播放＋麥克風被動同步錄音（`.amrrecording`）與 WAV/CSV/JSON 匯出結構 | [English](docs/en/PROGRAM_RECORDING.md) |
| [docs/LOUDNESS_AND_PROFILES.md](docs/LOUDNESS_AND_PROFILES.md) | ISO 226:2023 動態等響度快速切換與 Matrix 路由設定檔管理 | [English](docs/en/LOUDNESS_AND_PROFILES.md) |

## 授權條款（License）

本專案採用 [MIT License](LICENSE) 授權釋出。
