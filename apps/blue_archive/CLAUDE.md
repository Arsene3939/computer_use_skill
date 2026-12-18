# 蔚藍檔案 / ブルーアーカイブ (Blue Archive)

工具規範見 `..\..\SKILL.md`；個人帳號、哪個模擬器實例裝哪一服見 `..\..\local\preference.md`。
兩種版本：**Android 版**（台服/國際服 `com.nexon.bluearchive`，可跑在 LDPlayer 9）、**日服 PC 版**（原生 Windows 用戶端）。

## Android 版（LDPlayer 9，`com.nexon.bluearchive`）
- 狀態判斷一律走 headless：`ld -s <i> "screencap -p /sdcard/Pictures/x.png"` → 檔案出現在實例共享圖片夾
  （預設 `Documents\XuanZhi9\Pictures`）→ `ocr -Image <png>`。點擊用 `ld -s <i> "input tap x y"`，不要點模擬器視窗。
  （`ld`/`ldconsole` 只在 Session 1 可用；經 SSH 用 `run_in_session1.ps1 exec -Text "..."`。）
- `run_in_session1.ps1 exec` 算寫入指令，主螢幕被其他 agent `__lease` 時會回 `DISPLAY_LEASE_DENIED`，需重試（每 3 s）。
- 首次／改版資源下載畫面底部一行：`正在更新。[已完成檔數/總檔數] xx.xx%` ＋ `[已下載MB/總MB]`
  （首次完整下載約 9938 檔／3.6 GB）。
- 中途重開 App 時：`重置遊戲資料中…` → 標題 `TOUCH TO START`（點畫面中央）→ `Now Loading` →
  「更新通知／需要下載遊戲所需的檔案 X GB」對話框（`取消`／`確認`，1600×900 下 `確認` ≈ (956,628)）→ 按確認後續傳。
  下載完成後**會直接進遊戲**（彩奈簽到簿等），不停在標題——看到簽到簿／大廳即代表更新完成。
- APK 路徑：`ld -s <i> "pm path com.nexon.bluearchive"`（base.apk + split_config.x86_64.apk）。
- **桌面捷徑**：目標 `<LDPlayer9>\ldconsole.exe`，引數 `launchex --index <i> --packagename com.nexon.bluearchive`，
  視窗樣式可設最小化（7）。`launchex` 會在實例未開時先開模擬器再啟動 App；已開則只把 App 帶到前景。
- **App 圖示不必從 APK 抽**：LDPlayer 會把已安裝 App 的圖示快取在 host 端
  `%APPDATA%\XuanZhi9\cache\<package>_icon.png`（216×216）與 `<package>.png`（64×64），直接轉成 .ico 即可
  （PNG-in-ICO：System.Drawing 縮成 256/64/48/32/16 並寫 ICONDIR 標頭）。

## 日服 PC 版
- 行程 `BlueArchive`，視窗標題 `BlueArchive`；公用桌面捷徑 `ブルアカ.lnk`。
- 改版下載畫面底部：左 `アップデート中です。[n/N] xx.xx%`，右 `[已下載MB / 總MB] [速度 MB/s]`（完整下載約 20 GB）。
  下載完成後同樣直接進遊戲（アロナの出席簿）。視窗在背景時下載仍會繼續；檢查時 `__lease` → `activate -Text "BlueArchive"` → `ocr` → `__release`。
- 關閉：`alt+f4` 會跳「ゲームを終了しますか?」→ 點 `OK`（或 Enter）即結束行程。
