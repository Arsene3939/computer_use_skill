# Project instructions

This repository contains Windows desktop automation tools (`computer-use` skill) and
app-specific operational guides.

## Before operating any GUI app
1. Read `SKILL.md` (also linked at `~/.codex/skills/computer-use`,
   `~/.gemini/config/skills/computer-use`, and `~/.claude/skills/computer-use` via `install.ps1`).
2. Read `local\preference.md` if present — it holds user-specific display rules, accounts,
   daily routes, and wrap-up habits (gitignored; copy from `preference.example.md`).
3. Read the corresponding app guide in `apps\<app>\CLAUDE.md`:
   - `apps\blue_archive\CLAUDE.md` — 蔚藍檔案／ブルーアーカイブ
   - `apps\fl_studio\CLAUDE.md` — FL Studio（DAW；音訊設定／錄音疑難排解）
   - `apps\genshin_impact\CLAUDE.md` — 原神 (Genshin Impact)
   - `apps\honkai_star_rail\CLAUDE.md` — 崩壞：星穹鐵道 (Honkai: Star Rail)
   - `apps\hoyoplay\CLAUDE.md` — HoYoPlay 啟動器
   - `apps\mspaint\CLAUDE.md` — 小畫家 (MS Paint, Windows 11)
   - `apps\nte\CLAUDE.md` — 異環 (NTE)
   - `apps\stella_sora\CLAUDE.md` — ステラソラ／星塔旅人 (Stella Sora，LDPlayer)
   - `apps\wuthering_waves\CLAUDE.md` — 鳴潮 (Wuthering Waves)

## Maintenance rules
- Keep generic UI/mechanics/script learnings in `apps\<app>\CLAUDE.md` so Claude Code, Gemini,
  and Codex stay in sync.
- App notes (`apps\**\*.md`) hold **only preference-independent experience**: UI, mechanics,
  coordinates, script usage, pitfalls. Anything that depends on the user's choices — which
  accounts/servers/instances exist, daily scope and routes, team or target choices, inventory,
  personal progress, wrap-up habits — belongs in `local\preference.md` only (no copies in notes).
- `apps\<app>\CLAUDE.md` for games holds **only what daily runs need**: launch/login, UI basics,
  daily tasks, stamina farming, reward claiming, wrap-up, and their pitfalls. Everything else (limited-time
  events, minigames, weekly modes, first-clear pushes) goes in a separate file in the same folder
  (e.g. `event.md`, `minigame_<name>.md`), with only a one-line pointer in `CLAUDE.md`.
- Keep personal account details, UIDs, display setups, and personal routines in
  `local\preference.md` — never commit personal data into shared guides.

## Subagent dispatch & Emergency Abort rule
- Whenever the main/managing agent dispatches subagents to run GUI automation tasks, it **must immediately inform the user of the Emergency Abort Hotkey** (default `Ctrl+Alt+Backspace`, configurable via `__abort_config -Hotkey <spec>`).
- Pressing the Emergency Abort Hotkey immediately aborts all active and queued operations, releases held keys/buttons, writes `state\abort_event.json`, and returns `ABORTED_BY_USER`.
- Any subagent receiving `ABORTED_BY_USER` must stop immediately without retrying and report to the managing agent; never clear (`__abort_clear`) or resume until the user explicitly confirms.
- **Same-monitor multi-game queueing**: when running multiple games on the same monitor, acquire a Display Lease with **`-WaitSec <n>`** (`__lease -Agent <id> -Display primary -TtlSec 90 -WaitSec 600`) so the daemon queues callers in strict FIFO order and hands off immediately on `__release` or TTL expiry (**do NOT poll in a loop on `DISPLAY_LEASE_CONFLICT`**), then `activate` the target game before each task segment and `__release` when done or yielding (`farm_sim.ps1` and `farm_domain.ps1` handle this automatically via `apps\_common.ps1`).
