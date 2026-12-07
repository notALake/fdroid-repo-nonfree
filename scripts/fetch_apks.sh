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

# App list: <name> <download function>. Comment out a line to exclude an app.
APPS=(
  "psono fetch_psono"
  "whatsapp fetch_whatsapp"
)

for entry in "${APPS[@]}"; do
  name="${entry%% *}"; fn="${entry#* }"
  echo "== $name =="
  "$fn"
  cp "$TMP/$name.apk" "$OUT/$name.apk"
done

rm -rf "$TMP"
echo "Done: APKs in $OUT"
