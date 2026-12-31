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
# Files a brand/ directory can replace: code, and an image whose name has the
# characters Xcode's icon files use.
mark="lib/brand mark.dart"
logo="assets/logo@2x.png"
mkdir -p "$checkout/lib" "$checkout/assets"
printf 'original mark\n' > "$checkout/$mark"
printf 'original logo\n' > "$checkout/$logo"
ln -s "brand mark.dart" "$checkout/lib/link.dart"
git -C "$checkout" add -A
git -C "$checkout" -c user.name=Example -c user.email=dev@example.org commit -qm baseline
swap_dir="$checkout/.git/distributor-brand"
original_mark="$(git -C "$checkout" hash-object "$mark")"
overrides="$checkout/ios/Flutter/AppOverrides.xcconfig"
marker="// Installed by scripts/mobile-build-distributor.sh; removed after the build."

# Records each call's arguments, working directory, the Gradle settings it
# sees and the installed iOS overrides, then fails when FLUTTER_FAIL names the
# artifact. With LOG_BRAND set it also records the replaceable files;
# FLUTTER_RUN is a command to run during the build.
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
  if [[ -n "${LOG_BRAND:-}" ]]; then
    printf 'brand=%s|%s\n' "$(cat 'lib/brand mark.dart')" "$(cat assets/logo@2x.png)"
  fi
} >> "$CALL_LOG"
eval "${FLUTTER_RUN:-}"
[[ "${FLUTTER_FAIL:-}" != "$2" ]]
STUB
chmod +x "$fixture/bin/flutter"
export PATH="$fixture/bin:$PATH"
export CALL_LOG="$fixture/calls"
unset FLUTTER_FAIL FLUTTER_RUN LOG_BRAND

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
  git -C "$checkout" update-index --no-assume-unchanged "$logo"
  git -C "$checkout" reset -q --hard
  rm -rf "$swap_dir"
}
# add_brand: gives the config a brand/ that replaces the code and the image.
add_brand() {
  mkdir -p "$config/brand/lib" "$config/brand/assets"
  printf 'example mark\n' > "$config/brand/$mark"
  printf 'example logo\n' > "$config/brand/$logo"
  printf '# upstream version each file was based on\n\n%s %s\n' "$original_mark" "$mark" \
    > "$config/brand/base.txt"
}
brand_call() { printf 'brand=example mark|example logo\n' >> "$fixture/expected"; }
# restored NAME: the checkout's own files are back.
restored() {
  [[ "$(cat "$checkout/$mark")|$(cat "$checkout/$logo")" == "original mark|original logo" ]] ||
    expect_fail "$1: brand files left in the checkout"
  local changes
  changes="$(git -C "$checkout" status --porcelain)" || changes="git status failed"
  [[ -z "$changes" ]] || expect_fail "$1: git status is not clean: $changes"
  [[ ! -e "$swap_dir" ]] || expect_fail "$1: $swap_dir left behind"
}
# interrupt SIGNAL: starts a branded debug build of $config, then sends SIGNAL to
# its whole process group, as Ctrl-C and a closed terminal do.
interrupt() {
  local build
  # Job control, so the background build does not start out ignoring SIGINT.
  set -m
  FLUTTER_RUN="sleep 2" LOG_BRAND=1 /bin/bash "$checkout/scripts/mobile-build-distributor.sh" "$config" android debug \
    > "$fixture/output" 2>&1 &
  build=$!
  set +m
  for _ in {1..50}; do ! grep -q '^brand=' "$CALL_LOG" || break; sleep 0.1; done
  kill -s "$1" -- "-$build" 2> /dev/null || true
  if wait "$build" 2> /dev/null; then expect_fail "SIG$1 did not stop the build"; fi
  grep -q 'brand=example mark|example logo' "$CALL_LOG" || expect_fail "SIG$1: brand files were not in place"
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

# --- Brand files ---

reset
add_brand
printf 'finder\n' > "$config/brand/assets/.DS_Store"
example_android_call appbundle release "$config/dart-defines.env"
brand_call
ios_call example build ipa --release "$(defines)"
brand_call
LOG_BRAND=1 check "brand files replace the checkout's own while both platforms build" 0 "" "$config"
restored "after a build"

reset
add_brand
example_android_call apk debug "$config/dart-defines.env"
brand_call
FLUTTER_FAIL=apk LOG_BRAND=1 check "a failed build puts the checkout's own files back" 1 "" "$config" android debug
restored "after a failed build"

for signal in HUP INT TERM; do
  before="$failures"
  reset
  add_brand
  interrupt "$signal"
  restored "after SIG$signal"
  [[ "$failures" != "$before" ]] || echo "PASS: a build stopped by SIG$signal puts the checkout's own files back"
done

# The next build may use another config, so cleaning up cannot depend on this one.
reset
add_brand
interrupt KILL
[[ "$(cat "$checkout/$mark")" == "example mark" ]] || expect_fail "SIGKILL left nothing to clean up"
rm -r "$config/brand"
: > "$CALL_LOG"
example_android_call apk debug "$config/dart-defines.env"
printf 'brand=original mark|original logo\n' >> "$fixture/expected"
LOG_BRAND=1 check "the build after a killed one cleans up, whatever its config" 0 "" "$config" android debug
restored "after cleaning up a killed build"

# Refused builds change nothing: CASE|FILE|CONTENT. The first is what a killed
# build would leave, but no build left it.
while IFS='|' read -r case file content; do
  reset
  add_brand
  printf '%s\n' "$content" > "$checkout/$file"
  check "local changes to a replaced file stop the build ($case)" 1 "$file has local changes" "$config" android
  [[ "$(cat "$checkout/$file")" == "$content" ]] || expect_fail "$case: developer change lost"
  git -C "$checkout" checkout -q -- "$file"
  restored "$case: after a refused build"
done <<ROWS
same as the config's version|$logo|example logo
first file|$logo|my edit
last file|$mark|my edit
ROWS

reset
add_brand
git -C "$checkout" update-index --assume-unchanged "$logo"
printf 'my edit\n' > "$checkout/$logo"
check "local changes git was told to overlook stop the build" 1 "$logo has local changes" "$config" android
[[ "$(cat "$checkout/$logo")" == "my edit" ]] || expect_fail "overlooked developer change lost"

reset
add_brand
example_android_call apk debug "$config/dart-defines.env"
FLUTTER_RUN='echo "my edit" >> "lib/brand mark.dart"' \
  check "a file edited during the build fails it" 1 "$mark changed during the build" "$config" android debug
grep -q "my edit" "$checkout/$mark" || expect_fail "edit made during the build lost"
grep -qF "$mark was edited while it held the config's version" "$fixture/output" || expect_fail "edit made during the build not reported"
[[ "$(cat "$checkout/$logo")" == "original logo" ]] || expect_fail "the other brand file was left in the checkout"
: > "$fixture/expected"
: > "$CALL_LOG"
check "the next build stops until that file is dealt with" 1 "an earlier build could not put everything back" "$config" android
git -C "$checkout" checkout -q -- "$mark"
example_android_call apk debug "$config/dart-defines.env"
check "and runs once it is" 0 "" "$config" android debug
restored "after dealing with the edit"

reset
add_brand
example_android_call apk debug "$config/dart-defines.env"
FLUTTER_RUN='git checkout -q -- assets' \
  check "an original that comes back during the build fails it" 1 "$logo changed during the build" "$config" android debug
restored "after an original came back"

reset
add_brand
example_android_call apk debug "$config/dart-defines.env"
brand_call
LOG_BRAND=1 FLUTTER_RUN="rm -r '$config/brand'" \
  check "a config that changes during the build does not affect restoring" 0 "" "$config" android debug
restored "after the config changed"

# What git holds must also be as it was: CASE|COMMAND run during the build.
while IFS='|' read -r case command; do
  reset
  add_brand
  example_android_call apk debug "$config/dart-defines.env"
  FLUTTER_RUN="$command" check "$case during the build is reported" 1 \
    "git no longer has $mark as it was" "$config" android debug
  chmod u+rw "$checkout/.git/index"
  [[ "$(cat "$swap_dir/original/$mark")" == "original mark" ]] || expect_fail "$case: the original was not kept"
  : > "$fixture/expected"
  : > "$CALL_LOG"
  check "$case: the next build stops until it is undone" 1 "could not put everything back" "$config" android
done <<'ROWS'
staging the config's files|git add -A
staging an edit of the config's files|echo "my edit" >> "lib/brand mark.dart"; git add -A
an index git cannot read|git add -A; chmod a-rw .git/index
ROWS

reset
add_brand
interrupt KILL
chmod a-r "$swap_dir/paths"
: > "$CALL_LOG"
check "a list of replaced files that cannot be read stops the build" 1 "could not put everything back" "$config" android
[[ -e "$swap_dir/original/$mark" ]] || expect_fail "originals deleted without being restored"

reset
add_brand
example_android_call apk debug "$config/dart-defines.env"
FLUTTER_RUN="FLUTTER_RUN= /bin/bash scripts/mobile-build-distributor.sh '$config' android debug 2>&1 || true" \
  check "a second build in the checkout is refused" 0 "is using this checkout" "$config" android debug
restored "after a refused second build"

reset
add_brand
ios_call example build ios --debug --no-codesign "$(defines)"
brand_call
LOG_BRAND=1 FLUTTER_RUN='chmod a-w ios/Flutter' check "failing to remove the overrides still restores the files" 1 "" "$config" ios debug
chmod u+w "$checkout/ios/Flutter"
rm "$overrides"
restored "after failing to remove the overrides"

reset
add_brand
chmod a-rx "$config/brand/assets"
check "an unreadable brand directory stops the build" 1 "could not read" "$config" android
chmod u+rx "$config/brand/assets"

# Paths git knows, but not as a regular file: a directory and a symlink.
for path in assets lib/link.dart; do
  reset
  mkdir -p "$config/brand/lib"
  printf 'example\n' > "$config/brand/$path"
  check "brand/ may only replace regular files ($path)" 1 "brand/$path replaces nothing" "$config" android
  restored "after replacing $path"
done

reset
add_brand
printf 'new\n' > "$config/brand/lib/new.dart"
check "brand/ may only replace files the checkout has" 1 "brand/lib/new.dart replaces nothing" "$config" android
restored "after an unknown file"

reset
add_brand
ln -s "$config/dart-defines.env" "$config/brand/assets/link.png"
check "brand/ may not hold symlinks" 1 "brand/assets/link.png is not a regular file" "$config" android

reset
add_brand
printf '%s %s\n' "$(printf 'older mark\n' | git hash-object --stdin)" "$mark" > "$config/brand/base.txt"
check "a replaced code file that changed upstream stops the build" 1 "$mark has changed since" "$config" android
restored "after an outdated base"

for base in missing "without the file"; do
  reset
  add_brand
  if [[ "$base" == missing ]]; then rm "$config/brand/base.txt"; else : > "$config/brand/base.txt"; fi
  check "a replaced code file needs its upstream version (base.txt $base)" 1 "$original_mark $mark" "$config" android
done

reset
add_brand
rm "$config/brand/base.txt" "$config/brand/$mark"
example_android_call apk debug "$config/dart-defines.env"
printf 'brand=original mark|example logo\n' >> "$fixture/expected"
LOG_BRAND=1 check "images need no upstream version" 0 "" "$config" android debug
restored "after an image-only brand"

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
