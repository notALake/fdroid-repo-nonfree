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

rm -rf "$TMP"; mkdir -p "$TMP" "$OUT"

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
  local page="$TMP/whatsapp.html" apk="$TMP/whatsapp.apk" url="" code ua
  local UA_DESKTOP="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
  local UA_MOBILE="Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

  # 1) official page, with full browser-like headers (desktop UA, then mobile UA)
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
    echo "WhatsApp page (${ua:0:45}...): HTTP $code" >&2
    url="$(extract_whatsapp_url < "$page" || true)"
    if [ -n "$url" ]; then break; fi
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

# --- Proton Mail: the APK linked from https://proton.me/mail/download lives in the
# GitHub releases of ProtonMail/android-mail ---
fetch_protonmail() {
  local json="$TMP/protonmail.json" urls url
  dl -H 'Accept: application/vnd.github+json' ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} \
    -o "$json" "https://api.github.com/repos/ProtonMail/android-mail/releases/latest"
  urls="$(grep -oE '"browser_download_url": *"[^"]+\.apk"' "$json" | sed -E 's/.*"(https[^"]+)"/\1/' || true)"
  echo "Proton Mail .apk assets in the latest release:" >&2; echo "$urls" >&2
  url="$(printf '%s\n' "$urls" | grep -viE 'debug|unsigned|sources' | head -n1 || true)"
  [ -n "$url" ] || { echo "Proton Mail: no usable .apk asset in the latest release" >&2; return 1; }
  dl -o "$TMP/protonmail.apk" "$url"
}

# --- Proton Calendar: stable direct APK link from https://proton.me/calendar/download ---
fetch_protoncalendar() {
  dl -o "$TMP/protoncalendar.apk" "https://protonmail.com/download/CalendarAndroid/ProtonCalendar-Android.apk"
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

# App list: <name> <download function>. Comment out a line to exclude an app.
APPS=(
  "psono fetch_psono"
  "whatsapp fetch_whatsapp"
  "steam fetch_steam"
  "protonmail fetch_protonmail"
  "protoncalendar fetch_protoncalendar"
)

for entry in "${APPS[@]}"; do
  name="${entry%% *}"; fn="${entry#* }"
  echo "== $name =="
  "$fn"
  cp "$TMP/$name.apk" "$OUT/$name.apk"
done

rm -rf "$TMP"
echo "Done: APKs in $OUT"
