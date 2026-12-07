# Force Chromium/CEF accessibility on for a window's render widget, then re-walk the UIA tree.
param([string]$Title = 'HoYoPlay')
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase
Add-Type -Path (Join-Path $PSScriptRoot '..\bin\cu_native.dll')
if (-not ('CU.Probe' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
namespace CU {
public static class Probe {
  public delegate bool EnumChildProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumChildProc cb, IntPtr l);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint ms, out IntPtr res);
  public static List<IntPtr> Children(IntPtr parent) {
    var list = new List<IntPtr>();
    EnumChildWindows(parent, delegate (IntPtr h, IntPtr l) { list.Add(h); return true; }, IntPtr.Zero);
    return list;
  }
  public static string ClassOf(IntPtr h) {
    var sb = new StringBuilder(256); GetClassName(h, sb, 256); return sb.ToString();
  }
  // WM_GETOBJECT = 0x003D; UiaRootObjectId = -25; OBJID_CLIENT = -4. flags SMTO_NORMAL=0, 2s timeout.
  public static string EnableA11y(IntPtr hwnd) {
    IntPtr r1, r2;
    SendMessageTimeout(hwnd, 0x003D, IntPtr.Zero, new IntPtr(-25), 0, 2000, out r1);
    SendMessageTimeout(hwnd, 0x003D, IntPtr.Zero, new IntPtr(-4), 0, 2000, out r2);
    return "uia=" + r1.ToInt64() + " msaa=" + r2.ToInt64();
  }
}}
'@
}
[CU.Native]::InitDpi()
$w = [CU.Uia]::Windows() | Where-Object { $_.Title -like "*$Title*" } | Select-Object -First 1
"hunting '$Title' hwnd=$($w.Hwnd)"
$root = [IntPtr]$w.Hwnd
foreach ($c in [CU.Probe]::Children($root)) {
  $cls = [CU.Probe]::ClassOf($c)
  if ($cls -match 'Chrome_RenderWidgetHostHWND|Chrome_LegacyWindow|Chrome_WidgetWin') {
    "$cls -> WM_GETOBJECT: $([CU.Probe]::EnableA11y($c))"
  }
}
Start-Sleep -Seconds 2
$el = [System.Windows.Automation.AutomationElement]::FromHandle($root)
$all = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
"descendants after enabling: $($all.Count)"
$all | Where-Object { $_.Current.Name -ne '' } | Select-Object -First 30 | ForEach-Object {
  "  {0} '{1}' rect={2}" -f $_.Current.ControlType.ProgrammaticName.Replace('ControlType.',''), $_.Current.Name, $_.Current.BoundingRectangle
}
