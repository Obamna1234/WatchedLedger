#!/usr/bin/env bash
# Prepares a fresh clone for building.
#
# The repo commits only the platform files we customise (signing, permissions,
# network security, Info.plist). `flutter create` fills in the rest of the
# standard Android/iOS boilerplate and never overwrites files that already exist.
set -euo pipefail
cd "$(dirname "$0")/.."

flutter create \
  --project-name watchedledger \
  --org app \
  --platforms android,ios \
  --no-pub \
  .

# Packages come exactly from the committed pubspec.lock: same versions and
# same content hashes every build, or the build stops. To change packages,
# run the "Make pubspec.lock" workflow (or `flutter pub get` /
# `flutter pub upgrade` locally) and commit the new lock file.
if [ ! -f pubspec.lock ]; then
  echo "pubspec.lock is missing: builds must use the committed lock file." >&2
  exit 1
fi
flutter pub get --enforce-lockfile
dart run build_runner build --delete-conflicting-outputs
echo "Bootstrap complete."
