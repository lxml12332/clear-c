<#
.SYNOPSIS
  clear-c safety loop: snapshot protected items before cleaning, check them after.
.EXAMPLE
  ... -File verify-protected.ps1 -Mode Snapshot -SnapshotPath <run>\baseline.json
  ... -File verify-protected.ps1 -Mode Check    -SnapshotPath <run>\baseline.json [-ReportPath <run>\verify.json]
  ... -File verify-protected.ps1 -Mode Check    -SnapshotPath <run>\baseline.json -UserProfile C:\Users\Alice
  Exit codes (Check): 0 = PASS, 2 = WARN (review), 1 = FAIL (stop everything, report to user)
#>
param(
    [ValidateSet('Snapshot', 'Check')][string]$Mode = 'Check',
    [Parameter(Mandatory = $true)][string]$SnapshotPath,
    [string]$ReportPath = '',
    [string]$UserProfile = '',
    [string]$ConfigDir = ''
)
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\common.ps1"

if ($ConfigDir) { Set-ConfigDir $ConfigDir }

$base = $null
if ($Mode -eq 'Check') {
    if (-not (Test-Path -LiteralPath $SnapshotPath)) { Write-Host "FAIL: snapshot not found: $SnapshotPath"; exit 1 }
    $base = Read-JsonUtf8 $SnapshotPath
    if ($UserProfile) {
        Set-ProfileContext -UserProfile $UserProfile
    } elseif ($base.Profile -and $base.Profile.UserProfile) {
        Set-ProfileContext -UserProfile $base.Profile.UserProfile -LocalAppData $base.Profile.LocalAppData -AppData $base.Profile.AppData
    }
} else {
    if ($UserProfile) { Set-ProfileContext -UserProfile $UserProfile }
}

$cfg = Get-ProtectedConfig
if (-not $cfg.HasLocalConfig -and -not $cfg.UsingLegacy) {
    Write-Host "WARN: protected.local.json not found; run init-protected.ps1 first to protect machine-specific folders."
}

function Get-State {
    $rows = @()
    foreach ($e in (Get-ProtectedEntries)) {
        $exists = Test-Path -LiteralPath $e.Path
        $bytes = -1L; $files = -1L
        if ($exists -and $e.Size) { $st = Get-DirStats $e.Path; $bytes = $st.Bytes; $files = $st.Files }
        $rows += [pscustomobject]@{
            Path = $e.Path; Reason = $e.Reason; Exists = $exists; Bytes = $bytes; Files = $files
            IsLink = $(if ($exists) { Test-IsReparsePoint $e.Path } else { $false })
            Strict = [bool]$e.Strict
        }
    }
    $jr = @()
    foreach ($j in $cfg.junctions) {
        $p = Expand-PathVar $j.path; $t = Expand-PathVar $j.target
        $actual = Get-LinkTarget $p
        $jr += [pscustomobject]@{ Path = $p; Expected = $t; Actual = $actual; TargetExists = (Test-Path -LiteralPath $t) }
    }
    $nj = @()
    foreach ($n in $cfg.neverJunction) {
        $p = Expand-PathVar $n
        $nj += [pscustomobject]@{ Path = $p; Exists = (Test-Path -LiteralPath $p); IsLink = (Test-IsReparsePoint $p) }
    }
    return [pscustomobject]@{
        TakenAt       = (Get-Date).ToString('s')
        Profile       = (Get-ProfileContext)
        Items         = $rows
        Junctions     = $jr
        NeverJunction = $nj
    }
}

$dir = Split-Path -Parent $SnapshotPath
if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

if ($Mode -eq 'Snapshot') {
    $s = Get-State
    Write-Utf8Json -Object $s -Path $SnapshotPath
    $n = @($s.Items | Where-Object { $_.Exists }).Count
    Write-Host ("SNAPSHOT saved: {0} | profile: {1} | protected existing: {2}/{3} | junctions: {4}" -f $SnapshotPath, $s.Profile.UserProfile, $n, $s.Items.Count, $s.Junctions.Count)
    foreach ($j in $s.Junctions) {
        if ($j.Actual -ne $j.Expected -or -not $j.TargetExists) { Write-Host ("WARN baseline junction not healthy: {0} -> {1} (expected {2})" -f $j.Path, $j.Actual, $j.Expected) }
    }
    exit 0
}

$now = Get-State
$issues = @()

foreach ($b in $base.Items) {
    $c = $now.Items | Where-Object { $_.Path -eq $b.Path } | Select-Object -First 1
    if ($b.Exists -and (-not $c -or -not $c.Exists)) {
        $issues += [pscustomobject]@{ Level = 'FAIL'; Path = $b.Path; Detail = 'protected item disappeared'; Reason = $b.Reason }
        continue
    }
    if ($b.Exists -and $c -and ($b.IsLink -ne $c.IsLink)) {
        $issues += [pscustomobject]@{ Level = 'FAIL'; Path = $b.Path; Detail = "link state changed ($($b.IsLink) -> $($c.IsLink))"; Reason = $b.Reason }
    }
    if ($b.Files -gt 0 -and $c -and $c.Files -ge 0) {
        $drop = $b.Files - $c.Files
        $isStrict = [bool]$b.Strict
        if ($isStrict) {
            if ($c.Files -eq 0) {
                $issues += [pscustomobject]@{ Level = 'FAIL'; Path = $b.Path; Detail = ("strict protected folder emptied ({0} -> 0)" -f $b.Files); Reason = $b.Reason }
            } elseif ($drop -gt 0) {
                $issues += [pscustomobject]@{ Level = 'WARN'; Path = $b.Path; Detail = ("strict file count dropped ({0} -> {1})" -f $b.Files, $c.Files); Reason = $b.Reason }
            }
        } else {
            if (($drop -gt 50 -and ($drop / [double]$b.Files) -gt 0.2) -or ($b.Files -le 50 -and $drop -gt 0 -and ($drop / [double]$b.Files) -ge 0.5)) {
                $issues += [pscustomobject]@{ Level = 'WARN'; Path = $b.Path; Detail = ("file count {0} -> {1}" -f $b.Files, $c.Files); Reason = $b.Reason }
            }
        }
    }
}
foreach ($j in $now.Junctions) {
    if ($j.Actual -ne $j.Expected) { $issues += [pscustomobject]@{ Level = 'FAIL'; Path = $j.Path; Detail = "junction target '$($j.Actual)' != '$($j.Expected)'"; Reason = 'junction' } }
    if (-not $j.TargetExists) { $issues += [pscustomobject]@{ Level = 'FAIL'; Path = $j.Expected; Detail = 'junction target missing'; Reason = 'junction' } }
}
foreach ($n in $now.NeverJunction) {
    if ($n.IsLink) { $issues += [pscustomobject]@{ Level = 'FAIL'; Path = $n.Path; Detail = 'must be a real folder but is a reparse point'; Reason = 'neverJunction' } }
    $bn = $base.NeverJunction | Where-Object { $_.Path -eq $n.Path } | Select-Object -First 1
    if ($bn -and $bn.Exists -and -not $n.Exists) { $issues += [pscustomobject]@{ Level = 'FAIL'; Path = $n.Path; Detail = 'disappeared'; Reason = 'neverJunction' } }
}

$fail = @($issues | Where-Object { $_.Level -eq 'FAIL' }).Count
$warn = @($issues | Where-Object { $_.Level -eq 'WARN' }).Count
$result = $(if ($fail) { 'FAIL' } elseif ($warn) { 'WARN' } else { 'PASS' })
$checked = @($base.Items | Where-Object { $_.Exists }).Count
Write-Host ("VERIFY {0} | profile: {1} | protected checked: {2} | junctions: {3} | FAIL={4} WARN={5}" -f $result, $now.Profile.UserProfile, $checked, $now.Junctions.Count, $fail, $warn)
if ($issues.Count) { $issues | Format-Table -AutoSize | Out-String -Width 250 | Write-Host }
if ($ReportPath) {
    $rdir = Split-Path -Parent $ReportPath
    if ($rdir -and -not (Test-Path -LiteralPath $rdir)) { New-Item -ItemType Directory -Path $rdir -Force | Out-Null }
    Write-Utf8Json -Object ([pscustomobject]@{ Result = $result; CheckedAt = $now.TakenAt; Profile = $now.Profile; Checked = $checked; Issues = $issues }) -Path $ReportPath
}
if ($fail) { exit 1 } elseif ($warn) { exit 2 } else { exit 0 }
