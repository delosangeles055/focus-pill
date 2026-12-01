# Builds Focus.exe (a tiny host that runs focus.ps1 so the taskbar shows "Focus" with its own icon).
# Uses the C# compiler that ships with Windows (.NET Framework 4.x); nothing to install.
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
$sma = [System.Management.Automation.PSObject].Assembly.Location

$ico = Join-Path $here 'focus.ico'
if (-not (Test-Path $ico)) {
    & powershell -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $here 'tools\make_icon.ps1') `
        -OutIco $ico -PreviewPng (Join-Path $env:TEMP 'focus_icon_preview.png')
}

& $csc /nologo /target:winexe /out:"$here\Focus.exe" /win32icon:"$ico" /reference:"$sma" "$here\src\Focus.cs"
if ($LASTEXITCODE -ne 0) { throw "csc failed ($LASTEXITCODE)" }
Write-Host "Built $here\Focus.exe"
