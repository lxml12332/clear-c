# clear-c Knowledge Base

General Windows cleanup reference and heuristics for classifying unknown directories.

## Common Cleanup Candidates
| Path | Group | Notes |
|---|---|---|
| `%LOCALAPPDATA%\Temp`, `C:\Windows\Temp` | A / B | Clear contents only; files currently in use are skipped automatically |
| `%LOCALAPPDATA%\AMD\DxCache`, `GLCache`, `D3DSCache` | A | Shader caches; rebuilt automatically on next launch (minor first-run stutter possible) |
| `%LOCALAPPDATA%\*-updater` | A | Electron app updater downloads; re-downloaded on demand (keep agent/editor updaters excluded when desired) |
| `%LOCALAPPDATA%\Microsoft\Edge\User Data\Default\Cache`, `Code Cache` | A | Browser cache only; bookmarks, history, and passwords are unaffected |
| `%APPDATA%\Code\Crashpad`, `Cache` | A | VS Code crash dumps and UI cache |
| `%LOCALAPPDATA%\uv\cache` | A | Often hard-linked into virtual environments; actual freed space may be much smaller than logical size (`uv cache clean` is preferred when available) |
| `%LOCALAPPDATA%\pip\cache`, `%LOCALAPPDATA%\npm-cache\_cacache` | A | Package manager download caches |
| `%APPDATA%\baidunetdisk\*.tmp.node`, `Cache`, `baidu\BaiduYunKernel\.accelerate` | A | Exit client (including `YunDetectService`) before cleaning |
| `%USERPROFILE%\Microsoft\Power BI Desktop Store App\LuciaIndex`, `LuciaCache`, `WebView2` | A | Rebuildable search index and embedded browser cache; `.pbix` files are unaffected |
| `C:\ProgramData\LGHUB\cache` | B | Download cache only; **keep sibling `depots` folder**. Often re-downloaded quickly by G HUB |
| `C:\ProgramData\Timi Personal Computing\Update` | B | Game update package cache; may regenerate quickly |
| `C:\AMD` | B | Extracted driver/chipset installer packages; installed drivers are unaffected |
| `%APPDATA%\LarkShell\profile_explorer`, `sandbox_runtime`, `aha` | C | Exit client completely first; **never touch `sdk_storage`**. `aha` may contain local databases (e.g. `calendar.db`) and is skipped by default |
| `%APPDATA%\Tencent\WeChat\XPlugin` | C | Legacy WeChat 3.x plugin folder; remove only if migrated to WeChat 4.x (`xwechat`) or uninstalled |
| `%APPDATA%\Xmind\Electron v3` | C | Confirm before removing the whole folder (may contain local config/state) |
| `C:\ProgramData\webhelper-*` | C | Legacy webhelper installer leftovers; confirm unused before removing (requires admin) |
| `%LOCALAPPDATA%\Android\Sdk`, `%LOCALAPPDATA%\MathWorks\ServiceHost`, `%APPDATA%\Tencent\WeMeet`, `%APPDATA%\Netease\UU` | C | Remove only when confirmed unused or uninstalled; **never delete parent `Local\Tencent` or `Roaming\Tencent`** |

## Special Protection Notes
- **Claude Desktop VM (`%LOCALAPPDATA%\Claude-3p`)**: Must remain a **real directory on C:**. Moving it behind a junction breaks the VM (`can't reach its files through a folder that links to another location`). Do not delete its `rootfs.vhdx` bundle manually; manage disk usage inside Claude instead.
- **Migrated App Junctions**: If a user has moved large app directories or caches (such as `npm-cache`, editors, or Electron user data) to a secondary drive via directory junctions, list those junctions and their targets in `config/protected.local.json`. `clear-c` excludes junction descendants from C: sizes and refuses to delete across junctions.
- **Non-Standard Data Folders**: Never assume a folder named `Temp` on a secondary drive (e.g. `D:\Temp`) is disposable—users frequently store datasets or project files there. Always require explicit confirmation for non-standard folders.
- **Chat History & Keys**: Protect WeChat/QQ/Feishu message stores, `.ssh`, `.gnupg`, and AI CLI/editor data in `protected.default.json` or `protected.local.json`.

## Folders That Should Stay on C:
System components (WinSxS, drivers, services/driver-backed apps in `Program Files`), Windows Store app packages (`Packages\*`), `Claude-3p`, and antivirus/anti-cheat software (e.g. Vanguard, ACE). Many standalone Electron app data folders can be migrated via junctions (see [migrate-to-d.md](migrate-to-d.md)), always after closing the app and verifying afterwards.

## System-Level Commands
- **DISM component cleanup (Group B)**: `dism /Online /Cleanup-Image /StartComponentCleanup`. Run only when `scan-c.ps1` reports no `CBS RebootPending` or `WindowsUpdate RebootRequired` (a standalone `PendingFileRenameOperations` entry is common and usually harmless). Error `5` (`0x80070005`) means a reboot is required first. Wrap in an elevated `.ps1` script logging output and `DISM_EXIT_CODE=$LASTEXITCODE`. Never add `/ResetBase` without explicit user consent (it prevents uninstalling existing updates).
- **Windows Update leftovers**: Inspect `C:\Windows.old`, `C:\$WINDOWS.~BT`, and `C:\Windows\SoftwareDistribution\Download`. Remove `Windows.old` via Storage Sense / Disk Cleanup rather than manual `rd`.
- **Recycle Bin (Group C)**: `Clear-RecycleBin -DriveLetter C -Force` — always ask first.
- **Hibernation file**: `powercfg /h off` frees space equal to a large fraction of RAM, but disables hibernation and Fast Startup. Suggest only when explicitly requested.

## Triaging Unknown Directories
1. Cross-check the folder name/publisher against `scan-c.ps1`'s `InstalledMatch` (`not-found` is only a hint—display names can differ).
2. Inspect subfolder names: `Cache`, `Code Cache`, `GPUCache`, `Crashpad`, `logs`, `Temp`, `*-updater`, `update`, `download` are usually rebuildable; `User Data`, `Local Storage`, `IndexedDB`, `*.db`, `config`, `profiles`, `saves` are user data.
3. Last write > 6 months ago AND app confirmed uninstalled → Group C candidate; < 30 days → active app (cache subfolders only).
4. If still unsure → tell the user "uncertain — recommend keeping".
