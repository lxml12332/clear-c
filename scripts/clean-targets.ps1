<#
.SYNOPSIS
  clear-c Phase 5: guarded deletion + automatic protected-item verification.
.DESCRIPTION
  Targets come from catalog ids (-Ids) and/or a custom JSON file (-TargetsFile, array of
  { id, path, mode: contents|folder|files, filter, recurse, exclude[], keep[], requireClosed[], allowKeepPatterns }).
  Guards (each failing target is SKIPPED, never forced):
    - path missing / reparse point (junction) / nested reparse point / deny-root / under C:\Windows (except allowed)
    - equals or lies inside a protected path; children containing protected paths are skipped
    - tree contains keepFilePatterns (*.db, documents, keys...) unless allowKeepPatterns=true (no junction traversal)
    - warns (does not block) when warnFilePatterns (*.json, *.ini, etc.) are found
    - requireClosed process running
    - outside target UserProfile and D:-Z: while not elevated -> NEEDS_ADMIN (run again via UAC)
  Always run with -DryRun first. After a real run, verify-protected Check runs automatically when -SnapshotPath is given.
.EXAMPLE
  ... -File clean-targets.ps1 -Ids "user-temp,amd-dxcache" -LogPath <run>\clean-A.log -SnapshotPath <run>\baseline.json -DryRun
  Exit: 0 ok, 1 verify FAIL, 2 verify WARN, 3 some targets skipped/need admin (details in log)
#>
param(
    [string]$Ids = '',
    [string]$TargetsFile = '',
    [Parameter(Mandatory = $true)][string]$LogPath,
    [string]$SnapshotPath = '',
    [string]$UserProfile = '',
    [string]$ConfigDir = '',
    [switch]$DryRun
)
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\common.ps1"

if ($ConfigDir) { Set-ConfigDir $ConfigDir }

# Anchor profile context BEFORE loading protected paths / denyRoots.
if ($UserProfile) {
    Set-ProfileContext -UserProfile $UserProfile
} elseif ($SnapshotPath -and (Test-Path -LiteralPath $SnapshotPath)) {
    $snapMeta = Read-JsonUtf8 $SnapshotPath
    if ($snapMeta.Profile -and $snapMeta.Profile.UserProfile) {
        Set-ProfileContext -UserProfile $snapMeta.Profile.UserProfile -LocalAppData $snapMeta.Profile.LocalAppData -AppData $snapMeta.Profile.AppData
    }
}

$dir = Split-Path -Parent $LogPath
if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
function Log([string]$m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    Write-Host $line
}

$cfg = Get-ProtectedConfig
$protected = Get-ProtectedEntries
$isAdmin = Test-IsAdmin
$profileCtx = Get-ProfileContext
$denyRoots = @($cfg.denyRoots | ForEach-Object { (Expand-PathVar $_).ToLowerInvariant() })
$winAllowed = @($cfg.windowsAllowedUnder | ForEach-Object { Expand-PathVar $_ })
$keepPatterns = @($cfg.keepFilePatterns)
$warnPatterns = @($cfg.warnFilePatterns)

if (-not $cfg.HasLocalConfig -and -not $cfg.UsingLegacy) {
    Log 'WARN: protected.local.json not found; run init-protected.ps1 first to protect machine-specific folders.'
}

# ---- collect targets ----
$targets = @()
if ($Ids) {
    $catalog = Get-CatalogConfig
    foreach ($id in ($Ids -split '[,; ]+' | Where-Object { $_ })) {
        $it = $catalog.items | Where-Object { $_.id -eq $id } | Select-Object -First 1
        if ($it) { $targets += $it } else { Log "UNKNOWN catalog id: $id" }
    }
}
if ($TargetsFile) { $targets += @(Read-JsonUtf8 $TargetsFile) }

$mode = $(if ($DryRun) { 'DRY-RUN (nothing deleted)' } else { 'REAL' })
Log "=== clear-c clean start | $mode | IsAdmin=$isAdmin | Profile=$($profileCtx.UserProfile) | targets=$($targets.Count) ==="
$before = Get-DriveFree
foreach ($k in ($before.Keys | Sort-Object)) { Log ("BEFORE {0} free {1} GB" -f $k, $before[$k].FreeGB) }

function Get-ProtectedHit([string]$p) {
    foreach ($e in $protected) { if (Test-PathUnder -Child $p -Parent $e.Path) { return "inside protected '$($e.Path)' ($($e.Reason))" } }
    return ''
}
function Get-ProtectedInside([string]$p) {
    foreach ($e in $protected) { if ((Test-PathUnder -Child $e.Path -Parent $p) -and ($e.Path.TrimEnd('\') -ne $p.TrimEnd('\'))) { return $e.Path } }
    return ''
}
function Test-NeedsAdmin([string]$p) {
    if (Test-PathUnder -Child $p -Parent $profileCtx.UserProfile) { return $false }
    if ($p -match '^[D-Zd-z]:\\') { return $false }
    return $true
}

$results = @(); $skipped = 0
foreach ($t in $targets) {
    $raw = Expand-PathVar $t.path
    $paths = @()
    if ($raw -match '[\*\?]') {
        $ex = @(); if ($t.exclude) { $ex = @($t.exclude) }
        $paths = @(Get-Item -Path $raw -Force -ErrorAction SilentlyContinue | Where-Object { $ex -notcontains $_.Name } | ForEach-Object { $_.FullName.TrimEnd('\') })
    } else { $paths = @($raw) }
    if ($paths.Count -eq 0) { Log "SKIP [$($t.id)] no match: $raw"; continue }

    foreach ($p in $paths) {
        $tag = "[$($t.id)] $p"
        $reason = ''
        $warnFiles = @()

        if (-not (Test-Path -LiteralPath $p)) { $reason = 'NOT_FOUND' }
        elseif (Get-ReparseAncestor $p) { $reason = "REPARSE_POINT: '$(Get-ReparseAncestor $p)' is a junction (data lives elsewhere) - never delete" }
        elseif ($denyRoots -contains $p.ToLowerInvariant()) { $reason = 'DENY_ROOT' }
        elseif ((Test-PathUnder -Child $p -Parent 'C:\Windows') -and -not ($winAllowed | Where-Object { Test-PathUnder -Child $p -Parent $_ })) { $reason = 'WINDOWS_DIR_NOT_ALLOWED' }
        else {
            $hit = Get-ProtectedHit $p
            if ($hit) { $reason = "PROTECTED: $hit" }
        }
        if (-not $reason -and $t.mode -eq 'folder') {
            $inside = Get-ProtectedInside $p
            if ($inside) { $reason = "CONTAINS_PROTECTED: $inside" }
        }
        if (-not $reason -and $t.mode -eq 'folder') {
            $nestedReparse = @(Find-NestedReparsePoints -RootPath $p -MaxResults 1)
            if ($nestedReparse.Count -gt 0) { $reason = "CONTAINS_REPARSE_POINT: $($nestedReparse[0])" }
        }
        if (-not $reason -and $t.requireClosed) {
            $run = @(Get-Process -Name @($t.requireClosed) -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name -Unique)
            if ($run.Count) { $reason = "APP_RUNNING: $($run -join ',') (ask user to fully exit it)" }
        }
        if (-not $reason -and -not $isAdmin -and (Test-NeedsAdmin $p)) { $reason = 'NEEDS_ADMIN (run in the elevated batch)' }
        if (-not $reason -and $t.mode -ne 'files' -and -not $t.allowKeepPatterns) {
            $hitFiles = @(Find-MatchingFilesNoReparse -RootPath $p -Patterns $keepPatterns -Recurse -MaxResults 1)
            if ($hitFiles.Count -gt 0) { $reason = "KEEP_PATTERN_FOUND: $($hitFiles[0].FullName) (set allowKeepPatterns only after user confirms)" }
        }
        if ($reason) {
            Log "SKIP $tag -> $reason"; $skipped++
            $results += [pscustomobject]@{ Id = $t.id; Path = $p; Status = 'Skipped'; Reason = $reason; WarnFiles = @(); BeforeMB = 0; AfterMB = 0; FreedMB = 0 }
            continue
        }

        if ($t.mode -ne 'files' -and -not $t.allowKeepPatterns -and $warnPatterns.Count -gt 0) {
            $wMatches = @(Find-MatchingFilesNoReparse -RootPath $p -Patterns $warnPatterns -Recurse -MaxResults 5)
            if ($wMatches.Count -gt 0) {
                $warnFiles = @($wMatches | ForEach-Object { $_.FullName })
                Log ("WARN_CONFIG_FILES {0} -> found config files: {1}" -f $tag, ($warnFiles -join '; '))
            }
        }

        # ---- build delete list ----
        $keep = @(); if ($t.keep) { $keep = @($t.keep) }
        $items = @()
        if ($t.mode -eq 'files') {
            $rec = [bool]$t.recurse
            $items = @(Find-MatchingFilesNoReparse -RootPath $p -Patterns @($t.filter) -Recurse:$rec -MaxResults 0)
            $beforeBytes = [int64](($items | Measure-Object Length -Sum).Sum)
        } elseif ($t.mode -eq 'folder') {
            $items = @(Get-Item -LiteralPath $p -Force)
            $beforeBytes = (Get-DirStats $p).Bytes
        } else {
            $items = @(Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | Where-Object { $keep -notcontains $_.Name })
            $beforeBytes = (Get-DirStats $p).Bytes
        }
        if ($beforeBytes -eq 0 -and $t.mode -ne 'files') {
            Log "SKIP $tag -> EMPTY (0 MB, nothing to free)"
            continue
        }

        # Pre-filter unsafe children in BOTH DryRun and Real runs so reports match reality.
        $safeItems = @()
        $childSkipped = 0
        foreach ($c in $items) {
            $full = $c.FullName.TrimEnd('\')
            if ($c.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                Log "  SKIP child junction: $full"; $skipped++; $childSkipped++; continue
            }
            if ((Get-ProtectedHit $full) -or (Get-ProtectedInside $full)) {
                Log "  SKIP child protected: $full"; $skipped++; $childSkipped++; continue
            }
            if ($c.PSIsContainer -and $t.mode -ne 'files') {
                $childNested = @(Find-NestedReparsePoints -RootPath $full -MaxResults 1)
                if ($childNested.Count -gt 0) {
                    Log "  SKIP child contains reparse point: $full -> $($childNested[0])"; $skipped++; $childSkipped++; continue
                }
            }
            $safeItems += $c
        }

        Log ("TARGET {0} | mode={1} | {2:N2} MB | items={3} | safe={4} | childSkipped={5}" -f $tag, $t.mode, (Format-MB $beforeBytes), $items.Count, $safeItems.Count, $childSkipped)
        if ($DryRun) {
            $results += [pscustomobject]@{ Id = $t.id; Path = $p; Status = 'WouldClean'; Reason = ''; WarnFiles = $warnFiles; BeforeMB = (Format-MB $beforeBytes); AfterMB = 0; FreedMB = 0 }
            continue
        }

        $locked = 0
        foreach ($c in $safeItems) {
            $full = $c.FullName.TrimEnd('\')
            try { Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop }
            catch {
                if (Test-Path -LiteralPath $full) {
                    $lp = '\\?\' + $full
                    if ($c.PSIsContainer) { cmd /c rd /s /q "$lp" 2>$null | Out-Null } else { cmd /c del /f /q "$lp" 2>$null | Out-Null }
                }
            }
            if (Test-Path -LiteralPath $full) { $locked++ }
        }
        $afterBytes = $(if ($t.mode -eq 'files') {
            [int64]((Find-MatchingFilesNoReparse -RootPath $p -Patterns @($t.filter) -Recurse:([bool]$t.recurse) -MaxResults 0 | Measure-Object Length -Sum).Sum)
        } else {
            (Get-DirStats $p).Bytes
        })
        $freed = $beforeBytes - $afterBytes
        $status = $(if ($afterBytes -eq 0) { 'Cleaned' } elseif ($freed -gt 0) { 'Partial' } else { 'InUse' })
        Log ("DONE {0} | {1:N2} -> {2:N2} MB | freed {3:N2} MB | locked/in-use items {4} | {5}" -f $tag, (Format-MB $beforeBytes), (Format-MB $afterBytes), (Format-MB $freed), $locked, $status)
        $results += [pscustomobject]@{ Id = $t.id; Path = $p; Status = $status; Reason = ''; WarnFiles = $warnFiles; BeforeMB = (Format-MB $beforeBytes); AfterMB = (Format-MB $afterBytes); FreedMB = (Format-MB $freed) }
    }
}

$after = Get-DriveFree
foreach ($k in ($after.Keys | Sort-Object)) {
    $d = [math]::Round(($after[$k].FreeBytes - $before[$k].FreeBytes) / 1GB, 3)
    Log ("AFTER {0} free {1} GB (delta {2:+0.000;-0.000;0.000} GB)" -f $k, $after[$k].FreeGB, $d)
}
$sumMB = ($results | Measure-Object FreedMB -Sum).Sum
Log ("SUMMARY logical freed {0:N2} MB | skipped {1}" -f $sumMB, $skipped)

$exitCode = 0
if ($SnapshotPath -and -not $DryRun) {
    Log '--- verify-protected Check ---'
    $rep = [System.IO.Path]::ChangeExtension($LogPath, '.verify.json')
    $verifyArgs = @('-Mode', 'Check', '-SnapshotPath', $SnapshotPath, '-ReportPath', $rep, '-UserProfile', $profileCtx.UserProfile)
    if ($ConfigDir) { $verifyArgs += @('-ConfigDir', $ConfigDir) }
    & "$PSScriptRoot\verify-protected.ps1" @verifyArgs *>&1 | ForEach-Object { Log "  $_" }
    $vc = $LASTEXITCODE
    Log "VERIFY_EXIT=$vc (0 PASS / 2 WARN / 1 FAIL)"
    if ($vc -eq 1) { $exitCode = 1 } elseif ($vc -eq 2) { $exitCode = 2 }
}
if ($exitCode -eq 0 -and $skipped -gt 0) { $exitCode = 3 }
Write-Utf8Json -Object ([pscustomobject]@{ Mode = $mode; IsAdmin = $isAdmin; Profile = $profileCtx; Before = $before; After = $after; Results = $results; Skipped = $skipped; ExitCode = $exitCode }) -Path ([System.IO.Path]::ChangeExtension($LogPath, '.json'))
Log "=== clear-c clean end | exit $exitCode ==="
exit $exitCode
