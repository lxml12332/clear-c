# clear-c shared helpers (ASCII only; Windows PowerShell 5.1 compatible)
# Dot-source:  . "$PSScriptRoot\common.ps1"

$script:ClearCSkillRoot = Split-Path -Parent $PSScriptRoot
$script:ClearCConfigDir = $(if ($env:CLEAR_C_CONFIG_DIR) { $env:CLEAR_C_CONFIG_DIR } else { Join-Path $script:ClearCSkillRoot 'config' })

$script:ClearCProfileMap = @{
    USERPROFILE  = $env:USERPROFILE
    LOCALAPPDATA = $env:LOCALAPPDATA
    APPDATA      = $env:APPDATA
}

function Set-ConfigDir {
    param([string]$Dir)
    if (-not [string]::IsNullOrWhiteSpace($Dir)) {
        $script:ClearCConfigDir = $Dir.TrimEnd('\')
    }
}

function Get-ConfigDir {
    return $script:ClearCConfigDir
}

function Set-ProfileContext {
    param(
        [Parameter(Mandatory = $true)][string]$UserProfile,
        [string]$LocalAppData = '',
        [string]$AppData = ''
    )
    $up = $UserProfile.TrimEnd('\')
    $script:ClearCProfileMap['USERPROFILE'] = $up
    if ([string]::IsNullOrWhiteSpace($LocalAppData)) {
        $script:ClearCProfileMap['LOCALAPPDATA'] = Join-Path $up 'AppData\Local'
    } else {
        $script:ClearCProfileMap['LOCALAPPDATA'] = $LocalAppData.TrimEnd('\')
    }
    if ([string]::IsNullOrWhiteSpace($AppData)) {
        $script:ClearCProfileMap['APPDATA'] = Join-Path $up 'AppData\Roaming'
    } else {
        $script:ClearCProfileMap['APPDATA'] = $AppData.TrimEnd('\')
    }
}

function Get-ProfileContext {
    return [pscustomobject]@{
        UserProfile  = $script:ClearCProfileMap['USERPROFILE']
        LocalAppData = $script:ClearCProfileMap['LOCALAPPDATA']
        AppData      = $script:ClearCProfileMap['APPDATA']
    }
}

function Expand-PathVar {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    $p = $Path
    foreach ($key in @('LOCALAPPDATA', 'APPDATA', 'USERPROFILE')) {
        $val = $script:ClearCProfileMap[$key]
        if (-not [string]::IsNullOrWhiteSpace($val)) {
            $pattern = '%' + $key + '%'
            $p = [System.Text.RegularExpressions.Regex]::Replace(
                $p,
                [System.Text.RegularExpressions.Regex]::Escape($pattern),
                [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $val },
                [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
            )
        }
    }
    $p = [Environment]::ExpandEnvironmentVariables($p)
    return $p.TrimEnd('\')
}

function ConvertTo-PortablePath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    $p = $Path.TrimEnd('\')
    $ctx = Get-ProfileContext
    $pairs = @(
        @{ Token = '%LOCALAPPDATA%'; Base = $ctx.LocalAppData },
        @{ Token = '%APPDATA%';      Base = $ctx.AppData },
        @{ Token = '%USERPROFILE%';  Base = $ctx.UserProfile }
    )
    foreach ($pair in $pairs) {
        if ([string]::IsNullOrWhiteSpace($pair.Base)) { continue }
        $b = $pair.Base.TrimEnd('\')
        if ($p.Equals($b, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $pair.Token
        }
        if ($p.StartsWith($b + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $pair.Token + $p.Substring($b.Length)
        }
    }
    return $p
}

function Read-JsonUtf8 {
    param([string]$Path)
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Write-Utf8Json {
    param($Object, [string]$Path)
    $json = $Object | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-IsReparsePoint {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $false }
    return [bool]($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

function Get-LinkTarget {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }
    if (-not ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return $null }
    $t = $item.Target
    if ($t -is [array]) { $t = $t[0] }
    if ($t) { return ([string]$t).TrimEnd('\') }
    return '<reparse>'
}

# Returns the first ancestor (or self) that is a junction/reparse point, else ''.
# A path under a junction physically lives elsewhere - never clean it from C:.
function Get-ReparseAncestor {
    param([string]$Path)
    $p = $Path.TrimEnd('\')
    while ($p -and $p.Length -gt 3) {
        if ((Test-Path -LiteralPath $p) -and (Test-IsReparsePoint $p)) { return $p }
        $p = Split-Path -Parent $p
    }
    return ''
}

# Iterative BFS to find any reparse point (junction or symlink) strictly below $RootPath.
# Never descends into reparse points.
function Find-NestedReparsePoints {
    param(
        [Parameter(Mandatory = $true)][string]$RootPath,
        [int]$MaxResults = 1
    )
    $found = New-Object 'System.Collections.Generic.List[string]'
    $root = $RootPath.TrimEnd('\')
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    if (Test-IsReparsePoint $root) { return @() }
    $rootItem = Get-Item -LiteralPath $root -Force -ErrorAction SilentlyContinue
    if ($null -eq $rootItem -or -not $rootItem.PSIsContainer) { return @() }

    $queue = New-Object 'System.Collections.Generic.Queue[string]'
    $queue.Enqueue($root)
    while ($queue.Count -gt 0) {
        $dir = $queue.Dequeue()
        $entries = $null
        try {
            $di = New-Object System.IO.DirectoryInfo($dir)
            $entries = $di.EnumerateFileSystemInfos()
        } catch {
            continue
        }
        try {
            foreach ($entry in $entries) {
                $isReparse = [bool]($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
                if ($isReparse) {
                    $found.Add($entry.FullName.TrimEnd('\'))
                    if ($MaxResults -gt 0 -and $found.Count -ge $MaxResults) {
                        return $found.ToArray()
                    }
                    continue
                }
                if ($entry -is [System.IO.DirectoryInfo]) {
                    $queue.Enqueue($entry.FullName)
                }
            }
        } catch {
            continue
        }
    }
    return $found.ToArray()
}

# Iterative BFS file search that NEVER descends into junctions/reparse points.
# Returns [System.IO.FileInfo[]] matching any wildcard in $Patterns (case-insensitive).
function Find-MatchingFilesNoReparse {
    param(
        [Parameter(Mandatory = $true)][string]$RootPath,
        [Parameter(Mandatory = $true)][string[]]$Patterns,
        [switch]$Recurse,
        [int]$MaxResults = 0
    )
    $matches = New-Object 'System.Collections.Generic.List[System.IO.FileInfo]'
    $root = $RootPath.TrimEnd('\')
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    if (Test-IsReparsePoint $root) { return @() }
    $rootItem = Get-Item -LiteralPath $root -Force -ErrorAction SilentlyContinue
    if ($null -eq $rootItem -or -not $rootItem.PSIsContainer) { return @() }

    $activePatterns = @($Patterns | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($activePatterns.Count -eq 0) { return @() }

    $queue = New-Object 'System.Collections.Generic.Queue[string]'
    $queue.Enqueue($root)
    while ($queue.Count -gt 0) {
        $dir = $queue.Dequeue()
        $entries = $null
        try {
            $di = New-Object System.IO.DirectoryInfo($dir)
            $entries = $di.EnumerateFileSystemInfos()
        } catch {
            continue
        }
        try {
            foreach ($entry in $entries) {
                $isReparse = [bool]($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
                if ($isReparse) { continue }
                if ($entry -is [System.IO.DirectoryInfo]) {
                    if ($Recurse) { $queue.Enqueue($entry.FullName) }
                } else {
                    $name = $entry.Name
                    $matched = $false
                    foreach ($pat in $activePatterns) {
                        if ($name -like $pat) { $matched = $true; break }
                    }
                    if ($matched) {
                        $matches.Add([System.IO.FileInfo]$entry)
                        if ($MaxResults -gt 0 -and $matches.Count -ge $MaxResults) {
                            return $matches.ToArray()
                        }
                    }
                }
            }
        } catch {
            continue
        }
    }
    return $matches.ToArray()
}

# Junction-safe size: robocopy /L /XJ never follows junctions, handles long paths, fast.
function Get-DirStats {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{ Exists = $false; Bytes = 0L; Files = 0L }
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return [pscustomobject]@{ Exists = $false; Bytes = 0L; Files = 0L } }
    if (-not $item.PSIsContainer) {
        return [pscustomobject]@{ Exists = $true; Bytes = [int64]$item.Length; Files = 1L }
    }
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        return [pscustomobject]@{ Exists = $true; Bytes = 0L; Files = 0L }
    }
    $src = $Path.TrimEnd('\')
    if ($src -match '^[A-Za-z]:$') { $src = $src + '\.' }
    $out = & robocopy.exe $src NUL /L /S /XJ /BYTES /NP /NFL /NDL /NJH /R:0 /W:0 2>$null
    $nums = @()
    foreach ($l in $out) {
        if ($l -match ':\s+(\d+)\s+\d+') { $nums += [int64]$Matches[1] }
    }
    $bytes = 0L; $files = 0L
    if ($nums.Count -ge 3) { $bytes = $nums[$nums.Count - 1]; $files = $nums[$nums.Count - 2] }
    return [pscustomobject]@{ Exists = $true; Bytes = $bytes; Files = $files }
}

function Format-MB { param([int64]$Bytes) return [math]::Round($Bytes / 1MB, 2) }

function Get-DriveFree {
    $r = @{}
    foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
        if ($d.IsReady -and $d.DriveType -eq 'Fixed') {
            $r[$d.Name.Substring(0, 2)] = [pscustomobject]@{
                FreeBytes = [int64]$d.AvailableFreeSpace
                FreeGB    = [math]::Round($d.AvailableFreeSpace / 1GB, 2)
                TotalGB   = [math]::Round($d.TotalSize / 1GB, 2)
            }
        }
    }
    return $r
}

function Merge-StringArrayUnique {
    param([array]$Base, [array]$Extra)
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($arr in @($Base, $Extra)) {
        if ($null -eq $arr) { continue }
        foreach ($item in $arr) {
            $s = [string]$item
            if ([string]::IsNullOrWhiteSpace($s)) { continue }
            if ($seen.Add($s)) { $out.Add($s) }
        }
    }
    return $out.ToArray()
}

# Loads two-layer config: protected.default.json + protected.local.json (optional).
# Falls back to legacy protected.json if neither default nor local exists.
function Get-ProtectedConfig {
    $defaultPath = Join-Path $script:ClearCConfigDir 'protected.default.json'
    $localPath   = Join-Path $script:ClearCConfigDir 'protected.local.json'
    $legacyPath  = Join-Path $script:ClearCConfigDir 'protected.json'

    $hasDefault = Test-Path -LiteralPath $defaultPath
    $hasLocal   = Test-Path -LiteralPath $localPath
    $usingLegacy = $false

    $baseCfg = $null
    $localCfg = $null
    if ($hasDefault) {
        $baseCfg = Read-JsonUtf8 $defaultPath
    }
    if ($hasLocal) {
        $localCfg = Read-JsonUtf8 $localPath
    }
    if (-not $hasDefault -and -not $hasLocal -and (Test-Path -LiteralPath $legacyPath)) {
        $baseCfg = Read-JsonUtf8 $legacyPath
        $usingLegacy = $true
    }

    $protMap = [ordered]@{}
    foreach ($src in @($baseCfg, $localCfg)) {
        if ($null -eq $src -or $null -eq $src.protected) { continue }
        foreach ($e in $src.protected) {
            if (-not $e.path) { continue }
            $k = ([string]$e.path).TrimEnd('\').ToLowerInvariant()
            $protMap[$k] = [pscustomobject]@{
                path   = [string]$e.path
                reason = [string]$e.reason
                size   = [bool]$e.size
                strict = [bool]$e.strict
            }
        }
    }

    $juncMap = [ordered]@{}
    foreach ($src in @($baseCfg, $localCfg)) {
        if ($null -eq $src -or $null -eq $src.junctions) { continue }
        foreach ($j in $src.junctions) {
            if (-not $j.path -or -not $j.target) { continue }
            $k = ([string]$j.path).TrimEnd('\').ToLowerInvariant()
            $juncMap[$k] = [pscustomobject]@{
                path   = [string]$j.path
                target = [string]$j.target
            }
        }
    }

    return [pscustomobject]@{
        protected           = @($protMap.Values)
        junctions           = @($juncMap.Values)
        neverJunction       = Merge-StringArrayUnique -Base $(if ($baseCfg) { $baseCfg.neverJunction } else { @() }) -Extra $(if ($localCfg) { $localCfg.neverJunction } else { @() })
        keepFilePatterns    = Merge-StringArrayUnique -Base $(if ($baseCfg) { $baseCfg.keepFilePatterns } else { @() }) -Extra $(if ($localCfg) { $localCfg.keepFilePatterns } else { @() })
        warnFilePatterns    = Merge-StringArrayUnique -Base $(if ($baseCfg) { $baseCfg.warnFilePatterns } else { @() }) -Extra $(if ($localCfg) { $localCfg.warnFilePatterns } else { @() })
        denyRoots           = Merge-StringArrayUnique -Base $(if ($baseCfg) { $baseCfg.denyRoots } else { @() }) -Extra $(if ($localCfg) { $localCfg.denyRoots } else { @() })
        windowsAllowedUnder = Merge-StringArrayUnique -Base $(if ($baseCfg) { $baseCfg.windowsAllowedUnder } else { @() }) -Extra $(if ($localCfg) { $localCfg.windowsAllowedUnder } else { @() })
        HasLocalConfig      = $hasLocal
        LocalConfigPath     = $localPath
        DefaultConfigPath   = $defaultPath
        UsingLegacy         = $usingLegacy
    }
}

# Loads catalog.json and optionally merges catalog.local.json (matching id overrides).
function Get-CatalogConfig {
    $catPath   = Join-Path $script:ClearCConfigDir 'catalog.json'
    $localPath = Join-Path $script:ClearCConfigDir 'catalog.local.json'
    $base = $(if (Test-Path -LiteralPath $catPath) { Read-JsonUtf8 $catPath } else { [pscustomobject]@{ items = @(); commands = @() } })
    if (-not (Test-Path -LiteralPath $localPath)) {
        return $base
    }
    $local = Read-JsonUtf8 $localPath

    $itemMap = [ordered]@{}
    foreach ($it in @($base.items)) {
        if ($it -and $it.id) { $itemMap[([string]$it.id).ToLowerInvariant()] = $it }
    }
    foreach ($it in @($local.items)) {
        if ($it -and $it.id) { $itemMap[([string]$it.id).ToLowerInvariant()] = $it }
    }

    $cmdMap = [ordered]@{}
    foreach ($cm in @($base.commands)) {
        if ($cm -and $cm.id) { $cmdMap[([string]$cm.id).ToLowerInvariant()] = $cm }
    }
    foreach ($cm in @($local.commands)) {
        if ($cm -and $cm.id) { $cmdMap[([string]$cm.id).ToLowerInvariant()] = $cm }
    }

    return [pscustomobject]@{
        items    = @($itemMap.Values)
        commands = @($cmdMap.Values)
    }
}

# Expand merged protected config into a flat list of concrete entries.
function Get-ProtectedEntries {
    $cfg = Get-ProtectedConfig
    $list = @()
    foreach ($e in $cfg.protected) {
        $p = Expand-PathVar $e.path
        if ($p -match '[\*\?]') {
            $matched = @(Get-Item -Path $p -Force -ErrorAction SilentlyContinue)
            foreach ($m in $matched) {
                $list += [pscustomobject]@{ Path = $m.FullName.TrimEnd('\'); Reason = $e.reason; Size = [bool]$e.size; Strict = [bool]$e.strict }
            }
            if ($matched.Count -eq 0) {
                $list += [pscustomobject]@{ Path = $p; Reason = $e.reason; Size = $false; Strict = [bool]$e.strict }
            }
        } else {
            $list += [pscustomobject]@{ Path = $p; Reason = $e.reason; Size = [bool]$e.size; Strict = [bool]$e.strict }
        }
    }
    foreach ($j in $cfg.junctions) {
        $list += [pscustomobject]@{ Path = (Expand-PathVar $j.path); Reason = ('junction -> ' + $j.target); Size = $false; Strict = $false }
        $list += [pscustomobject]@{ Path = (Expand-PathVar $j.target); Reason = ('junction target of ' + $j.path); Size = $false; Strict = $false }
    }
    return $list
}

# Discover user-level junctions (depth <= 2 under LOCALAPPDATA, depth 1 elsewhere).
# Filters out standard Windows legacy compatibility junctions and intra-profile links.
function Get-UserJunctions {
    param($ProfileContext = $null)
    if ($null -eq $ProfileContext) { $ProfileContext = Get-ProfileContext }

    $legacyNames = @(
        'Application Data', 'Cookies', 'Local Settings', 'My Documents',
        'NetHood', 'PrintHood', 'Recent', 'SendTo', 'Start Menu', 'Templates',
        'History', 'Temporary Internet Files'
    )
    $roots = @(
        $ProfileContext.UserProfile,
        $ProfileContext.LocalAppData,
        $ProfileContext.AppData,
        (Join-Path $ProfileContext.LocalAppData 'Programs')
    )
    $raw = @()
    foreach ($r in $roots) {
        if ([string]::IsNullOrWhiteSpace($r) -or -not (Test-Path -LiteralPath $r)) { continue }
        foreach ($c in @(Get-ChildItem -LiteralPath $r -Force -Directory -ErrorAction SilentlyContinue)) {
            if ($legacyNames -contains $c.Name) { continue }
            if ($c.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                $raw += [pscustomobject]@{ Path = $c.FullName.TrimEnd('\'); Target = (Get-LinkTarget $c.FullName) }
            } elseif ($r -eq $ProfileContext.LocalAppData) {
                foreach ($g in @(Get-ChildItem -LiteralPath $c.FullName -Force -Directory -ErrorAction SilentlyContinue)) {
                    if ($legacyNames -contains $g.Name) { continue }
                    if ($g.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                        $raw += [pscustomobject]@{ Path = $g.FullName.TrimEnd('\'); Target = (Get-LinkTarget $g.FullName) }
                    }
                }
            }
        }
    }

    $up = $ProfileContext.UserProfile.TrimEnd('\')
    $filtered = @($raw | Sort-Object Path -Unique | Where-Object {
        if (-not $_.Target -or $_.Target -eq '<reparse>') { return $false }
        foreach ($sub in @('AppData', 'Documents', 'Desktop')) {
            if (Test-PathUnder -Child $_.Target -Parent (Join-Path $up $sub)) { return $false }
        }
        return $true
    })
    return $filtered
}

# True if $Child equals $Parent or lies under it (case-insensitive).
function Test-PathUnder {
    param([string]$Child, [string]$Parent)
    if ([string]::IsNullOrWhiteSpace($Child) -or [string]::IsNullOrWhiteSpace($Parent)) { return $false }
    $c = $Child.TrimEnd('\').ToLowerInvariant()
    $p = $Parent.TrimEnd('\').ToLowerInvariant()
    if ($c -eq $p) { return $true }
    return $c.StartsWith($p + '\')
}
