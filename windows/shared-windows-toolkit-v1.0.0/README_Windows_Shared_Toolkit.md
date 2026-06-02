# Shared Windows Toolkit v1.0.0

## Purpose
A Windows version of the shared-device cleanup workflow. It installs a scheduled watcher that runs as SYSTEM and cleans a designated shared Standard user after logout or when files remain.

## What it cleans
- `C:\Users\<TargetUser>\Desktop`
- `C:\Users\<TargetUser>\Documents`
- `C:\Users\<TargetUser>\Downloads`
- User Temp and Recent Items
- Google Chrome local history/cache/session data
- Microsoft Edge local history/cache/session data

## Requirements
- Windows 10/11
- Run PowerShell as Administrator
- A shared Standard user must already exist and must have logged in at least once
- Do not target an Administrator account

## Install
Open PowerShell as Administrator, then run:

```powershell
cd $env:USERPROFILE\Downloads
powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 install -TargetUser user
```

For another shared user:

```powershell
powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 install -TargetUser shareduser
```

## Commands

```powershell
powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 status
powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 doctor -TargetUser user
powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 dry-run -TargetUser user
powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 test -TargetUser user
powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 rotate-logs
powershell.exe -ExecutionPolicy Bypass -File .\shared-windows-installer-v1.0.0.ps1 uninstall
```

## Test flow
1. Ensure the target user is logged out.
2. Run `doctor`.
3. Run `dry-run`.
4. Run `test`.
5. Check logs in `C:\ProgramData\SharedWindowsToolkit\Logs`.

## Important warnings
- This tool permanently deletes local files and browser data for the target user.
- Browser sync can restore history after cleanup. Avoid Chrome Sync / Edge Sync for shared users.
- OneDrive Known Folder Move may redirect Desktop/Documents/Downloads to OneDrive; test carefully before production use.
- If Controlled Folder Access or endpoint protection is enabled, cleanup may be blocked.

## Installed paths
- Scripts/config: `C:\ProgramData\SharedWindowsToolkit`
- Logs: `C:\ProgramData\SharedWindowsToolkit\Logs`
- Scheduled Task: `SharedWindowsCleanupWatcher`
