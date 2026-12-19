# Roadmap

最後更新：2026-12-16

## 現況

### 鳴潮 `apps\wuthering_waves\farm_sim.ps1`（＋ `marker_finder.ps1`）
- 已取代舊版：開戰 → 戰鬥 → **自動找回音之鑰** → 領獎 → 再次挑戰；每日耗體力預設改刷**無音清剿**（`-NoStartDevice -MinWaveplates 60 -MaxRounds 4 -MaxCombatChunks 40`），模擬領域為備用路線。
- 自動找領獎點：逐像素偵測白色圓環（逐角度比對環與內圈亮度差，修正亮色天空誤判）→ 二值化 OCR 讀「N米」→ 轉向／前進 → 按 F。
- 戰鬥結束判定已修正（大招／變身藏 HUD 不再誤判結束）；`Invoke-CU` 改為本程序呼叫（省每次 ~1.2 s）。
- 實測：共鳴促劑多輪完整流程每輪約 83–145 秒；無音清剿亦已支援。

### 異環 `apps\nte\farm_domain.ps1`（＋ `marker_finder.ps1`）
- 已取代舊版：戰鬥 → **自動找寶箱** → 領紀念品 → 再次挑戰。
- 自動找寶箱：像素偵測粉紅菱形標記（限洋紅色域＋黑框）→ 多種前處理 OCR 投票讀「Nm」→ 轉向／調俯仰／前進 → 按 F。
- 戰鬥結束判定已比照鳴潮修正（不因大招藏 HUD 誤判結束）；`Invoke-CU` 改為本程序呼叫。
- 遊戲設定**無法關掉**「挑戰成功」後約 2–3 分的時限（使用者已確認）。

### 已加入的防卡死機制（兩支腳本共用設計）
| 機制 | 內容 |
|---|---|
| 遊戲存活 | 每步檢查程序，消失即結束（已實測 1.1 秒結束） |
| 時間上限 | `-MaxTotalMinutes`（30）、`-NavTimeoutSec`（異環 140／鳴潮 240） |
| 被傳出副本（異環） | 「挑戰成功」橫幅與標記連 2 次消失即結束 |
| 戰鬥上限 | 打滿 `-MaxCombatChunks` 仍未見結束證據即結束，不盲目找領獎點 |
| 撞障礙物 | 走完距離沒縮短連 2 次 → 側移＋跳＋前進 |
| 擺盪 | 轉向方向反覆 3 次 → 增益 ×0.6 |
| 再次挑戰 | 確認進入下一輪，否則結束 |
| 領獎確認 | 讀不到剩餘體力 → 結束，不盲目繼續 |
| 結果回報 | 最後一行 `RESULT: <狀態>` ＋ exit code，失敗自動截圖 |

exit code：`0` 完成／`2` 找不到領獎點／`3` 遊戲未執行／`4` 開戰或再次挑戰失敗／`5` 超過整體時間／`6` 被傳出副本（異環）／`7` 領獎後讀不到剩餘體力／`8` 戰鬥打滿上限未確認結束。

除「遊戲未執行」外，上述防卡死機制多數**尚未在實機刻意觸發驗證**。

## 待辦

### 高優先：`cu_daemon` 多 Agent／多螢幕管控 ＋ 防卡死改造

背景與現有瓶頸（以下升級項目已完成）：
- **原先實作層瓶頸（已解決）**：舊版 `cu_daemon.ps1` 為單連線（`maxNumberOfServerInstances = 1`）、單執行緒循序處理，且指令無外層逾時；`run_in_session1.ps1` 連上後為無限 `ReadLine()`、500 ms 逾時誤判重啟，且 `snapshot.json` 全域共用、寫入座標無螢幕邊界檢查。
- **Windows 單一桌面硬限制**：同一個 `WinSta0\Default` 桌面即使有多螢幕，仍共用 1 隻滑鼠游標（`SendInput`）、1 個前景焦點（`ForceForeground`）、1 個剪貼簿；Windows 虛擬桌面（Win+Tab）與 `CreateDesktop` 皆無法解除此限制。

#### 單一 `cu_daemon` 升級為「多連線 ＋ 讀寫分離 ＋ 輸入排程器 ＋ 螢幕圍欄」
- [x] **多連線 Accept 與讀寫分離（RW Concurrency）**：
  - `cu_daemon.ps1` 改支援多連線收件與背景 worker，避免單一耗時指令卡死整條 pipe。
  - **Read-Only 指令並行**：`screenshot`、`ocr`、`snapshot`、`find`、`pixel`、`wait_for`、`wait_change`、`wait_stable`、`wait_pixel`、`windows`、`cursor_position`、`ocr_status`、`screen_size` 可跨多螢幕同時執行、互不阻塞。
  - **Headless 指令免鎖並行**：`exec` 與 `uia_invoke`、`uia_set_value`、`uia_toggle` 繞過 Input Lock、Display Lease 與 User Lock（僅遵循緊急中止 `ABORTED_BY_USER`），不阻塞 GUI 寫入排程。
  - **Write / Input 指令序列化**：`click`、`drag`、`path`、`type`、`key`、`key_hold`、`scroll`、`activate`、`clipboard`、`launch` 統一進入 daemon 內部的 **Input Queue（單一 Mutex）** 依序執行。
- [x] **client 排隊與讀取逾時保護**：
  - 修改 `run_in_session1.ps1`：區分「daemon 未啟動」與「連線排隊忙碌中」，消除 500 ms 誤判重啟；`Send-Request` 的 `ReadLine()` 改為非同步讀取＋逾時（預設約 60 秒），逾時強制重啟 daemon（結束舊程序、清 mutex），保持向下相容。
- [x] **螢幕租約（Screen Lease）與座標圍欄（Display Fence）**：
  - 請求帶上 `-AgentId` 與 `-Display`，daemon 維護 `Display -> AgentId` 綁定表；所有寫入指令驗證 `(X, Y)` 與目標視窗是否落在綁定螢幕範圍內，越界直接拒絕（避免誤點其他螢幕或使用者終端機）。
- [x] **Per-Display／Per-Agent 狀態隔離**：
  - 將 `state\snapshot.json` 改為依螢幕或 Agent 分檔（如 `state\snapshot_<display>.json`），避免多 Agent 互相覆蓋導致 `click -Label` 點錯目標。
- [x] **交易鎖（Input Lease）與焦點保護**：
  - 單一 `-Batch` 自動持有 Input Lock 直到整批完成（確保 `activate`＋`clipboard`＋`click`＋`type` 原子執行）。
  - 提供帶 TTL 的顯式租約指令（`__lock -Agent <id> -TtlSec <n>` / `__unlock`）供跨回合連續操作使用，TTL 到期自動釋放防死鎖。
  - 記錄各螢幕 `lastFocusedHwnd`，寫入前自動還原目標視窗焦點。
- [x] **OCR 等待加時限**：
  - `computer_use.ps1` 與兩支 `marker_finder.ps1` 的 WinRT `task.Wait(-1)` 改為有限等待（如 10 秒），逾時當作讀不到。
- [x] **使用者輸入最高優先權與 1.5 秒 Preempt Lock（`CU.UserPreempt`，可透過 `config.json` / `local\config.json` 自訂）**：
  - 以低階 Hook（`WH_MOUSE_LL` + `WH_KEYBOARD_LL`）預設僅過濾自身 `SendInput`（`CU_EXTRA_INFO` 標記，可透過 `preempt.ignore_external_injected` 切換嚴格實體模式），讓實體鍵鼠、遠端桌面、觸控與外部腳本皆可共用同一個僅擋 CU 的 1.5 秒 Preempt Lock 並觸發緊急中止熱鍵，立即暫停正在執行的腳本輸入原語與 daemon `-Batch` 排程，並持有 1.5 秒滑動 Preempt Lock（含按鍵長按／左鍵拖曳中斷自動放開、即時歸還游標與視窗焦點、pipe 斷線取消殘留 batch 與可選 `max_wait_sec`），鎖定釋放後自動接續原操作與排程。

#### 減少桌面輸入競爭與架構擴充（搭配方案 A）
- [x] **方案 B — 不搶焦點／游標的無頭操作（UIA Pattern）**：已在 `cu_native.cs` 與 `computer_use.ps1` 實作 `uia_invoke`、`uia_set_value`、`uia_toggle`（`InvokePattern`、`ValuePattern.SetValue`、`TogglePattern`）；瀏覽器類獨立 profile Playwright／CDP 視後續任務需求整合。

#### 遊戲腳本穩定性與觀測
- [x] **心跳檔**：`farm_sim.ps1`（`state\heartbeat_ww.json`）與 `farm_domain.ps1`（`state\heartbeat_nte.json`）已於各階段與健康檢查寫入時間、PID、步驟與狀態。
- [ ] **腳本層再保險（視方案 A 落地後評估）**：若仍需最外層逾時保險，`Invoke-CU` 可提供外部程序逾時保護（需權衡另開 `powershell.exe` 每次 ~1.2 s 的延遲成本）。
- [ ] **實機觸發防卡死機制**：刻意製造撞牆、被傳出副本等情境，確認偵測與應對如預期。

