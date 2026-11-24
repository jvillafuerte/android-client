#!/usr/bin/env bash
# Publishes a NetBird fork build to the household release server (apkcast,
# https://releases.juanjavier.xyz), where the TV and the launcher can find it.
#
#   tools/release.sh                                  # stable
#   CHANNEL=beta tools/release.sh                     # beta
#   NOTES="- What changed" tools/release.sh           # release notes (Markdown)
#
# Before each release raise versionCode (and versionName) in version.properties:
# Android only takes a higher code, and the server refuses one that is not above
# the published one. This script never creates the app or changes its certificate
# pin; those are owner decisions (runbook: ../releases/HANDOFF.md).
#
# The APK is signed with the fork's release key, the key the TV already has.
# The signing material lives outside the repository in
# ~/.config/netbird-android/signing.env (mode 0600); never commit or print it.
set -euo pipefail
# Never stop without saying where (set -e alone exits silently).
trap 'echo "release.sh: failed at line $LINENO: $BASH_COMMAND" >&2' ERR
cd "$(dirname "$0")/.."

APP=netbird
PACKAGE=io.netbird.client
CHANNEL="${CHANNEL:-stable}"
VARIANT=universal
BUILD_TOOLS="${BUILD_TOOLS:-$HOME/Library/Android/sdk/build-tools/36.0.0}"
SERVER="${APKCAST_SERVER:-https://releases.juanjavier.xyz}"
MAX_APK_BYTES=$((256 * 1024 * 1024))
# The universal APK is ~228 MB; the CLI's publish default (2m) is too short.
PUBLISH_TIMEOUT="${APKCAST_PUBLISH_TIMEOUT:-15m}"

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
if [ -z "${JAVA_HOME:-}" ] && [ -x /usr/libexec/java_home ]; then
  JAVA_HOME=$(/usr/libexec/java_home -v 17)
  export JAVA_HOME
fi

command -v apkcast >/dev/null || { echo "apkcast is not installed (~/.local/bin/apkcast)." >&2; exit 1; }
command -v curl >/dev/null || { echo "curl is required." >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 is required." >&2; exit 1; }
[ -f "$HOME/.config/apkcast/env" ] || { echo "Missing ~/.config/apkcast/env." >&2; exit 1; }
# shellcheck disable=SC1090
. "$HOME/.config/apkcast/env"

# Release signing material stays outside the repository.
signing_env="${NETBIRD_SIGNING_ENV:-$HOME/.config/netbird-android/signing.env}"
if [ -f "$signing_env" ]; then
  # shellcheck disable=SC1090
  . "$signing_env"
fi
: "${NETBIRD_UPLOAD_STORE_FILE:?set NETBIRD_UPLOAD_* in $signing_env (or the environment)}"
: "${NETBIRD_UPLOAD_STORE_PASSWORD:?set NETBIRD_UPLOAD_* in $signing_env (or the environment)}"
: "${NETBIRD_UPLOAD_KEY_ALIAS:?set NETBIRD_UPLOAD_* in $signing_env (or the environment)}"
: "${NETBIRD_UPLOAD_KEY_PASSWORD:?set NETBIRD_UPLOAD_* in $signing_env (or the environment)}"

apkcast doctor >/dev/null || { echo "apkcast doctor failed: run it to see why." >&2; exit 1; }
apkcast app show "$APP" --json >/dev/null || {
  echo "The app '$APP' is not on the server: create it first (an owner decision; see ../releases/HANDOFF.md)." >&2
  exit 1
}

code=$(sed -n 's/^versionCode=\([0-9][0-9]*\).*/\1/p' version.properties | sed -n 1p)
name=$(sed -n 's/^versionName=\(.*\)/\1/p' version.properties | sed -n 1p)
if [ -z "$code" ] || [ -z "$name" ]; then
  echo "Could not read versionCode/versionName from version.properties." >&2
  exit 1
fi

# Before building: a new release must be above the published one (the server refuses it otherwise).
published=$(curl -fsS "$SERVER/api/v1/apps/$APP/latest?variant=$VARIANT&channel=$CHANNEL" 2>/dev/null \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["version_code"])' 2>/dev/null || true)
if [ -n "$published" ] && [ "$code" -le "$published" ]; then
  echo "versionCode $code is not above the published $published ($CHANNEL): raise it in version.properties." >&2
  exit 1
fi

git submodule update --init --quiet
if [ ! -f gomobile/netbird.aar ]; then
  echo "gomobile/netbird.aar is missing; building it with ./build-android-lib.sh"
  ./build-android-lib.sh
fi

./gradlew --no-daemon -q test lint assembleRelease
apk=app/build/outputs/apk/release/app-release.apk

# What the APK says it is, before it goes anywhere.
# Filters read their whole input: with pipefail, an early exit (head -1) fails the writer with SIGPIPE.
badging=$("$BUILD_TOOLS/aapt2" dump badging "$apk" | sed -n 1p)
case "$badging" in
  *"name='$PACKAGE'"*"versionCode='$code'"*"versionName='$name'"*) ;;
  *) echo "The APK is not $PACKAGE $name ($code): $badging" >&2; exit 1 ;;
esac

# The APK must be signed by the key the server has pinned for this app.
signer=$("$BUILD_TOOLS/apksigner" verify --print-certs "$apk" \
  | awk '/Signer #[0-9]+ certificate SHA-256 digest/ {print $NF; n++} END {if (n != 1) exit 2}')
pinned=$(apkcast app show "$APP" --json \
  | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)["cert_sha256"]))')
printf '%s\n' "$pinned" | awk -v s="$signer" '$0 == s {found = 1} END {exit found ? 0 : 1}' || {
  echo "The APK signer $signer is not pinned for $APP." >&2
  exit 1
}

bytes=$(wc -c < "$apk" | tr -d ' ')
if [ "$bytes" -gt "$MAX_APK_BYTES" ]; then
  echo "The APK is $bytes bytes, above the server's 256 MiB limit." >&2
  exit 1
fi

mkdir -p build/release
asset="build/release/$APP-$VARIANT-$code.apk"
cp "$apk" "$asset"
notes="build/release/notes-$code.md"
printf '%s\n' "${NOTES:-NetBird $name ($code).}" > "$notes"

apkcast release publish --app "$APP" --version-code "$code" --version-name "$name" --channel "$CHANNEL" \
  --timeout "$PUBLISH_TIMEOUT" --notes-file "$notes" "$asset" --json

# What the TV will be served: the new version, its file downloadable with the right size.
latest=$(curl -fsS "$SERVER/api/v1/apps/$APP/latest?variant=$VARIANT&channel=$CHANNEL")
read -r got url size < <(printf '%s' "$latest" | python3 -c 'import json,sys
d = json.load(sys.stdin); a = d["assets"][0]
print(d["version_code"], a["browser_download_url"], a["size"])')
[ "$got" = "$code" ] || { echo "The server's latest $VARIANT is $got, not $code." >&2; exit 1; }

headers=$(curl -fsSIL "$url")
printf '%s' "$headers" | awk -v want="$size" '
  BEGIN { IGNORECASE = 1 }
  /^content-length:/ { gsub("\r", ""); if ($2 == want) size_ok = 1 }
  /^content-type:/ { gsub("\r", ""); if (tolower($2) == "application/vnd.android.package-archive") type_ok = 1 }
  END { exit (size_ok && type_ok) ? 0 : 1 }
' || {
  echo "Download of $url: wrong size or content type." >&2
  exit 1
}

echo "Published $APP $name ($code, $CHANNEL/$VARIANT): $SERVER/apps/$APP"
echo "Latest: $SERVER/api/v1/apps/$APP/latest?variant=$VARIANT&channel=$CHANNEL"
echo "Download: $url ($size bytes) verified."
