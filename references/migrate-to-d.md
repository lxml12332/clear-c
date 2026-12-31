# Migrating App Data From C: to a Secondary Drive (Junction Method)

Use this guide only when the user explicitly asks to **move/migrate** data to another drive instead of deleting it.

## Never Migrate
- Any path listed in `neverJunction` in `config/protected.default.json` or `config/protected.local.json` (for example, `%LOCALAPPDATA%\Claude-3p`).
- System directories, Windows Store `Packages\*`, antivirus/anti-cheat software, or service/driver-backed applications.

## Migration Steps
1. Ask the user to completely exit the target app; confirm with `Get-Process` that no related processes remain (never force-kill).
2. Measure source size and file count with `Get-DirStats <src>`; confirm the destination drive has enough free space.
3. Copy with `robocopy`:
   ```powershell
   robocopy "<src>" "<dst>" /E /COPY:DAT /DCOPY:DAT /XJ /R:1 /W:1 /NP /LOG:<run>\migrate.log
   ```
   Verify source and destination file counts and byte counts match.
4. Grant full access to the current user account:
   ```powershell
   icacls "<dst>" /grant "$env:USERDOMAIN\$env:USERNAME:(OI)(CI)F" /T /C /Q
   ```
5. Rename `<src>` to `<src>.bak_migration`, then create the junction:
   ```powershell
   cmd /c mklink /J "<src>" "<dst>"
   ```
6. Launch the app and verify login state and historical data. Add the new junction to `junctions` and its destination to `protected` in `config/protected.local.json`.
7. Remove `<src>.bak_migration` only after the user confirms everything works normally.
8. **Rollback** if the app rejects linked folders: run `cmd /c rmdir "<src>"` (removes only the link, not destination data), rename `<src>.bak_migration` back to `<src>`, remove the copy on the secondary drive, and add `<src>` to `neverJunction` in `config/protected.local.json`.

## Repairing a Broken Junction
If `verify-protected.ps1` reports a mismatched or missing junction: verify the destination data still exists, run `cmd /c rmdir "<link>"`, recreate with `cmd /c mklink /J "<link>" "<target>"`, and re-run `-Mode Check`.
