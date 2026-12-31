# clear-c

Safe, portable, verification-backed Windows C-drive (and secondary drive) cleanup Agent Skill following the open `SKILL.md` specification.

Workflow: **First-run local onboarding → Read-only baseline snapshot → Layered scan → Tiered plan (A normal / B admin UAC / C user decision) → DryRun → Guarded deletion → Automatic verification loop**.

## Key Features

- **Portable Two-Layer Config**:
  - `config/protected.default.json` (tracked): generic Windows baseline (`Documents`, `Desktop`, `Downloads`, `Pictures`, `Videos`, `Music`, `.ssh`, `.gnupg`, chat DBs, `denyRoots`, `keepFilePatterns`, `warnFilePatterns`).
  - `config/protected.local.json` (gitignored): machine-specific protected paths, detected junctions, and `neverJunction` rules generated automatically by `scripts/init-protected.ps1`.
- **Deep Junction Safety**:
  - Sizing uses `robocopy /L /S /XJ` (never follows junctions).
  - Deletion and file-pattern scanning use iterative BFS helpers that never descend into junctions/reparse points and skip any target or subfolder containing nested junctions (`CONTAINS_REPARSE_POINT`).
- **Cross-Account UAC Profile Anchoring**:
  - `baseline.json` records the original `UserProfile`, `LocalAppData`, and `AppData`. Both `clean-targets.ps1` and `verify-protected.ps1` accept `-UserProfile` (or inherit it from `baseline.json`), so elevating Group B under a different administrator account still protects and verifies the original user's data.
- **Tiered Guards & Loop Verification**:
  - Hard blocks: `PROTECTED`, `CONTAINS_PROTECTED`, `REPARSE_POINT`, `CONTAINS_REPARSE_POINT`, `KEEP_PATTERN_FOUND`, `APP_RUNNING`, `DENY_ROOT`, `NEEDS_ADMIN`.
  - Soft warnings: `WARN_CONFIG_FILES` for `*.json`, `*.ini`, `*.xml`, `*.yaml`, `*.cfg`, etc.
  - Small critical folders can set `"strict": true` so any file count drop raises `WARN` (and emptying raises `FAIL`).
- **Exit Codes**: `0` PASS, `1` verify FAIL, `2` verify WARN, `3` targets skipped / needs admin.
- **Automated Sandbox Regression Suite**: `tests/run-tests.ps1` runs end-to-end tests in an isolated temp directory on `windows-latest` for every push, PR, and release tag.

## Repository Layout

```text
clear-c/
├── .github/workflows/
│   ├── ci.yml                         # push / PR sandbox regression tests
│   └── release.yml                    # v* tag test, package (excludes *.local.json), and release
├── SKILL.md                           # Host-agnostic skill specification & workflow
├── config/
│   ├── catalog.json                   # Known cleanup candidates (A/B/C groups)
│   ├── protected.default.json         # Generic tracked Windows protection baseline
│   └── protected.local.example.json   # Example per-machine override template
├── references/
│   ├── cleanup-knowledge.md           # General Windows cleanup & triage knowledge
│   └── migrate-to-d.md                # Junction migration & repair guide
├── scripts/
│   ├── common.ps1                     # Shared helpers (two-layer config, BFS reparse guards, Get-DirStats)
│   ├── init-protected.ps1             # Phase 0 first-run onboarding (generates protected.local.json)
│   ├── scan-c.ps1                     # Read-only scan (supports -Fast / -Drive)
│   ├── clean-targets.ps1              # DryRun, guarded deletion, auto-verify
│   └── verify-protected.ps1           # Baseline snapshot & verification loop
├── tests/
│   └── run-tests.ps1                  # Zero-dependency PS 5.1 sandbox regression suite
├── CHANGELOG.md
├── LICENSE                            # MIT License
└── README.md
```

## Quick Install

### Option 1: Git Clone (recommended)

```powershell
git clone https://github.com/lxml12332/clear-c.git "$env:USERPROFILE\.gemini\config\skills\clear-c"
```

### Option 2: GitHub Releases

Download `clear-c-vX.Y.Z.zip` from [Releases](https://github.com/lxml12332/clear-c/releases) and extract it into your agent's skills directory (for example, `%USERPROFILE%\.gemini\config\skills\clear-c` or `%USERPROFILE%\.claude\skills\clear-c`).

## Manual Quick Start

```powershell
$s = ".\scripts"
powershell -NoProfile -ExecutionPolicy Bypass -File "$s\init-protected.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File "$s\verify-protected.ps1" -Mode Snapshot -SnapshotPath ".\baseline.json"
powershell -NoProfile -ExecutionPolicy Bypass -File "$s\scan-c.ps1" -OutJson ".\scan.json"
```

## Running Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

## Requirements

- Windows 10 / 11
- Windows PowerShell 5.1+ (no external dependencies)

## License

[MIT](./LICENSE)
