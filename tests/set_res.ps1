# Change a display's resolution (no admin needed). Verifies by reading back the current mode.
# Usage: .\set_res.ps1 -Device '\\.\DISPLAY5' -Width 1920 -Height 1080
param(
  [string]$Device = '\\.\DISPLAY5',
  [int]$Width = 1920,
  [int]$Height = 1080,
  [switch]$List
)
$ErrorActionPreference = 'Stop'
if (-not ('Disp.Res' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Disp {
public static class Res {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
    public int dmFields;
    public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public short dmLogPixels;
    public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  public static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  public static extern int ChangeDisplaySettings(string deviceName, int flags, ref DEVMODE devMode, int extra, IntPtr para);
  const int ENUM_CURRENT_SETTINGS = -1;
  public static string List(string device) {
    var s = "";
    for (int i = 0; ; i++) {
      var dm = new DEVMODE(); dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
      if (!EnumDisplaySettings(device, i, ref dm)) break;
      s += dm.dmPelsWidth + "x" + dm.dmPelsHeight + " " + dm.dmBitsPerPel + "bit " + dm.dmDisplayFrequency + "Hz orient=" + dm.dmDisplayOrientation + "\n";
    }
    return s;
  }
  public static DEVMODE Current(string device) {
    var dm = new DEVMODE(); dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
    if (!EnumDisplaySettings(device, ENUM_CURRENT_SETTINGS, ref dm)) throw new Exception("EnumDisplaySettings failed for " + device);
    return dm;
  }
  public static string Set(string device, int w, int h) {
    var cur = Current(device);
    for (int i = 0; ; i++) {
      var dm = new DEVMODE(); dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
      if (!EnumDisplaySettings(device, i, ref dm)) break;
      if (dm.dmPelsWidth == w && dm.dmPelsHeight == h && dm.dmBitsPerPel == cur.dmBitsPerPel) {
        int r = ChangeDisplaySettings(device, 0, ref dm, 0, IntPtr.Zero);
        if (r != 0) return "ChangeDisplaySettings returned " + r + " (1=refresh rate locked, 2=cannot change, -1=bad mode)";
        var chk = Current(device);
        return "set " + device + " -> " + chk.dmPelsWidth + "x" + chk.dmPelsHeight + " @" + chk.dmDisplayFrequency + "Hz";
      }
    }
    return "mode " + w + "x" + h + " not found for " + device;
  }
}}
'@
}
if ($List) { [Disp.Res]::List($Device) } else { [Disp.Res]::Set($Device, $Width, $Height) }
