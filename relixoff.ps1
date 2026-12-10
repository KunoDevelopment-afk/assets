<#
    relixoff.ps1 — removes Relix from the machine it runs on.

    One-liner (remote):
        irm https://raw.githubusercontent.com/KunoDevelopment-afk/assets/main/relixoff.ps1 | iex

    Local:
        powershell -NoProfile -ExecutionPolicy Bypass -File relixoff.ps1
        powershell -NoProfile -ExecutionPolicy Bypass -File relixoff.ps1 -DryRun
        powershell -NoProfile -ExecutionPolicy Bypass -File relixoff.ps1 -NoSaves

    No elevation needed for a per-user install. Run as admin only if Relix was
    installed for every account on the box (HKLM leftovers).
#>

[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$NoSaves,
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'
$script:Removed = 0

function Say([string]$verb, [string]$target) {
    if ($Quiet -and -not $DryRun) { return }
    $script:Removed++
    '  {0,-9} {1}' -f $verb, $target
}

$LocalAppData = $env:LOCALAPPDATA
$Temp         = [IO.Path]::GetTempPath().TrimEnd('\')
$Startup      = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup'
$StartMenu    = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$Roaming      = $env:APPDATA

if (-not $Quiet) {
    if ($DryRun) { 'relixoff - DRY RUN. Nothing will be deleted.' }
    else { 'relixoff - removing Relix from this machine.' }
    ''
}

# ---------------------------------------------------------------- processes

function Stop-Relix {
    $names = @('RelixOrbis','relixhost','Relix','RelixSetup','Xbox360Dashboard','DashRecomp','xenia','xenia_canary')
    $self  = $PID

    foreach ($n in $names) {
        Get-Process -Name $n -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.Id -eq $self) { return }
            if ($DryRun) { Say 'would kill' "$n.exe (pid $($_.Id))"; return }
            try {
                $_.Kill($true)
                $null = $_.WaitForExit(4000)
                Say 'stopped' "$n.exe"
            } catch { }
        }
    }

    # Startup lnk runs cmd.exe; children holding RelixInit / the temp host outlive the tree kill.
    Get-CimInstance Win32_Process -Filter "Name='cmd.exe' or Name='RelixOrbis.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'relix' -and $_.ProcessId -ne $self } |
        ForEach-Object {
            if ($DryRun) {
                Say 'would kill' "cmd.exe pid $($_.ProcessId)"
                return
            }
            try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop; Say 'stopped' "pid $($_.ProcessId)" } catch { }
        }

    if (-not $DryRun) { Start-Sleep -Milliseconds 400 }
}

# -------------------------------------------------------------------- helpers

function Remove-Target([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    if ($DryRun) { Say 'would rm' $path; return }

    try {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReadOnly) {
            $item.Attributes = $item.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)
        }
    } catch { }

    try {
        Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
        Say 'removed' $path
        return
    } catch { }

    # Locked file: retry once cheaply, then queue at reboot.
    Start-Sleep -Milliseconds 250
    try {
        Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
        Say 'removed' $path
        return
    } catch { }

    $survivors = 0
    Get-ChildItem -LiteralPath $path -Recurse -Force -File -ErrorAction SilentlyContinue | ForEach-Object {
        try {
            $_.Attributes = [IO.FileAttributes]::Normal
            Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
        } catch {
            $survivors++
            try {
                MoveFileEx -Existing $_.FullName -Target $null -Flags 0x4 | Out-Null
            } catch { }
        }
    }
    try { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    Say 'removed*' "$path ($survivors queued for reboot)"
}

# MoveFileEx for the delete-on-reboot fallback.
$script:HasQueue = $false
try {
    if (-not ('RelixOff.Native' -as [type])) {
        Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;

namespace RelixOff
{
    public static class Native
    {
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern bool MoveFileEx(string existing, string target, uint flags);
    }
}
'@ -ErrorAction Stop
    }
    $script:HasQueue = $true
} catch {
    $script:HasQueue = $false
}

function MoveFileEx([string]$Existing, [string]$Target, [uint32]$Flags) {
    if (-not $script:HasQueue) { return $false }
    return [RelixOff.Native]::MoveFileEx($Existing, $Target, $Flags)
}

# --------------------------------------------------------------------- saves

function Backup-Saves {
    $source = Join-Path $LocalAppData 'Relix'
    if (-not (Test-Path -LiteralPath $source)) { return }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $dest  = Join-Path $env:USERPROFILE "relix-saves-backup-$stamp"

    if ($DryRun) { Say 'would save' $dest; return }

    foreach ($entry in @('360reborn01','playtime.json','steam-appid.json')) {
        $from = Join-Path $source $entry
        if (-not (Test-Path -LiteralPath $from)) { continue }
        try {
            if (Test-Path -LiteralPath $from -PathType Leaf) {
                New-Item -ItemType Directory -Force -Path $dest | Out-Null
                Copy-Item -LiteralPath $from -Destination (Join-Path $dest $entry) -Force
            } else {
                Copy-Item -LiteralPath $from -Destination (Join-Path $dest $entry) -Recurse -Force
            }
        } catch { }
    }

    if (Test-Path -LiteralPath $dest) { Say 'saves' $dest }
}

# ----------------------------------------------------------------- shortcuts

function Remove-Shortcuts {
    foreach ($lnk in @('setuprelix.lnk','Relix.lnk','RelixOrbis.lnk')) {
        Remove-Target (Join-Path $Startup $lnk)
    }
    Remove-Target (Join-Path $StartMenu 'Relix')

    foreach ($dir in @([Environment]::GetFolderPath('Desktop'), (Join-Path $env:USERPROFILE 'Downloads'))) {
        if ([string]::IsNullOrWhiteSpace($dir)) { continue }
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        Get-ChildItem -LiteralPath $dir -Filter '*elix*.lnk' -File -ErrorAction SilentlyContinue |
            ForEach-Object { Remove-Target $_.FullName }
    }

    $quick = Join-Path $Roaming 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
    if (Test-Path -LiteralPath $quick) {
        Get-ChildItem -LiteralPath $quick -Filter '*.lnk' -File -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                if ((Get-Content -LiteralPath $_.FullName -Raw -Encoding Default) -match 'relix') {
                    Remove-Target $_.FullName
                }
            } catch { }
        }
    }
}

# --------------------------------------------------------------------- files

function Remove-Files {
    Remove-Target (Join-Path $LocalAppData 'Relix')
    Remove-Target (Join-Path $Temp 'relix-cache')
    Remove-Target (Join-Path $Temp 'relixhost')
    Remove-Target (Join-Path $LocalAppData 'Programs\Relix')
    Remove-Target (Join-Path $Roaming 'Relix')

    foreach ($pattern in @('relix-*','relixhost*','relix-unzip-*')) {
        Get-ChildItem -LiteralPath $Temp -Filter $pattern -Force -ErrorAction SilentlyContinue |
            ForEach-Object {
                if ($_.Name -match 'saves-backup') { return }
                Remove-Target $_.FullName
            }
    }

    # A shared box can leave a stray copy in the profile root or ProgramData.
    foreach ($root in @($env:USERPROFILE, $env:ProgramData, (Join-Path $LocalAppData 'Programs'))) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        Get-ChildItem -LiteralPath $root -Filter '*elix*' -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch 'backup' } |
            ForEach-Object {
                if ($_.PSIsContainer) { Remove-Target $_.FullName }
                elseif ($_.Extension -in @('.exe','.lnk','.zip')) { Remove-Target $_.FullName }
            }
    }
}

# ------------------------------------------------------------------ registry

function Remove-Registry {
    $uninstallRoots = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($root in $uninstallRoots) {
        Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue | ForEach-Object {
            $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            $hay = "$($p.DisplayName) $($p.InstallLocation) $($p.UninstallString)"
            if ($hay -match 'relix') {
                if ($DryRun) { Say 'would rm' $_.PSPath; return }
                try { Remove-Item -LiteralPath $_.PSPath -Recurse -Force; Say 'registry' $_.PSPath } catch { }
            }
        }
    }

    $runKeys = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'
    )
    foreach ($key in $runKeys) {
        $rk = Get-Item -LiteralPath $key -ErrorAction SilentlyContinue
        if (-not $rk) { continue }
        foreach ($name in $rk.GetValueNames()) {
            $data = "$($rk.GetValue($name))"
            if ($name -match 'relix' -or $data -match 'relix') {
                if ($DryRun) { Say 'would rm' "$key :: $name"; continue }
                try { Remove-ItemProperty -LiteralPath $key -Name $name -Force; Say 'registry' "$key :: $name" } catch { }
            }
        }
    }

    foreach ($key in @('HKCU:\Software\Relix','HKCU:\Software\RelixOrbis','HKLM:\Software\Relix','HKLM:\Software\WOW6432Node\Relix')) {
        Remove-Target $key
    }

    foreach ($classes in @('HKCU:\Software\Classes','HKLM:\Software\Classes')) {
        Get-ChildItem -LiteralPath $classes -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match '^relix' } |
            ForEach-Object {
                if ($DryRun) { Say 'would rm' $_.PSPath; return }
                try { Remove-Item -LiteralPath $_.PSPath -Recurse -Force; Say 'registry' $_.PSPath } catch { }
            }
    }

    # Shell caches remember the exe names; clearing stops ghost entries in Settings.
    $mui = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\MuiCache'
    $rk = Get-Item -LiteralPath $mui -ErrorAction SilentlyContinue
    if ($rk) {
        foreach ($name in $rk.GetValueNames()) {
            if ($name -match 'relix') {
                if ($DryRun) { Say 'would rm' "MuiCache :: $name"; continue }
                try { Remove-ItemProperty -LiteralPath $mui -Name $name -Force; Say 'registry' "MuiCache :: $name" } catch { }
            }
        }
    }
}

# ------------------------------------------------------------ tasks / rules

function Remove-TasksAndRules {
    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object { $_.TaskName -match 'relix' -or ($_.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -match 'relix' } |
        ForEach-Object {
            if ($DryRun) { Say 'would rm' "task $($_.TaskName)"; return }
            try { Unregister-ScheduledTask -TaskName $_.TaskName -Confirm:$false -ErrorAction Stop; Say 'task' $_.TaskName } catch { }
        }

    Get-NetFirewallRule -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -match 'relix' } |
        ForEach-Object {
            if ($DryRun) { Say 'would rm' "firewall $($_.DisplayName)"; return }
            try { Remove-NetFirewallRule -Name $_.Name -ErrorAction Stop; Say 'firewall' $_.DisplayName } catch { }
        }
}

# -------------------------------------------------------------------- drive

Stop-Relix
if (-not $NoSaves) { Backup-Saves }
Remove-Shortcuts
Remove-Files
Remove-Registry
Remove-TasksAndRules

if ($DryRun) {
    ''
    'Dry run complete. Run without -DryRun to remove.'
    return
}

Say 'done' 'Relix removed from this account'
''
'Any file still locked is queued for deletion at the next reboot.'
