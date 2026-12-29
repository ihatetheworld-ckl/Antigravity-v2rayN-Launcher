[CmdletBinding()]
param([switch]$Integration)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
$testRoot = Join-Path $projectRoot ('.launcher-test-' + [Guid]::NewGuid().ToString('N'))
$savedLocalAppData = $env:LOCALAPPDATA
$savedRoaming = $env:APPDATA
$savedExplicitPath = $env:ANTIGRAVITY_PATH
$listener = $null
$fixtureExe = $null

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (!$Condition) { throw $Message }
    Write-Output "PASS: $Message"
}

function Invoke-TestScript {
    param([string]$ScriptPath, [string]$ExtraArguments)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $start.Arguments = "-NoProfile -STA -ExecutionPolicy Bypass -File `"$ScriptPath`" $ExtraArguments"
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.WindowStyle = 'Hidden'
    $child = [Diagnostics.Process]::Start($start)
    try {
        if (!$child.WaitForExit(20000)) { $child.Kill(); throw 'Test script timed out.' }
        return $child.ExitCode
    } finally { $child.Dispose() }
}

try {
    [void][IO.Directory]::CreateDirectory($testRoot)
    $env:LOCALAPPDATA = $testRoot
    $env:APPDATA = $testRoot
    $env:ANTIGRAVITY_PATH = $null
    foreach ($file in @(Get-ChildItem -LiteralPath $projectRoot -Filter '*.ps1')) {
        $tokens = $null
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        Assert-True ($errors.Count -eq 0) "Parse $($file.Name)"
    }
    . (Join-Path $projectRoot 'Launch-Antigravity.ps1') -LibraryOnly
    # A path with spaces exercises all command-line and shortcut quoting.
    $fixtureDir = Join-Path $testRoot 'Mock App With Spaces'
    [void][IO.Directory]::CreateDirectory($fixtureDir)
    $fixtureExe = Join-Path $fixtureDir 'Antigravity.exe'
    $fixtureCode = @'
using System;
using System.IO;
using System.Windows.Forms;
using System.Runtime.InteropServices;
public static class LauncherFixture {
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hwnd, int command);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    [STAThread] public static void Main(string[] args) {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        File.WriteAllLines(Path.Combine(dir, "launch.txt"), new [] {
            Environment.GetEnvironmentVariable("HTTP_PROXY") ?? "",
            Environment.GetEnvironmentVariable("HTTPS_PROXY") ?? "",
            Environment.GetEnvironmentVariable("ALL_PROXY") ?? "",
            Environment.GetEnvironmentVariable("NO_PROXY") ?? "",
            String.Join("\n", args)
        });
        var form = new Form { Text = "Antigravity launcher TEST", Width = 320, Height = 120 };
        Application.Run(form);
    }
}
'@
    Add-Type -TypeDefinition $fixtureCode -ReferencedAssemblies System.Windows.Forms,System.Drawing -OutputAssembly $fixtureExe -OutputType WindowsApplication
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes($fixtureExe))
    Assert-True ((Resolve-AntigravityPath $fixtureExe) -eq $fixtureExe) 'Resolve custom executable path with spaces'
    $invalidRejected = $false
    try { [void](Resolve-AntigravityPath (Join-Path $testRoot 'missing.exe')) } catch { $invalidRejected = $true }
    Assert-True $invalidRejected 'Reject missing executable'

    $beforeProxy = $env:HTTP_PROXY
    $startInfo = New-AntigravityStartInfo $fixtureExe 10808
    Assert-True (!$startInfo.UseShellExecute) 'Direct executable launch'
    Assert-True ($startInfo.EnvironmentVariables['AGY_PROXY_URL'] -eq 'http://127.0.0.1:10808') 'Native proxy URL'
    & {
        function Get-AntigravityWslProxy { param($Port) "http://172.20.0.1:$Port" }
        $backend = New-AntigravityStartInfo $fixtureExe 10808
        foreach ($key in 'grpc_proxy','AGY_PROXY_URL','HTTPS_PROXY') {
            Assert-True ($backend.EnvironmentVariables[$key] -eq 'http://172.20.0.1:10808') "WSL $key"
        }
    }
    foreach ($name in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY')) {
        Assert-True ($startInfo.EnvironmentVariables[$name] -eq 'http://127.0.0.1:10808') "Child $name"
    }
    Assert-True ($env:HTTP_PROXY -ceq $beforeProxy) 'Parent proxy environment preserved'
    Assert-True ($startInfo.Arguments.Contains('--proxy-server=http://127.0.0.1:10808')) 'Electron proxy argument'
    Assert-True ($startInfo.EnvironmentVariables['NO_PROXY'] -eq 'localhost,127.0.0.1,::1') 'Loopback bypass environment'
    & {
        $names = @('NODE_OPTIONS', 'NODE_PATH', 'ELECTRON_RUN_AS_NODE', 'VSCODE_IPC_HOOK_CLI', 'grpc_proxy', 'NO_PROXY')
        $saved = @{}
        foreach ($name in $names) {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            [Environment]::SetEnvironmentVariable($name, 'conflicting-accelerator-value', 'Process')
        }
        try {
            $clean = New-AntigravityStartInfo $fixtureExe 10808
            foreach ($name in @('NODE_OPTIONS', 'NODE_PATH', 'ELECTRON_RUN_AS_NODE', 'VSCODE_IPC_HOOK_CLI')) {
                Assert-True (!$clean.EnvironmentVariables.ContainsKey($name)) "Remove inherited $name from child"
            }
            Assert-True ($clean.EnvironmentVariables['grpc_proxy'] -eq 'http://127.0.0.1:10808') 'Override conflicting gRPC proxy'
            Assert-True ($clean.EnvironmentVariables['NO_PROXY'] -eq 'localhost,127.0.0.1,::1') 'Override wildcard or conflicting bypass'
            Assert-True ($env:NODE_OPTIONS -eq 'conflicting-accelerator-value') 'Do not alter parent runtime settings'
        } finally {
            foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
        }
    }
    & {
        function Get-Process {
            param($Name, $ErrorAction)
            [pscustomobject]@{ Id = 1; Path = $null }
            [pscustomobject]@{ Id = 2; Path = $fixtureExe }
        }
        $found = @(Get-AntigravityProcesses $fixtureExe)
        Assert-True ($found.Count -eq 1 -and $found[0].Id -eq 2) 'Unreadable helper does not block known running application'
    }
    & {
        function Get-Process { param($Name, $ErrorAction); [pscustomobject]@{ Id = 1; Path = $null } }
        $rejected = $false
        try { Get-AntigravityProcesses $fixtureExe } catch { $rejected = $true }
        Assert-True $rejected 'Unidentified running processes block duplicate launch'
    }

    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    Test-LocalProxy $port
    Write-Output 'PASS: Listening local proxy port accepted'

    $desktop = Join-Path $testRoot 'Redirected Desktop With Spaces'
    [void][IO.Directory]::CreateDirectory($desktop)
    $creator = Join-Path $projectRoot 'Create-Shortcut.ps1'
    $creatorArgs = "-AntigravityPath `"$fixtureExe`" -ProxyPort $port -DesktopDirectory `"$desktop`" -NoDialog"
    Assert-True ((Invoke-TestScript $creator $creatorArgs) -eq 0) 'Create shortcut in isolated desktop'
    $lnkPath = Join-Path $desktop 'Antigravity (v2rayN).lnk'
    $com = New-Object -ComObject WScript.Shell
    $lnk = $com.CreateShortcut($lnkPath)
    try {
        Assert-True ($lnk.TargetPath -like '*\powershell.exe') 'Shortcut target is Windows PowerShell'
        Assert-True ($lnk.IconLocation -eq "$fixtureExe,0") 'Shortcut uses application icon'
        Assert-True ($lnk.Arguments.Contains('-WindowStyle Hidden')) 'Shortcut launches without a console window'
        Assert-True ($lnk.Arguments.Contains("-AntigravityPath `"$fixtureExe`"")) 'Shortcut quotes executable path'
        Assert-True ($lnk.Arguments.Contains("-ProxyPort $port")) 'Shortcut preserves configured port'
    } finally {
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($lnk)
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($com)
    }
    $installed = Join-Path $testRoot 'AntigravityProxyLauncher\Launch-Antigravity.ps1'
    Assert-True ((Get-FileHash -LiteralPath $installed).Hash -eq (Get-FileHash -LiteralPath (Join-Path $projectRoot 'Launch-Antigravity.ps1')).Hash) 'Installed launcher matches source'
    Assert-True ((Invoke-TestScript $creator $creatorArgs) -eq 0) 'Repeated shortcut creation succeeds'

    if ($Integration) {
        Initialize-WindowApi
        $launchArgs = "-AntigravityPath `"$fixtureExe`" -ProxyPort $port -WindowTimeoutSeconds 8 -NoDialog"
        Assert-True ((Invoke-TestScript $installed $launchArgs) -eq 0) 'Launch fixture through installed script'
        $record = Get-Content -LiteralPath (Join-Path $fixtureDir 'launch.txt')
        Assert-True ($record[0] -eq "http://127.0.0.1:$port" -and $record[1] -eq $record[0] -and $record[2] -eq $record[0]) 'Actual child inherits proxy environment'
        Assert-True ($record[4] -eq "--proxy-server=http://127.0.0.1:$port") 'Actual child receives proxy argument'
        Assert-True ($record[5] -eq '--proxy-bypass-list=localhost;127.0.0.1;[::1]') 'Quoted bypass argument arrives intact'
        $beforeIds = @(Get-AntigravityProcesses $fixtureExe | ForEach-Object { $_.Id })
        Assert-True ($beforeIds.Count -eq 1) 'Only one fixture process exists'
        $handle = Wait-AntigravityWindow $fixtureExe 3
        [void][LauncherFixture]::ShowWindowAsync($handle, 6)
        Start-Sleep -Milliseconds 250
        Assert-True ([LauncherFixture]::IsIconic($handle)) 'Fixture minimized for activation test'
        $listener.Stop()
        Assert-True ((Invoke-TestScript $installed $launchArgs) -eq 0) 'Activate existing application even when proxy is unavailable'
        Assert-True (![LauncherFixture]::IsIconic($handle)) 'Existing minimized window restored'
        $afterIds = @(Get-AntigravityProcesses $fixtureExe | ForEach-Object { $_.Id })
        Assert-True (($afterIds -join ',') -eq ($beforeIds -join ',')) 'Repeated launch reuses existing process'
        foreach ($fixture in @(Get-AntigravityProcesses $fixtureExe)) { Stop-Process -Id $fixture.Id -Force }
        $failureArgs = "-AntigravityPath `"$fixtureExe`" -ProxyPort $port -WindowTimeoutSeconds 1 -NoDialog"
        Assert-True ((Invoke-TestScript $installed $failureArgs) -eq 1) 'Unavailable proxy produces failure exit code'
        Assert-True (@(Get-AntigravityProcesses $fixtureExe).Count -eq 0) 'Unavailable proxy does not launch application'
    }
    $listener.Stop()
    $closedRejected = $false
    try { Test-LocalProxy $port } catch { $closedRejected = $true }
    Assert-True $closedRejected 'Unavailable local proxy port rejected'
} finally {
    if ($listener) { $listener.Stop() }
    if ($fixtureExe) {
        foreach ($fixture in @(Get-Process -Name Antigravity -ErrorAction SilentlyContinue)) {
            if ($fixture.Path -eq $fixtureExe) { Stop-Process -Id $fixture.Id -Force }
        }
    }
    $env:LOCALAPPDATA = $savedLocalAppData
    $env:APPDATA = $savedRoaming
    $env:ANTIGRAVITY_PATH = $savedExplicitPath
    # Recursive cleanup is restricted to the exact random test directory inside this project.
    $resolvedTest = [IO.Path]::GetFullPath($testRoot)
    $resolvedProject = [IO.Path]::GetFullPath($projectRoot).TrimEnd('\') + '\'
    if (!$resolvedTest.StartsWith($resolvedProject, [StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($resolvedTest) -notlike '.launcher-test-*') { throw 'Unsafe test cleanup path.' }
    if (Test-Path -LiteralPath $resolvedTest) { Remove-Item -LiteralPath $resolvedTest -Recurse -Force }
}
