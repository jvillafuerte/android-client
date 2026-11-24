# NetBird Android fork — release notes

## apkcast

- **App id:** `netbird` — <https://releases.juanjavier.xyz/apps/netbird>
- **Package:** `io.netbird.client`
- **Channel:** `stable`; **variant:** `universal` (one APK for every ABI).
- **Pinned signer SHA-256:** `02b35f1d9d74add818fa478c0425f1840c87f1f4ec9f6d9f833b9a46cd302f45`
- The household TV runs this fork. At setup it had `0.0.3-ui-contrast` (`versionCode 10002`); the first apkcast release is `0.0.4` (`10003`).

## Releasing

1. Raise `versionCode` and `versionName` in `version.properties`. Never lower them; the server refuses a code that is not above the published one, and Android refuses an update with a lower code.
2. Publish:
   ```sh
   NOTES="- What changed (Markdown)" tools/release.sh
   # optional: CHANNEL=beta tools/release.sh
   ```
   The script:
   - sources `~/.config/apkcast/env` and `~/.config/netbird-android/signing.env`;
   - runs `apkcast doctor` and checks the `netbird` app exists (it never creates apps or pins certificates);
   - refuses a code not above `/api/v1/apps/netbird/latest`;
   - builds `gomobile/netbird.aar` if missing, then runs `./gradlew test lint assembleRelease`;
   - checks package, version, single signer against the pinned cert, and the 256 MiB limit;
   - publishes `<app>-universal-<code>.apk` and verifies `/latest` plus the download's size and MIME type.
3. Check the website and `/api/v1/updates?variant=universal&channel=stable`.

## Signing

- The APK must be signed by the release key the server pins; otherwise every update is uninstallable.
- Keystore: `~/development/personal/netbird-android-keys/netbird-remote-control.jks`;
  alias `netbird-remote-control`; the password is in that directory and in
  `~/.config/netbird-android/signing.env` (mode 0600). Keep a backup.
- Never commit, print, or paste the keystore password, `~/.config/apkcast/env`, or `APKCAST_TOKEN`.

## Build and checks

- `gomobile/netbird.aar` is built by `./build-android-lib.sh` (gomobile + NDK `23.1.7779620`).
- `./gradlew test lint` must pass; lint currently has warnings only. The release script gates on both.
- The universal APK is about 228 MB, below apkcast's 256 MiB per-APK limit.

## Owner decisions — ask first

Creating or deleting an app, changing/adding/removing the certificate pin, deleting a release, running `prune`, editing a published release, withdrawing one, or restarting/deploying the server. The release script never performs these operations.

Push, open a PR, or merge only when the owner asks. Commits are local until then.

## Not included

The optional in-app update library (`apk-updater`) is not part of this app. The launcher/owner updates it from apkcast; the app itself does not self-update.
