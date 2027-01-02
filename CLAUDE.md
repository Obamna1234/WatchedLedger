# CLAUDE.md – Working rules for WatchedLedger

You are building WatchedLedger, a private Flutter app for Android and iOS, distributed through GitHub only. You work directly in this repo and automate the process end to end.

## Source of truth
- `SPEC.md` defines what to build. Follow it in every session.
- If a request conflicts with `SPEC.md`, point it out and ask which wins before changing anything.
- Read `PROGRESS.md` at the start of every session to see what's done and what's next.

## Privacy (non-negotiable)
- Never add analytics, tracking, ads, accounts, crash reporting or cloud services, even if a package or template includes them by default.
- Never commit secrets, keystores, API keys or personal data.

## How to work
- One branch and one pull request per stage. Each PR gets a plain-language summary: what changed, why, and how I can test it.
- After pushing, check the GitHub Actions build. If it fails, read the logs, fix and push again before reporting back.
- Keep dependencies minimal and check them for known vulnerabilities.
- At the end of each stage, update `PROGRESS.md` (Done, Next, Waiting on me, Decisions made) in the same PR. If a decision changes the plan, update `SPEC.md` too.

## Talking to me
- I'm not a professional developer. Explain things in plain language and keep reports short.
- When something needs me (adding GitHub Secrets, signing up for an API key, installing a build on my phone), give exact step-by-step instructions and list it under "Waiting on me" in `PROGRESS.md`.
- Ask before anything hard to undo, like deleting files or rewriting history.

## Technical notes (added by Claude)
- Technical design and stage plan: SPEC.md §12–13.
- Any new network call must go through the single `NetClient` gate, and must be listed on the in-app privacy page and in PRIVACY.md. Never give `NetClient` a plain `http.Client()` in the app: internet requests use `publicOnlyClient`. `test/hostile_files_test.dart` must keep passing; never weaken it to get a build through.
- Every new package needs a reason in the PR, plus a row in the SPEC.md §13 table.
- Branch names: `stage-1b-core-lists`, `stage-2-lookup`, …

### Building
- Your cloud workspace usually **can't download Flutter or pub packages**. GitHub Actions is the compiler.
- Verify Flutter and package APIs against source checkouts cloned from GitHub (flutter/flutter at the stable tag, simolus3/drift, etc.) rather than guessing.
- Avoid deprecated APIs. `flutter analyze` fails on infos too.
- Never put literal invisible or bidi characters in source. Use `\uXXXX` escapes (analyzer warning `text_direction_code_point_in_literal`).
- Running the project locally: `bash tool/bootstrap.sh`, then `flutter analyze && flutter test`.
- `*.g.dart` files are generated and are not committed.
- **Pinned builds (owner's security fix, 2026-12-29):** `pubspec.lock` is committed and every build runs `flutter pub get --enforce-lockfile` (exact versions and content hashes, or the build stops). Flutter is pinned to an exact version (`3.47.9`) in every workflow; CI fails if any workflow differs. To add or change a package: edit `pubspec.yaml` on the branch, run the **Make pubspec.lock** workflow on that branch, copy the lock from its log (checksum line included) and commit it. `flutter create` (run by bootstrap) overwrites `pubspec.lock`, so bootstrap keeps the committed lock aside and puts it back; every build checks the lock is unchanged afterwards. Never loosen the pins to get a build through.

### Data safety
- Enums are persisted by index. **Only ever append new values.**
- Schema changes need a `schemaVersion` bump, a migration step and a migration test. Never drop user data.
- Nothing in the app deletes the database file. Recovery only moves it aside.

### Releasing (owner's release checklist, 2026-11-19)
- Every fix gets a regression test; every new feature gets tests that it does what was asked.
- Before bumping the version: `docs/reviews/vX.Y.Z.md`, a security and privacy review of `git diff vLAST..HEAD` by a separate agent that didn't write the changes (checklist in `docs/reviews/README.md`). Fix anything medium or worse first. The release workflow refuses to publish without it.
- A version bump on main publishes a **beta** (pre-release), but only after CI, **Update keeps the library** and **Device tests** passed on that exact commit (release.yml waits for them; if one failed or was flaky, re-run it, then re-run **Release**). Only when the owner says "release it": run the **Release it** workflow (`promote.yml`) for that version. It refuses unless CI, **Update keeps the library** and **Device tests** passed on that exact commit.
- Signing secrets (owner's security fix, 2026-12-03): they live only in the protected GitHub environment **release** (deployment branches: main; tags: v*). Only main and v* release builds may ask for signing; every other branch and pull request gets a debug-signed build and no secrets. **Never add any workflow that outputs, uploads or "backs up" a secret.**
- Self-maintenance (2026-12-04, owner's request): **Health check** (`health.yml`) asks every outside service a tiny question daily, no secrets; CI, Device tests and Update keeps the library also run on the 4th of each month (scheduled runs never get the signing key). Owner's guide: `claude/MAINTENANCE.md` in the claude.ai project; keep it current when how the project runs changes.
- After each release, run **Past release databases** for the new tag and commit `test/fixtures/db_vX.Y.Z.sqlite` (from the `past-release-dbs` branch), so every past database keeps being opened by the tests.
