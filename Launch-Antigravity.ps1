# Requires Windows PowerShell 5.1 or later on Windows.
[CmdletBinding()]
param(
    [string]$AntigravityPath,
    [ValidateRange(1, 65535)][int]$ProxyPort = 10808,
    [ValidateRange(1, 120)][int]$WindowTimeoutSeconds = 30,
    [switch]$NoDialog,
    [switch]$Diagnose,
    [switch]$LibraryOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Resolve-AntigravityPath {
    param([string]$ExplicitPath)
    if ($ExplicitPath) {
        $resolved = (Resolve-Path -LiteralPath $ExplicitPath -ErrorAction Stop).ProviderPath
        if (!(Test-Path -LiteralPath $resolved -PathType Leaf) -or
            [IO.Path]::GetFileName($resolved) -ine 'Antigravity.exe') {
            throw 'AntigravityPath must point to Antigravity.exe.'
        }
        return $resolved
    }
    if ($env:ANTIGRAVITY_PATH) { return Resolve-AntigravityPath $env:ANTIGRAVITY_PATH }

    $candidates = [Collections.Generic.List[string]]::new()
    foreach ($base in @($env:LOCALAPPDATA, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (!$base) { continue }
        $candidates.Add((Join-Path $base 'Antigravity\Antigravity.exe'))
        $candidates.Add((Join-Path $base 'Programs\Antigravity\Antigravity.exe'))
    }
    foreach ($hive in @('HKCU:', 'HKLM:')) {
        foreach ($branch in @('Software', 'Software\WOW6432Node')) {
            $appKey = "$hive\$branch\Microsoft\Windows\CurrentVersion\App Paths\Antigravity.exe"
            if (Test-Path -LiteralPath $appKey) {
                $value = (Get-Item -LiteralPath $appKey).GetValue('')
                if ($value) { $candidates.Add(([string]$value).Trim('"')) }
            }
            $uninstall = "$hive\$branch\Microsoft\Windows\CurrentVersion\Uninstall"
            foreach ($key in @(Get-ChildItem -LiteralPath $uninstall -ErrorAction SilentlyContinue)) {
                if ([string]$key.GetValue('DisplayName') -notmatch '^Antigravity(?:\s|$)') { continue }
                $location = $key.GetValue('InstallLocation')
                if ($location) { $candidates.Add((Join-Path $location 'Antigravity.exe')) }
            }
        }
    }
    foreach ($name in @('Antigravity.exe', 'antigravity.cmd')) {
        foreach ($command in @(Get-Command $name -CommandType Application -ErrorAction SilentlyContinue)) {
            if ($name -like '*.exe') { $candidates.Add($command.Source) }
            else { $candidates.Add((Join-Path (Split-Path (Split-Path $command.Source -Parent) -Parent) 'Antigravity.exe')) }
        }
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).ProviderPath
        }
    }
    throw 'Antigravity.exe was not found. Pass -AntigravityPath or set ANTIGRAVITY_PATH to its full path.'
}

function Write-LauncherLog {
    param([string]$Message)
    try {
        $logDir = Join-Path $env:LOCALAPPDATA 'AntigravityProxyLauncher'
        [void][IO.Directory]::CreateDirectory($logDir)
        $logFile = Join-Path $logDir 'launcher.log'
        if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).Length -gt 1MB) {
            Move-Item -LiteralPath $logFile -Destination "$logFile.old" -Force
        }
        Add-Content -LiteralPath $logFile -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message" -Encoding UTF8
    } catch { Write-Verbose "Could not write launcher log: $_" }
}

function Show-LauncherError {
    param([string]$Message, [switch]$Silent)
    Write-LauncherLog "ERROR: $Message"
    if (!$Silent) {
        try {
            Add-Type -AssemblyName System.Windows.Forms
            [void][Windows.Forms.MessageBox]::Show($Message, 'Antigravity proxy launcher', 'OK', 'Error')
        } catch { Write-Warning $Message }
    }
    Write-Error -Message $Message -ErrorAction Continue
}

function Initialize-WindowApi {
    if ('AntigravityLauncher.WindowApi' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace AntigravityLauncher {
    public static class WindowApi {
        private delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr param);
        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr param);
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hwnd);
        [DllImport("user32.dll")] private static extern int GetWindowTextLength(IntPtr hwnd);
        [DllImport("user32.dll")] private static extern bool ShowWindowAsync(IntPtr hwnd, int command);
        [DllImport("user32.dll")] private static extern bool BringWindowToTop(IntPtr hwnd);
        [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hwnd);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] private static extern bool AttachThreadInput(uint from, uint to, bool attach);
        [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
        [DllImport("user32.dll")] private static extern bool FlashWindow(IntPtr hwnd, bool invert);
        public static IntPtr FindWindow(int[] processIds) {
            var ids = new HashSet<int>(processIds);
            IntPtr found = IntPtr.Zero;
            EnumWindows(delegate(IntPtr hwnd, IntPtr unused) {
                uint pid;
                GetWindowThreadProcessId(hwnd, out pid);
                if (ids.Contains((int)pid) && IsWindowVisible(hwnd) && GetWindowTextLength(hwnd) > 0) {
                    found = hwnd;
                    return false;
                }
                return true;
            }, IntPtr.Zero);
            return found;
        }
        public static bool Activate(IntPtr hwnd) {
            if (IsIconic(hwnd)) ShowWindowAsync(hwnd, 9); // SW_RESTORE
            uint unused;
            uint current = GetCurrentThreadId();
            uint foreground = GetWindowThreadProcessId(GetForegroundWindow(), out unused);
            uint target = GetWindowThreadProcessId(hwnd, out unused);
            bool joinedForeground = false, joinedTarget = false;
            try {
                if (foreground != 0 && foreground != current)
                    joinedForeground = AttachThreadInput(current, foreground, true);
                if (target != current && target != foreground)
                    joinedTarget = AttachThreadInput(current, target, true);
                BringWindowToTop(hwnd);
                SetForegroundWindow(hwnd);
            } finally {
                if (joinedTarget) AttachThreadInput(current, target, false);
                if (joinedForeground) AttachThreadInput(current, foreground, false);
            }
            return GetForegroundWindow() == hwnd;
        }
        public static void Notify(IntPtr hwnd) { FlashWindow(hwnd, true); }
    }
}
'@
}

function Get-AntigravityProcesses {
    param([string]$ExePath)
    $matching = @()
    $uninspectable = @()
    foreach ($process in @(Get-Process -Name Antigravity -ErrorAction SilentlyContinue)) {
        try {
            if ($process.Path -ieq $ExePath) { $matching += $process }
            elseif (!$process.Path) { $uninspectable += $process.Id }
        } catch { $uninspectable += $process.Id }
    }
    if ($matching.Count -eq 0 -and $uninspectable.Count -gt 0) {
        throw 'Antigravity processes exist but their paths cannot be inspected. Use the same Windows account and privilege level; no new instance was started.'
    }
    $matching
}

function Wait-AntigravityWindow {
    param([string]$ExePath, [int]$TimeoutSeconds)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        $processes = @(Get-AntigravityProcesses $ExePath)
        if ($processes.Count -gt 0) {
            $handle = [AntigravityLauncher.WindowApi]::FindWindow([int[]]@($processes | ForEach-Object { $_.Id }))
            if ($handle -ne [IntPtr]::Zero) { return $handle }
        }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $deadline)
    throw 'No Antigravity window appeared before the timeout. Check launcher.log; if only background processes remain, fully exit Antigravity and retry.'
}

function Test-LocalProxy {
    param([int]$Port)
    $client = [Net.Sockets.TcpClient]::new()
    try {
        $task = $client.ConnectAsync('127.0.0.1', $Port)
        if (!$task.Wait(2000) -or !$client.Connected) { throw 'Connection timed out.' }
    } catch {
        throw "Cannot connect to v2rayN at 127.0.0.1:$Port. Start v2rayN, select a working node, and enable its HTTP/mixed inbound on this port. Details: $_"
    } finally { $client.Dispose() }
}

function Get-AntigravityWslProxy {
    param([int]$Port, [string]$StatePath = (Join-Path $env:APPDATA 'Antigravity\wsl_state.json'))
    if (!(Test-Path -LiteralPath $StatePath -PathType Leaf)) { return }
    $state = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json
    $distroProperty = if ($null -ne $state) { $state.PSObject.Properties['distro'] }
    if (!$distroProperty -or [string]::IsNullOrWhiteSpace([string]$distroProperty.Value)) { return }
    $distro = [string]$distroProperty.Value
    if ($distro -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$') {
        throw 'Invalid Antigravity WSL distribution name.'
    }
    $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
    $routes = @(& $wsl -d $distro --exec ip -4 route show default 2>$null)
    if ($LASTEXITCODE -ne 0) { throw "Cannot read the network route for $distro." }
    foreach ($route in $routes) {
        if ($route -notmatch '^\s*default\s+via\s+((?:[0-9]{1,3}\.){3}[0-9]{1,3})(?:\s|$)') { continue }
        $gateway = $Matches[1]
        $local = @(Get-NetIPAddress -AddressFamily IPv4 -IPAddress $gateway -ErrorAction SilentlyContinue |
            Where-Object { $_.InterfaceAlias -like 'vEthernet (WSL*' })
        if ($local.Count -gt 0) { return ('http://{0}:{1}' -f $gateway, $Port) }
    }
    throw "No Windows-owned WSL NAT gateway was found for $distro; proxy was not forwarded."
}

function New-AntigravityStartInfo {
    param([string]$ExePath, [int]$Port)
    $proxy = "http://127.0.0.1:$Port"
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $ExePath
    $info.WorkingDirectory = Split-Path $ExePath -Parent
    $info.UseShellExecute = $false
    # Preserve only the existing PowerTools switch for this exact installation.
    $menu = Join-Path ([Environment]::GetFolderPath('Programs')) 'Antigravity.lnk'
    if (Test-Path -LiteralPath $menu) {
        $entry = (New-Object -ComObject WScript.Shell).CreateShortcut($menu)
        $keepDebugPort = $entry.TargetPath -eq $ExePath -and $entry.Arguments -match '(?:^|\s)--remote-debugging-port=0(?:\s|$)'
    } else { $keepDebugPort = $false }
    $info.Arguments = "--proxy-server=$proxy --proxy-bypass-list=`"localhost;127.0.0.1;[::1]`""
    if ($keepDebugPort) { $info.Arguments += ' --remote-debugging-port=0' }
    # These are child-process settings; the parent and persistent user/system environment stay intact.
    foreach ($name in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy')) {
        $info.EnvironmentVariables[$name] = $proxy
    }
    foreach ($name in @('NO_PROXY', 'no_proxy')) { $info.EnvironmentVariables[$name] = 'localhost,127.0.0.1,::1' }
    # Discard inherited runtime/preload/CLI routing from terminals, IDEs or accelerators.
    foreach ($name in @('ELECTRON_RUN_AS_NODE', 'NODE_OPTIONS', 'NODE_PATH', 'VSCODE_IPC_HOOK_CLI', 'VSCODE_CWD')) {
        $info.EnvironmentVariables.Remove($name)
    }
    # gRPC clients use their own proxy environment keys (case matters on some runtimes).
    foreach ($name in @('grpc_proxy', 'GRPC_PROXY')) { $info.EnvironmentVariables[$name] = $proxy }
    foreach ($name in @('no_grpc_proxy', 'NO_GRPC_PROXY')) { $info.EnvironmentVariables[$name] = 'localhost,127.0.0.1,::1' }
    # Keep Chromium and Windows clients on loopback. Antigravity 2.39
    # forwards a non-loopback AGY_PROXY_URL to its WSL language server.
    $info.EnvironmentVariables['AGY_PROXY_URL'] = $proxy
    $wslProxy = Get-AntigravityWslProxy -Port $Port
    if ($wslProxy) {
        $info.EnvironmentVariables['AGY_PROXY_URL'] = $wslProxy
        $info.EnvironmentVariables['grpc_proxy'] = $wslProxy
        # Antigravity forwards these non-loopback variables into WSL.
        # OAuth's HTTP client uses the standard proxy variables.
        foreach ($name in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy')) {
            $info.EnvironmentVariables[$name] = $wslProxy
        }
    }
    return $info
}

function Test-ProxyTunnel {
    param([int]$Port)
    # Read-only network probe: validates HTTP CONNECT and verified TLS, not just an open port.
    $client = [Net.Sockets.TcpClient]::new()
    $tls = $null
    try {
        if (!$client.ConnectAsync('127.0.0.1', $Port).Wait(3000)) { throw 'Proxy connection timed out.' }
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        $stream.WriteTimeout = 5000
        $request = [Text.Encoding]::ASCII.GetBytes("CONNECT www.google.com:443 HTTP/1.1`r`nHost: www.google.com:443`r`n`r`n")
        $stream.Write($request, 0, $request.Length)
        $header = ''
        while (!$header.EndsWith("`r`n`r`n")) {
            $value = $stream.ReadByte()
            if ($value -lt 0 -or $header.Length -ge 16384) { throw 'Invalid or incomplete HTTP proxy response.' }
            $header += [char]$value
        }
        $status = ($header -split "`r`n")[0]
        if ($status -notmatch '^HTTP/1\.[01] 200(?: |$)') { throw "HTTP CONNECT failed: $status" }
        $tls = [Net.Security.SslStream]::new($stream, $false)
        $pending = $tls.BeginAuthenticateAsClient('www.google.com', $null, $null)
        try {
            if (!$pending.AsyncWaitHandle.WaitOne(8000)) { throw 'TLS handshake timed out through proxy.' }
            $tls.EndAuthenticateAsClient($pending)
        } finally { $pending.AsyncWaitHandle.Close() }
        'HTTP CONNECT and certificate-verified TLS to www.google.com:443 succeeded.'
    } finally {
        if ($tls) { $tls.Dispose() }
        $client.Dispose()
    }
}

function Set-AntigravityForeground {
    param([IntPtr]$Handle, [string]$ExePath)
    if ([AntigravityLauncher.WindowApi]::Activate($Handle)) { return }
    $shell = New-Object -ComObject WScript.Shell
    try {
        foreach ($process in @(Get-AntigravityProcesses $ExePath)) { [void]$shell.AppActivate($process.Id) }
    } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
    Start-Sleep -Milliseconds 100
    if (![AntigravityLauncher.WindowApi]::Activate($Handle)) {
        [AntigravityLauncher.WindowApi]::Notify($Handle)
        Write-LauncherLog 'Windows refused foreground activation; the taskbar button was flashed.'
    }
}

if ($LibraryOnly) { return }

$mutex = $null
$ownsMutex = $false
try {
    $exe = Resolve-AntigravityPath $AntigravityPath
    if ($Diagnose) {
        Write-Output "Executable: $exe"
        Write-Output "Proxy: http://127.0.0.1:$ProxyPort"
        Write-Output "Matching running processes: $(@(Get-AntigravityProcesses $exe).Count)"
        Test-LocalProxy $ProxyPort
        Test-ProxyTunnel $ProxyPort
        $wslProxy = Get-AntigravityWslProxy -Port $ProxyPort
        if ($wslProxy) { Write-Output "WSL backend proxy: $wslProxy" }
        Write-Output 'Diagnostics only: no application was started, stopped or activated.'
        exit 0
    }
    # A session-local lock prevents rapid double clicks from launching competing instances.
    $mutex = [Threading.Mutex]::new($false, 'Local\AntigravityProxyLauncher')
    try { $ownsMutex = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
    if (!$ownsMutex) { Write-LauncherLog 'Another launcher is already handling this request.'; exit 0 }

    Initialize-WindowApi
    if (@(Get-AntigravityProcesses $exe).Count -gt 0) {
        Write-LauncherLog 'Existing application detected; activating it without changing its proxy.'
        Set-AntigravityForeground (Wait-AntigravityWindow $exe $WindowTimeoutSeconds) $exe
    } else {
        Test-LocalProxy $ProxyPort
        $info = New-AntigravityStartInfo $exe $ProxyPort
        $process = [Diagnostics.Process]::Start($info)
        Write-LauncherLog "Launched PID $($process.Id) using http://127.0.0.1:$ProxyPort"
        $process.Dispose()
        Set-AntigravityForeground (Wait-AntigravityWindow $exe $WindowTimeoutSeconds) $exe
    }
} catch {
    Show-LauncherError ([string]$_) -Silent:$NoDialog
    exit 1
} finally {
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}
