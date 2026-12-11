#!/usr/bin/env bash
# Downloads the APKs from the official sites, verifies the signature against
# pinned-certs.txt and puts them in fdroid/repo/. Any error stops everything
# (no partial deploys).
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="fdroid/repo"
PINS="pinned-certs.txt"
TMP=".tmp-apks"
UA="Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0"

CHL=".tmp-changelogs"
rm -rf "$TMP" "$CHL"; mkdir -p "$TMP" "$CHL" "$OUT"
command -v apksigner >/dev/null || { echo "apksigner not found (apt install apksigner)" >&2; exit 1; }

dl() { curl -fsSL --retry 3 --retry-delay 5 -A "$UA" "$@"; }

# --- Psono: stable link from https://psono.com/download ---
fetch_psono() {
  dl -o "$TMP/psono.apk" "https://get.psono.com/psono/psono-app/latest/app.apk"
}

# --- WhatsApp: the link behind the "Download WhatsApp directly" button is a CDN URL
# with signed parameters that expire, so it has to be extracted from the page on every run.
extract_whatsapp_url() {
  grep -oE 'https:[^"'"'"' <>]*WhatsApp\.apk[^"'"'"' <>]*' \
    | head -n1 \
    | sed -e 's/&amp;/\&/g' -e 's/\\u0026/\&/g' -e 's#\\/#/#g'
}
fetch_whatsapp() {
  local page="$TMP/whatsapp.html" info url
  : > "$page"
  info="$(curl -sS -L --retry 3 --retry-delay 5 -A "$UA" \
    -H 'Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' \
    -H 'Accept-Language: en-US,en;q=0.9' \
    -o "$page" -w '%{http_code} %{url_effective}' \
    'https://www.whatsapp.com/download/android?lang=en' || true)"
  echo "WhatsApp page: $info" >&2
  url="$(extract_whatsapp_url < "$page" || true)"
  if [ -z "$url" ]; then
    echo "WhatsApp download link not found on the page. First bytes of the response:" >&2
    head -c 300 "$page" >&2; echo >&2
    return 1
  fi
  dl -o "$TMP/whatsapp.apk" "$url"
}

# --- Signature check + pin ---
verify() {
  local name="$1" file="$2" fp want
  apksigner verify "$file" >/dev/null || { echo "$name: invalid APK signature" >&2; return 1; }
  fp="$(apksigner verify --print-certs "$file" \
        | sed -n 's/^Signer #1 certificate SHA-256 digest: //p' | head -n1 | tr 'A-F' 'a-f')"
  [ -n "$fp" ] || { echo "$name: unable to read the fingerprint" >&2; return 1; }
  want="$(awk -v n="$name" '$1==n {print tolower($2)}' "$PINS" | head -n1)"
  if [ -z "$want" ]; then
    echo "$name: no pin in $PINS. Fingerprint found: $fp" >&2
    echo "Compare it with the app installed on your phone and add it to $PINS." >&2
    return 1
  fi
  [ "$fp" = "$want" ] || { echo "$name: SIGNATURE DIFFERS from the pin! found=$fp expected=$want" >&2; return 1; }
  echo "$name: signature OK ($fp)"
}

# --- Steam: versioned APK link published on https://store.steampowered.com/mobile ---
fetch_steam() {
  local page="$TMP/steam.html" url
  dl -o "$page" "https://store.steampowered.com/mobile?l=english"
  url="$(grep -oE 'https://media\.steampowered\.com/apps/steam-android/steam-[0-9.]+\.apk' "$page" | sort -uV | tail -n1 || true)"
  [ -n "$url" ] || { echo "Steam APK link not found on the page" >&2; return 1; }
  echo "Steam: $url" >&2
  dl -o "$TMP/steam.apk" "$url"
}

# --- Generic GitHub releases fetcher ---
# usage: fetch_github_apk <name> <owner/repo> [allow-prerelease: 0|1] [exclude-regex]
# Picks the newest non-draft release that has a usable .apk asset, downloads it to
# $TMP/<name>.apk and saves the release notes to $CHL/<name>.txt (used for the changelog).
fetch_github_apk() {
  local name="$1" repo="$2" pre="${3:-0}" excl="${4:-debug|unsigned|sources}"
  local json="$TMP/$name.json" url
  dl -H 'Accept: application/vnd.github+json' ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} \
    -o "$json" "https://api.github.com/repos/$repo/releases?per_page=10"
  url="$(python3 - "$json" "$pre" "$excl" "$CHL/$name.txt" <<'PY'
import json, re, sys
rels = json.load(open(sys.argv[1]))
allow_pre, excl, notes = sys.argv[2] == "1", re.compile(sys.argv[3], re.I), sys.argv[4]
for rel in rels:
    if rel.get("draft") or (rel.get("prerelease") and not allow_pre):
        continue
    apks = [a["browser_download_url"] for a in rel.get("assets", []) if a["name"].endswith(".apk")]
    print("%s: %s" % (rel.get("tag_name"), ", ".join(u.rsplit("/", 1)[-1] for u in apks) or "no .apk assets"), file=sys.stderr)
    ok = [u for u in apks if not excl.search(u.rsplit("/", 1)[-1])]
    if ok:
        open(notes, "w", encoding="utf-8").write((rel.get("body") or "").replace("\r", ""))
        print(ok[0])
        break
PY
)"
  [ -n "$url" ] || { echo "$name: no usable .apk asset in the recent releases of $repo" >&2; return 1; }
  echo "$name: $url" >&2
  dl -o "$TMP/$name.apk" "$url"
}

# --- Proton Mail: the APK linked from https://proton.me/mail/download lives in the
# GitHub releases of ProtonMail/android-mail ---
fetch_protonmail() { fetch_github_apk protonmail ProtonMail/android-mail; }

# --- iDroid: GitHub releases of tiann/iDroid (work in progress, so pre-releases allowed) ---
fetch_idroid() { fetch_github_apk idroid tiann/iDroid 1; }

# --- Proton Calendar: stable direct APK link from https://proton.me/calendar/download ---
fetch_protoncalendar() {
  dl -o "$TMP/protoncalendar.apk" "https://protonmail.com/download/CalendarAndroid/ProtonCalendar-Android.apk"
}

# App list: <name> <download function>. Comment out a line to exclude an app.
APPS=(
  "psono fetch_psono"
  "whatsapp fetch_whatsapp"
  "steam fetch_steam"
  "protonmail fetch_protonmail"
  "protoncalendar fetch_protoncalendar"
  "idroid fetch_idroid"
)

for entry in "${APPS[@]}"; do
  name="${entry%% *}"; fn="${entry#* }"
  echo "== $name =="
  "$fn"
  verify "$name" "$TMP/$name.apk"
  cp "$TMP/$name.apk" "$OUT/$name.apk"
done

rm -rf "$TMP"
echo "Done: APKs in $OUT"
