# Changelog

All notable changes to `clear-c` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-12-31

### Added
- Portable two-layer protection configuration: generic tracked `config/protected.default.json` merged with gitignored machine-local `config/protected.local.json`, plus `config/protected.local.example.json`.
- Phase 0 first-run onboarding script (`scripts/init-protected.ps1`) that discovers user junctions and common AI/developer/sync directories and lists secondary-drive review candidates without deleting anything.
- Reparse-point-safe iterative BFS traversal helpers (`Find-NestedReparsePoints`, `Find-MatchingFilesNoReparse`) in `scripts/common.ps1` preventing deep-junction deletion (`CONTAINS_REPARSE_POINT`) and preventing junction traversal during `KEEP_PATTERN_FOUND` and `mode=files` scans.
- Cross-account UAC profile anchoring (`-UserProfile` and persisted `Profile` in `baseline.json`) across `verify-protected.ps1`, `clean-targets.ps1`, and `scan-c.ps1`.
- Tiered file guards: `keepFilePatterns` (hard block including SSH/key extensions) and `warnFilePatterns` (`WARN_CONFIG_FILES` for `*.json`, `*.ini`, `*.xml`, `*.yaml`, `*.cfg`, etc.), plus `strict: true` verification sensitivity for small critical folders.
- Host-agnostic `SKILL.md` with an optional `Host Adapters` section separating runtime-specific parameters.
- Zero-dependency Windows PowerShell 5.1 sandbox regression suite (`tests/run-tests.ps1`) covering JSON/AST/ASCII checks, privacy lint, two-layer config merge, onboarding, DryRun guards, deep-junction protection, cross-account profile inheritance, and `PASS`/`WARN`/`FAIL` exit codes.
- GitHub Actions CI workflow (`.github/workflows/ci.yml`) running regression tests on `push` and `pull_request`, and updated release workflow (`.github/workflows/release.yml`) testing and excluding `*.local.json` before packaging.
- General Windows cleanup knowledge base (`references/cleanup-knowledge.md`) and junction migration guide (`references/migrate-to-d.md`).
