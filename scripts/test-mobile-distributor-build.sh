#!/bin/bash
# Exercise scripts/mobile-build-distributor.sh with /bin/bash (Bash 3.2 on
# macOS) and a stub flutter, in a throwaway git checkout so the real
# ios/Flutter is untouched.
set -euo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
repo_root=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$fixture"' EXIT
checkout="$fixture/checkout"
mkdir -p "$fixture/bin" "$checkout/scripts" "$checkout/ios/Flutter" "$checkout/android/app"
cp "$repo_root/scripts/mobile-build-distributor.sh" "$checkout/scripts/"
cp "$repo_root/android/app/build.gradle.kts" "$checkout/android/app/"
printf '/distributor/\n' > "$checkout/.gitignore"
git -C "$checkout" init -q
overrides="$checkout/ios/Flutter/AppOverrides.xcconfig"
marker="// Installed by scripts/mobile-build-distributor.sh; removed after the build."

# Records each call's arguments, working directory, the Gradle settings it
# sees and the installed iOS overrides, then fails when FLUTTER_FAIL names the
# artifact.
cat > "$fixture/bin/flutter" <<'STUB'
#!/bin/bash
set -eu
{
  printf 'call:'; printf ' %s' "$@"; printf '\n'
  printf 'cwd=%s\n' "$PWD"
  printf 'android=%s|%s|%s\n' "${BUZZ_ANDROID_APPLICATION_ID:-}" "${BUZZ_ANDROID_APP_NAME:-}" "${BUZZ_FIREBASE_APP_ID:-}"
  if [[ -e ios/Flutter/AppOverrides.xcconfig ]]; then
    printf 'ios=%s\n' "$(tr '\n' '|' < ios/Flutter/AppOverrides.xcconfig)"
  fi
} >> "$CALL_LOG"
[[ "${FLUTTER_FAIL:-}" != "$2" ]]
STUB
chmod +x "$fixture/bin/flutter"
export PATH="$fixture/bin:$PATH"
export CALL_LOG="$fixture/calls"
unset FLUTTER_FAIL

failures=0
config=""
expect_fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
# reset: a fresh copy of the example config outside the checkout.
reset() {
  rm -rf "$fixture/config" "$checkout/distributor" "$checkout/tracked" "$fixture/link" "$overrides"
  : > "$fixture/expected"
  : > "$CALL_LOG"
  cp -R "$repo_root/distributor.example" "$fixture/config"
  config="$fixture/config"
}
# check NAME WANT_STATUS WANT_MESSAGE [ARGS...]: runs the script from
# $fixture and compares its exit status, its error message (a substring, or
# empty) and its flutter calls with $fixture/expected.
check() {
  local name="$1" want="$2" message="$3" got=0
  shift 3
  (cd "$fixture" && /bin/bash "$checkout/scripts/mobile-build-distributor.sh" "$@") \
    > "$fixture/output" 2>&1 || got=$?
  if [[ "$got" != "$want" ]] ||
    { [[ -n "$message" ]] && ! grep -qF -- "$message" "$fixture/output"; } ||
    ! diff -u "$fixture/expected" "$CALL_LOG" > "$fixture/diff"; then
    expect_fail "$name (exit $got, want $want${message:+, message '$message'})"
    cat "$fixture/output" "$fixture/diff" >&2 2>/dev/null || true
  else
    echo "PASS: $name"
  fi
}
# Expected calls, appended to $fixture/expected.
# android_call ARTIFACT MODE DEFINES_FILE APP_ID APP_NAME [EXTRA_ARGS...]
android_call() {
  { printf 'call: build %s --%s --dart-define-from-file=%s' "$1" "$2" "$3"
    [[ $# -le 5 ]] || printf ' %s' "${@:6}"
    printf '\ncwd=%s\nandroid=%s|%s|\n' "$checkout" "$4" "$5"; } >> "$fixture/expected"
}
example_android_call() { # ARTIFACT MODE DEFINES_FILE [EXTRA_ARGS...]
  android_call "$1" "$2" "$3" com.example.chat "Example Chat" "${@:4}"
}
# ios_call OVERRIDES FLUTTER_ARGS...: OVERRIDES is "example" or "none".
ios_call() {
  local installed="$1"
  shift
  { printf 'call:'; printf ' %s' "$@"
    printf '\ncwd=%s\nandroid=||\n' "$checkout"
    if [[ "$installed" == example ]]; then
      printf 'ios=%s|' "$marker"; tr '\n' '|' < "$repo_root/distributor.example/AppOverrides.xcconfig"; printf '\n'
    fi; } >> "$fixture/expected"
}
defines() { printf '%s' "--dart-define-from-file=$config/dart-defines.env"; }
without() { grep -v "$1" "$2" > "$fixture/edited" || true; mv "$fixture/edited" "$2"; }

# --- Builds ---

reset
example_android_call apk debug "$config/dart-defines.env"
BUZZ_ANDROID_APPLICATION_ID=com.other.app BUZZ_FIREBASE_APP_ID=leaked \
  check "android debug uses only the config's settings, not inherited ones" 0 "" "$config" android debug

reset
example_android_call appbundle release "$config/dart-defines.env" --build-name=1.2.3 --build-number=7
ios_call example build ipa --release "$(defines)" --build-name=1.2.3 --build-number=7
check "all builds the Android bundle, then iOS, with extra flutter arguments" 0 "" \
  "$config" all release --build-name=1.2.3 --build-number=7
[[ ! -e "$overrides" ]] || expect_fail "installed overrides left behind"

reset
ios_call example build ios --debug --no-codesign "$(defines)"
check "ios debug builds without code signing" 0 "" "$config" ios debug

reset
cp -R "$config" "$checkout/distributor"
example_android_call apk debug "$checkout/distributor/dart-defines.env"
check "a relative path to an ignored config inside the checkout is accepted" 0 "" \
  checkout/distributor android debug

reset
printf '# identity\r\n\r\n  BUZZ_ANDROID_APP_NAME="Example Chat"  \r\nBUZZ_ANDROID_APPLICATION_ID='"'com.example.chat'" \
  > "$config/android.env"
example_android_call apk debug "$config/dart-defines.env"
check "android.env with CRLF, quotes, comments and no final newline" 0 "" "$config" android debug

reset
without BUZZ_ANDROID_APP_NAME "$config/android.env"
printf 'BUZZ_ANDROID_APP_NAME="$(touch %s/ran)"\n' "$fixture" >> "$config/android.env"
android_call apk debug "$config/dart-defines.env" com.example.chat "\$(touch $fixture/ran)"
check "android.env is parsed, never executed" 0 "" "$config" android debug
[[ ! -e "$fixture/ran" ]] || expect_fail "android.env was executed"

reset
rm "$config/android.env" "$config/AppOverrides.xcconfig"
without 'BUZZ_AUTH_CALLBACK_SCHEME\|BUZZ_APP_NAME' "$config/dart-defines.env"
android_call appbundle release "$config/dart-defines.env" "" ""
ios_call none build ipa --release "$(defines)"
check "a config keeping Buzz's identity needs no callback scheme or name" 0 "" "$config"

reset
rm "$config/AppOverrides.xcconfig"
printf '%s\nBUNDLE_IDENTIFIER = com.example.chat\n' "$marker" > "$overrides"
ios_call none build ipa --release "$(defines)"
check "a copy left by an interrupted run is removed before building" 0 "" "$config" ios
[[ ! -e "$overrides" ]] || expect_fail "leftover overrides kept"

# --- Failures ---

reset
ios_call example build ipa --release "$(defines)"
FLUTTER_FAIL=ipa check "a failed iOS build still removes the installed overrides" 1 "" "$config" ios
[[ ! -e "$overrides" ]] || expect_fail "overrides left after a failed build"

reset
example_android_call appbundle release "$config/dart-defines.env"
FLUTTER_FAIL=appbundle check "a failed Android build stops before iOS" 1 "" "$config"

for config_has_overrides in yes no; do
  reset
  [[ "$config_has_overrides" == yes ]] || rm "$config/AppOverrides.xcconfig"
  printf 'BUNDLE_IDENTIFIER = com.example.personal\n' > "$overrides"
  check "a developer's own overrides stop the build before Android (config xcconfig: $config_has_overrides)" 1 \
    "holds your own settings" "$config"
  grep -q com.example.personal "$overrides" || expect_fail "developer overrides changed"
done

reset
cp -R "$config" "$checkout/tracked"
ln -s checkout/tracked "$fixture/link"
check "a symlink to a config the checkout tracks is refused" 1 "not ignored by git" link android

reset
rm "$config/dart-defines.env"
check "dart-defines.env is required" 1 "dart-defines.env is missing" "$config" android

# Callback scheme lines Flutter would read differently, or not as a valid
# scheme: CASE|LINES (\n-separated)|MESSAGE.
while IFS='|' read -r case lines message; do
  reset
  without BUZZ_AUTH_CALLBACK_SCHEME "$config/dart-defines.env"
  printf '%b\n' "$lines" >> "$config/dart-defines.env"
  check "dart-defines.env: $case" 1 "$message" "$config" android
done <<'ROWS'
empty scheme|BUZZ_AUTH_CALLBACK_SCHEME=|must set BUZZ_AUTH_CALLBACK_SCHEME
uppercase scheme|BUZZ_AUTH_CALLBACK_SCHEME=Com.Example.Chat|lowercase URI scheme
trailing comment|BUZZ_AUTH_CALLBACK_SCHEME=com.example.chat # app id|expected KEY=value
spaces around =|BUZZ_AUTH_CALLBACK_SCHEME = com.example.chat|expected KEY=value
set twice|BUZZ_AUTH_CALLBACK_SCHEME=com.example.chat\nBUZZ_AUTH_CALLBACK_SCHEME=com.example.other|set more than once
ROWS

# App names Gradle would reject, or none for a changed identity.
while IFS='|' read -r case line message; do
  reset
  without BUZZ_APP_NAME "$config/dart-defines.env"
  printf '%s\n' "$line" >> "$config/dart-defines.env"
  check "dart-defines.env: $case" 1 "$message" "$config" android
done <<'ROWS'
no app name||must set BUZZ_APP_NAME
empty app name|BUZZ_APP_NAME=|must set BUZZ_APP_NAME
app name with other characters|BUZZ_APP_NAME="Example & Chat"|BUZZ_APP_NAME must be
app name over 40 characters|BUZZ_APP_NAME=Example-Chat-Example-Chat-Example-Chat-Ex|BUZZ_APP_NAME must be
ROWS

reset
rm "$config/AppOverrides.xcconfig"
without BUZZ_AUTH_CALLBACK_SCHEME "$config/dart-defines.env"
check "a changed Android identity needs its own callback scheme" 1 "must set BUZZ_AUTH_CALLBACK_SCHEME" "$config" android

reset
rm "$config/android.env"
without BUZZ_AUTH_CALLBACK_SCHEME "$config/dart-defines.env"
printf 'BUNDLE_IDENTIFIER[config=Release] = com.example.chat\n' > "$config/AppOverrides.xcconfig"
check "a changed iOS identity needs its own callback scheme" 1 "must set BUZZ_AUTH_CALLBACK_SCHEME" "$config" ios

reset
printf 'BUZZ_ANDROID_APPLICATIONID=com.example.chat\n' >> "$config/android.env"
check "android.env rejects settings Gradle does not read" 1 "does not read BUZZ_ANDROID_APPLICATIONID" "$config" android

reset
printf '#include "identity.xcconfig"\n' >> "$config/AppOverrides.xcconfig"
check "the config's xcconfig may not include other files" 1 "must not #include" "$config" ios

reset
check "an unknown platform is a usage error" 2 "usage:" "$config" windows
check "an unknown mode is a usage error" 2 "usage:" "$config" android profile

if [[ "$failures" -gt 0 ]]; then
  echo "$failures distributor build check(s) failed" >&2
  exit 1
fi
echo "all distributor build checks passed"
