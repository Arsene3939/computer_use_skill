param([string]$Path)
# 鳴潮寶箱／回音之鑰標記圖示偵測：白色圓環（1080p 半徑約 20 px、環寬 2-3 px），環內一圈暗色間隙，中間白色寶箱圖案。
# 用法：. .\marker_finder.ps1 後呼叫 Find-MarkerIcon <png>；或直接 marker_finder.ps1 -Path <png> 印出結果。
if (-not ('WWMarker' -as [type])) {
  Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class WWMarker {
  // returns {x, y, score} of the best ring, or null
  public static int[] Find(string path) {
    using (var bmp = new Bitmap(path)) {
      int W = bmp.Width, H = bmp.Height;
      var data = bmp.LockBits(new Rectangle(0, 0, W, H), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
      int stride = data.Stride;
      byte[] px = new byte[stride * H];
      Marshal.Copy(data.Scan0, px, 0, px.Length);
      bmp.UnlockBits(data);
      double k = H / 1080.0;
      // 圓環只有 2-3 px 寬：必須逐像素掃描（每 2 px 取樣會剛好跳過環心而漏抓），每個角度容許半徑 ±1 px
      double rGap = 15.0 * k;
      double[] rr = { 18.5 * k, 19.5 * k, 20.5 * k };
      const int N = 32;
      int[,] ox = new int[3, N], oy = new int[3, N];
      int[] gx = new int[N], gy = new int[N];
      for (int i = 0; i < N; i++) {
        double a = 2 * Math.PI * i / N;
        for (int j = 0; j < 3; j++) { ox[j, i] = (int)Math.Round(Math.Cos(a) * rr[j]); oy[j, i] = (int)Math.Round(Math.Sin(a) * rr[j]); }
        gx[i] = (int)Math.Round(Math.Cos(a) * rGap);  gy[i] = (int)Math.Round(Math.Sin(a) * rGap);
      }
      int m = (int)(rr[2] + 3);
      int bestS = 0, bx = -1, by = -1;
      {
        int x0 = m, x1 = W - m, y0 = m, y1 = H - m;
        for (int y = y0; y < y1; y++) {
          for (int x = x0; x < x1; x++) {
            // HUD 排除區（1080p 座標）：頂列圖示、右側隊伍頭像、底部技能列、左上小地圖＋任務欄
            double X = x / k, Y = y / k;
            if (Y < 140 || Y > 900 || X > 1700 || (X < 280 && Y < 340)) continue;
            int ring = 0, miss = 0;
            // 先檢查每隔 4 個角度的 8 點，快速淘汰
            for (int pass = 0; pass < 2 && miss <= 6; pass++) {
              for (int i = 0; i < N; i++) {
                if (((i % 4) == 0) != (pass == 0)) continue;
                bool hit = false;
                for (int j = 0; j < 3 && !hit; j++) {
                  int o = (y + oy[j, i]) * stride + (x + ox[j, i]) * 3;
                  int b = px[o], g = px[o + 1], r = px[o + 2];
                  int mx = Math.Max(r, Math.Max(g, b)), mn = Math.Min(r, Math.Min(g, b));
                  if (mx > 175 && mx - mn < 45) hit = true;
                }
                if (hit) ring++; else if (++miss > 6) break;
              }
            }
            if (ring < 26) continue;
            // 環內間隙用「相對對比」判斷（比環上最亮處暗 70 以上），不寫死絕對亮度，
            // 以免亮背景透過半透明底色時漏抓
            int ringMax = 0;
            for (int i = 0; i < N; i++) {
              int o = (y + oy[1, i]) * stride + (x + ox[1, i]) * 3;
              int v = (px[o] + px[o + 1] + px[o + 2]) / 3;
              if (v > ringMax) ringMax = v;
            }
            // 另外逐角度比較「環上（3 個半徑取最亮）」與「同角度環內間隙」：真圓環每個角度都有明顯亮暗差。
            // 只用 ringMax 會被「均勻淡色天空＋環上剛好 1 個亮點」騙過（實測淡紫天空 161,151,180 誤判 64 分）。
            int gap = 0, contrast = 0;
            for (int i = 0; i < N; i++) {
              int o = (y + gy[i]) * stride + (x + gx[i]) * 3;
              int v = (px[o] + px[o + 1] + px[o + 2]) / 3;
              if (v < ringMax - 70) gap++;
              int rv = 0;
              for (int j = 0; j < 3; j++) {
                int q = (y + oy[j, i]) * stride + (x + ox[j, i]) * 3;
                int t = (px[q] + px[q + 1] + px[q + 2]) / 3;
                if (t > rv) rv = t;
              }
              if (rv - v >= 45) contrast++;
            }
            if (gap < 22 || contrast < 22) continue;
            int s = ring + gap;
            if (s > bestS) { bestS = s; bx = x; by = y; }
          }
        }
      }
      // 真標記實測分數 62-64；其他遊戲畫面的圓形 UI 曾出現 48 分的誤判
      if (bx < 0 || bestS < 56) return null;
      return new int[] { bx, by, bestS };
    }
  }
}
'@
}

# 讀圖示下方的「N米」距離字：只保留近純白像素（白字）→ 黑字白底、放大 3 倍後 Windows OCR。
# 直接對螢幕 OCR 時，白字疊在角色淺色頭髮／亮背景上常讀不到；二值化可濾掉偏黃的頭髮與彩色背景。
function Initialize-WWOcr {
  if ($script:WWOcr) { return }
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
  $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
  $script:WWAsTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } |
    Select-Object -First 1
  $eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
  if (-not $eng) {
    $lang = [Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages | Select-Object -First 1
    if ($lang) { $eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang) }
  }
  $script:WWOcr = $eng
}
function Wait-WWWinRT($op, [type]$t, [int]$timeoutMs = 10000) {
  $task = $script:WWAsTask.MakeGenericMethod($t).Invoke($null, @($op))
  if (-not $task.Wait($timeoutMs)) { return $null }
  return $task.Result
}

# 回傳距離（double）或 $null。$ix/$iy 為圖示中心（截圖座標）
function Try-WWOneOcr {
  if ($script:WWOneOcrChecked) { return $script:WWOneOcrReady }
  $script:WWOneOcrChecked = $true
  $script:WWOneOcrReady = $false
  try {
    $rootDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    if (-not ('CU.OneOcr' -as [type])) {
      $dll = Join-Path $rootDir 'bin\cu_native.dll'
      if (Test-Path $dll) { Add-Type -Path $dll }
    }
    if (('CU.OneOcr' -as [type]) -and [CU.OneOcr]::Init($rootDir)) {
      $script:WWOneOcrReady = $true
    } elseif ('CU.OneOcr' -as [type]) {
      [Console]::Error.WriteLine("[OCR FALLBACK] WW marker_finder: OneOCR unavailable ($([CU.OneOcr]::LastError)); using Windows.Media.Ocr")
    }
  } catch { }
  return $script:WWOneOcrReady
}

function Read-MarkerDistance([string]$png, [int]$ix, [int]$iy) {
  Add-Type -AssemblyName System.Drawing
  $src = [Drawing.Bitmap]::FromFile($png)
  $imgs = @()
  try {
    if (Try-WWOneOcr) {
      try {
        $k = $src.Height / 1080.0
        $w = [int](150 * $k); $h = [int](40 * $k)
        $x0 = [math]::Max(0, $ix - [int]($w / 2)); $y0 = [math]::Max(0, $iy + [int](24 * $k))
        $w = [math]::Min($w, $src.Width - $x0); $h = [math]::Min($h, $src.Height - $y0)
        if ($w -lt 4 -or $h -lt 4) { return $null }
        $rect = New-Object Drawing.Rectangle $x0, $y0, $w, $h
        $crop = $src.Clone($rect, $src.PixelFormat)
        try {
          $lines = [CU.OneOcr]::Recognize($crop)
          $txt = (($lines | ForEach-Object { $_.Text }) -join ' ') -replace '\s', ''
          if ($txt -match '(\d{1,3}(?:\.\d)?)(?:米|m)') {
            return [double]$Matches[1]
          }
          # OneOCR ran cleanly on the raw crop without throwing -> skip legacy binarized Windows.Media.Ocr
          return $null
        } finally { $crop.Dispose() }
      } catch { }
    }
    Initialize-WWOcr
    if (-not $script:WWOcr) { return $null }
    $k = $src.Height / 1080.0
    # 從圓環下緣（半徑約 21）之下開始裁，避免環的弧線干擾 OCR
    $w = [int](150 * $k); $h = [int](40 * $k)
    $x0 = [math]::Max(0, $ix - [int]($w / 2)); $y0 = [math]::Max(0, $iy + [int](24 * $k))
    $w = [math]::Min($w, $src.Width - $x0); $h = [math]::Min($h, $src.Height - $y0)
    if ($w -lt 4 -or $h -lt 4) { return $null }
    # 兩份二值圖：原樣 + 水平加粗 1 px。「1」筆畫只有 2 px 寬，OCR 常漏讀（「12米」→「2米」），
    # 漏讀只會讓數字變小，所以兩份都讀、取較大值。
    $f = 3
    foreach ($bold in 0, 1) {
      $out = New-Object Drawing.Bitmap ($w * $f + 40), ($h * $f + 40)
      $g = [Drawing.Graphics]::FromImage($out); $g.Clear([Drawing.Color]::White); $g.Dispose()
      for ($y = 0; $y -lt $h; $y++) {
        for ($x = 0; $x -lt $w; $x++) {
          $c = $src.GetPixel($x0 + $x, $y0 + $y)
          $mn = [math]::Min($c.R, [math]::Min($c.G, $c.B))
          if ($mn -gt 215) {
            for ($dy = 0; $dy -lt $f; $dy++) { for ($dx = 0; $dx -lt $f * (1 + $bold); $dx++) { $out.SetPixel(20 + $x * $f + $dx, 20 + $y * $f + $dy, [Drawing.Color]::Black) } }
          }
        }
      }
      $imgs += $out
    }
  } finally { $src.Dispose() }
  $best = $null
  foreach ($out in $imgs) {
    $ms = New-Object IO.MemoryStream
    $out.Save($ms, [Drawing.Imaging.ImageFormat]::Bmp); $out.Dispose(); $ms.Position = 0
    $ras = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($ms)
    $dec = Wait-WWWinRT ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $sb = Wait-WWWinRT ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $res = Wait-WWWinRT ($script:WWOcr.RecognizeAsync($sb)) ([Windows.Media.Ocr.OcrResult])
    $sb.Dispose(); $ms.Dispose()
    $txt = (($res.Lines | ForEach-Object { $_.Text }) -join ' ') -replace '\s', ''
    if ($txt -match '(\d{1,3}(?:\.\d)?)(?:米|m)') {
      $v = [double]$Matches[1]
      if ($null -eq $best -or $v -gt $best) { $best = $v }
    }
  }
  return $best
}

function Find-MarkerIcon([string]$png) {
  $r = [WWMarker]::Find($png)
  if ($null -eq $r) { return $null }
  return [pscustomobject]@{ X = $r[0]; Y = $r[1]; Score = $r[2] }
}

if ($Path) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $m = Find-MarkerIcon $Path
  if ($m) { "marker @ ($($m.X),$($m.Y)) score=$($m.Score)  [$($sw.ElapsedMilliseconds) ms]" } else { "no marker  [$($sw.ElapsedMilliseconds) ms]" }
}
