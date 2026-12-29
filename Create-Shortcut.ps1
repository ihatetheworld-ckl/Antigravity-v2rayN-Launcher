[CmdletBinding()]
param(
    [string]$AntigravityPath,
    [ValidateRange(1, 65535)][int]$ProxyPort = 10808,
    [string]$DesktopDirectory,
    [switch]$NoDialog
)

$ErrorActionPreference = 'Stop'
$silent = $NoDialog
try {
    $source = Join-Path $PSScriptRoot 'Launch-Antigravity.ps1'
    if (!(Test-Path -LiteralPath $source -PathType Leaf)) { throw "Missing launcher: $source" }
    # Capture setup parameters before dot-sourcing the shared library.
    $requestedExe = $AntigravityPath
    $requestedPort = $ProxyPort
    $silent = $NoDialog
    . $source -LibraryOnly
    $exe = Resolve-AntigravityPath $requestedExe
    $installDir = Join-Path $env:LOCALAPPDATA 'AntigravityProxyLauncher'
    [void][IO.Directory]::CreateDirectory($installDir)
    $installedScript = Join-Path $installDir 'Launch-Antigravity.ps1'
    if ([IO.Path]::GetFullPath($source) -ine [IO.Path]::GetFullPath($installedScript)) {
        Copy-Item -LiteralPath $source -Destination $installedScript -Force
    }
    $desktop = if ($DesktopDirectory) {
        (Resolve-Path -LiteralPath $DesktopDirectory).ProviderPath
    } else {
        [Environment]::GetFolderPath('DesktopDirectory')
    }
    if (!$desktop -or !(Test-Path -LiteralPath $desktop -PathType Container)) { throw 'The desktop directory could not be found.' }
    $shortcutPath = Join-Path $desktop 'Antigravity (v2rayN).lnk'
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $null
    try {
        $shortcut = $shell.CreateShortcut($shortcutPath)
        $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $shortcut.Arguments = "-NoLogo -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$installedScript`" -ProxyPort $requestedPort"
        # Default shortcuts re-discover the app after upgrades; explicit custom paths stay pinned.
        if ($requestedExe) { $shortcut.Arguments += " -AntigravityPath `"$exe`"" }
        $shortcut.WorkingDirectory = $installDir
        $shortcut.IconLocation = "$exe,0"
        $shortcut.Description = "Launch Antigravity through v2rayN (127.0.0.1:$requestedPort), or activate its existing window."
        $shortcut.WindowStyle = 7
        $shortcut.Save()
    } finally {
        if ($shortcut) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) }
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
    }
    Write-LauncherLog "Created desktop shortcut: $shortcutPath"
    Write-Output "Created: $shortcutPath"
    if (!$silent) {
        Add-Type -AssemblyName System.Windows.Forms
        [void][Windows.Forms.MessageBox]::Show("Shortcut created:`r`n$shortcutPath`r`n`r`nStart v2rayN before launching Antigravity.", 'Antigravity proxy launcher', 'OK', 'Information')
    }
} catch {
    if (Get-Command Show-LauncherError -ErrorAction SilentlyContinue) {
        Show-LauncherError ([string]$_) -Silent:($NoDialog -or $silent)
    } else {
        Write-Error -Message ([string]$_) -ErrorAction Continue
        if (!$NoDialog) {
            Add-Type -AssemblyName System.Windows.Forms
            [void][Windows.Forms.MessageBox]::Show([string]$_, 'Antigravity proxy launcher', 'OK', 'Error')
        }
    }
    exit 1
}
