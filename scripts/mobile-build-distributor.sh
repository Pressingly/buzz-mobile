#!/usr/bin/env bash
# Build a distributor's app from a config directory kept out of this
# repository. See "Distributor builds" in README.md.
#
#   scripts/mobile-build-distributor.sh CONFIG_DIR [android|ios|all] [debug|release] [FLUTTER_ARGS...]
#
# CONFIG_DIR holds:
#   dart-defines.env        required; passed to --dart-define-from-file
#   android.env             optional; settings Gradle reads from the environment
#   AppOverrides.xcconfig   optional; installed as ios/Flutter/AppOverrides.xcconfig
#                           while the iOS build runs
#
# The build sees only these settings: BUZZ_* variables inherited from the
# shell (or from .env through the Justfile) are cleared first.
set -euo pipefail

usage() {
  echo "usage: $0 CONFIG_DIR [android|ios|all] [debug|release] [FLUTTER_ARGS...]" >&2
  exit 2
}

fail() {
  echo "Error: $*" >&2
  exit 1
}

[[ $# -ge 1 ]] || usage
platform="${2:-all}"
mode="${3:-release}"
case "$platform" in android | ios | all) ;; *) usage ;; esac
case "$mode" in debug | release) ;; *) usage ;; esac
config_arg="$1"
shift $(($# < 3 ? $# : 3))
flutter_args=("$@")

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
for variable in $(compgen -e); do
  case "$variable" in BUZZ_*) unset "$variable" ;; esac
done

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
[[ -d "$config_arg" ]] || fail "config directory not found: $config_arg"
config_dir="$(cd "$config_arg" && pwd -P)"
dart_defines="$config_dir/dart-defines.env"
android_env="$config_dir/android.env"
ios_overrides="$config_dir/AppOverrides.xcconfig"
installed_overrides="$repo_root/ios/Flutter/AppOverrides.xcconfig"
# First line of an installed copy, so a copy left by an interrupted run is
# recognized as this script's and never mistaken for a developer's own file.
installed_marker="// Installed by scripts/mobile-build-distributor.sh; removed after the build."

# Private values must never be committed to this repository. A config
# directory inside the checkout is accepted only when git ignores it.
case "$config_dir/" in
  "$repo_root"/*)
    status=0
    git -C "$repo_root" check-ignore -q "$config_dir" || status=$?
    case "$status" in
      0) ;;
      1) fail "$config_dir is inside the repository but not ignored by git; keep distributor config outside the checkout or in an ignored directory" ;;
      *) fail "could not ask git whether $config_dir is ignored" ;;
    esac
    ;;
esac

[[ -s "$dart_defines" ]] || fail "$dart_defines is missing or empty"

# Reads a .env file as tab-separated KEY and VALUE lines, without executing
# it. Accepts only lines Flutter's --dart-define-from-file reads the same way:
# KEY=value with no spaces or '#', or KEY="value" / KEY='value' without that
# quote inside. Blank lines and whole-line # comments are skipped.
env_key='^([A-Z_][A-Z0-9_]*)='
env_double_quoted="$env_key\"([^\"]*)\"\$"
env_single_quoted="$env_key'([^']*)'\$"
env_unquoted="$env_key([^#\"'\`[:space:]]*)\$"
read_env_file() {
  local file="$1" line key value number=0 seen=" "
  while IFS= read -r line || [[ -n "$line" ]]; do
    number=$((number + 1))
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" =~ $env_double_quoted || "$line" =~ $env_single_quoted ||
      "$line" =~ $env_unquoted ]]; then
      key="${BASH_REMATCH[1]}"
      value="${BASH_REMATCH[2]}"
    else
      fail "$file:$number: expected KEY=value or KEY=\"value\" (no spaces around '=', no trailing comment)"
    fi
    [[ "$seen" != *" $key "* ]] || fail "$file:$number: $key is set more than once"
    seen="$seen$key "
    printf '%s\t%s\n' "$key" "$value"
  done < "$file"
}

# Prints the value of KEY in the output of read_env_file.
env_value() {
  local key="$1" values="$2" line
  while IFS= read -r line; do
    [[ "$line" == "$key"$'\t'* ]] && printf '%s' "${line#*$'\t'}"
  done <<< "$values"
  return 0
}

defines="$(read_env_file "$dart_defines")"
callback_scheme="$(env_value BUZZ_AUTH_CALLBACK_SCHEME "$defines")"
if [[ -n "$callback_scheme" && ! "$callback_scheme" =~ ^[a-z][a-z0-9+.-]*$ ]]; then
  fail "$dart_defines: BUZZ_AUTH_CALLBACK_SCHEME must be a lowercase URI scheme ([a-z][a-z0-9+.-]*), got: $callback_scheme"
fi
# The same characters build.gradle.kts accepts for BUZZ_ANDROID_APP_NAME.
app_name="$(env_value BUZZ_APP_NAME "$defines")"
app_name_pattern='^[A-Za-z0-9][A-Za-z0-9 ._()-]{0,39}$'
if [[ -n "$app_name" && ! "$app_name" =~ $app_name_pattern ]]; then
  fail "$dart_defines: BUZZ_APP_NAME must be 1-40 letters, digits, spaces or ._()- and start with a letter or digit, got: $app_name"
fi

android_values=""
if [[ -e "$android_env" ]]; then
  android_values="$(read_env_file "$android_env")"
  known_keys=" $(grep -o 'environmentVariable("BUZZ_[A-Z0-9_]*")' "$repo_root/android/app/build.gradle.kts" |
    sed -E 's/.*"(.*)".*/\1/' | tr '\n' ' ')"
  while IFS=$'\t' read -r key _; do
    [[ -z "$key" || "$known_keys" == *" $key "* ]] ||
      fail "$android_env: the Android build does not read $key"
  done <<< "$android_values"
fi

if [[ "$platform" != android ]]; then
  if [[ -e "$ios_overrides" ]] && grep -Eq '^[[:space:]]*#include' "$ios_overrides"; then
    fail "$ios_overrides must not #include other files; they would resolve from ios/Flutter"
  fi
  # Debug and Release include ios/Flutter/AppOverrides.xcconfig last, so a
  # developer's own copy would silently replace the distributor's identity.
  if [[ -e "$installed_overrides" ]] &&
    [[ "$(head -n 1 "$installed_overrides")" != "$installed_marker" ]]; then
    fail "$installed_overrides holds your own settings and would change this build; move it aside first"
  fi
fi

# A changed app identity that keeps Buzz's sign-in callback scheme lets a
# sign-in callback open the wrong app on a device that has both installed. One
# that keeps Buzz's name would ship someone else's app calling itself Buzz.
if [[ -z "$callback_scheme" || -z "$app_name" ]]; then
  if [[ -n "$(env_value BUZZ_ANDROID_APPLICATION_ID "$android_values")" ]] ||
    { [[ -e "$ios_overrides" ]] &&
      grep -Eq '^[[:space:]]*BUNDLE_IDENTIFIER([[:space:]]*\[[^]]*\])*[[:space:]]*=' "$ios_overrides"; }; then
    [[ -n "$callback_scheme" ]] ||
      fail "$dart_defines must set BUZZ_AUTH_CALLBACK_SCHEME when the config changes the app identifier"
    fail "$dart_defines must set BUZZ_APP_NAME when the config changes the app identifier"
  fi
fi

remove_installed_overrides=false
cleanup() {
  if [[ "$remove_installed_overrides" == true ]]; then
    rm -f "$installed_overrides"
  fi
}
trap cleanup EXIT

build_android() {
  local artifact=apk
  [[ "$mode" == debug ]] || artifact=appbundle
  (
    if [[ -n "$android_values" ]]; then
      while IFS=$'\t' read -r key value; do
        export "$key=$value"
      done <<< "$android_values"
    fi
    cd "$repo_root"
    flutter build "$artifact" "--$mode" "--dart-define-from-file=$dart_defines" ${flutter_args[@]+"${flutter_args[@]}"}
  )
}

build_ios() {
  if [[ -e "$ios_overrides" ]]; then
    remove_installed_overrides=true
    { printf '%s\n' "$installed_marker"; cat "$ios_overrides"; } > "$installed_overrides"
  else
    # Only a copy left by an interrupted run can be here (checked above).
    rm -f "$installed_overrides"
  fi
  (
    cd "$repo_root"
    if [[ "$mode" == debug ]]; then
      flutter build ios --debug --no-codesign "--dart-define-from-file=$dart_defines" ${flutter_args[@]+"${flutter_args[@]}"}
    else
      flutter build ipa --release "--dart-define-from-file=$dart_defines" ${flutter_args[@]+"${flutter_args[@]}"}
    fi
  )
}

[[ "$platform" == ios ]] || build_android
[[ "$platform" == android ]] || build_ios
