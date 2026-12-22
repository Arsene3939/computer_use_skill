# Computer Use Skill (Windows)

無外部相依的本機 Windows 桌面自動化工具組（PowerShell 5.1 + .NET UI Automation + Win32 `SendInput` + Windows OCR），設計給 Claude Code、Gemini (Antigravity)、Codex 等 Agent 透過 CLI 呼叫使用，並附帶各 App／遊戲的通用操作指南與腳本。

## 目錄結構

```text
computer_use_skill/
├─ SKILL.md                 # 核心工具規格與 Agent 使用手冊
├─ AGENTS.md                # 專案層級指引（指向 SKILL.md、local\preference.md 與 apps\）
├─ computer_use.ps1         # 核心自動化 CLI（截圖、UIA snapshot、OCR、鍵鼠、視窗管理）
├─ cu_native.cs             # C# 原生層（自動編譯快取至 bin\cu_native.dll）
├─ cu_daemon.ps1            # Session 1 常駐提權伺服器（Named Pipe \\.\pipe\cu_daemon）
├─ run_in_session1.ps1      # Daemon 客戶端（支援從 SSH / Session 0 跨 Session 操控桌面）
├─ config.json              # 預設設定（Preempt、緊急中止熱鍵、Daemon 參數等）
├─ cu_config.ps1            # 設定讀取與覆寫合併（config.json + local\config.json）
├─ task_timer.ps1           # 任務計時與用量報告腳本
├─ statusline_usage.ps1     # Claude Code statusLine 用量快取腳本
├─ claude_usage.ps1         # Claude Code 即時用量查詢（claude -p "/usage"，非互動 session 也可用）
├─ agy_usage.ps1            # Antigravity (agy) 用量快取腳本
├─ install.ps1              # 一鍵建立各 Agent skill Junction 並初始化 local\preference.md
├─ preference.example.md    # 個人偏好範本
├─ tools/                   # 輔助工具（如 rapidocr_worker.py）
├─ apps/                    # 各 App／遊戲的通用操作指南與腳本（不含個人帳號資訊）
│  ├─ _common.ps1           # 各遊戲腳本共用輔助函式
│  ├─ blue_archive/
│  ├─ fl_studio/
│  ├─ honkai_star_rail/
│  ├─ hoyoplay/
│  ├─ mspaint/
│  ├─ nte/
│  ├─ stella_sora/
│  └─ wuthering_waves/
├─ local/                   # [gitignored] 個人偏好檔 local\preference.md 與設定覆寫 local\config.json（可在此獨立 git init 追蹤）
├─ mcp_test/                # MCP 測試與比較實驗腳本
├─ tests/                   # 自動化單元測試、冒煙測試與環境診斷腳本（UIA、輸入、解析度等）
└─ roadmap.md               # 後續改良規劃
```

## 環境需求

- **Windows 10 / 11**（內建 Windows PowerShell 5.1 與 .NET Framework，無需額外安裝套件）
- **OCR 引擎（三層自動備援）**：預設自動串接 Windows 11 本機 **OneOCR**（與 `Win+Shift+T` 同源，免裝語言包即支援多語言）；找不到時自動降級至本機開源神經網路 **RapidOCR**（選裝 `pip install rapidocr onnxruntime pillow`），最後保底內建 **Windows.Media.Ocr**（需對應語言包）。降級時會透過 stderr `[OCR FALLBACK]` 與 `state\ocr_status.json` 通知使用者與 Agent
- **管理員權限（首次啟動 Daemon）**：透過 `run_in_session1.ps1` 啟動常駐 daemon 時，會註冊一個 `RunLevel Highest` 的工作排程任務（`ClaudeComputerUse_Daemon`），以便在 UAC 提權視窗（如遊戲啟動器）前台時仍可送出鍵鼠輸入（繞過 UIPI）
- 若系統預設封鎖 PowerShell 腳本執行，請以 `-ExecutionPolicy Bypass` 執行（所有指令範例皆已附上）

> **安全提醒**：`cu_daemon.ps1` 以管理員權限常駐並執行 pipe 傳入的命令（Pipe ACL 僅允許當前使用者連線），請僅於個人信任環境使用。

## 快速安裝

### 1. 下載專案並執行安裝腳本

```powershell
git clone <repo-url> computer_use_skill
cd computer_use_skill
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

`install.ps1` 會做兩件事（可重複執行）：
1. 建立 Directory Junction，將本專案連結至以下 Agent skill 路徑（不需系統管理員權限）：
   - `~/.claude/skills/computer-use`
   - `~/.gemini/config/skills/computer-use`
   - `~/.codex/skills/computer-use`
2. 若尚未存在 `local\preference.md`，自動從 `preference.example.md` 複製一份。

若只安裝特定 Agent，可指定參數：
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Agents claude,gemini
```

### 2. 填寫個人偏好 `local\preference.md`

編輯 `local\preference.md`，填入你的螢幕配置（例如雙螢幕是否保留副螢幕給終端機）、個人遊戲帳號／伺服器清單、預設刷本路線與收尾習慣。

> `local/` 已列入 `.gitignore`，不會被推上共用 repo。若你想在本地以 Git 追蹤自己的 `preference.md`，可直接進 `local\` 獨立執行 `git init`（亦可推到你自己的私人備份 repo）。

### 3. 在各 Agent 的全域指令檔加入指標

請將 `<path-to-repo>` 換成你的實際 clone 路徑：

- **Claude Code**（`~/.claude/CLAUDE.md`）：
  ```markdown
  ## Computer use / desktop automation (Windows)
  - Tool: `<path-to-repo>\` - before operating any GUI app, read `SKILL.md` and
    `local\preference.md` (incl. using `run_in_session1.ps1` when running over SSH / Session 0).
  - App-specific guides live in `<path-to-repo>\apps\<app>\CLAUDE.md`; read before operating an app.
  ```
- **Gemini / Antigravity**（`~/.gemini/config/GEMINI.md`）：
  ```markdown
  ## Computer use / desktop automation (Windows)
  - Tool: `<path-to-repo>\` - before operating any GUI app, read `SKILL.md` and
    `local\preference.md`. Use `run_in_session1.ps1` when `(Get-Process -Id $PID).SessionId` is `0`,
    and run with `BypassSandbox: true` (sandbox cannot reach desktop or `\\.\pipe\cu_daemon`).
  - App-specific guides live in `<path-to-repo>\apps\<app>\CLAUDE.md`; read before operating an app.
  ```
- **Codex**（`~/.codex/AGENTS.md`）：
  ```markdown
  ## Computer use / desktop automation (Windows)
  - Tool: `<path-to-repo>\` (also linked at `~/.codex/skills/computer-use/SKILL.md`) - before
    operating any GUI app, read `SKILL.md` and `local\preference.md` (use `run_in_session1.ps1`
    when in Session 0 / over SSH).
  - App-specific guides live in `<path-to-repo>\apps\<app>\CLAUDE.md`; read before operating an app.
  ```

### 4. 啟動 Daemon 並驗證

> **重要**：由於遊戲啟動器等 UAC 提權程式會受 Windows UIPI 保護（非提權進程送出的鍵鼠輸入會被靜默忽略），且從 SSH（Session 0）無法直接接觸互動桌面（Session 1），**請務必以系統管理員權限手動啟動 daemon，或加入 Windows 工作排程器以最高權限執行**。

以下兩種方式擇一即可：

#### 方式 A：手動以系統管理員權限啟動
在本機桌面以**系統管理員身分**開啟 PowerShell，切至本專案目錄執行：

```powershell
# 背景隱藏啟動（會透過工作排程器註冊並啟動 ClaudeComputerUse_Daemon）
powershell -NoProfile -ExecutionPolicy Bypass -File .\run_in_session1.ps1 -Daemon start
```

或直接以管理員 PowerShell 執行 daemon 本體（保持該視窗開啟即可）：
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\cu_daemon.ps1
```

#### 方式 B：加入工作排程器（登入時自動以最高權限背景啟動，推薦）
若希望開機登入後自動常駐、平時直接從一般權限終端機或 SSH 連線就能使用，可用**系統管理員 PowerShell** 執行以下指令建立登入排程（在專案目錄下執行）：

```powershell
$repo = (Get-Location).Path
$action = New-ScheduledTaskAction -Execute 'conhost.exe' -WorkingDirectory $repo `
  -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$repo\cu_daemon.ps1`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
  -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'ComputerUse_Daemon_Logon' -Action $action -Trigger $trigger `
  -Settings $settings -User $env:USERNAME -RunLevel Highest -Force
Start-ScheduledTask -TaskName 'ComputerUse_Daemon_Logon'
```

> 若改由「工作排程器（Task Scheduler）」介面手動建立，關鍵設定為：**僅在使用者登入時執行**、勾選**以最高權限執行**、觸發程序選**登入時**、動作執行 `conhost.exe` 並帶入上述 `--headless powershell.exe ...` 參數（使用獨立名稱 `ComputerUse_Daemon_Logon` 可避免日後執行 `run_in_session1.ps1 -Daemon restart` 時覆蓋掉登入觸發條件）。

#### 驗證與常用管理指令

```powershell
# 確認 daemon 狀態、版本新鮮度與螢幕解析度（成功回傳顯示器列表即代表正常）
powershell -NoProfile -ExecutionPolicy Bypass -File .\run_in_session1.ps1 -Daemon status
powershell -NoProfile -ExecutionPolicy Bypass -File .\run_in_session1.ps1 -Daemon check
powershell -NoProfile -ExecutionPolicy Bypass -File .\run_in_session1.ps1 screen_size

# 其他管理指令（重啟一律用系統管理員權限；日誌位於 state\daemon.log）
powershell -NoProfile -ExecutionPolicy Bypass -File .\run_in_session1.ps1 -Daemon stop
powershell -NoProfile -ExecutionPolicy Bypass -File .\run_in_session1.ps1 -Daemon restart
```

## 日常更新

由於各 Agent 的 skill 目錄是透過 Directory Junction 直接指向本 repo，平常更新只需：

```powershell
git pull
```

- **只改了 `SKILL.md`、`apps/`、`computer_use.ps1`**：立刻生效，無需重啟。
- **改了 `cu_daemon.ps1` 或 `cu_native.cs`**：daemon 啟動時會將兩檔的 SHA-256 指紋寫入 `state\daemon_fingerprint.json`，之後每次呼叫（或執行 `-Daemon check`）會自動比對。若偵測到版本不符會立即回傳 `ERROR: DAEMON_OUTDATED`（exit code `3`）並阻擋執行，**必須先重啟 daemon 才會恢復**。錯誤訊息結尾會附上已填好本 repo 絕對路徑的指令，請**以系統管理員身分**開啟 `cmd.exe`（或 PowerShell）貼上執行（`-ExecutionPolicy Bypass` 不受執行原則／下載檔標記阻擋；一般權限可能停不掉卡住的提權 daemon，因此一律用管理員）：
  ```bat
  powershell -NoProfile -ExecutionPolicy Bypass -File "<repo>\run_in_session1.ps1" -Daemon restart
  ```

## 協作與發 PR 規範

1. **個人資訊勿進共用檔**：UID、帳號 email、個人多帳清單、雙螢幕配置等一律寫在 `local\preference.md`；`apps\<app>\CLAUDE.md` 只記錄所有使用者通用的 UI 避坑、流程與腳本說明。
2. **含中文的 `.ps1` 須保留 UTF-8 with BOM**：Windows PowerShell 5.1 讀取無 BOM 的 UTF-8 腳本會以系統預設編碼（如 Big5）誤讀中文字串（影響視窗標題比對與 OCR 關鍵字）。編輯 `apps\` 下的腳本時請保留 UTF-8 with BOM 與 CRLF 換行（`.gitattributes` 已設定 `*.ps1` 為 CRLF）。
3. **腳本定位請用相對路徑**：新增 `apps\<app>\*.ps1` 時，請以 `$PSScriptRoot` 相對定位 `run_in_session1.ps1`，勿寫死絕對路徑。
4. **標註環境前提**：遊戲腳本與參考座標若依賴特定解析度或語言（目前多為 1920×1080、繁體中文介面），請在該 `CLAUDE.md` 開頭註明。
5. **變更核心功能同步更新 `SKILL.md`**：新增或修改 `computer_use.ps1` 動作與參數時，請同步更新 `SKILL.md` 的 Actions 表格。
