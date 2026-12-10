# 自動校準與本機 MCP 伺服器指南

**繁體中文（台灣）** | [English](en/AUTOMATIC_CALIBRATION_AND_MCP.md)

Audio Matrix Router 透過標準 stdio **Model Context Protocol（MCP）**（`amrctl mcp` → macOS `CFMessagePort` 本機通訊），將量測工作台、校準工作區、單點 FIR 設計、播放准入驗證與同步錄音功能安全開放給本機 AI Agent 操作。

## 連線設定與安全授權模型

1. 開啟主視窗的 **MCP** 分頁（**MCP 模型控制**）。
2. 開啟 **本機模型連線**，點擊 **複製 MCP 設定**，即可複製指向 `<AudioMatrixRouter.app>/Contents/Helpers/amrctl` 的 JSON 設定片段。
3. **預設僅允許唯讀查詢**：未開啟發聲授權前，AI 模型可讀取工作區狀態、量測紀錄與診斷資訊，但**絕不會發出任何聲音或改動播放設定**。
4. 若要授權模型在受控範圍內執行量測或切換播放設定：
   - 確認本輪安全上限：**測試訊號上限（dBFS）**（`−60…−18`）、**SUB 衰減上限（dB）**（`−66…0`）與 **Router Master 上限（dB）**（`−48…目前上限`）。
   - 選擇 **單次授權時間**（`5 / 10 / 15 / 30 / 60 / 120` 分鐘，預設 `5` 分鐘）。
   - 點擊開啟 **本輪發聲與播放權限**。執行期間你隨時可以點擊 **撤回後續操作權限** 或 **停止** 立即中斷。
5. 所有模型呼叫的工具名稱、輸入參數、工作編號（Job ID）與執行結果皆會留存於本機 **操作紀錄**（保留最近 200 筆事件／100 筆工作），並同步以唯讀方式顯示於區域網路 `/mcp` 監看網頁。

## 中置與 LFE 自動校準（Automatic C/LFE Calibration）

可從 **Calibration／校準 → 量測工作台 → 中置與 LFE 自動校準…** 啟動（或透過 MCP 工具 `amr_calibration_automatic`／相容舊指令 `amr_start` 呼叫）：
- 以經校準之粉紅噪音比較中置（`C`）與 `LFE` 在固定頻帶（`50 / 63 / 80 Hz`）的帶內電平。
- 若頻率響應形狀誤差超過 `3 dB`，會自動擷取 `LFE` 的 Before Raw ESS、在可用餘裕內設計有界最小相位候選 FIR、通過硬體播放准入檢查、連續執行兩次 `FIR After` 驗收，並重新確認帶內配平。
- 若目前已啟用低頻管理，亦可在完成後接續驗證受管主聲道與超低音的交越合流。
- 若中途取消、驗收未通過或程式異常重啟，所有未經驗收的試用播放設定皆會自動回滾至安全狀態，而已擷取的原始量測檔案仍會完整保留以供離線檢視。

## 公開版單點 MCP 工具指令一覽表

| 工具名稱 | 功能說明 |
| --- | --- |
| `amr_calibration_read` | 唯讀分頁查詢：`overview`、`profiles`、`channels`、`speakers`、`positions`、`campaigns`、`sessions`、`groups`、`filters`、`assets`、`timing`、`bass`、`loudness`、`jobs`、`events` 與 `diagnostics` |
| `amr_calibration_profile` | 建立、複製、選取、更新、儲存、JSON 匯入／匯出、刪除校準 Profile 與同步硬體端點 |
| `amr_calibration_speaker` | 指派實體喇叭名稱、角色、Core Audio 輸出裝置與聲道索引 |
| `amr_calibration_position` | 建立、更新與選取聆聽位置（含選用座標／方向資訊） |
| `amr_calibration_group` | 建立或選取量測組（Measurement Group），支援單一失敗聲道增量補量 |
| `amr_calibration_campaign` | 建立、查詢、重新綁定或刪除單點量測 Campaign（`preset: "one"`） |
| `amr_calibration_measure` | 在本輪授權音量上限內啟動非同步量測工作（`before`、`timing`、`firAfter`、`timingAfter`、`bassAfter`、`level`、`lfeInBand`、`loudness`） |
| `amr_calibration_automatic` | 設定並啟動整合式「中置與 LFE 自動校準」流程 |
| `amr_calibration_stop` | 依 `jobId` 立即停止執行中的非同步校準工作並恢復安全播放狀態 |
| `amr_calibration_output` | 套用或還原輸出電平微調、延遲、極性、全通濾波、時間對齊、LFE 配平基準或手動 PEQ 備註 |
| `amr_calibration_analysis` | 執行離線分析：`raw`、`repeatability`、`rew`、`exit_gates`、500–2,000 Hz `broadband_levels` 或 `crossover_optimize` |
| `amr_calibration_drc` | 非同步執行單點最小相位 FIR 之離線 `preview`、自動最佳化 `optimize` 與經驗證之 `save` |
| `amr_calibration_playback` | 管理 FIR 播放 `plan`、硬體 `admit`、`stage`、`routing`、`wet`、`rollback`、`clear`、`soak` 與 `hot_swap` |
| `amr_calibration_bass` | 讀取或套用低頻管理分頻點、斜率、餘裕策略與比較音量對齊模式 |
| `amr_calibration_asset` | 匯入、匯出或移除本機麥克風校正檔與 REW／FIR 資產檔案 |
| `amr_calibration_recording` | 啟動／停止被動同步錄音（`ProgramRecording`）並讀取頻譜與時鐘診斷摘要 |
| `amr_calibration_diagnostics` | 唯讀執行離線係數檢查、合流餘裕分析與 FIR／Matrix 效能基準測試 |

舊版簡化指令（`amr_plan`、`amr_start`、`amr_status`、`amr_stop`、`amr_report`、`amr_recording_analysis`）亦維持向下相容，並同樣受本輪音量上限與時限約束。

## 終端機直接呼叫範例

```sh
./amrctl list
./amrctl amr_calibration_read '{"section":"overview"}'
./amrctl amr_status
```
