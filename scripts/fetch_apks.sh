#!/usr/bin/env bash
# Downloads the APKs from the official sites and puts them in fdroid/repo/.
# If an app cannot be downloaded, the copy from the last successful run is reused;
# with no previous copy the script fails (no partial deploys).
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="fdroid/repo"
TMP=".tmp-apks"
UA="Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0"

CHL=".tmp-changelogs"
CACHE=".apk-cache"   # last good copy of each APK (restored by the workflow cache)
rm -rf "$TMP" "$CHL"; mkdir -p "$TMP" "$CHL" "$CACHE" "$OUT"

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
  local page="$TMP/whatsapp.html" apk="$TMP/whatsapp.apk" url="" code ua round
  local UA_DESKTOP="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
  local UA_MOBILE="Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

  # 1) official page, full browser-like headers; desktop then mobile UA, 3 rounds with a pause
  #    (WhatsApp answers HTTP 400 intermittently, so a single attempt is not enough)
  for round in 1 2 3; do
    for ua in "$UA_DESKTOP" "$UA_MOBILE"; do
      : > "$page"
      code="$(curl -sS -L --compressed --retry 2 -A "$ua" \
        -H 'Accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8' \
        -H 'Accept-Language: en-US,en;q=0.9' \
        -H 'Upgrade-Insecure-Requests: 1' \
        -H 'Sec-Fetch-Dest: document' -H 'Sec-Fetch-Mode: navigate' \
        -H 'Sec-Fetch-Site: none' -H 'Sec-Fetch-User: ?1' \
        -o "$page" -w '%{http_code}' \
        'https://www.whatsapp.com/download/android?lang=en' || true)"
      echo "WhatsApp page, round $round (${ua:0:30}...): HTTP $code" >&2
      url="$(extract_whatsapp_url < "$page" || true)"
      if [ -n "$url" ]; then break 2; fi
    done
    if [ "$round" -lt 3 ]; then sleep 20; fi
  done
  if [ -n "$url" ]; then
    if dl -o "$apk" "$url"; then return 0; fi
    echo "WhatsApp: download from the extracted link failed" >&2
  fi

  # 2) fallback: legacy stable URL, if it is still served
  code="$(curl -sS -L --retry 2 -A "$UA_DESKTOP" -o "$apk" -w '%{http_code}' \
    'https://www.whatsapp.com/android/current/WhatsApp.apk' || true)"
  echo "WhatsApp legacy URL: HTTP $code, $(stat -c %s "$apk" 2>/dev/null || echo 0) bytes" >&2
  if [ "$code" = 200 ] && [ "$(stat -c %s "$apk")" -gt 20000000 ]; then return 0; fi

  echo "WhatsApp: all attempts failed (see the lines above)" >&2
  return 1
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
  if "$fn"; then
    cp "$TMP/$name.apk" "$CACHE/$name.apk"
  elif [ -f "$CACHE/$name.apk" ]; then
    echo "WARNING: $name download failed, reusing the copy from the last successful run" >&2
    cp "$CACHE/$name.apk" "$TMP/$name.apk"
  else
    echo "$name: download failed and there is no previous copy to reuse" >&2
    exit 1
  fi
  cp "$TMP/$name.apk" "$OUT/$name.apk"
done

rm -rf "$TMP"
echo "Done: APKs in $OUT"
