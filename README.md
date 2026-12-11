# Personal F-Droid repo

GitHub Actions downloads the APKs from the official sites (Psono, WhatsApp), checks
that the signature matches the one pinned in `pinned-certs.txt`, builds the index with
`fdroidserver` (signed with your own key) and publishes `fdroid/repo/` to GitHub Pages.

## Setup

1. Generate the keystore (once, locally, never commit it):

       keytool -genkeypair -v -keystore keystore.p12 -storetype PKCS12 \
         -alias repokey -keyalg RSA -keysize 4096 -validity 10000

   Use an alphanumeric-only password.

2. Repo secrets (Settings > Secrets and variables > Actions):

   - `KEYSTORE_B64`  = output of `base64 -w0 keystore.p12`
   - `KEYSTORE_PASS` = the password you chose

3. Pin the signatures: run `./scripts/fetch_apks.sh` locally (needs `curl` and
   `apksigner`) and compare the printed fingerprints with the installed apps:

       adb shell pm path com.whatsapp
       adb pull <path>/base.apk /tmp/wa.apk
       apksigner verify --print-certs /tmp/wa.apk

   Then add the lines to `pinned-certs.txt`.

4. Settings > Pages > Source: GitHub Actions.

5. Actions > Update F-Droid repo > Run workflow.

6. In F-Droid: Settings > Repositories > + and enter `https://<user>.github.io/<repo>/repo`.
   Check that the fingerprint shown matches your keystore:

       keytool -list -v -keystore keystore.p12 -alias repokey | grep SHA256
