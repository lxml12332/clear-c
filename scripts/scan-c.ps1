<#
.SYNOPSIS
  clear-c Phase 2: READ-ONLY scan. Never deletes anything.
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scan-c.ps1 -OutJson <run>\scan.json
  powershell ... -File scan-c.ps1 -Drive D -OutJson <run>\scan-d.json
  powershell ... -File scan-c.ps1 -Fast        # catalog + junctions only, no discovery sizing
#>
param(
    [string]$Drive = 'C',
    [string]$OutJson = '',
    [int]$MinMB = 100,
    [string]$UserProfile = '',
    [string]$ConfigDir = '',
    [switch]$Fast
)
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\common.ps1"

if ($ConfigDir) { Set-ConfigDir $ConfigDir }
if ($UserProfile) { Set-ProfileContext -UserProfile $UserProfile }

$Drive = $Drive.TrimEnd(':', '\').ToUpperInvariant()
$profileCtx = Get-ProfileContext
$cfg = Get-ProtectedConfig
$protected = Get-ProtectedEntries
$catalog = Get-CatalogConfig

function Get-ProtectedReason([string]$p) {
    foreach ($e in $protected) {
        if (Test-PathUnder -Child $p -Parent $e.Path) { return $e.Reason }
    }
    foreach ($e in $protected) {
        if (Test-PathUnder -Child $e.Path -Parent $p) { return ('contains protected: ' + $e.Path) }
    }
    return ''
}

Write-Host "=== clear-c scan (read-only) | Drive $Drive | IsAdmin=$(Test-IsAdmin) | Profile=$($profileCtx.UserProfile) ==="
if (-not $cfg.HasLocalConfig -and -not $cfg.UsingLegacy) {
    Write-Host "NOTE: config/protected.local.json not found. Run init-protected.ps1 first to protect machine-specific folders."
}

$drives = Get-DriveFree
foreach ($k in ($drives.Keys | Sort-Object)) {
    Write-Host ("Drive {0} free {1} GB / {2} GB" -f $k, $drives[$k].FreeGB, $drives[$k].TotalGB)
}

# --- Pending reboot (DISM / driver / Windows Update need a reboot first) ---
$pending = @()
if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $pending += 'CBS RebootPending' }
if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $pending += 'WindowsUpdate RebootRequired' }
$pfro = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations
if ($pfro) { $pending += 'PendingFileRenameOperations' }
$lastBoot = (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).LastBootUpTime
Write-Host ("Last boot: {0} | Pending reboot: {1}" -f $lastBoot, ($(if ($pending.Count) { $pending -join ', ' } else { 'none' })))

# --- Junction map (user profile, depth <= 2 under LOCALAPPDATA) ---
Write-Host "`n--- Junctions / reparse points (do NOT delete; sizes on C: exclude them) ---"
$junctions = @(Get-UserJunctions -ProfileContext $profileCtx)
$junctions | Format-Table -AutoSize | Out-String -Width 220 | Write-Host
foreach ($nj in $cfg.neverJunction) {
    $p = Expand-PathVar $nj
    if (Test-IsReparsePoint $p) { Write-Host "!!! WARNING: $p is a junction/reparse point but MUST be a real folder (app will break)." }
}

# --- Catalog candidates ---
Write-Host "`n--- Known cleanup candidates (catalog.json) ---"
$cands = @()
foreach ($it in $catalog.items) {
    $p = Expand-PathVar $it.path
    if (-not $p.StartsWith($Drive + ':', [StringComparison]::OrdinalIgnoreCase)) { continue }
    $paths = @()
    if ($p -match '[\*\?]') {
        $ex = @(); if ($it.exclude) { $ex = @($it.exclude) }
        $paths = @(Get-Item -Path $p -Force -ErrorAction SilentlyContinue | Where-Object { $ex -notcontains $_.Name } | ForEach-Object { $_.FullName })
    } elseif (Test-Path -LiteralPath $p) { $paths = @($p) }
    foreach ($pp in $paths) {
        $ra = Get-ReparseAncestor $pp
        if ($ra) { Write-Host ("SKIP [{0}] {1} -> via junction '{2}' (data is not on C:, never clean)" -f $it.id, $pp, $ra); continue }
        $bytes = 0L; $files = 0L
        if ($it.mode -eq 'files') {
            $rec = [bool]$it.recurse
            $fl = @(Find-MatchingFilesNoReparse -RootPath $pp -Patterns @($it.filter) -Recurse:$rec -MaxResults 0)
            $bytes = [int64](($fl | Measure-Object Length -Sum).Sum); $files = $fl.Count
        } else {
            $st = Get-DirStats $pp; $bytes = $st.Bytes; $files = $st.Files
        }
        if ($bytes -lt 1MB) { continue }
        $running = @()
        if ($it.requireClosed) { $running = @(Get-Process -Name @($it.requireClosed) -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name -Unique) }
        $lw = (Get-Item -LiteralPath $pp -Force -ErrorAction SilentlyContinue).LastWriteTime
        $cands += [pscustomobject]@{
            Id = $it.id; Group = $it.group; SizeMB = (Format-MB $bytes); Files = $files; Mode = $it.mode
            Filter = $it.filter; LastWrite = $(if ($lw) { $lw.ToString('yyyy-MM-dd') } else { '' })
            Running = ($running -join ','); Protected = (Get-ProtectedReason $pp); Path = $pp; Note = $it.note
        }
    }
}
$cands = @($cands | Sort-Object Group, @{ Expression = 'SizeMB'; Descending = $true })
$cands | Select-Object Group, Id, SizeMB, LastWrite, Running, Path | Format-Table -AutoSize | Out-String -Width 250 | Write-Host
foreach ($g in 'A', 'B', 'C') {
    $s = ($cands | Where-Object { $_.Group -eq $g } | Measure-Object SizeMB -Sum).Sum
    Write-Host ("Group {0} total: {1:N1} MB" -f $g, $s)
}

# --- Discovery: big folders not in catalog ---
$discover = @()
$apps = @()
if (-not $Fast) {
    Write-Host "`n--- Discovery: folders >= $MinMB MB (junctions excluded) ---"
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $apps = @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName } | Select-Object DisplayName, Publisher, InstallLocation)
    $appText = (($apps | ForEach-Object { "$($_.DisplayName) $($_.Publisher) $($_.InstallLocation)" }) -join ' | ').ToLowerInvariant()
    $catPaths = @($cands | ForEach-Object { $_.Path.ToLowerInvariant() })

    if ($Drive -eq 'C') {
        $scanRoots = @($profileCtx.LocalAppData, $profileCtx.AppData, (Join-Path $profileCtx.UserProfile 'AppData\LocalLow'), $profileCtx.UserProfile, 'C:\ProgramData', 'C:\')
        $skipNames = @('Windows', 'Program Files', 'Program Files (x86)', 'Users', 'ProgramData', '$Recycle.Bin', 'System Volume Information', 'Recovery', 'AppData', 'Documents', 'Desktop', 'Downloads', 'Microsoft', 'Packages')
    } else {
        $scanRoots = @($Drive + ':\')
        $skipNames = @('$Recycle.Bin', 'System Volume Information')
    }
    foreach ($r in $scanRoots) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        foreach ($c in @(Get-ChildItem -LiteralPath $r -Force -ErrorAction SilentlyContinue)) {
            if ($skipNames -contains $c.Name) { continue }
            if ($c.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
            if ($r -eq 'C:\' -and -not $c.PSIsContainer) { continue }
            $st = Get-DirStats $c.FullName
            if ($st.Bytes -lt ($MinMB * 1MB)) { continue }
            $nameKey = ($c.Name -replace '[^A-Za-z0-9\u4e00-\u9fa5]', '').ToLowerInvariant()
            $installed = ''
            if ($nameKey.Length -ge 3) { $installed = $(if ($appText.Contains($nameKey)) { 'yes' } else { 'not-found' }) }
            $discover += [pscustomobject]@{
                SizeMB = (Format-MB $st.Bytes); LastWrite = $c.LastWriteTime.ToString('yyyy-MM-dd')
                InstalledMatch = $installed; InCatalog = [bool]($catPaths | Where-Object { Test-PathUnder -Child $_ -Parent $c.FullName.ToLowerInvariant() })
                Protected = (Get-ProtectedReason $c.FullName); Path = $c.FullName
            }
        }
    }
    $discover = @($discover | Sort-Object SizeMB -Descending)
    $discover | Format-Table -AutoSize | Out-String -Width 250 | Write-Host

    if ($Drive -eq 'C') {
        Write-Host "--- System items (info) ---"
        foreach ($s in 'C:\Windows\Temp', 'C:\Windows\SoftwareDistribution\Download', 'C:\Windows.old', 'C:\$WINDOWS.~BT', 'C:\$Recycle.Bin') {
            if (Test-Path -LiteralPath $s) { $st = Get-DirStats $s; Write-Host ("{0,-45} {1,10:N1} MB" -f $s, (Format-MB $st.Bytes)) }
        }
        foreach ($f in 'C:\hiberfil.sys', 'C:\pagefile.sys', 'C:\swapfile.sys') {
            $fi = Get-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
            if ($fi) { Write-Host ("{0,-45} {1,10:N1} MB  (system file - never delete directly)" -f $f, (Format-MB $fi.Length)) }
        }
    }
}

if ($OutJson) {
    $dir = Split-Path -Parent $OutJson
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Write-Utf8Json -Object ([pscustomobject]@{
        ScannedAt = (Get-Date).ToString('s'); Drive = $Drive; Profile = $profileCtx; Drives = $drives; PendingReboot = $pending
        LastBoot = "$lastBoot"; Junctions = $junctions; Candidates = $cands; Discovery = $discover
    }) -Path $OutJson
    Write-Host "`nScan JSON: $OutJson"
}
