<#
.SYNOPSIS
  clear-c Phase 0: read-only first-run onboarding to generate config/protected.local.json.
.DESCRIPTION
  Scans the target user profile for existing junctions and common AI/developer/productivity
  folders, and writes a machine-local protected.local.json (gitignored) without overwriting
  an existing file unless -Force is specified. Also prints top-level folders on non-C fixed
  drives as review candidates for manual addition.
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File init-protected.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File init-protected.ps1 -DryRun
  powershell -NoProfile -ExecutionPolicy Bypass -File init-protected.ps1 -OutPath .\protected.local.json -UserProfile C:\Users\Alice -Force
#>
param(
    [string]$OutPath = '',
    [string]$ConfigDir = '',
    [string]$UserProfile = '',
    [switch]$Force,
    [switch]$DryRun
)
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\common.ps1"

if ($ConfigDir) { Set-ConfigDir $ConfigDir }
if ($UserProfile) { Set-ProfileContext -UserProfile $UserProfile }
if (-not $OutPath) { $OutPath = Join-Path (Get-ConfigDir) 'protected.local.json' }

if ((Test-Path -LiteralPath $OutPath) -and -not $Force -and -not $DryRun) {
    Write-Host "EXISTS: $OutPath already exists. Use -Force to overwrite or -DryRun to preview."
    exit 0
}

$ctx = Get-ProfileContext
$defaultPath = Join-Path (Get-ConfigDir) 'protected.default.json'
$defaultPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
if (Test-Path -LiteralPath $defaultPath) {
    $defCfg = Read-JsonUtf8 $defaultPath
    foreach ($e in @($defCfg.protected)) {
        if ($e -and $e.path) {
            [void]$defaultPaths.Add((Expand-PathVar $e.path).ToLowerInvariant())
            [void]$defaultPaths.Add(([string]$e.path).TrimEnd('\').ToLowerInvariant())
        }
    }
}

$protList = New-Object 'System.Collections.Generic.List[object]'
$seenProt = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
function Add-LocalProtected([string]$RawPath, [string]$Reason, [bool]$Size, [bool]$Strict) {
    $expanded = Expand-PathVar $RawPath
    if ($defaultPaths.Contains($expanded.ToLowerInvariant())) { return }
    $portable = ConvertTo-PortablePath $expanded
    if ($defaultPaths.Contains($portable.ToLowerInvariant())) { return }
    if ($seenProt.Add($portable.ToLowerInvariant())) {
        $entry = [ordered]@{
            path   = $portable
            reason = $Reason
            size   = $Size
        }
        if ($Strict) { $entry['strict'] = $true }
        $protList.Add([pscustomobject]$entry)
    }
}

# 1. Auto-detect user junctions and protect their targets.
$junctions = @(Get-UserJunctions -ProfileContext $ctx)
$juncOut = New-Object 'System.Collections.Generic.List[object]'
$seenJuncTargets = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($j in $junctions) {
    $pPortable = ConvertTo-PortablePath $j.Path
    $tPortable = ConvertTo-PortablePath $j.Target
    $juncOut.Add([pscustomobject][ordered]@{
        path   = $pPortable
        target = $tPortable
    })
    if ($seenJuncTargets.Add($tPortable.ToLowerInvariant())) {
        Add-LocalProtected -RawPath $tPortable -Reason 'Auto-detected junction target' -Size $true -Strict $false
    }
}

# 2. Probe common developer / AI / productivity / sync directories (only if present).
$probeSpecs = @(
    @{ Path = '%USERPROFILE%\.codex';          Reason = 'Codex CLI/app data';         Size = $true;  Strict = $false },
    @{ Path = '%USERPROFILE%\.claude';         Reason = 'Claude CLI/app data';        Size = $true;  Strict = $false },
    @{ Path = '%USERPROFILE%\.gemini';         Reason = 'Gemini / Antigravity data';  Size = $false; Strict = $false },
    @{ Path = '%USERPROFILE%\.cursor';         Reason = 'Cursor editor data';         Size = $false; Strict = $false },
    @{ Path = '%USERPROFILE%\.kube';           Reason = 'Kubernetes configuration';   Size = $true;  Strict = $true  },
    @{ Path = '%USERPROFILE%\.aws';            Reason = 'AWS credentials and config'; Size = $true;  Strict = $true  },
    @{ Path = '%USERPROFILE%\.docker';         Reason = 'Docker configuration';       Size = $false; Strict = $false },
    @{ Path = '%LOCALAPPDATA%\OpenAI';         Reason = 'OpenAI app data';            Size = $false; Strict = $false },
    @{ Path = '%LOCALAPPDATA%\Claude';         Reason = 'Claude desktop data';        Size = $false; Strict = $false },
    @{ Path = '%APPDATA%\Obsidian';            Reason = 'Obsidian app data';          Size = $false; Strict = $false },
    @{ Path = '%APPDATA%\Code\User';           Reason = 'VS Code user settings';      Size = $true;  Strict = $false }
)
foreach ($spec in $probeSpecs) {
    $exp = Expand-PathVar $spec.Path
    if (Test-Path -LiteralPath $exp) {
        Add-LocalProtected -RawPath $spec.Path -Reason $spec.Reason -Size $spec.Size -Strict $spec.Strict
    }
}

# OneDrive* folders under UserProfile
$oneDriveMatches = @(Get-ChildItem -LiteralPath $ctx.UserProfile -Force -Directory -Filter 'OneDrive*' -ErrorAction SilentlyContinue)
foreach ($od in $oneDriveMatches) {
    Add-LocalProtected -RawPath $od.FullName -Reason 'OneDrive synced folder' -Size $false -Strict $false
}

$outObj = [pscustomobject][ordered]@{
    _comment      = 'Auto-generated machine-local protection overrides (gitignored). Review and add any work/game/lab directories manually.'
    protected     = @($protList.ToArray())
    junctions     = @($juncOut.ToArray())
    neverJunction = @()
}

Write-Host "=== clear-c init-protected (read-only discovery) ==="
Write-Host ("Profile: {0}" -f $ctx.UserProfile)
Write-Host ("Detected protected candidates: {0} | junctions: {1}" -f $outObj.protected.Count, $outObj.junctions.Count)
if ($outObj.protected.Count -gt 0) {
    $outObj.protected | Format-Table -AutoSize | Out-String -Width 220 | Write-Host
}
if ($outObj.junctions.Count -gt 0) {
    Write-Host "--- Detected junctions ---"
    $outObj.junctions | Format-Table -AutoSize | Out-String -Width 220 | Write-Host
}

# 3. Print non-C fixed drive top-level folders as manual review candidates.
$skipNames = @('$Recycle.Bin', 'System Volume Information', 'Recovery')
$reviewRows = @()
foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
    if (-not ($d.IsReady -and $d.DriveType -eq 'Fixed')) { continue }
    $dl = $d.Name.Substring(0, 2).ToUpperInvariant()
    if ($dl -eq 'C:') { continue }
    foreach ($c in @(Get-ChildItem -LiteralPath ($dl + '\') -Force -Directory -ErrorAction SilentlyContinue)) {
        if ($skipNames -contains $c.Name) { continue }
        $reviewRows += [pscustomobject]@{ Drive = $dl; Folder = $c.FullName; LastWrite = $c.LastWriteTime.ToString('yyyy-MM-dd') }
    }
}
if ($reviewRows.Count -gt 0) {
    Write-Host "--- Review candidates on non-C fixed drives (not auto-added; add important ones manually) ---"
    $reviewRows | Format-Table -AutoSize | Out-String -Width 220 | Write-Host
}

if ($DryRun) {
    Write-Host "DRY-RUN: would write $OutPath"
    exit 0
}

$dir = Split-Path -Parent $OutPath
if ($dir -and -not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
}
Write-Utf8Json -Object $outObj -Path $OutPath
Write-Host "WROTE: $OutPath (review and customize before running cleanup)"
exit 0
