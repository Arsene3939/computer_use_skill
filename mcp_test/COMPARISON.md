# 自製 computer-use skill vs Windows-MCP（2026-11-27 實測）

任務：點工作列小畫家 → 畫火柴人 → 文字工具輸入 "success!"

## 實測結果
| | 自製 skill (`computer_use.ps1`) | Windows-MCP (`windows-mcp` via uvx) |
|---|---|---|
| 開啟小畫家 | ✅ | ✅（UI tree 直接給出「小畫家 - 已釘選」座標） |
| 頭（圓） | ✅ `circle` 折線畫圓 | ❌ 無曲線 / 多點路徑，改用橢圓形工具拖曳，筆畫遺失 |
| 身體/四肢 | ✅ | ⚠️ 不穩：手、腿成功；身體那一筆連續 3 次失敗 |
| 文字 "success!" | ✅ | ❌ 3 次嘗試都沒有切到文字工具 / 沒打上字 |
| 最終完成 | ✅ | ❌（同一個小畫家視窗，用自製工具補畫則立即成功） |

失敗原因（看過原始碼）：`windows_mcp/uia/core.py` 的 `Click`/`PressMouse` 先 `SetCursorPos` 再送 `mouse_event` 按鍵，
沒有先送 MOVE 事件。新版小畫家（WinUI）會漏接這類「瞬移後直接按下」的輸入。
自製 skill 第一版也踩過同一個坑，改成 `SendInput` + `MOUSEEVENTF_MOVE|ABSOLUTE` 逐步移動後解決。

## 架構 / 功能比較
| 面向 | 自製 skill | Windows-MCP |
|---|---|---|
| 介面 | Claude 透過 PowerShell 呼叫腳本；SKILL.md 說明 | 標準 MCP（stdio/SSE/HTTP），任何 MCP client 可用 |
| 相依 | 無（PowerShell 5.1 + Win32） | uv + Python 3.13 + 83 個套件（含 posthog 遙測，已用 `ANONYMIZED_TELEMETRY=false` 關閉） |
| 啟動成本 | 每次呼叫約 0.3–0.5s（Add-Type 編譯） | 伺服器常駐；單次 Click ~0.6s、Drag ~1.2s（內建 sleep） |
| 「看」畫面 | 截圖 + 座標格線 + 游標十字，靠視覺判斷座標 | 截圖 + **UI Automation 樹**（元件名稱、座標、狀態）+ Set-of-Mark 編號標註 |
| 定位元件 | 只能靠看圖估座標 | 可用 label/名稱定位，不必猜座標（大優勢） |
| 繪圖 / 精細滑鼠 | 折線 `path`、`circle`，平滑 SendInput 移動 | 只有兩點直線 drag；無多點路徑 |
| 輸入可靠度（本次） | 高 | 小畫家上不穩定 |
| 工具廣度 | 12 個基本動作 + activate | 20 個工具：App 啟動/視窗管理、WaitFor（等 UI 條件）、Clipboard、Process、Registry、FileSystem、Scrape、Notification、多欄位輸入… |
| 安全面 | 只有滑鼠鍵盤截圖 | 含 PowerShell/Registry/FileSystem 等高權限工具，建議用 `--exclude-tools` 或 `--tools` 收斂 |
| 可維護性 | ~200 行，自己能改 | 社群維護、功能多，但行為細節（如上面的 click 問題）要改原始碼或回報 |

## 整合後（v2，2026-11-27）
已把 Windows-MCP 的優點移植進自製 skill（仍零相依）：UIA 元件清單 + Set-of-Mark 編號截圖、`-Label`/`-Name` 定位、
`wait_for`、`launch`（Get-StartApps）、`windows`/`activate`（AttachThreadInput）、`clipboard`、`type -Clear -Enter`。
另外比 Windows-MCP 多做：被其他視窗遮住的元件會被濾掉（中心點 hit-test）、多螢幕（預設在副螢幕操作）、per-monitor DPI。
實測：在 4K 副螢幕用 `launch` 開小畫家 → `click -Name "筆刷"/"文字"/"選取"` → 畫火柴人 + 打 "success!"，一次成功。

## 結論
- **一般桌面 App 操作（按鈕、表單、檔案總管、設定）**：Windows-MCP 較好——UI tree 讓 agent 不用猜座標，WaitFor/App 等高階工具省很多回合。
- **需要精細滑鼠軌跡（繪圖、拖曳路徑）或 WinUI 類 App**：自製 skill 較可靠。
- 最實用的組合：用 Windows-MCP 的 Snapshot 取得元件座標，滑鼠動作交給自製 skill（或把 MCP 的 click 改成先送 MOVE 事件）。
