# 同步錄音與被動頻譜分析指南（Program Recording）

**繁體中文（台灣）** | [English](en/PROGRAM_RECORDING.md)

**同步錄音／分析（Program Recording）** 能在不發出任何測試音、也不更動播放 DSP 的前提下，同步錄下 Audio Matrix Router 的數位輸出訊號與獨立量測麥克風在空間中收到的真實聲音，方便診斷實際播放節目時的頻譜與時鐘狀態。

## 錄音操作步驟

1. 前往 **Calibration／校準 → 量測工作台 → 同步錄音／分析（目前播放＋麥克風）**。
2. 先讓 Matrix Router 以你想檢視的 FIR Bank、低頻管理與動態等響度設定正常播放音樂或節目。
3. 選擇量測麥克風輸入裝置與聲道（若與目前校準 Profile 綁定的麥克風一致，會自動套用該 Profile 的方向校正曲線），設定錄音長度（`1–30` 秒），並選擇要錄下全部已路由的 Matrix 輸出或僅鎖定單一輸出聲道。
4. 可選填播放內容與座位備註後點擊 **開始**。錄音期間切換分頁或將視窗退至背景皆不會中斷錄音；也可隨時從工作台或主視窗頂端工具列點擊 **停止錄音並保存**。

## 匯出錄音套件結構（`.amrrecording`）

錄音完成後會儲存於 `~/Library/Application Support/AudioMatrixRouter/ProgramRecordings/`：

| 檔案／資料夾 | 內容說明 |
| --- | --- |
| `amr-output.wav` | 多聲道 32-bit Float 數位輸出錄音，聲道順序對應 `manifest.json` 中記錄的已路由輸出索引 |
| `microphone.wav` | 以輸入裝置原生取樣率錄製之單聲道 32-bit Float 原始麥克風音訊 |
| `manifest.json` | 聲道配置、擷取注入點（Tap Points）、停止原因、掉幀計數與 SHA-256 檔案校驗碼 |
| `analysis.json`、`spectrum.csv` | `20 Hz–20 kHz` 1/3 八度音程功率頻譜、正規化頻響形狀對照與雙裝置時鐘漂移診斷 |
| `timing-*.csv` | 每次音訊 callback 之主機時戳（Host Ticks）、取樣時間與幀數範圍 |
| `parameter-timeline.json`、`parameters/` | 錄音期間週期觀測到的參數快照（Router、Matrix、Bass、ISO、Master、Dolby、SUB、Timing、FIR） |
| `control-commands.json` | 控制執行緒下達增益或切換指令的主機時戳紀錄 |
| `fir/`、`loudness/` | 錄音期間實際作用中的 FIR 與動態響度濾波器係數與前置衰減紀錄 |
| `workspace-start/end.json`、`hardware-start/end.json` | 錄音起訖時之 Profile／硬體資訊與實際 callback 速率（絕不匯出任何網路權杖或私密憑證） |
| `microphone-calibration.txt` | 配對使用的麥克風校正曲線副本（若有綁定） |

## 訊號擷取點與判讀注意事項

- 數位音軌擷取位置位於 **FIR／動態響度／最終合併增益／峰值限制器之後**（主輸出裝置鏡像 AUHAL 客戶端緩衝區；副輸出裝置擷取進入副輸出環形緩衝區／SRC 前的邏輯輸出）。透過「App 輸出」直通硬體（繞過主 Matrix）的音訊不會出現在 `amr-output.wav` 內，但仍會被空間中的麥克風錄到。
- 被動節目錄音不會扣除喇叭到麥克風的空氣傳播延遲；節目本身缺乏能量的靜音區段在分析中會標示為能量不足，不可誤判為 `0 dB` 平坦響應。
- 同步錄音僅供實際播放狀態診斷——正式的空間校正與分頻交越驗收，請一律使用 **量測工作台** 的 `DRC Before`、`FIR After` 與 `Bass 合流` 掃頻量測。
