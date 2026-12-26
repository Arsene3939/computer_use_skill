---
name: computer-use
description: Control the local Windows desktop - snapshot the UI (screenshot + UI Automation element list with numbered labels), OCR on-screen text, click/type by label, name, visible text or coordinates, draw with the mouse, launch/switch apps, wait for UI/text/screen changes. Works on the PRIMARY monitor by default. Use when a task requires operating GUI applications.
---

# Computer Use (local Windows, no dependencies)

`computer_use.ps1 <action> [args]` - PowerShell 5.1 + .NET UI Automation + Win32 `SendInput` + Windows OCR.
`cu_native.cs` auto-compiles to `bin\cu_native.dll`.

## Before you start
1. **Which session am I in?** `(Get-Process -Id $PID).SessionId`
   - `1` (interactive) -> call `computer_use.ps1` directly.
   - `0` (e.g. shell over SSH) -> call `run_in_session1.ps1` with the **same args**. It talks to a resident
     daemon (`cu_daemon.ps1`, started automatically, elevated + hidden) over a named pipe: ~30-150 ms per command.
   - **Gotcha**: from a Session-1 shell, a *non*-`-Batch` `run_in_session1.ps1 <action>` runs `computer_use.ps1` in-process
     (your own, usually non-elevated token), not in the daemon. Against elevated apps (games/launchers), `exec`
     then fails (e.g. `SetWindowPos` -> error 5) and input can be dropped by UIPI. Use `-Batch "<action> ..."` to force the daemon.
2. `screen_size` - resolution can change between runs; never reuse old coordinates.
3. Check `local\preference.md` (if present) for user-specific display rules (e.g., which display is
   reserved for the terminal and must not be touched), accounts, and habits. Default target display
   is `-Display primary`.
4. `task_timer.ps1 -Start "<task>"` - starts the run timer and snapshots usage (see *Wrap-up report*). Only the managing agent does this; subagents must not call `-Start` (a single shared state file - it overwrites the parent's timer).

## Wrap-up report (every task)
- Mark phases as you go: `task_timer.ps1 -Phase "<name>"` (ends the previous phase).
- When the task ends (done, aborted or blocked), run `task_timer.ps1 -End` and include its output in the
  final reply: **time per phase + total**, and **subscription usage consumed: 5h and weekly % (start -> end)**.
- Usage is queried live by `task_timer.ps1` on `-Start`/`-End`/`-Report` and cached in `state\usage.json`.
  Not available (API-key auth, query failed) -> report usage as N/A and say why; never guess the numbers.
- **Other agents (Codex, Gemini, ...)**: the first time you read this rule, if your agent has no entry in the
  list below, design your own way to read your plan's usage (e.g. a CLI/status command, a local log or
  cache file, a status-line hook), make it write the same `state\usage.json` shape
  (`{ts, five_hour:{used_percentage,resets_at}, seven_day:{...}}`, mapping your windows to the closest ones),
  test it, then add your entry below. If no reliable source exists, add an entry saying so (usage = N/A).
  - Claude Code: `claude_usage.ps1` parses `claude -p "/usage"` (no tokens used, ~5 s; whole percents), auto-called
    when `CLAUDECODE` is set. Works in every session type. `statusline_usage.ps1` as `statusLine` in
    `~/.claude/settings.json` is optional: it also refreshes the cache, but only in the interactive terminal UI,
    never in `claude -p` / SDK / web-UI sessions.
  - Antigravity (`agy`): `agy_usage.ps1` queries `agy usage --json` and writes `state\usage.json` (auto-called by `task_timer.ps1` on `-Start`/`-End`/`-Report` whenever `ANTIGRAVITY_*` env vars are present; converts `remaining_fraction` to `used_percentage`, auto-selects the active model group from `settings.json`, and records all groups so cross-group consumption is reported too; override with `-Source agy|claude|file` or `-Group <name>`).
- **Usage cap** ("stop at N% of 5h"): `usage_guard.ps1 -Limit N` prints `5h/week %, snapshot age, reset time`;
  exit 3 = at/over limit, 2 = no data or stale (usage unknown: the cap is NOT being enforced, so tell the user).
  Call it at the start of every turn/wake-up and from long-running drivers before each unit of work.
  It re-queries live when the snapshot is older than 60 s, and rejects one still older than 5 min.

## Fast loop
- **Batch** several steps in one call (stops at the first error, prints ms per step):
  `run_in_session1.ps1 -Batch "click_text -Text '確認'" "wait_stable -Ms 600" "ocr"`
- Prefer **text over images**: `ocr` / `click_text` / `wait_for -Condition ocr` instead of screenshot + guess.
- Wait on **events, not sleeps**: `wait_for ...`, `wait_change`, `wait_stable`, `wait_pixel`.
- **Isolate screenshot-heavy phases in subagents**: delegate multi-step segments so screenshots stay in the subagent's context and only a brief text state/result returns.
  - **Headless `claude -p` hosts (e.g. a web UI that runs each turn as `claude -p --resume`)**: after the managing agent ends its turn, still-running background subagents are stopped after **600 s** (`CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS`, default 600000; `0` = wait forever) and later notifications say they "didn't finish before the previous session ended". Either keep the turn alive until they finish (run them in the foreground, or poll `ListAgents` between short sleeps), or raise the ceiling in the host's environment. Interrupted subagents can be resumed with `SendMessage`; tell them to re-check the screen first so nothing is done twice.
  - **Multi-app / multi-subagent concurrency**:
    - **Sequential (must NOT run in parallel)**: phases of the **same** app, or un-leased concurrent GUI writes fighting over the same display without a Display Lease.
    - **Parallel / Interleaved (safe with isolation)**: multiple subagents MAY be dispatched concurrently — each must pass a distinct `-AgentId <id>` (for snapshot isolation and Display Leases):
      1. **Same monitor (queued via Display Lease)**: multiple GUI apps/games sharing the same monitor (e.g., WuWa + NTE) MAY be dispatched together when each acquires a Display Lease with **`-WaitSec <n>`** (`__lease -Agent <id> -Display primary -TtlSec 90 -WaitSec 600`) so the daemon queues callers in strict FIFO order and hands off immediately on `__release` or TTL expiry (**do NOT poll/sleep in a loop on `DISPLAY_LEASE_CONFLICT`**; `<<HEARTBEAT:LEASE_WAIT>>` keeps the pipe alive automatically), calls `activate -Text "<app>"` before interacting, and releases (`__release`) on exit or segment handoff (`farm_sim.ps1` and `farm_domain.ps1` handle this automatically).
      2. **Distinct displays (parallel)**: subagents targeting separate monitors (`-Display primary` vs `-Display secondary`) MAY run concurrently via the daemon's FIFO input queue, Display Fence, and cross-monitor cursor/focus restoration (each write batch should `activate` its own target window so focus is restored cleanly).
      3. **Independent non-GUI / headless input channels** alongside a foreground GUI app — e.g., Android emulator automation via `ld.exe input tap` + `screencap` (`apps\stella_sora` with `--no-sync` / `ss_lib.ps1` / `daily_helper.ps1` / `run_rescue_ld.ps1`), or headless UIA actions (`uia_invoke`/`uia_set_value`/`uia_toggle`). Keep background emulator windows behind the active foreground game (`HWND_BOTTOM`, no focus steal).
- Standard apps: `snapshot -Window "<title>"` -> act by `-Label n` / `-Name`.

## Actions
| action | args | notes |
|---|---|---|
| snapshot | `[-Window t] [-IncludeText] [-NoAnnotate]` | UIA element list, labels saved per-display/agent to `state\snapshot_[<agent>_]<display>.json` |
| find | `-Name n [-Window t] [-ControlType c]` | exact > prefix > contains |
| screenshot | `[-Out f] [-NoGrid] [-Rect r] [-Scale 0.5] [-Jpeg]` | grid in global coords, green cross = cursor |
| ocr | `[-Text q] [-Rect r] [-Scale 1] [-Lang ja] [-Image f] [-OcrEngine auto\|oneocr\|rapidocr\|windows_ocr]` | lines (or matches of q) with global centers (OneOCR -> RapidOCR -> Windows.Media.Ocr); `-Image` reads a PNG file instead of the screen (`-Rect`/output in image pixels; e.g. an Android screencap) |
| ocr_status | | prints active OCR engine & fallback reason JSON (also saved to `state\ocr_status.json`) |
| click_text | `-Text q [-Index n] [-Rect r] [-Timeout s] [-Lang ja]` | OCR-polls until q appears, clicks it |
| click / double_click / right_click / move | `-Label n` \| `-Name n [-Window t]` \| `-X -Y` | |
| move_rel | `-X dx -Y dy [-Steps 10]` | relative mouse move (`SendInput` without `ABSOLUTE`), for 3D game cameras |
| type | `-Text s [-Label/-Name/-X -Y] [-Clear] [-Enter]` | Unicode |
| key | `-Keys "alt+f4"` | |
| key_hold | `-Keys "w" [-Ms 500]` | holds key(s) down for `-Ms` ms before releasing |
| drag / path / circle | `-X -Y -X2 -Y2` / `-Points "x,y;x,y"` / `-X -Y -Radius` | left button held |
| path + hold action | `-Points ... -HoldAt i -HoldAction "key:r;wait:150;wheel:1"` | runs the action while the left button is still down, after reaching waypoint `i` (0-based; `-HoldAt 0` = right after press). Steps: `key:X`, `wheel:N`, `wait:Ms`. Use it for "drag and rotate" (e.g. press R mid-drag). Right-button is not available here. |
| scroll | `-Amount -3 [-Label/-Name/-X -Y]` | |
| wait_for | `-Condition window\|element\|text\|gone\|ocr\|ocr_gone -Text s [-Timeout 10]` | |
| wait_change / wait_stable | `[-Rect r] [-Timeout s] [-Threshold 0.01]` / `+ [-Ms 500]` | thumbnail diff, ~100 ms resolution |
| pixel / wait_pixel | `-X -Y` / `-X -Y -Color RRGGBB [-Tolerance 24] [-Not]` | |
| launch / activate | `-Text s [-Maximize]` | `launch` accepts an app/shortcut name (resolves Desktop/Start-menu `.lnk` target `.exe` directly, then falls back to Start-menu `AppsFolder`) or a direct `.exe`/`.lnk` path; moves window to target display |
| windows / screen_size / cursor_position / clipboard / wait | `-Mode get\|set -Text s` / `-Ms 500` | |
| exec | `-Text "<command line>" [-Timeout 10]` | runs a console command **in the daemon's session** (Session 1) and prints output + `exit=N`; for CLIs that only see the interactive desktop (e.g. LDPlayer `ldconsole`/`ld.exe`). Headless: bypasses Input Lock, Display Lease, and User Lock (still honors Emergency Abort). Output goes via a temp file (child processes may hold pipes open) |
| uia_invoke / uia_set_value / uia_toggle | `-Name n` \| `-Label n` `[-Window t] [-ControlType c] [-Text s]` | headless UIA Pattern actions (no cursor move / no focus steal; bypasses Input Lock, Display Lease, and User Lock; still honors Emergency Abort) |
| (all) | `-Display primary\|secondary\|all\|<index> [-AgentId id] [-NoFence] [-OcrTimeoutMs 10000] [-RestoreCursor] [-RestoreFocus] [-StrictPreemptGuard]` | default primary; write coords are fenced to target display unless `-NoFence`; `-RestoreCursor`/`-RestoreFocus` return cursor & foreground window focus to user's monitor; `-StrictPreemptGuard` aborts click if preempt changed window |

Daemon: `run_in_session1.ps1 -Daemon status|check|start|stop|restart` (**restart after editing `cu_daemon.ps1` or `cu_native.cs`**); supports multi-connection RW concurrency, `-TimeoutSec 60` async read timeout with auto-restart, on-demand non-focus-stealing corner Status HUD (visible only while an agent task is running or aborted; `__hud -On|-Off`), automatic log rotation (>10 MB) + 7-day screenshot cleanup + hook auto-rehook (`__preempt_rehook`), cross-monitor cursor & window focus restore (enabled by default; `__preempt_config -RestoreCursor true|false -RestoreFocus true|false`), `__lease`/`__release`/`__leases`/`__lock`/`__unlock`/`__status`/`__preempt_status`, a **1.5s (1500ms) user input preempt lock** (any non-CU mouse movement/click or keypress — including physical input, remote desktop tools, touch/pen, and external scripts; only CU's own `CU_EXTRA_INFO` events are ignored unless `preempt.ignore_external_injected: true` — immediately pauses active scripts and batches for 1.5s before resuming; defaults loaded from `config.json` and overridden by `local\config.json`, hot-reloadable via `__reload_config` or `__preempt_config -Ms <n> [-MaxWaitSec <n>] [-IgnoreExternalInjected true|false]`), and an **Emergency Abort Hotkey** (default `Ctrl+Alt+Backspace`, configurable via `__abort_config -Hotkey <spec>`; `__abort` / `__abort_status` / `__abort_clear`); log in `state\daemon.log`.

## Daemon Version Freshness Check (Early Detect)
- Before dispatching subagents or starting a new automation task, run `run_in_session1.ps1 -Daemon check` (also enforced automatically on every command call).
- `cu_daemon.ps1` writes SHA-256 content hashes of `cu_daemon.ps1` and `cu_native.cs` into `state\daemon_fingerprint.json` on startup. Pulling commits that do **not** modify those two files will never trigger a false alarm.
- If any call returns `ERROR: DAEMON_OUTDATED` (exit code `3`), **stop immediately without retrying** and ask the user to restart the daemon **as administrator**, giving the restart command **verbatim** from the end of that error line (after `run this in an administrator cmd.exe: `) — the repo's absolute path is filled in:
  `powershell -NoProfile -ExecutionPolicy Bypass -File "<repo>\run_in_session1.ps1" -Daemon restart`
  Never hand out a bare `run_in_session1.ps1 -Daemon restart` (cmd can't run `.ps1`; execution policy may block it). **Always tell the user to run it in an administrator cmd** (Start -> type `cmd` -> "Run as administrator" / 以系統管理員身分執行), every time: a non-elevated shell may fail to stop a hung elevated daemon, and the scheduled task `ClaudeComputerUse_Daemon` then refuses to start a new one. Never say a normal cmd is enough. Success = `daemon restarted`, then `-Daemon check` prints `daemon ok (... up_to_date=True)`.

## Emergency Abort & Subagent Notification (Mandatory)
- **Before/immediately after dispatching subagents** (or starting any background automation task), the managing/main agent **MUST output a clear message telling the user the Emergency Abort Hotkey** (default `Ctrl+Alt+Backspace`, or the currently configured hotkey from `__abort_status`), explaining that pressing it immediately aborts all active/queued operations and notifies the managing agent.
- **When the Emergency Abort Hotkey is pressed**: the daemon immediately cancels active waits/queues, releases held keys/buttons, writes `state\abort_event.json`, and returns `ERROR: ABORTED_BY_USER` (exit code `2` from `run_in_session1.ps1`, exit code `9` from game scripts).
- **Subagent & managing agent handling**: any subagent or script receiving `ABORTED_BY_USER` **must stop immediately without retrying** and report back to the managing agent. The managing agent must inform the user that automation was aborted and **must not call `__abort_clear` or resume** until the user explicitly confirms.

## Same-Monitor Multi-Game Interleaving (Display Lease Lock)
- `apps\wuthering_waves\farm_sim.ps1` and `apps\nte\farm_domain.ps1` automatically acquire a script-level Display Lease (`__lease -Agent <id> -Display <disp> -TtlSec 90`), auto-renew it every 20s during execution, bring their own game window to the foreground on handoff, and release it (`__release`) on exit or abort.
- If multiple game daily subagents share the **same monitor**, each subagent must acquire the lease with **`-WaitSec <n>`**: `__lease -Agent <id> -Display primary -TtlSec 90 -WaitSec 600` (daemon queues in strict FIFO order and hands off immediately on `__release` or TTL expiry with automatic heartbeat keepalives — **do NOT write polling/retry loops on `DISPLAY_LEASE_CONFLICT`**; omit `-WaitSec` only for fail-fast checks or lease renewal), call `activate -Text "<game>"` before interacting, and call `__release -Agent <id> -Display primary` when finishing or yielding between segments — preventing cross-game misclicks while still allowing dual-monitor parallelism on separate displays (`-Display primary` vs `-Display secondary`).

## Rules of thumb
- Coordinates are **global** physical pixels; use grid labels / element list / OCR centers, not pixels of a scaled image.
- `-Text`/`-Window` match **substrings** - pass the full window title, or you may hit the terminal.
  `activate`/`launch` rank title matches from terminals/editors/browsers (`WindowsTerminal`, `Code`, `chrome`, ...)
  last, because a terminal tab is often titled after the user's prompt. Prefer the process name
  (e.g. `activate -Text Client-Win64-Shipping`) when the title is generic.
- OCR: 3-tier local pipeline (**OneOCR** -> **RapidOCR** -> **Windows.Media.Ocr**). Matching ignores spaces/case;
  on fallback, stderr logs `[OCR FALLBACK]` and `state\ocr_status.json` records `engine`/`fallback`/`reason`.
  RapidOCR auto-discovers `$env:CU_PYTHON` / `.venv\Scripts\python.exe` before PATH `python`; prefer native `-Scale 1`
  for OneOCR/RapidOCR (upscaling `-Scale 2/3` is unnecessary and slows RapidOCR).
- Canvas / game content is pixels, invisible to UIA - use OCR or a screenshot.
- **A screenshot is how you judge state.** Do not script a fixed sequence of clicks; look, decide, act.
  OCR text is for locating a target you already saw, not for telling what screen you are on (mid-animation
  frames give wrong text/positions, and expected text may simply be absent).
- `wait_stable` / `wait_change` only make sense on a **mostly still** screen (desktop, dialogs, menus).
  Animated content (game worlds, login backgrounds) never settles and always "changes" - so `wait_stable`
  times out and `wait_change` cannot prove a UI opened. There, wait on text (`wait_for -Condition ocr`)
  or a pixel (`wait_pixel`), or just screenshot and look.
- `activate` before `key`/`type`: a keystroke sent to a non-foreground window is lost, and re-sending it
  can toggle a panel back closed.
- Input silently ignored = **UIPI** (elevated foreground window, non-elevated sender). The daemon runs elevated.
- **Elevated apps / game launchers (UAC)**: do **not** click desktop or Start-menu icons (spawning via `explorer.exe` triggers a UAC Secure Desktop prompt and hangs). Use `launch -Text "<shortcut-name-or-exe>"` through the elevated daemon — it resolves the Desktop/Start-menu `.lnk` target `.exe` and starts it directly without hardcoding install paths.
- PowerShell `[Math]::Min(1, $x)` picks the int overload - use `1.0`.
- `-Rect` is `x,y,width,height` (not x2,y2).
- In `-Batch` strings quote comma args: `"ocr -Rect '0,0,800,600'"` (unquoted -> argument conversion error).
- The daemon serves up to 16 concurrent connections: read-only commands (`screenshot`, `ocr`, `wait_for`, etc.) and headless commands (`exec`, `uia_invoke`, `uia_set_value`, `uia_toggle`) run in parallel without blocking input, while write/input commands serialize through the FIFO input queue. Keep shell calls ≤ ~170 s when possible (shell calls >180 s get backgrounded).
- Only one display detected -> `DisplaySwitch.exe /extend`.

## Iterating on this skill
Any session or agent may modify this skill (`computer_use.ps1`, `cu_daemon.ps1`, `run_in_session1.ps1`, this file)
when a task needs a missing primitive. Keep changes small and backward compatible, test them with `tests\`,
and record the change here in the actions table. `cu_daemon.ps1` and `cu_native.cs` changes need `run_in_session1.ps1 -Daemon restart`;
`computer_use.ps1` changes take effect on the next call.

## App-specific notes & personal preferences
- Generic app guides: `apps\<app>\CLAUDE.md` (read before operating an app).
- Personal preferences (monitor layout, accounts, habits): `local\preference.md` (gitignored).

## Files
`computer_use.ps1`, `cu_native.cs`, `run_in_session1.ps1` (client), `cu_daemon.ps1` (Session-1 server),
`task_timer.ps1` + `claude_usage.ps1` + `statusline_usage.ps1` + `agy_usage.ps1` + `usage_guard.ps1` (usage / wrap-up report),
`config.json` + `cu_config.ps1` (default settings, overridden by gitignored `local\config.json`), `apps\` (app-specific guides & scripts), `local\preference.md` (gitignored personal preferences),
`bin\`, `state\`, `screenshots\`, `tests\`.
