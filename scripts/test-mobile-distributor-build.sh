#!/bin/bash
# Exercise scripts/mobile-build-distributor.sh with macOS's system Bash and a
# stub flutter, in a throwaway git checkout so the real ios/Flutter is untouched.
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$fixture"' EXIT
checkout="$fixture/checkout"
mkdir -p "$fixture/bin" "$checkout/scripts" "$checkout/ios/Flutter"
cp "$repo_root/scripts/mobile-build-distributor.sh" "$checkout/scripts/"
printf '/distributor/\n' > "$checkout/.gitignore"
git -C "$checkout" init -q
overrides="$checkout/ios/Flutter/AppOverrides.xcconfig"

# Records each call's arguments, the Gradle identity it sees and whether the
# iOS overrides are installed, then fails when FLUTTER_FAIL names the artifact.
cat > "$fixture/bin/flutter" <<'STUB'
#!/bin/bash
set -eu
{
  printf 'call:'; printf ' %s' "$@"; printf '\n'
  printf 'android-id=%s\n' "${BUZZ_ANDROID_APPLICATION_ID:-}"
  printf 'android-name=%s\n' "${BUZZ_ANDROID_APP_NAME:-}"
  if [[ -e ios/Flutter/AppOverrides.xcconfig ]]; then
    printf 'ios-overrides=%s\n' "$(grep BUNDLE_IDENTIFIER ios/Flutter/AppOverrides.xcconfig)"
  fi
} >> "$CALL_LOG"
[[ "${FLUTTER_FAIL:-}" != "$2" ]]
STUB
chmod +x "$fixture/bin/flutter"
export PATH="$fixture/bin:$PATH"
export CALL_LOG="$fixture/calls"
unset BUZZ_ANDROID_APPLICATION_ID BUZZ_ANDROID_APP_NAME FLUTTER_FAIL

failures=0
config=""
# reset: a fresh copy of the example config outside the checkout.
reset() {
  rm -rf "$fixture/config" "$checkout/distributor" "$CALL_LOG" "$overrides"
  : > "$fixture/expected"
  cp -R "$repo_root/distributor.example" "$fixture/config"
  config="$fixture/config"
  : > "$CALL_LOG"
}
# check NAME WANT_STATUS [ARGS...]: compares the calls with $fixture/expected.
check() {
  local name="$1" want="$2" got=0
  shift 2
  (cd "$fixture" && /bin/bash "$checkout/scripts/mobile-build-distributor.sh" "$@") \
    > "$fixture/output" 2>&1 || got=$?
  if [[ "$got" != "$want" ]] || ! diff -u "$fixture/expected" "$CALL_LOG" > "$fixture/diff"; then
    echo "FAIL: $name (exit $got, want $want)" >&2
    cat "$fixture/output" "$fixture/diff" >&2
    failures=$((failures + 1))
  else
    echo "PASS: $name"
  fi
}
# Expected calls, appended to $fixture/expected.
android_call() { # artifact mode defines
  printf 'call: build %s --%s --dart-define-from-file=%s\nandroid-id=com.example.chat\nandroid-name=Example Chat\n' "$@" \
    >> "$fixture/expected"
}
ios_call() { # flutter args...
  { printf 'call:'; printf ' %s' "$@"
    printf '\nandroid-id=\nandroid-name=\nios-overrides=BUNDLE_IDENTIFIER = com.example.chat\n'; } >> "$fixture/expected"
}

defines() { printf '%s' "--dart-define-from-file=$config/dart-defines.env"; }

reset
android_call apk debug "$config/dart-defines.env"
check "android debug builds an APK with the config's identity" 0 "$config" android debug

reset
ios_call build ipa --release "$(defines)"
check "ios release installs the overrides only while it builds" 0 "$config" ios
[[ ! -e "$overrides" ]] || { echo "FAIL: installed overrides left behind" >&2; failures=$((failures + 1)); }

reset
android_call appbundle release "$config/dart-defines.env"
ios_call build ipa --release "$(defines)"
check "all builds the Android bundle, then iOS" 0 "$config"

reset
ios_call build ios --debug --no-codesign "$(defines)"
check "ios debug builds without code signing" 0 "$config" ios debug

reset
ios_call build ipa --release "$(defines)"
export FLUTTER_FAIL=ipa
check "a failed iOS build still removes the installed overrides" 1 "$config" ios
unset FLUTTER_FAIL
[[ ! -e "$overrides" ]] || { echo "FAIL: overrides left after a failed build" >&2; failures=$((failures + 1)); }

reset
printf 'BUNDLE_IDENTIFIER = com.example.personal\n' > "$overrides"
check "a developer's own overrides are never replaced" 1 "$config" ios
grep -q com.example.personal "$overrides" || { echo "FAIL: developer overrides changed" >&2; failures=$((failures + 1)); }

reset
cp "$config/AppOverrides.xcconfig" "$overrides"
ios_call build ipa --release "$(defines)"
check "identical installed overrides are reused and kept" 0 "$config" ios
[[ -e "$overrides" ]] || { echo "FAIL: pre-existing identical overrides removed" >&2; failures=$((failures + 1)); }

reset
cp -R "$config" "$checkout/tracked-config"
check "config inside the checkout must be ignored by git" 1 "$checkout/tracked-config" android
rm -rf "$checkout/tracked-config"

reset
cp -R "$config" "$checkout/distributor"
android_call apk debug "$checkout/distributor/dart-defines.env"
check "an ignored config inside the checkout is accepted" 0 "$checkout/distributor" android debug

reset
rm "$config/dart-defines.env"
check "dart-defines.env is required" 1 "$config" android

reset
grep -v BUZZ_AUTH_CALLBACK_SCHEME "$config/dart-defines.env" > "$fixture/defines" && mv "$fixture/defines" "$config/dart-defines.env"
check "a changed Android identity needs its own callback scheme" 1 "$config" android

reset
grep -v BUZZ_AUTH_CALLBACK_SCHEME "$config/dart-defines.env" > "$fixture/defines" && mv "$fixture/defines" "$config/dart-defines.env"
rm "$config/android.env"
check "a changed iOS identity needs its own callback scheme" 1 "$config" ios

reset
printf 'export BUZZ_ANDROID_APP_NAME=$(touch %s/ran)\n' "$fixture" >> "$config/android.env"
check "android.env is parsed, never executed" 1 "$config" android
[[ ! -e "$fixture/ran" ]] || { echo "FAIL: android.env was executed" >&2; failures=$((failures + 1)); }

reset
check "an unknown platform is a usage error" 2 "$config" windows

if [[ "$failures" -gt 0 ]]; then
  echo "$failures distributor build check(s) failed" >&2
  exit 1
fi
echo "all distributor build checks passed"
