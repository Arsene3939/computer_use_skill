param([string]$Path)
# 異環（NTE）通關寶箱標記偵測：菱形，上下左右四角為粉紅三角（約 RGB 230,105,165），外框黑，中間白色寶箱圖案；
# 1080p 寬約 30-33 px。目標在畫面中央區時，圖示「上方」約 36 px 有白色「Nm」距離字；在視野外時沿橢圓貼邊＋箭頭、無距離字。
# 用法：. .\marker_finder.ps1 後呼叫 Find-NteMarker <png> / Read-NteDistance <png> x y；或 marker_finder.ps1 -Path <png>。
if (-not ('NteMarker' -as [type])) {
  Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class NteMarker {
  static bool[] pink, white, dark;
  static int W, H;
  static bool Any(bool[] m, int x0, int y0, int x1, int y1) {
    for (int y = y0; y <= y1; y++) {
      if (y < 0 || y >= H) continue;
      for (int x = x0; x <= x1; x++) { if (x >= 0 && x < W && m[y * W + x]) return true; }
    }
    return false;
  }
  // returns {x, y, score} or null
  public static int[] Find(string path) {
    byte[] px; int stride;
    using (var bmp = new Bitmap(path)) {
      W = bmp.Width; H = bmp.Height;
      var data = bmp.LockBits(new Rectangle(0, 0, W, H), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
      stride = data.Stride; px = new byte[stride * H];
      Marshal.Copy(data.Scan0, px, 0, px.Length); bmp.UnlockBits(data);
    }
    pink = new bool[W * H]; white = new bool[W * H]; dark = new bool[W * H];
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
      int o = y * stride + x * 3; int b = px[o], g = px[o + 1], r = px[o + 2];
      // 標記粉紅實測 (247,109,172)/(228,101,162)：偏洋紅、R 明顯大於 B。
      // 「鐘錶把戲」場景的淡粉紅像素裝飾（偏紫、G/B 較高）曾被誤判 → 收緊色域
      pink[y * W + x] = r > 195 && g > 70 && g < 140 && b > 125 && b < 205 && r - b > 40 && r - g > 90;
      int mx = Math.Max(r, Math.Max(g, b)), mn = Math.Min(r, Math.Min(g, b));
      white[y * W + x] = mn > 195 && mx - mn < 35;   // 中性白
      dark[y * W + x] = (r + g + b) / 3 < 90;        // 菱形黑外框
    }
    double k = H / 1080.0;
    int a = (int)Math.Round(9 * k), c = (int)Math.Round(15 * k), s = Math.Max(1, (int)Math.Round(2 * k));
    int wx = (int)Math.Round(8 * k), wy0 = (int)Math.Round(-5 * k), wy1 = (int)Math.Round(7 * k);
    int bestS = 0, bx = -1, by = -1;
    for (int y = c + 2; y < H - c - 2; y++) {
      double Y = y / k;
      if (Y < 120 || Y > 960) continue;              // 頂列圖示、底部技能列
      for (int x = c + 2; x < W - c - 2; x++) {
        double X = x / k;
        if (X > 1720 || (X < 300 && Y < 330)) continue; // 右側隊伍頭像、左上小地圖
        // 上下兩個粉紅角（必要）
        if (!Any(pink, x - s, y - c, x + s, y - a)) continue;
        if (!Any(pink, x - s, y + a, x + s, y + c)) continue;
        int sc = 2;
        if (Any(pink, x - c - 1, y - s, x - a - 3, y + s)) sc++;   // 左角
        if (Any(pink, x + a + 3, y - s, x + c + 1, y + s)) sc++;   // 右角
        if (sc < 3) continue;
        // 中間白色寶箱（四點）
        int wcount = 0;
        if (Any(white, x - wx - 1, y + wy0 - 1, x - wx + 1, y + wy0 + 1)) wcount++;
        if (Any(white, x + wx - 1, y + wy0 - 1, x + wx + 1, y + wy0 + 1)) wcount++;
        if (Any(white, x - wx - 1, y + wy1 - 1, x - wx + 1, y + wy1 + 1)) wcount++;
        if (Any(white, x + wx - 1, y + wy1 - 1, x + wx + 1, y + wy1 + 1)) wcount++;
        if (wcount < 3) continue;
        // 菱形上、下尖端外側是黑外框（實測粉紅上角止於 dy≈-15、下角止於 dy≈+15，其外 1-4 px 為深色）
        int d1 = (int)Math.Round(16 * k), d2 = (int)Math.Round(20 * k);
        if (!Any(dark, x - s, y - d2, x + s, y - d1)) continue;
        if (!Any(dark, x - s, y + d1, x + s, y + d2)) continue;
        int score = sc * 10 + wcount;
        if (score > bestS) { bestS = score; bx = x; by = y; }
      }
    }
    if (bx < 0) return null;
    return new int[] { bx, by, bestS };
  }
}
'@
}

function Find-NteMarker([string]$png) {
  $r = [NteMarker]::Find($png)
  if ($null -eq $r) { return $null }
  return [pscustomobject]@{ X = $r[0]; Y = $r[1]; Score = $r[2] }
}

# ---- 距離字（圖示上方白色「Nm」）：只保留近純白像素二值化、放大 3 倍 OCR；原樣＋水平加粗兩份取大值 ----
function Initialize-NteOcr {
  if ($script:NteOcr) { return }
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
  $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
  $script:NteAsTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } |
    Select-Object -First 1
  $eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
  if (-not $eng) {
    $lang = [Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages | Select-Object -First 1
    if ($lang) { $eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang) }
  }
  $script:NteOcr = $eng
}
function Wait-NteWinRT($op, [type]$t, [int]$timeoutMs = 10000) {
  $task = $script:NteAsTask.MakeGenericMethod($t).Invoke($null, @($op))
  if (-not $task.Wait($timeoutMs)) { return $null }
  return $task.Result
}

function Try-NteOneOcr {
  if ($script:NteOneOcrChecked) { return $script:NteOneOcrReady }
  $script:NteOneOcrChecked = $true
  $script:NteOneOcrReady = $false
  try {
    $rootDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    if (-not ('CU.OneOcr' -as [type])) {
      $dll = Join-Path $rootDir 'bin\cu_native.dll'
      if (Test-Path $dll) { Add-Type -Path $dll }
    }
    if (('CU.OneOcr' -as [type]) -and [CU.OneOcr]::Init($rootDir)) {
      $script:NteOneOcrReady = $true
    } elseif ('CU.OneOcr' -as [type]) {
      [Console]::Error.WriteLine("[OCR FALLBACK] NTE marker_finder: OneOCR unavailable ($([CU.OneOcr]::LastError)); using Windows.Media.Ocr")
    }
  } catch { }
  return $script:NteOneOcrReady
}

function Read-NteDistance([string]$png, [int]$ix, [int]$iy) {
  Add-Type -AssemblyName System.Drawing
  $src = [Drawing.Bitmap]::FromFile($png)
  $imgs = @()
  try {
    if (Try-NteOneOcr) {
      try {
        $k = $src.Height / 1080.0
        $w = [int](70 * $k); $h = [int](30 * $k)
        $x0 = [math]::Max(0, $ix - [int]($w / 2)); $y0 = [math]::Max(0, $iy - [int](50 * $k))
        $w = [math]::Min($w, $src.Width - $x0); $h = [math]::Min($h, $src.Height - $y0)
        if ($w -lt 4 -or $h -lt 4) { return $null }
        $rect = New-Object Drawing.Rectangle $x0, $y0, $w, $h
        $crop = $src.Clone($rect, $src.PixelFormat)
        try {
          $lines = [CU.OneOcr]::Recognize($crop)
          $txt = (($lines | ForEach-Object { $_.Text }) -join ' ') -replace '\s', ''
          $script:NteLastText = "[oneocr:$txt]"
          if ($txt -match '^([0-9TlI|!Oo]{1,3})') {
            $digits = $Matches[1] -replace '[TlI|!]', '1' -replace '[Oo]', '0'
            if ($digits -match '^\d{1,2}$') {
              $v = [int]$digits
              if ($v -ge 1 -and $v -le 60) { return [double]$v }
            }
          }
          # OneOCR ran cleanly on the raw crop and found no valid distance text -> do NOT waste
          # 10 legacy binarized Windows.Media.Ocr passes (offline test on 30 navdbg frames: 0/24 recovery).
          return $null
        } finally { $crop.Dispose() }
      } catch { }
    }
    Initialize-NteOcr
    if (-not $script:NteOcr) { return $null }
    $k = $src.Height / 1080.0
    # 字寬最多約 35 px（「23m」）；裁太寬會吃進角色衣服的白色蕾絲等雜訊導致讀不到 → 寬 70
    $w = [int](70 * $k); $h = [int](30 * $k)
    $x0 = [math]::Max(0, $ix - [int]($w / 2)); $y0 = [math]::Max(0, $iy - [int](50 * $k))
    $w = [math]::Min($w, $src.Width - $x0); $h = [math]::Min($h, $src.Height - $y0)
    if ($w -lt 4 -or $h -lt 4) { return $null }
    # 字很細（「1」只剩 1 px、頂端一撇像 T），角色銀白頭髮亮度 170~205 與字接近 → 單一前處理都不穩。
    # 實測 6 張已知距離的圖：沒有任何單一方法全對，但多種方法「投票」時正解總是最多票 →
    # 硬門檻 205/215（水平加粗 1 格）、205（加粗 2 格）、柔和灰階 190/170（雙三次放大），各 3、4 倍，共 10 份
    $mn = New-Object 'int[,]' $w, $h
    for ($y = 0; $y -lt $h; $y++) {
      for ($x = 0; $x -lt $w; $x++) {
        $c = $src.GetPixel($x0 + $x, $y0 + $y)
        $mn[$x, $y] = [math]::Min($c.R, [math]::Min($c.G, $c.B))
      }
    }
    foreach ($mode in @(@('hard', 205, 1), @('hard', 215, 1), @('hard', 205, 2), @('soft', 190, 0), @('soft', 170, 0))) {
      foreach ($f in 3, 4) {
        $out = New-Object Drawing.Bitmap ($w * $f + 60), ($h * $f + 60)
        $g = [Drawing.Graphics]::FromImage($out); $g.Clear([Drawing.Color]::White)
        if ($mode[0] -eq 'hard') {
          for ($y = 0; $y -lt $h; $y++) { for ($x = 0; $x -lt $w; $x++) {
            if ($mn[$x, $y] -gt $mode[1]) { $g.FillRectangle([Drawing.Brushes]::Black, 30 + $x * $f, 30 + $y * $f, $f * (1 + $mode[2]), $f) } } }
        } else {
          $lo = $mode[1]
          $tmp = New-Object Drawing.Bitmap $w, $h
          for ($y = 0; $y -lt $h; $y++) { for ($x = 0; $x -lt $w; $x++) {
            $v = [int](255 - [math]::Max(0, [math]::Min(255, ($mn[$x, $y] - $lo) * 255 / (250 - $lo))))
            $tmp.SetPixel($x, $y, [Drawing.Color]::FromArgb($v, $v, $v)) } }
          $g.InterpolationMode = 'HighQualityBicubic'; $g.DrawImage($tmp, 30, 30, $w * $f, $h * $f); $tmp.Dispose()
        }
        $g.Dispose()
        $imgs += $out
      }
    }
  } finally { $src.Dispose() }
  $votes = @{}
  foreach ($out in $imgs) {
    $ms = New-Object IO.MemoryStream
    $out.Save($ms, [Drawing.Imaging.ImageFormat]::Bmp); $out.Dispose(); $ms.Position = 0
    $ras = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($ms)
    $dec = Wait-NteWinRT ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $sb = Wait-NteWinRT ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $res = Wait-NteWinRT ($script:NteOcr.RecognizeAsync($sb)) ([Windows.Media.Ocr.OcrResult])
    $sb.Dispose(); $ms.Dispose()
    $txt = (($res.Lines | ForEach-Object { $_.Text }) -join ' ') -replace '\s', ''
    $script:NteLastText += "[$txt]"   # 除錯用：最近一次 OCR 原文
    # 取開頭的「類數字」字元並校正常見錯字：T l I | ! → 1、O o → 0（實測「T5m」=15、「lOm」=10）；
    # 「m」常被讀成 rn / 、/ 「 / E 等，忽略其後內容
    if ($txt -match '^([0-9TlI|!Oo]{1,3})') {
      $digits = $Matches[1] -replace '[TlI|!]', '1' -replace '[Oo]', '0'
      if ($digits -match '^\d{1,2}$') {
        $v = [int]$digits
        if ($v -ge 1 -and $v -le 60) { $votes[$v] = 1 + [int]$votes[$v] }   # 副本場地不大，>60 視為誤讀
      }
    }
  }
  if ($votes.Count -eq 0) { return $null }
  $top = $votes.GetEnumerator() | Sort-Object @{ Expression = 'Value'; Descending = $true }, @{ Expression = 'Key'; Descending = $true } | Select-Object -First 1
  $script:NteLastVotes = ($votes.GetEnumerator() | ForEach-Object { "$($_.Key):$($_.Value)" }) -join ' '
  return [double]$top.Key
}

if ($Path) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $m = Find-NteMarker $Path
  if ($m) { $d = Read-NteDistance $Path $m.X $m.Y; "marker @ ($($m.X),$($m.Y)) score=$($m.Score) dist=$d  [$($sw.ElapsedMilliseconds) ms]" }
  else { "no marker  [$($sw.ElapsedMilliseconds) ms]" }
}
