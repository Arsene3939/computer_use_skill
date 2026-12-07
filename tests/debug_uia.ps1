# Debug helper: walk one window with raw UIA (no cache) to see what the tree looks like
param([string]$Title = 'Paint')
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase
Add-Type -Path (Join-Path $PSScriptRoot '..\bin\cu_native.dll')
[CU.Native]::InitDpi()
$w = [CU.Uia]::Windows() | Where-Object { $_.Title -like "*$Title*" } | Select-Object -First 1
"window: $($w.Title) hwnd=$($w.Hwnd)"
$root = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$w.Hwnd)
"root: $($root.Current.Name) / $($root.Current.ControlType.ProgrammaticName)"
$all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
"descendants: $($all.Count)"
$all | Select-Object -First 15 | ForEach-Object { "  {0} '{1}' off={2} rect={3}" -f $_.Current.ControlType.ProgrammaticName, $_.Current.Name, $_.Current.IsOffscreen, $_.Current.BoundingRectangle }
try { $r = [CU.Uia]::Collect($Title, $false); "Collect -> $($r.Count)"; [CU.Uia]::LastDebug } catch { "Collect threw: $_" }
