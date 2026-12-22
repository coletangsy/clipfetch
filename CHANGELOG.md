# Changelog

This changelog starts on 2026-11-07. Release history is represented by Git tags
and GitHub releases.

## [Unreleased]

### Changed

- Moved owner assignment and merged remote branch cleanup from GitHub Actions to local commands.

### Fixed

- Use whole-file metadata or show Unknown when any selected track lacks a usable size.
- Reject blank translations of nonblank comments and keep the original available for translation retry.
- Keep completed translations in memory after a save failure. Retry Save writes to the same folder without fetching comments or spending more credits.

### Added

- Added merged same-repository branch cleanup with pre-delete branch checks, an explicit SHA lease, and 22 regression tests.

### Documentation

- Added English contribution guidelines, issue and PR templates, and automatic owner assignment for new issues and same-repository PRs.
- Added root architecture and changelog entry points and linked them from the
  repository guide and README.
