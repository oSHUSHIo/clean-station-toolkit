<#
Shared Windows Toolkit Installer
Version: 1.0.0

Purpose:
- Install a scheduled cleanup watcher for a shared Windows user.
- Clean Desktop, Documents, Downloads, Temp, Recent Items, Chrome and Edge local browsing data.

Usage examples:
  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 install -TargetUser user
  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 uninstall
  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 status
  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 doctor -TargetUser user
  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 dry-run -TargetUser user
  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 test -TargetUser user
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('install','uninstall','status','doctor','dry-run','test','rotate-logs','help')]
    [string]$Action = 'install',

    [string]$TargetUser = 'user',

    [int]$StartIntervalMinutes = 1,

    [switch]$AutoConfirm,

    [int64]$MaxLogSizeBytes = 5242880
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$AppName = 'Shared Windows Toolkit'
$Version = '1.0.0'
$TaskName = 'SharedWindowsCleanupWatcher'
$InstallDir = 'C:\ProgramData\SharedWindowsToolkit'
$LogDir = Join-Path $InstallDir 'Logs'
$ConfigPath = Join-Path $InstallDir 'config.json'
$CleanupPath = Join-Path $InstallDir 'cleanup.ps1'
$WatcherPath = Join-Path $InstallDir 'watcher.ps1'
$StatePath = Join-Path $InstallDir 'user-state.txt'
$LockPath = Join-Path $InstallDir 'cleanup.lock'

function Write-Header {
    Write-Host '================================='
    Write-Host $AppName
    Write-Host "Version: $Version"
    Write-Host '================================='
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Require-Admin {
    if (-not (Test-IsAdmin)) {
        throw 'Please run PowerShell as Administrator.'
    }
}

function Get-LocalUserSafe {
    param([string]$Name)
    try {
        return Get-LocalUser -Name $Name -ErrorAction Stop
    } catch {
        return $null
    }
}

function Test-UserIsAdmin {
    param([string]$Name)
    try {
        $adminGroupName = ([System.Security.Principal.SecurityIdentifier]'S-1-5-32-544').Translate([System.Security.Principal.NTAccount]).Value.Split('\')[-1]
        $members = Get-LocalGroupMember -Group $adminGroupName -ErrorAction Stop
        foreach ($member in $members) {
            $memberName = $member.Name.Split('\')[-1]
            if ($memberName -ieq $Name) { return $true }
        }
    } catch {
        # Fallback: if membership cannot be checked, do not assume admin.
        return $false
    }
    return $false
}

function Ensure-TargetUserSafe {
    if ([string]::IsNullOrWhiteSpace($TargetUser)) {
        throw 'TargetUser is empty.'
    }

    $blockedUsers = @(
        'administrator','admin','defaultuser0','guest','public','default','all users',
        'system','localsystem','localservice','networkservice','wdagutilityaccount'
    )

    if ($blockedUsers -contains $TargetUser.ToLowerInvariant()) {
        throw "Refusing to target protected or high-risk user: $TargetUser"
    }

    $user = Get-LocalUserSafe -Name $TargetUser
    if (-not $user) {
        throw "Target user does not exist: $TargetUser. Create the shared Standard user first."
    }

    $profilePath = Join-Path 'C:\Users' $TargetUser
    if (-not (Test-Path -LiteralPath $profilePath)) {
        throw "Target user profile path does not exist: $profilePath. Login as that user once to create the profile."
    }

    if (Test-UserIsAdmin -Name $TargetUser) {
        throw "TargetUser appears to be an Administrator: $TargetUser. Use a disposable/shared Standard user only."
    }
}

function Write-Config {
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

    $config = [ordered]@{
        TargetUser = $TargetUser
        InstallDir = $InstallDir
        LogDir = $LogDir
        StartIntervalMinutes = $StartIntervalMinutes
        Version = $Version
    }

    $config | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ConfigPath -Encoding UTF8
}

function Write-CleanupScript {
@'
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Continue'

$ConfigPath = 'C:\ProgramData\SharedWindowsToolkit\config.json'
if (-not (Test-Path -LiteralPath $ConfigPath)) { exit 1 }
$Config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json

$TargetUser = [string]$Config.TargetUser
$InstallDir = [string]$Config.InstallDir
$LogDir = [string]$Config.LogDir
$UserHome = Join-Path 'C:\Users' $TargetUser
$LogFile = Join-Path $LogDir 'cleanup.log'

New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

function Write-Log {
    param([string]$Message)
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
    Add-Content -LiteralPath $LogFile -Value $line
}

function Remove-PathSafe {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        Write-Log "Removing: $Path"
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        } catch {
            Write-Log "WARN: Failed to remove $Path - $($_.Exception.Message)"
        }
    }
}

function Clear-DirectoryContents {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Log "Skip missing dir: $Path"
        return
    }
    Write-Log "Cleaning dir: $Path"
    try {
        Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop | ForEach-Object {
            try {
                Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop
            } catch {
                Write-Log "WARN: Failed to remove $($_.FullName) - $($_.Exception.Message)"
            }
        }
    } catch {
        Write-Log "WARN: Cannot list $Path - $($_.Exception.Message)"
    }
}

function Stop-TargetUserProcesses {
    param([string[]]$ProcessNames)
    foreach ($name in $ProcessNames) {
        try {
            $procs = Get-CimInstance Win32_Process -Filter "Name='$name'" -ErrorAction Stop
            foreach ($proc in $procs) {
                try {
                    $owner = Invoke-CimMethod -InputObject $proc -MethodName GetOwner -ErrorAction Stop
                    if ($owner.User -ieq $TargetUser) {
                        Write-Log "Stopping process $name PID=$($proc.ProcessId) for $TargetUser"
                        Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
                    }
                } catch {}
            }
        } catch {}
    }
}

function Get-RemainingCount {
    $total = 0
    foreach ($path in @(
        (Join-Path $UserHome 'Desktop'),
        (Join-Path $UserHome 'Documents'),
        (Join-Path $UserHome 'Downloads')
    )) {
        if (Test-Path -LiteralPath $path) {
            try {
                $total += @(Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop).Count
            } catch {
                Write-Log "WARN: Cannot count $path - $($_.Exception.Message)"
            }
        }
    }
    return $total
}

Write-Log '================================='
Write-Log 'CLEANUP START'
Write-Log 'SCRIPT VERSION = WINDOWS-V1.0.0'
Write-Log "RUNNING AS USER: $([Security.Principal.WindowsIdentity]::GetCurrent().Name)"
Write-Log "Target user: $TargetUser"
Write-Log "Target home: $UserHome"

if (-not (Test-Path -LiteralPath $UserHome)) {
    Write-Log "ERROR: User home not found: $UserHome"
    exit 1
}

Stop-TargetUserProcesses -ProcessNames @('chrome.exe','msedge.exe','firefox.exe','iexplore.exe','notepad.exe','winword.exe','excel.exe','powerpnt.exe')
Start-Sleep -Seconds 3

Write-Log 'Cleaning user folders...'
Clear-DirectoryContents (Join-Path $UserHome 'Desktop')
Clear-DirectoryContents (Join-Path $UserHome 'Documents')
Clear-DirectoryContents (Join-Path $UserHome 'Downloads')

Write-Log 'Cleaning Temp and Recent items...'
Clear-DirectoryContents (Join-Path $UserHome 'AppData\Local\Temp')
Clear-DirectoryContents (Join-Path $UserHome 'AppData\Roaming\Microsoft\Windows\Recent')
Remove-PathSafe (Join-Path $UserHome 'AppData\Local\Microsoft\Windows\INetCache')

Write-Log 'Cleaning Google Chrome browser data...'
$chromeBase = Join-Path $UserHome 'AppData\Local\Google\Chrome\User Data'
if (Test-Path -LiteralPath $chromeBase) {
    $profiles = @()
    foreach ($pattern in @('Default','Profile *','Guest Profile')) {
        $profiles += Get-ChildItem -LiteralPath $chromeBase -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like $pattern }
    }
    $profiles = $profiles | Sort-Object FullName -Unique
    foreach ($profile in $profiles) {
        Write-Log "Cleaning Chrome profile: $($profile.FullName)"
        foreach ($item in @(
            'History','History-journal','Cookies','Cookies-journal','Network\Cookies','Network\Cookies-journal',
            'Cache','Code Cache','GPUCache','Session Storage','Local Storage','Sessions','Visited Links','Top Sites',
            'Shortcuts','Favicons','Favicons-journal','Login Data','Login Data-journal','Web Data','Web Data-journal'
        )) {
            Remove-PathSafe (Join-Path $profile.FullName $item)
        }
    }
}
Remove-PathSafe (Join-Path $UserHome 'AppData\Local\Google\Chrome\User Data\ShaderCache')

Write-Log 'Cleaning Microsoft Edge browser data...'
$edgeBase = Join-Path $UserHome 'AppData\Local\Microsoft\Edge\User Data'
if (Test-Path -LiteralPath $edgeBase) {
    $profiles = @()
    foreach ($pattern in @('Default','Profile *','Guest Profile')) {
        $profiles += Get-ChildItem -LiteralPath $edgeBase -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like $pattern }
    }
    $profiles = $profiles | Sort-Object FullName -Unique
    foreach ($profile in $profiles) {
        Write-Log "Cleaning Edge profile: $($profile.FullName)"
        foreach ($item in @(
            'History','History-journal','Cookies','Cookies-journal','Network\Cookies','Network\Cookies-journal',
            'Cache','Code Cache','GPUCache','Session Storage','Local Storage','Sessions','Visited Links','Top Sites',
            'Shortcuts','Favicons','Favicons-journal','Login Data','Login Data-journal','Web Data','Web Data-journal'
        )) {
            Remove-PathSafe (Join-Path $profile.FullName $item)
        }
    }
}
Remove-PathSafe (Join-Path $UserHome 'AppData\Local\Microsoft\Edge\User Data\ShaderCache')

$remaining = Get-RemainingCount
Write-Log "Total remaining count: $remaining"

if ($remaining -gt 0) {
    Write-Log 'CLEANUP FAILED: files still remain in Desktop/Documents/Downloads'
    Write-Log 'CLEANUP COMPLETE WITH ERROR'
    exit 1
}

Write-Log 'CLEANUP COMPLETE'
exit 0
'@ | Set-Content -LiteralPath $CleanupPath -Encoding UTF8
}

function Write-WatcherScript {
@'
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Continue'

$ConfigPath = 'C:\ProgramData\SharedWindowsToolkit\config.json'
if (-not (Test-Path -LiteralPath $ConfigPath)) { exit 1 }
$Config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json

$TargetUser = [string]$Config.TargetUser
$InstallDir = [string]$Config.InstallDir
$LogDir = [string]$Config.LogDir
$UserHome = Join-Path 'C:\Users' $TargetUser
$CleanupPath = Join-Path $InstallDir 'cleanup.ps1'
$StatePath = Join-Path $InstallDir 'user-state.txt'
$LockPath = Join-Path $InstallDir 'cleanup.lock'
$WatcherLog = Join-Path $LogDir 'watcher.log'
$DebugLog = Join-Path $LogDir 'debug.log'

New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

function Write-Log {
    param([string]$Message)
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
    Add-Content -LiteralPath $WatcherLog -Value $line
}

function Test-TargetUserLoggedIn {
    try {
        $sessions = (query user 2>$null) -join "`n"
        if ($sessions -match "(?im)^\s*>?\s*$([regex]::Escape($TargetUser))\s+") { return $true }
    } catch {}
    return $false
}

function Get-RemainingCount {
    $total = 0
    foreach ($path in @(
        (Join-Path $UserHome 'Desktop'),
        (Join-Path $UserHome 'Documents'),
        (Join-Path $UserHome 'Downloads')
    )) {
        if (Test-Path -LiteralPath $path) {
            try { $total += @(Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop).Count } catch {}
        }
    }
    return $total
}

Write-Log '================================='
Write-Log 'WATCHER RUN'

if (-not (Test-Path -LiteralPath $UserHome)) {
    Write-Log "Target user home does not exist: $UserHome"
    exit 0
}

if (Test-Path -LiteralPath $LockPath) {
    Write-Log 'Lock file exists. Skip.'
    exit 0
}

New-Item -ItemType File -Force -Path $LockPath | Out-Null
try {
    $isLoggedIn = Test-TargetUserLoggedIn
    $currentState = 'unknown'
    if (Test-Path -LiteralPath $StatePath) {
        $currentState = (Get-Content -LiteralPath $StatePath -Raw).Trim()
    }

    Write-Log "Target user logged in: $isLoggedIn"
    Write-Log "Current state: $currentState"

    if ($isLoggedIn) {
        Set-Content -LiteralPath $StatePath -Value 'logged_in' -Encoding UTF8
        Write-Log 'User is logged in. Mark state logged_in. Skip cleanup.'
        exit 0
    }

    $remaining = Get-RemainingCount
    Write-Log "Remaining files count: $remaining"

    if ($currentState -eq 'cleaned' -and $remaining -eq 0) {
        Write-Log 'User already cleaned and no files remain. Skip cleanup.'
        exit 0
    }

    if ($currentState -eq 'cleaned' -and $remaining -gt 0) {
        Write-Log 'State is cleaned but files still remain. Running cleanup again...'
    } else {
        Write-Log 'User is not logged in and state is not cleaned. Running cleanup...'
    }

    Add-Content -LiteralPath $DebugLog -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') WATCHER CALLING CLEANUP"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $CleanupPath
    $exitCode = $LASTEXITCODE
    Add-Content -LiteralPath $DebugLog -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') WATCHER CLEANUP RETURN CODE=$exitCode"

    if ($exitCode -eq 0) {
        Set-Content -LiteralPath $StatePath -Value 'cleaned' -Encoding UTF8
        Write-Log 'Watcher completed'
    } else {
        Write-Log "Cleanup failed with exit code $exitCode"
    }
} finally {
    Remove-Item -LiteralPath $LockPath -Force -ErrorAction SilentlyContinue
}

exit 0
'@ | Set-Content -LiteralPath $WatcherPath -Encoding UTF8
}

function Validate-GeneratedFiles {
    Write-Host 'Validating generated scripts...'
    $null = [scriptblock]::Create((Get-Content -LiteralPath $CleanupPath -Raw))
    $null = [scriptblock]::Create((Get-Content -LiteralPath $WatcherPath -Raw))
    Write-Host 'Validation OK.'
}

function Set-InstalledPermissions {
    # Keep permissions simple and readable to local Administrators/SYSTEM.
    # ProgramData is protected enough for this use case when installing as Administrator.
}

function Register-CleanupTask {
    Write-Host "Registering scheduled task: $TaskName"
    $taskAction = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$WatcherPath`""

    schtasks.exe /Delete /TN $TaskName /F 2>$null | Out-Null
    schtasks.exe /Create /TN $TaskName /TR $taskAction /SC MINUTE /MO $StartIntervalMinutes /RU SYSTEM /RL HIGHEST /F | Out-Null
    schtasks.exe /Run /TN $TaskName | Out-Null
}

function Clear-RuntimeState {
    Remove-Item -LiteralPath $StatePath -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $InstallDir 'last-cleanup.timestamp') -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $InstallDir 'cleanup.lock') -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $LogDir 'debug.log') -Force -ErrorAction SilentlyContinue
}

function Install-Toolkit {
    Write-Header
    Require-Admin
    Ensure-TargetUserSafe

    Write-Host "Installing for target user: $TargetUser"
    Write-Host "Install path: $InstallDir"
    Write-Host "Log path: $LogDir"
    Write-Host "Start interval: $StartIntervalMinutes minute(s)"
    Write-Host ''
    Write-Host 'WARNING:'
    Write-Host "This tool will permanently delete data from C:\Users\$TargetUser Desktop, Documents, Downloads, Temp, Recent Items, Chrome and Edge local data."
    Write-Host ''

    if (-not $AutoConfirm) {
        $confirm = Read-Host "Type YES to continue installing for TargetUser=$TargetUser"
        if ($confirm -ne 'YES') { throw 'Install cancelled.' }
    }

    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

    Write-Config
    Write-CleanupScript
    Write-WatcherScript
    Validate-GeneratedFiles
    Set-InstalledPermissions
    Clear-RuntimeState
    Register-CleanupTask

    Write-Host ''
    Write-Host 'Install complete.'
    Write-Host ''
    Write-Host 'Verify:'
    Write-Host "powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 doctor -TargetUser $TargetUser"
    Write-Host "Get-ScheduledTask -TaskName $TaskName"
}

function Uninstall-Toolkit {
    Write-Header
    Require-Admin
    Write-Host 'Uninstalling...'
    schtasks.exe /Delete /TN $TaskName /F 2>$null | Out-Null
    Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host 'Uninstall complete.'
}

function Status-Toolkit {
    Write-Header
    Write-Host 'Scheduled Task:'
    try { Get-ScheduledTask -TaskName $TaskName | Format-List TaskName,State,TaskPath } catch { Write-Host 'Task not found' }
    Write-Host ''
    Write-Host 'Installed files:'
    if (Test-Path -LiteralPath $InstallDir) { Get-ChildItem -LiteralPath $InstallDir -Force | Format-Table Name,Length,LastWriteTime } else { Write-Host "$InstallDir not found" }
    Write-Host ''
    Write-Host 'Logs:'
    if (Test-Path -LiteralPath $LogDir) { Get-ChildItem -LiteralPath $LogDir -Force | Format-Table Name,Length,LastWriteTime } else { Write-Host "$LogDir not found" }
}

function Rotate-Logs {
    Require-Admin
    New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
    $logs = @('cleanup.log','watcher.log','debug.log','task.stderr.log','task.stdout.log')
    foreach ($log in $logs) {
        $path = Join-Path $LogDir $log
        if (Test-Path -LiteralPath $path) {
            $size = (Get-Item -LiteralPath $path).Length
            if ($size -ge $MaxLogSizeBytes) {
                Write-Host "Rotating $path"
                Remove-Item -LiteralPath "$path.3" -Force -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath "$path.2") { Move-Item -LiteralPath "$path.2" -Destination "$path.3" -Force }
                if (Test-Path -LiteralPath "$path.1") { Move-Item -LiteralPath "$path.1" -Destination "$path.2" -Force }
                Move-Item -LiteralPath $path -Destination "$path.1" -Force
                New-Item -ItemType File -Path $path -Force | Out-Null
            } else {
                Write-Host "OK: $path ($size bytes)"
            }
        }
    }
}

function Doctor-Toolkit {
    Write-Header
    $errors = 0
    $warnings = 0
    function OK($m) { Write-Host "[OK] $m" }
    function WARN($m) { Write-Host "[WARN] $m"; $script:warnings++ }
    function FAIL($m) { Write-Host "[FAIL] $m"; $script:errors++ }

    Write-Host '1. Checking target user...'
    try { Ensure-TargetUserSafe; OK "Target user is safe: $TargetUser" } catch { FAIL $_.Exception.Message }

    Write-Host '2. Checking installed files...'
    if (Test-Path -LiteralPath $ConfigPath) { OK "Config exists: $ConfigPath" } else { FAIL "Missing config: $ConfigPath" }
    if (Test-Path -LiteralPath $CleanupPath) { OK "Cleanup exists: $CleanupPath" } else { FAIL "Missing cleanup: $CleanupPath" }
    if (Test-Path -LiteralPath $WatcherPath) { OK "Watcher exists: $WatcherPath" } else { FAIL "Missing watcher: $WatcherPath" }

    Write-Host '3. Checking syntax...'
    try { if (Test-Path $CleanupPath) { $null = [scriptblock]::Create((Get-Content -LiteralPath $CleanupPath -Raw)); OK 'cleanup.ps1 syntax OK' } } catch { FAIL "cleanup.ps1 syntax failed: $($_.Exception.Message)" }
    try { if (Test-Path $WatcherPath) { $null = [scriptblock]::Create((Get-Content -LiteralPath $WatcherPath -Raw)); OK 'watcher.ps1 syntax OK' } } catch { FAIL "watcher.ps1 syntax failed: $($_.Exception.Message)" }

    Write-Host '4. Checking scheduled task...'
    try { $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop; OK "Scheduled task exists: $($task.TaskName) State=$($task.State)" } catch { FAIL 'Scheduled task not found' }

    Write-Host '5. Checking logs...'
    if (Test-Path -LiteralPath $LogDir) { OK "Log dir exists: $LogDir" } else { WARN "Log dir not found yet: $LogDir" }
    foreach ($log in @('cleanup.log','watcher.log','debug.log')) {
        $p = Join-Path $LogDir $log
        if (Test-Path $p) { OK "Log found: $log" } else { WARN "Log not found yet: $log" }
    }

    Write-Host ''
    Write-Host "Errors: $errors"
    Write-Host "Warnings: $warnings"
    if ($errors -gt 0) { Write-Host 'Doctor result: FAILED'; exit 1 }
    Write-Host 'Doctor result: OK'
}

function DryRun-Toolkit {
    Write-Header
    Ensure-TargetUserSafe
    $home = Join-Path 'C:\Users' $TargetUser
    Write-Host 'Dry Run Mode - no files will be deleted.'
    Write-Host "Target user: $TargetUser"
    Write-Host "Target home: $home"
    Write-Host ''
    foreach ($dir in @('Desktop','Documents','Downloads','AppData\Local\Temp','AppData\Roaming\Microsoft\Windows\Recent')) {
        $path = Join-Path $home $dir
        $count = 0
        if (Test-Path $path) { $count = @(Get-ChildItem -LiteralPath $path -Force -ErrorAction SilentlyContinue).Count }
        Write-Host "Would clean: $path ($count item(s))"
    }
    Write-Host ''
    Write-Host 'Would clean browser data:'
    Write-Host "- Chrome: $home\AppData\Local\Google\Chrome\User Data"
    Write-Host "- Edge:   $home\AppData\Local\Microsoft\Edge\User Data"
}

function Test-Toolkit {
    Write-Header
    Require-Admin
    Ensure-TargetUserSafe

    $sessions = (query user 2>$null) -join "`n"
    if ($sessions -match "(?im)^\s*>?\s*$([regex]::Escape($TargetUser))\s+") {
        throw "Target user appears to be logged in. Please log out $TargetUser before running test."
    }

    $home = Join-Path 'C:\Users' $TargetUser
    Set-Content -LiteralPath (Join-Path $home 'Desktop\SHARED_WINDOWS_TEST_DESKTOP.txt') -Value 'test'
    Set-Content -LiteralPath (Join-Path $home 'Documents\SHARED_WINDOWS_TEST_DOCUMENTS.txt') -Value 'test'
    Set-Content -LiteralPath (Join-Path $home 'Downloads\SHARED_WINDOWS_TEST_DOWNLOADS.txt') -Value 'test'
    Clear-RuntimeState

    Write-Host 'Starting scheduled task...'
    schtasks.exe /Run /TN $TaskName | Out-Null
    Start-Sleep -Seconds 30

    Write-Host 'Remaining items:'
    Get-ChildItem -LiteralPath (Join-Path $home 'Desktop') -Force -ErrorAction SilentlyContinue | Select-Object FullName
    Get-ChildItem -LiteralPath (Join-Path $home 'Documents') -Force -ErrorAction SilentlyContinue | Select-Object FullName
    Get-ChildItem -LiteralPath (Join-Path $home 'Downloads') -Force -ErrorAction SilentlyContinue | Select-Object FullName

    Write-Host ''
    Write-Host 'Recent watcher log:'
    $watcherLog = Join-Path $LogDir 'watcher.log'
    if (Test-Path $watcherLog) { Get-Content $watcherLog -Tail 60 }
}

function Show-Help {
    Write-Header
    Write-Host 'Usage:'
    Write-Host '  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 install -TargetUser user'
    Write-Host '  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 uninstall'
    Write-Host '  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 status'
    Write-Host '  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 doctor -TargetUser user'
    Write-Host '  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 dry-run -TargetUser user'
    Write-Host '  powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 test -TargetUser user'
}

try {
    switch ($Action) {
        'install' { Install-Toolkit }
        'uninstall' { Uninstall-Toolkit }
        'status' { Status-Toolkit }
        'doctor' { Doctor-Toolkit }
        'dry-run' { DryRun-Toolkit }
        'test' { Test-Toolkit }
        'rotate-logs' { Rotate-Logs }
        'help' { Show-Help }
    }
} catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 1
}
