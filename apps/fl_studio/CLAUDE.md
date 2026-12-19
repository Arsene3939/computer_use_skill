# FL Studio (Windows) — 操作經驗

## 介面操作
- `F10` 開 Settings，`Audio` 分頁可用 `click_text -Text Audio` 點；`F9` 開/關混音台；在 FL 子視窗按 `Esc` 會**關掉該子視窗**（不是取消選單）。
- 混音台與設定視窗都是 FL 自繪的內部視窗，UIA 看不到，只能截圖＋座標。
- 混音台 FX 面板（含 track 輸入選擇器）在混音台視窗最右側，混音台很寬時會被擠出螢幕；在混音台工具列空白處往左拖可以捲動軌道列，讓 FX 面板露出來（拖到工具列圖示上則是移動視窗）。
- FL 的下拉選單在**下一次 daemon 指令**時就會關閉：開選單＋點選項要放在**同一個 `-Batch`** 裡。
- FL Studio ASIO 面板（Settings → Audio → Show ASIO panel）的 Input/Output 是 Win32 ComboBox，滑鼠點清單項常常沒生效，用 `home`/`end`/`down` + `enter` 選比較穩。Windows 聲音控制台（`control mmsys.cpl,,1`）的格式下拉選單也一樣。
- 選了外部輸入時，FL 會問要不要改成「External input only」→ `Yes`（這是 Producer 版功能，試用版也會問）。
- 改取樣率時，如果有開著的專案，FL 會要求先關閉專案（按 Cancel 可保留原本設定，但之後狀態會變 Disabled，要把 Device 切到 `(none)` 再切回來才會重新啟用）。
- 頂端工具列的示波器／電平表（約 x=1050–1210，2560 寬畫面）可以拿來快速看 master 有沒有訊號。
- 試用版每次啟動都會跳出「Update your license」→ 點 `Continue in trial mode`。
- **`Ctrl+N` 是「Save new version」（另存新版本），不是開新專案**。開新專案要走 File → New from template → Minimal → `Empty`。
- 選單列：滑鼠從 `FILE` 水平移過去會切換到 EDIT 等其他選單，展開子選單前要先**垂直**往下移，再往右移。
- **不要透過 daemon 的 `launch` 啟動 FL**：daemon 是以系統管理員權限執行的，這樣開出來的 FL 也會是管理員權限，從檔案總管拖檔案進去會被 UIPI 擋住（出現禁止符號）。請使用者自己開 FL，或確保 FL 以一般權限執行。
- 子視窗位置存在 `HKCU\Software\Image-Line\FL Studio 21\Windows\<虛擬桌面寬>x<高>x0\<Form>`（混音台是 `FXForm`，Playlist 是 `PLForm`），只在 FL **正常關閉**時寫回。混音台若被拖到螢幕外，就在 FL 關著時直接改 `Left/Top/Width/Height`。
- 混音軌改名：選取該軌後按 `F2`，要先**點一下輸入框**再打字，按 `Enter` 確認。
- 錄音鈕按右鍵可以設定錄音過濾（Automation/Notes/Audio/Clips），還有 `Recording starts playback`（按下錄音就直接開始播放並錄音）。只錄人聲時只留 `Audio`。
- 混音軌設好外部輸入後，FL 會自動把它設成錄音備妥（底部紅圈），並即時監聽（輸入 → Master）。
- PAT/SONG 切換鈕在播放鈕左邊；要播 Playlist 上的伴奏必須切到 SONG。
- 偵測 BPM：Channel 設定波形右鍵 → `Detect tempo`（右鍵＋點選項要同一個 `-Batch`）。第一個視窗會顯示估計值（如 `75.013 (estimated)`）和範圍按鈕；**按右上角 X 關掉也會繼續偵測**，接著跳出「detected as N BPM，要不要設成專案 tempo」→ 只想看數字就按 `No`。實測同一首第一步估 75、第二步報 195，兩者不一致，數字只能當參考。

## 疑難排解
- **USB 麥克風在 FL 裡變成滿格雜訊／方波，Gain 關到最小也一樣**（實際案例：Sennheiser Profile 搭配 FL 21.2.1 內建的 FL Studio ASIO v1.05）：
  根本原因是這支麥克風在 Windows 的「啟用音訊增強」。FL Studio ASIO 收到的訊號被放大約 +96 dB 後削波，用其他程式直接錄（WASAPI/MME）卻是乾淨的 −97 dBFS。
  修法：聲音控制台 → 錄製 → 該麥克風 → 內容 → 進階 → **取消勾選「啟用音訊增強」**，再到 FL 把 Device 切 `(none)` 再切回 FL Studio ASIO。
  已排除的因素：取樣率/位元深度不一致、獨佔模式、輸出裝置、專案或效果器。
- 判斷方法：FL 開著時，用 Python `sounddevice` 直接錄同一支麥克風比較電平；或分析 `Documents\Image-Line\FL Studio\Audio\Recorded\*.wav`（32-bit float，要用 `soundfile` 讀，標準函式庫的 `wave` 讀不了）。
- **ASIO4ALL v2.15 在啟用 Sennheiser Profile 時，FL 熱切換到 ASIO4ALL 會直接當掉**（ntdll 0xc0000005），就算先切到 `(none)` 也一樣，所以避免用 ASIO4ALL。
- FL Studio ASIO 的端點設定存在 `HKCU\Software\Image-Line\ASIO`（`inputEndPoint`/`outputEndPoint`）；FL 的音訊裝置存在 `HKCU\Software\Image-Line\FL Studio 21\Devices\Audio output`。FL 當掉時，可以趁它關著直接改這裡的設定。
- 自動備份：`Documents\Image-Line\FL Studio\Projects\Backup\*(autosaved at HHhMM).flp`（約每 10 分鐘一份）。
