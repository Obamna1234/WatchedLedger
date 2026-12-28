#!/usr/bin/env bash
# Prepares a fresh clone for building.
#
# The repo commits only the platform files we customise (signing, permissions,
# network security, Info.plist). `flutter create` fills in the rest of the
# standard Android/iOS boilerplate and never overwrites files that already exist
# (except pubspec.lock, which is kept aside and put back below).
set -euo pipefail
cd "$(dirname "$0")/.."

# Packages come exactly from the committed pubspec.lock: same versions and
# same content hashes every build, or the build stops. To change packages,
# run the "Make pubspec.lock" workflow (or `flutter pub get` /
# `flutter pub upgrade` locally) and commit the new lock file.
if [ ! -f pubspec.lock ]; then
  echo "pubspec.lock is missing: builds must use the committed lock file." >&2
  exit 1
fi

# `flutter create` (Flutter 3.47) always overwrites pubspec.lock with a lock of
# only Flutter's own packages, so keep the committed one aside and put it back.
lock_copy="$(mktemp)"
cp pubspec.lock "$lock_copy"
flutter create \
  --project-name watchedledger \
  --org app \
  --platforms android,ios \
  --no-pub \
  .
cp "$lock_copy" pubspec.lock
rm -f "$lock_copy"

flutter pub get --enforce-lockfile
dart run build_runner build --delete-conflicting-outputs

# The lock must still be exactly the committed one.
if git rev-parse --git-dir >/dev/null 2>&1 && ! git diff --quiet -- pubspec.lock; then
  echo "pubspec.lock changed during bootstrap; it must match the committed file." >&2
  git --no-pager diff --stat -- pubspec.lock >&2
  exit 1
fi
echo "Bootstrap complete."
