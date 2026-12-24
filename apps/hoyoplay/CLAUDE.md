# HoYoPlay 啟動器 操作經驗

工具見 `..\..\SKILL.md`。

- **啟動方式**：以提權 daemon 執行 `launch -Text 'HoYoPlay'`（會自動解析桌面／開始功能表捷徑指向的 `.exe`，避免點圖示觸發 UAC，詳見 `SKILL.md`）。
- **提權與 UIPI**：啟動器以系統管理員權限執行（子遊戲會繼承），非提權送出的輸入會被靜默丟棄；須透過提權端（如 `cu_daemon`）操作，或以非提權方式重開整條啟動鏈。
- **UIA 不可見**：介面為 Qt 包 CEF/Chromium，UIA 看不到網頁內容，改用 OCR 或截圖座標。
- **非最前台會吞點擊**：`click_text` 會回報成功但畫面無反應，點擊前務必先 `activate -Text 'HoYoPlay'`。
- **多螢幕**：`activate -Text 'HoYoPlay'` 不帶 `-Display` 會把視窗搬到主螢幕，舊座標點擊全部落空 → 一律帶 `-Display <n>`，並用 `click_text -Text '開始遊戲' -Display <n>`。
- **右下通知彈窗搶 activate**：啟動後常有 `"Dialog - HoYoPlay"` 通知小窗，`activate -Text 'HoYoPlay'` 會選到它而非主窗；因同程序，直接點主窗座標（「開始遊戲」~`1394, 757`，以 OCR 為準）仍有效。
- **啟動後重啟換 PID**：按「開始遊戲」後啟動器會自行重啟（PID 改變），約 1 分鐘後遊戲程序才出現；勿用舊 PID 或舊視窗判斷狀態。
