# Personal F-Droid repo

GitHub Actions downloads the APKs from the official sites (Psono, WhatsApp, Steam,
Proton Mail, Proton Calendar, iDroid), builds the index with `fdroidserver` (signed with
your own key, with changelogs where available) and publishes `fdroid/repo/` to GitHub Pages.

## Setup

1. Generate the keystore (once, locally, never commit it):

       keytool -genkeypair -v -keystore keystore.p12 -storetype PKCS12 \
         -alias repokey -keyalg RSA -keysize 4096 -validity 10000

   Use an alphanumeric-only password.

2. Repo secrets (Settings > Secrets and variables > Actions):

   - `KEYSTORE_B64`  = output of `base64 -w0 keystore.p12`
   - `KEYSTORE_PASS` = the password you chose

3. Settings > Pages > Source: GitHub Actions.

4. Actions > Update F-Droid repo > Run workflow.

5. In F-Droid: Settings > Repositories > + and enter `https://<user>.github.io/<repo>/repo`.
   Check that the fingerprint shown matches your keystore:

       keytool -list -v -keystore keystore.p12 -alias repokey | grep SHA256

## Adding an app

Add a `fetch_<name>` function and an entry in `APPS` in `scripts/fetch_apks.sh`, plus a
`fdroid/metadata/<package>.yml`. For GitHub releases use `fetch_github_apk`.
