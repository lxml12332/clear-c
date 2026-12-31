# clear-c automated sandbox regression test suite (ASCII only; Windows PowerShell 5.1 compatible)
# Exit 0 when all checks pass, 1 otherwise.

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$scriptsDir = Join-Path $repoRoot 'scripts'
$psExe = (Get-Command powershell.exe -ErrorAction Stop).Source

$passed = 0
$failed = 0
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Message"
    } else {
        $script:failed++
        Write-Host "[FAIL] $Message" -ForegroundColor Red
    }
}

function Run-Script {
    param(
        [string]$ScriptName,
        [string[]]$Arguments
    )
    $scriptPath = Join-Path $scriptsDir $ScriptName
    $oldPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $psExe -NoProfile -ExecutionPolicy Bypass -File $scriptPath @Arguments 2>&1 | Out-String
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldPref
    }
    return [pscustomobject]@{ ExitCode = $code; Output = $out }
}

function Remove-TestTreeSafely {
    param([string]$Root)
    if (-not (Test-Path -LiteralPath $Root)) { return }
    # First remove all reparse points without descending into them.
    $queue = New-Object 'System.Collections.Generic.Queue[string]'
    $links = New-Object 'System.Collections.Generic.List[string]'
    $queue.Enqueue($Root)
    while ($queue.Count -gt 0) {
        $dir = $queue.Dequeue()
        try {
            $di = New-Object System.IO.DirectoryInfo($dir)
            foreach ($entry in $di.EnumerateFileSystemInfos()) {
                if ($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                    $links.Add($entry.FullName)
                } elseif ($entry -is [System.IO.DirectoryInfo]) {
                    $queue.Enqueue($entry.FullName)
                }
            }
        } catch { continue }
    }
    for ($i = $links.Count - 1; $i -ge 0; $i--) {
        cmd /c rmdir "$($links[$i])" 2>$null | Out-Null
    }
    Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue
}

# 1. JSON validation
Write-Host "`n--- 1. JSON syntax validation ---"
$jsonFiles = @(Get-ChildItem -Path (Join-Path $repoRoot 'config') -Filter '*.json')
Assert-True ($jsonFiles.Count -ge 3) "Found at least 3 config JSON files ($($jsonFiles.Count))"
foreach ($jf in $jsonFiles) {
    $ok = $true
    try { Get-Content -LiteralPath $jf.FullName -Raw -Encoding UTF8 | ConvertFrom-Json | Out-Null } catch { $ok = $false }
    Assert-True $ok "Valid JSON: $($jf.Name)"
}

# 2. PowerShell AST validation + ASCII-only check
Write-Host "`n--- 2. PowerShell AST & ASCII validation ---"
$psFiles = @()
$psFiles += @(Get-ChildItem -Path $scriptsDir -Filter '*.ps1')
$psFiles += @(Get-ChildItem -Path $PSScriptRoot -Filter '*.ps1')
foreach ($pf in $psFiles) {
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($pf.FullName, [ref]$null, [ref]$errors) | Out-Null
    Assert-True ($errors.Count -eq 0) "AST valid: $($pf.Name)"
    $raw = [System.IO.File]::ReadAllText($pf.FullName, [System.Text.Encoding]::UTF8)
    $nonAscii = ($raw -match '[^\x00-\x7F]')
    Assert-True (-not $nonAscii) "ASCII-only (PS 5.1 safe): $($pf.Name)"
}

# 3. Privacy check (no personal identifiers / machine history in repo files)
Write-Host "`n--- 3. Privacy lint ---"
$bannedPatterns = @(
    '34312',
    'MovedFromC',
    'Kaoyan',
    'amoA',
    'BioEdit',
    'Redmi Book',
    'perfectworldarena',
    '5E\u5bf9\u6218\u5e73\u53f0',
    '\u8bcd\u4e91\u793a\u4f8b',
    '20241021_',
    'Doubao'
)
$checkFiles = @()
foreach ($rel in @('SKILL.md', 'README.md', 'CHANGELOG.md')) {
    $fp = Join-Path $repoRoot $rel
    if (Test-Path -LiteralPath $fp) { $checkFiles += Get-Item -LiteralPath $fp }
}
$checkFiles += @(Get-ChildItem -Path (Join-Path $repoRoot 'config') -Filter '*.json')
$checkFiles += @(Get-ChildItem -Path $scriptsDir -Filter '*.ps1')
$checkFiles += @(Get-ChildItem -Path (Join-Path $repoRoot 'references') -Filter '*.md')

$privacyHits = @()
foreach ($cf in $checkFiles) {
    $content = [System.IO.File]::ReadAllText($cf.FullName, [System.Text.Encoding]::UTF8)
    foreach ($pat in $bannedPatterns) {
        if ([System.Text.RegularExpressions.Regex]::IsMatch($content, $pat, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
            $privacyHits += "$($cf.Name) matched /$pat/"
        }
    }
}
Assert-True ($privacyHits.Count -eq 0) "No personal strings in tracked files ($(if ($privacyHits.Count) { $privacyHits -join '; ' } else { 'clean' }))"

# 4. Sandbox regression tests
$sandbox = Join-Path $env:TEMP ('clear-c-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$fakeProfile = Join-Path $sandbox 'FakeUser'
$fakeLocal = Join-Path $fakeProfile 'AppData\Local'
$fakeRoaming = Join-Path $fakeProfile 'AppData\Roaming'
$fakeConfig = Join-Path $sandbox 'config'
$fakeRun = Join-Path $sandbox 'run'
$extTarget = Join-Path $sandbox 'ExternalData'
$nestedTarget = Join-Path $sandbox 'NestedExternalData'
$neverJuncTarget = Join-Path $sandbox 'NeverJuncTarget'

try {
    New-Item -ItemType Directory -Force -Path $fakeLocal, $fakeRoaming, $fakeConfig, $fakeRun, $extTarget, $nestedTarget, $neverJuncTarget | Out-Null
    Copy-Item -LiteralPath (Join-Path $repoRoot 'config\protected.default.json') -Destination $fakeConfig
    Copy-Item -LiteralPath (Join-Path $repoRoot 'config\catalog.json') -Destination $fakeConfig

    # Populate fake user profile
    $protDir = Join-Path $fakeProfile 'Documents'
    $strictDir = Join-Path $fakeProfile '.ssh'
    $neverJuncDir = Join-Path $fakeLocal 'Claude-3p'
    $juncLink = Join-Path $fakeLocal 'MyLinkedApp'
    $aiDir = Join-Path $fakeProfile '.codex'
    $safeCache = Join-Path $fakeLocal 'SafeCache'
    $dbDir = Join-Path $fakeLocal 'DbDir'
    $cfgWarnDir = Join-Path $fakeLocal 'CfgWarnDir'
    $deepJuncFolder = Join-Path $fakeLocal 'DeepJuncFolder'
    $deepJuncParent = Join-Path $deepJuncFolder 'sub'
    $deepJuncLink = Join-Path $deepJuncParent 'link'
    $contentsMixDir = Join-Path $fakeLocal 'ContentsMixDir'
    $contentsSafeFile = Join-Path $contentsMixDir 'safe.tmp'
    $contentsSubWithJunc = Join-Path $contentsMixDir 'subWithJunc'
    $contentsNestedLink = Join-Path $contentsSubWithJunc 'innerLink'
    $containsProtDir = Join-Path $fakeLocal 'ContainsProtDir'
    $protInsideDir = Join-Path $containsProtDir 'secret'
    $filesModeDir = Join-Path $fakeLocal 'FilesModeDir'
    $filesModeLink = Join-Path $filesModeDir 'juncSub'

    New-Item -ItemType Directory -Force -Path $protDir, $strictDir, $neverJuncDir, $aiDir, $safeCache, $dbDir, $cfgWarnDir, $deepJuncParent, $contentsSubWithJunc, $protInsideDir, $filesModeDir | Out-Null

    Set-Content -LiteralPath (Join-Path $protDir 'doc.txt') -Value 'keep me'
    Set-Content -LiteralPath (Join-Path $strictDir 'id_ed25519') -Value 'private-key'
    Set-Content -LiteralPath (Join-Path $strictDir 'config') -Value 'Host test'
    Set-Content -LiteralPath (Join-Path $neverJuncDir 'vm.txt') -Value 'real dir'
    Set-Content -LiteralPath (Join-Path $aiDir 'state.txt') -Value 'ai data'
    Set-Content -LiteralPath (Join-Path $extTarget 'sentinel.txt') -Value 'do not touch'
    Set-Content -LiteralPath (Join-Path $nestedTarget 'nested-sentinel.txt') -Value 'do not touch nested'
    Set-Content -LiteralPath (Join-Path $nestedTarget 'drop.tmp') -Value 'should not be deleted via junction'
    Set-Content -LiteralPath (Join-Path $neverJuncTarget 'x.txt') -Value 'bad link'
    Set-Content -LiteralPath (Join-Path $safeCache 'cache1.tmp') -Value ('x' * 2048)
    Set-Content -LiteralPath (Join-Path $dbDir 'app.db') -Value 'sqlite data'
    Set-Content -LiteralPath (Join-Path $cfgWarnDir 'settings.json') -Value '{"ok":true}'
    Set-Content -LiteralPath (Join-Path $cfgWarnDir 'cache.tmp') -Value 'temp'
    Set-Content -LiteralPath $contentsSafeFile -Value 'delete me'
    Set-Content -LiteralPath (Join-Path $contentsSubWithJunc 'keep_sibling.txt') -Value 'keep folder'
    Set-Content -LiteralPath (Join-Path $protInsideDir 'important.txt') -Value 'keep inside'
    Set-Content -LiteralPath (Join-Path $filesModeDir 'top.tmp') -Value 'delete top tmp'

    cmd /c mklink /J "$juncLink" "$extTarget" | Out-Null
    cmd /c mklink /J "$deepJuncLink" "$nestedTarget" | Out-Null
    cmd /c mklink /J "$contentsNestedLink" "$nestedTarget" | Out-Null
    cmd /c mklink /J "$filesModeLink" "$nestedTarget" | Out-Null
    Assert-True (Test-Path -LiteralPath $juncLink) 'Created test junction'
    Assert-True (Test-Path -LiteralPath $deepJuncLink) 'Created nested test junction'

    # 5. Test init-protected.ps1
    Write-Host "`n--- 4. init-protected.ps1 onboarding ---"
    $initOut = Join-Path $fakeConfig 'protected.local.json'
    $res = Run-Script -ScriptName 'init-protected.ps1' -Arguments @('-ConfigDir', $fakeConfig, '-UserProfile', $fakeProfile, '-OutPath', $initOut)
    Assert-True ($res.ExitCode -eq 0) "init-protected.ps1 exited 0"
    Assert-True (Test-Path -LiteralPath $initOut) "Generated protected.local.json"
    $genCfg = Get-Content -LiteralPath $initOut -Raw -Encoding UTF8 | ConvertFrom-Json
    $hasJunc = @($genCfg.junctions | Where-Object { $_.path -like '*MyLinkedApp' }).Count -gt 0
    $hasCodex = @($genCfg.protected | Where-Object { $_.path -eq '%USERPROFILE%\.codex' }).Count -gt 0
    Assert-True $hasJunc "init-protected detected MyLinkedApp junction"
    Assert-True $hasCodex "init-protected detected .codex folder"

    # Add custom protected subfolder for CONTAINS_PROTECTED test
    $genCfg.protected = @($genCfg.protected) + @([pscustomobject]@{ path = '%LOCALAPPDATA%\ContainsProtDir\secret'; reason = 'test secret'; size = $true })
    [System.IO.File]::WriteAllText($initOut, ($genCfg | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))

    # 6. Test Snapshot + Check (PASS) + cross-account profile anchoring
    Write-Host "`n--- 5. verify-protected.ps1 & cross-account profile ---"
    $baseline = Join-Path $fakeRun 'baseline.json'
    $resSnap = Run-Script -ScriptName 'verify-protected.ps1' -Arguments @('-Mode', 'Snapshot', '-SnapshotPath', $baseline, '-ConfigDir', $fakeConfig, '-UserProfile', $fakeProfile)
    Assert-True ($resSnap.ExitCode -eq 0) "Snapshot exited 0"
    $snapObj = Get-Content -LiteralPath $baseline -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($snapObj.Profile.UserProfile -eq $fakeProfile) "Snapshot persisted Profile.UserProfile"

    # Call Check WITHOUT -UserProfile (must inherit from baseline.json even though $env:USERPROFILE differs!)
    $resChk = Run-Script -ScriptName 'verify-protected.ps1' -Arguments @('-Mode', 'Check', '-SnapshotPath', $baseline, '-ConfigDir', $fakeConfig)
    Assert-True ($resChk.ExitCode -eq 0) "Check inherited profile from baseline and exited 0 (PASS)"

    # Verify two-layer merge directly by dot-sourcing common.ps1
    . (Join-Path $scriptsDir 'common.ps1')
    Set-ConfigDir $fakeConfig
    Set-ProfileContext -UserProfile $fakeProfile
    $mergedCfg = Get-ProtectedConfig
    Assert-True ($mergedCfg.HasLocalConfig -eq $true) "Two-layer config reports HasLocalConfig=true"
    Assert-True (@($mergedCfg.protected | Where-Object { $_.path -like '*Documents' }).Count -eq 1) "Default protected entry retained in merge"
    Assert-True (@($mergedCfg.protected | Where-Object { $_.path -like '*ContainsProtDir\secret' }).Count -eq 1) "Local protected entry retained in merge"

    # 7. Test clean-targets.ps1 DryRun guards
    Write-Host "`n--- 6. clean-targets.ps1 DryRun guards ---"
    $targetsJson = Join-Path $fakeRun 'targets.json'
    $targets = @(
        [pscustomobject]@{ id = 't-prot';     path = '%USERPROFILE%\Documents';               mode = 'contents' },
        [pscustomobject]@{ id = 't-cprot';    path = '%LOCALAPPDATA%\ContainsProtDir';        mode = 'folder' },
        [pscustomobject]@{ id = 't-junc';     path = '%LOCALAPPDATA%\MyLinkedApp';            mode = 'folder' },
        [pscustomobject]@{ id = 't-deepj';    path = '%LOCALAPPDATA%\DeepJuncFolder';         mode = 'folder' },
        [pscustomobject]@{ id = 't-db';       path = '%LOCALAPPDATA%\DbDir';                  mode = 'contents' },
        [pscustomobject]@{ id = 't-deny';     path = '%LOCALAPPDATA%';                        mode = 'contents' },
        [pscustomobject]@{ id = 't-warn';     path = '%LOCALAPPDATA%\CfgWarnDir';             mode = 'contents' },
        [pscustomobject]@{ id = 't-mix';      path = '%LOCALAPPDATA%\ContentsMixDir';         mode = 'contents' },
        [pscustomobject]@{ id = 't-files';    path = '%LOCALAPPDATA%\FilesModeDir';           mode = 'files'; filter = '*.tmp'; recurse = $true },
        [pscustomobject]@{ id = 't-safe';     path = '%LOCALAPPDATA%\SafeCache';              mode = 'contents' }
    )
    [System.IO.File]::WriteAllText($targetsJson, ($targets | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))

    $dryLog = Join-Path $fakeRun 'dry.log'
    # Omit -UserProfile to prove clean-targets inherits it from baseline.json
    $resDry = Run-Script -ScriptName 'clean-targets.ps1' -Arguments @('-TargetsFile', $targetsJson, '-LogPath', $dryLog, '-SnapshotPath', $baseline, '-ConfigDir', $fakeConfig, '-DryRun')
    $dryText = Get-Content -LiteralPath $dryLog -Raw -Encoding UTF8
    Assert-True ($resDry.ExitCode -eq 3) "DryRun exited 3 due to skipped targets (got $($resDry.ExitCode))"
    Assert-True ($dryText -match 'PROTECTED:') "DryRun caught PROTECTED"
    Assert-True ($dryText -match 'CONTAINS_PROTECTED:') "DryRun caught CONTAINS_PROTECTED"
    Assert-True ($dryText -match 'REPARSE_POINT:') "DryRun caught REPARSE_POINT"
    Assert-True ($dryText -match 'CONTAINS_REPARSE_POINT:') "DryRun caught CONTAINS_REPARSE_POINT"
    Assert-True ($dryText -match 'KEEP_PATTERN_FOUND:') "DryRun caught KEEP_PATTERN_FOUND"
    Assert-True ($dryText -match 'DENY_ROOT') "DryRun caught DENY_ROOT"
    Assert-True ($dryText -match 'WARN_CONFIG_FILES') "DryRun logged WARN_CONFIG_FILES for *.json"
    Assert-True ($dryText -match 'SKIP child contains reparse point:') "DryRun caught nested reparse point in contents mode"
    Assert-True (Test-Path -LiteralPath (Join-Path $safeCache 'cache1.tmp')) "DryRun deleted nothing (safe cache intact)"

    # 8. Test clean-targets.ps1 Real run (safe cleaned, junctions/protected untouched, verify PASS)
    Write-Host "`n--- 7. clean-targets.ps1 Real run ---"
    $realLog = Join-Path $fakeRun 'real.log'
    $resReal = Run-Script -ScriptName 'clean-targets.ps1' -Arguments @('-TargetsFile', $targetsJson, '-LogPath', $realLog, '-SnapshotPath', $baseline, '-ConfigDir', $fakeConfig)
    $realText = Get-Content -LiteralPath $realLog -Raw -Encoding UTF8
    Assert-True ($resReal.ExitCode -eq 3) "Real run exited 3 (verify PASS + skipped items, got $($resReal.ExitCode))"
    Assert-True ($realText -match 'VERIFY_EXIT=0') "Automatic post-clean verify passed (VERIFY_EXIT=0)"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $safeCache 'cache1.tmp'))) "SafeCache file was deleted"
    Assert-True (-not (Test-Path -LiteralPath $contentsSafeFile)) "ContentsMixDir safe sibling file was deleted"
    Assert-True (Test-Path -LiteralPath $contentsNestedLink) "ContentsMixDir nested junction link survived"
    Assert-True (Test-Path -LiteralPath (Join-Path $nestedTarget 'nested-sentinel.txt')) "Nested junction target sentinel survived"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $filesModeDir 'top.tmp'))) "FilesModeDir top.tmp was deleted"
    Assert-True (Test-Path -LiteralPath (Join-Path $nestedTarget 'drop.tmp')) "FilesModeDir did NOT delete drop.tmp through junction"
    Assert-True (Test-Path -LiteralPath (Join-Path $extTarget 'sentinel.txt')) "External junction target sentinel survived"
    Assert-True (Test-Path -LiteralPath $deepJuncLink) "DeepJuncFolder nested junction link survived"
    Assert-True (Test-Path -LiteralPath (Join-Path $dbDir 'app.db')) "Database file survived"
    Assert-True (Test-Path -LiteralPath (Join-Path $protDir 'doc.txt')) "Protected Documents file survived"
    Assert-True (Test-Path -LiteralPath (Join-Path $protInsideDir 'important.txt')) "Protected child inside ContainsProtDir survived"

    # 9. Test verify-protected strict WARN (exit 2)
    Write-Host "`n--- 8. verify-protected.ps1 strict WARN & FAIL ---"
    Remove-Item -LiteralPath (Join-Path $strictDir 'config') -Force
    $resWarn = Run-Script -ScriptName 'verify-protected.ps1' -Arguments @('-Mode', 'Check', '-SnapshotPath', $baseline, '-ConfigDir', $fakeConfig)
    Assert-True ($resWarn.ExitCode -eq 2) "Strict folder single-file drop returned exit 2 (WARN, got $($resWarn.ExitCode))"

    # 10. Test verify-protected neverJunction FAIL (exit 1)
    Remove-Item -LiteralPath $neverJuncDir -Recurse -Force
    cmd /c mklink /J "$neverJuncDir" "$neverJuncTarget" | Out-Null
    $resFail = Run-Script -ScriptName 'verify-protected.ps1' -Arguments @('-Mode', 'Check', '-SnapshotPath', $baseline, '-ConfigDir', $fakeConfig)
    Assert-True ($resFail.ExitCode -eq 1) "neverJunction turned into junction returned exit 1 (FAIL, got $($resFail.ExitCode))"

    # Restore neverJuncDir and remove protected dir to test disappearance FAIL
    if (Test-Path -LiteralPath $neverJuncDir) {
        $njItem = Get-Item -LiteralPath $neverJuncDir -Force -ErrorAction SilentlyContinue
        if ($njItem -and ($njItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            cmd /c rmdir "$neverJuncDir" 2>$null | Out-Null
        } else {
            Remove-Item -LiteralPath $neverJuncDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    New-Item -ItemType Directory -Force -Path $neverJuncDir | Out-Null
    Remove-Item -LiteralPath $protDir -Recurse -Force
    $resFail2 = Run-Script -ScriptName 'verify-protected.ps1' -Arguments @('-Mode', 'Check', '-SnapshotPath', $baseline, '-ConfigDir', $fakeConfig)
    Assert-True ($resFail2.ExitCode -eq 1) "Disappeared protected folder returned exit 1 (FAIL, got $($resFail2.ExitCode))"
}
finally {
    Remove-TestTreeSafely $sandbox
}

Write-Host ("`n=== SUMMARY: passed={0} failed={1} ===" -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
