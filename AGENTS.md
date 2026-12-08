## Agent skills

### Issue tracker

Issues live in GitHub Issues for `coletangsy/clipfetch`. See `docs/agents/issue-tracker.md`.

### Triage labels

Uses the default triage labels, including `ready-for-agent`. See `docs/agents/triage-labels.md`.

### Domain docs

This is a single-context project. See `docs/agents/domain.md`.

## Teaching materials

- The Swift/macOS lesson lives at `lessons/0001-build-a-macos-app-with-swift.html` and uses `assets/lesson.css`.
- Keep English and Traditional Chinese in the same HTML file; the `zhHant` map drives the language switch.
- After editing the lesson script, run `awk '/<script>/{inside=1; next} /<\/script>/{inside=0} inside' lessons/0001-build-a-macos-app-with-swift.html | node --check` and verify both languages in a browser.

## Release artifacts

- Keep distributable DMGs in `dist/`, named `ClipFetch-v<version>-unsigned.dmg`.
- The v1 DMG is a universal macOS 26+ build that is ad-hoc signed but not notarized.
- In GitHub's Release UI, create a `v<version>` tag targeting `main`, then publish the release. It runs the release workflow; no separate tag push is needed. The workflow tests, builds, packages, and uploads the matching unsigned DMG.

## Documentation

- [Architecture](ARCHITECTURE.md) summarizes the native app, bundled tools, and
  release boundary.
- [Changelog](CHANGELOG.md) records user-visible changes and documentation
  maintenance.
- Update `ARCHITECTURE.md` when app boundaries, bundled tools, or release
  packaging change; update `CHANGELOG.md` for user-visible behavior.

## GitHub issue tracking

- Before creating a working branch for a bug fix or feature, confirm the original GitHub issue and its acceptance criteria. Reuse an existing issue for the same work. If needed, open one with context, expected behavior, and verification steps.
- Reference the original issue in the PR. Use `Closes #123` only if merging into the default branch satisfies all acceptance criteria. Use a plain issue link for a PR to a release branch, partial work, or work awaiting a release, deployment, or acceptance check.
- After merge, verify the original criteria and record the PR and any required release, deployment, or acceptance evidence on the issue. Once all criteria pass, close the issue as `completed` if it is still open. Read back the GitHub state and closure reason even when GitHub closes it automatically. Keep incomplete issues open and record the next step.
