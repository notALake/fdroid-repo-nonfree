#!/usr/bin/env bash
# Turns the release notes saved by fetch_apks.sh into F-Droid "What's new" files:
# fdroid/metadata/<package>/en-US/changelogs/<versionCode>.txt (max 500 characters).
# Run after a first `fdroid update --rename-apks` (APKs are then named <package>_<versionCode>.apk)
# and before the final `fdroid update`.
set -euo pipefail
cd "$(dirname "$0")/.."

declare -A PKG=(
  [protonmail]=ch.protonmail.android
  [idroid]=dev.idroid.panel
)

for name in "${!PKG[@]}"; do
  pkg="${PKG[$name]}"; src=".tmp-changelogs/$name.txt"
  [ -s "$src" ] || { echo "$name: no release notes, skipping"; continue; }
  apk="$(ls fdroid/repo/"${pkg}"_*.apk 2>/dev/null | sort -V | tail -n1 || true)"
  [ -n "$apk" ] || { echo "$name: no renamed APK found, skipping changelog" >&2; continue; }
  vc="${apk##*_}"; vc="${vc%.apk}"
  dir="fdroid/metadata/$pkg/en-US/changelogs"
  mkdir -p "$dir"
  python3 - "$src" "$dir/$vc.txt" <<'PY'
import sys
t = open(sys.argv[1], encoding="utf-8").read().strip()
if len(t) > 500:
    t = t[:496].rstrip() + "..."
open(sys.argv[2], "w", encoding="utf-8").write(t + "\n")
PY
  echo "$name: changelog written for versionCode $vc"
done
