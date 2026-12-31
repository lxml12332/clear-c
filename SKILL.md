---
name: clear-c
description: >-
  Safe, repeatable, verification-backed Windows C-drive (and secondary drive) cleanup workflow:
  first-run local protection onboarding -> read-only baseline snapshot -> layered scan ->
  tiered plan (A normal rights, B admin UAC, C user decision) -> DryRun -> guarded deletion ->
  automatic verification loop that proves protected directories and junctions remain intact.
  Use when the user asks to clean C:/D:, free disk space, clear caches, or run "clear-c".
version: "1.0.0"
license: MIT
compatibility: Windows 10/11, Windows PowerShell 5.1+
metadata:
  author: lxml12332
  repository: https://github.com/lxml12332/clear-c
---

# clear-c: Safe Windows Disk Cleanup Workflow

Environment: Windows 10/11, **Windows PowerShell 5.1+**.

## Core Rules (Always Follow)
1. **Read-only first**: Never delete anything during onboarding, snapshotting, or scanning. Always get explicit user confirmation of groups/IDs before deleting.
2. **Protect must-keep data**: Protection rules are layered:
   - [config/protected.default.json](config/protected.default.json): generic Windows baseline (personal folders, SSH/GPG keys, chat databases, `denyRoots`, `keepFilePatterns`, `warnFilePatterns`).
   - `config/protected.local.json` (gitignored): machine-specific protected folders, junctions, and `neverJunction` overrides generated in Phase 0.
   - Whenever the user says "do not touch X", **add X to `config/protected.local.json` first** before continuing.
3. **Least privilege first**: Execute Group A (standard user) first, then run Group B in one elevated UAC batch; Group C runs only items explicitly named by the user.
4. **DryRun before real delete**, then run automatic loop verification. On `FAIL` (exit code `1`), stop immediately and report honestly.
5. **Caches only for active apps**: Never delete databases, credentials, or user configs. If an app is running, ask the user to fully exit it (the script skips it automatically).
6. **Confirm leftovers before removing**: Before classifying a folder as an uninstalled-app leftover, check `InstalledMatch`, last-write timestamp, and confirm with the user when unsure. Folders written within the last 30 days are treated as active (cache subfolders only).
7. **Hard safety boundaries**: Never convert `neverJunction` folders (e.g. `%LOCALAPPDATA%\Claude-3p`) into junctions. Never delete `pagefile.sys` / `hiberfil.sys` directly. Never use registry cleaners. Never pass `DISM /ResetBase` by default.
8. **Never follow junctions**: Use `Get-DirStats` (`robocopy /L /S /XJ`) for sizing and the built-in BFS helpers for scanning. Never delete a target or subfolder containing a nested junction/reparse point.

## Working Directory & Invocation
Create a temporary run directory per session: `<RunDir>` (for example, `$env:TEMP\clear-c-<yyyyMMdd-HHmm>`).
Let `<SkillDir>` be the directory containing this `SKILL.md`, and `$s = "<SkillDir>\scripts"`.

Invoke scripts with Windows PowerShell 5.1 (use `;`, never `&&`):
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$s\<script>.ps1" ...
```

## Workflow

### Phase 0 — First-Run Setup (Local Protection Onboarding)
Check whether `<SkillDir>\config\protected.local.json` exists.
If it does **not** exist (or the user asks to re-initialize protections), run read-only discovery:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$s\init-protected.ps1"
```
This script:
- Auto-detects user-level junctions and protects their targets.
- Probes common AI/developer/config/sync folders (`~/.codex`, `~/.claude`, `~/.gemini`, `~/.cursor`, `~/.kube`, `~/.aws`, `~/.docker`, `OneDrive*`, VS Code user settings, etc.) and adds only those that exist.
- Prints top-level folders on non-C fixed drives as **manual review candidates** (not auto-added).

Show the generated `config/protected.local.json` and review candidates to the user so they can add work, lab, game, or personal data folders before cleaning. See [config/protected.local.example.json](config/protected.local.example.json) for format examples (including `"strict": true` for small critical folders).

### Phase 1 — Baseline Snapshot (Verification Start)
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$s\verify-protected.ps1" -Mode Snapshot -SnapshotPath "<RunDir>\baseline.json"
```
Records existence, file counts/sizes (for `size: true` entries), strictness flags, junction targets, `neverJunction` folders, and the active user profile (`UserProfile`, `LocalAppData`, `AppData`). If the baseline warns that a junction is unhealthy, tell the user before proceeding.

### Phase 2 — Read-Only Scan
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$s\scan-c.ps1" -OutJson "<RunDir>\scan.json"            # full scan
powershell -NoProfile -ExecutionPolicy Bypass -File "$s\scan-c.ps1" -Fast -OutJson "<RunDir>\scan.json"      # catalog + junctions only
powershell -NoProfile -ExecutionPolicy Bypass -File "$s\scan-c.ps1" -Drive D -OutJson "<RunDir>\scan-d.json" # secondary drive
```
Reports free space, **pending reboot status**, detected junctions (sizes exclude junctions via `/XJ`), [config/catalog.json](config/catalog.json) candidates, and unknown directories ≥ 100 MB (with uninstall-registry matching and last-write dates).

### Phase 3 — Classify Results
| Group | Criteria | Action |
|---|---|---|
| Protected | Matches `protected.default.json` or `protected.local.json`, junction/target, chat DB, personal documents, active app data | Never delete; summarize in the plan under "Protected" |
| A — Standard User | Catalog `group=A`, or pure cache subfolders under user profile (`Cache`, `Code Cache`, `GPUCache`, `Crashpad`, `Temp`, `*-updater`, shader caches) | Recommend |
| B — Administrator | `C:\ProgramData`, `C:\Windows\Temp`, `C:\AMD`, Windows Update download cache, `DISM` | Recommend; run together in one UAC prompt |
| C — User Decision | Uninstalled app leftovers, inactive app data, folders requiring app exit, Recycle Bin, SDKs, sign-in-resetting caches | Explain impact; execute only if explicitly selected |

For unknown large folders, consult [references/cleanup-knowledge.md](references/cleanup-knowledge.md). If still uncertain, place in Group C and note "uncertain — recommend keeping".

### Phase 4 — Present Plan & Wait for Confirmation
Present Groups A, B, and C as structured tables with: ID, path, size (MB/GB), last modified, cleanup impact, whether app must close, and whether admin is required. Include total estimated recovery, current free space, and a brief list of protected items. Ask the user which groups/IDs to execute (e.g. `A`, `A+B`, `A+B+C1`). **Delete nothing in this phase.**

### Phase 5 — Execute (Least Privilege First)
1. Prepare targets: catalog items use `-Ids "id1,id2"`; custom items go in `<RunDir>\targets-A.json` (array of `{id, path, mode: "contents"|"folder"|"files", filter, recurse, keep[], requireClosed[], allowKeepPatterns}`).
2. **DryRun** (mandatory):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "$s\clean-targets.ps1" -Ids "..." -LogPath "<RunDir>\clean-A-dry.log" -SnapshotPath "<RunDir>\baseline.json" -DryRun
   ```
   Review output carefully:
   - `APP_RUNNING` → ask the user to fully exit the app.
   - `KEEP_PATTERN_FOUND` → database/document/key file found; ask user before ever setting `allowKeepPatterns`.
   - `WARN_CONFIG_FILES` → config files (`*.json`, `*.ini`, `*.xml`, `*.yaml`, `*.cfg`, etc.) detected; verify they are safe to delete before proceeding.
   - `PROTECTED` / `CONTAINS_PROTECTED` / `REPARSE_POINT` / `CONTAINS_REPARSE_POINT` → remove from plan and inform the user.
   - `NEEDS_ADMIN` → move to Group B.
3. **Group A real run** (standard user):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "$s\clean-targets.ps1" -Ids "..." -LogPath "<RunDir>\clean-A.log" -SnapshotPath "<RunDir>\baseline.json"
   ```
4. **Group B real run** (inform the user a UAC prompt will appear, then run once):
   Pass `-UserProfile` explicitly so elevation under a *different* administrator account still resolves protected paths and `baseline.json` against the original user's profile:
   ```powershell
   $up = $env:USERPROFILE
   Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"<SkillDir>\scripts\clean-targets.ps1",'-Ids','windows-temp,lghub-cache','-UserProfile',$up,'-LogPath',"<RunDir>\clean-B.log",'-SnapshotPath',"<RunDir>\baseline.json"
   ```
   Note: When invoking `Start-Process -ArgumentList`, paths containing spaces must be properly quoted (or placed in a path without spaces). Because the elevated window output is not captured directly, read `<RunDir>\clean-B.log` and `<RunDir>\clean-B.json` afterwards. If UAC is cancelled (no log created), stop and ask the user.
5. System commands (e.g. `DISM`): see [references/cleanup-knowledge.md](references/cleanup-knowledge.md#system-level-commands). Do not run while a reboot is pending.

### Phase 6 — Automatic Verification Loop
- After a real run with `-SnapshotPath`, `clean-targets.ps1` automatically calls `verify-protected.ps1 -Mode Check` (logged as `VERIFY_EXIT`).
- Exit codes:
  - `0` = `PASS`
  - `1` = `FAIL` (protected item disappeared, link state changed, junction target broken, `neverJunction` became a link, or `strict: true` folder emptied)
  - `2` = `WARN` (file count dropped beyond threshold, or any drop in a `strict: true` folder)
  - `3` = some targets/subfolders were skipped or require admin
- On `FAIL`, stop all further batches immediately and report the exact issue (deletion is irreversible; never pretend it is fixed). Broken junctions can be repaired per [references/migrate-to-d.md](references/migrate-to-d.md).
- To re-check manually:
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File "$s\verify-protected.ps1" -Mode Check -SnapshotPath "<RunDir>\baseline.json"
  ```

### Phase 7 — Report Results
Summarize in a table: item / before / after / freed / status; drive free-space delta (explain if hard links make logical freed ≠ actual freed); verification result (`PASS`/`WARN`/`FAIL` + key checks); log path; optional next steps (e.g. Group B UAC or DISM after reboot).

## Common Pitfalls
- Always measure sizes with `Get-DirStats` (`robocopy /L /S /XJ`), never recursive `Measure-Object` (which can follow junctions across drives).
- Long paths (>260 chars) fall back to `cmd /c rd /s /q "\\?\<path>"` only after passing all reparse-point and protection checks.
- `uv\cache` heavily hard-links into virtual environments; actual freed space is typically much smaller than logical size.
- Reboot after driver/Windows updates before running cleanup. DISM error `5` (`0x80070005`) indicates a reboot is required first.
- Locked/in-use files are skipped (`Partial` / `InUse`); never force-kill user processes.
- To migrate app data to another drive instead of deleting it, see [references/migrate-to-d.md](references/migrate-to-d.md).

## Optional Host Adapters
This skill is host-agnostic and works with any agent that can invoke PowerShell on Windows. Optional runtime conventions:
- **Async shell execution**: When launching the Group B elevated `Start-Process -Verb RunAs -Wait` command, use a generous wait/notification timeout (e.g. waiting up to 120 seconds) so the user has time to respond to the UAC dialog.
- **Artifact/run directory**: Store `<RunDir>` in your host's scratch/artifact directory (e.g. `<ArtifactDir>\scratch\clear-c-<timestamp>\`) or `$env:TEMP\clear-c-<timestamp>\`.
- **Presentation preferences**: Adapt language, table formatting, clickable `file:///` links, and concise numbered choices to the user's preferences.
