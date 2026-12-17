#!/usr/bin/env bash
# Build a distributor's app from a config directory kept outside version
# control. See "Distributor builds" in README.md.
#
#   scripts/mobile-build-distributor.sh CONFIG_DIR [android|ios|all] [debug|release]
#
# CONFIG_DIR holds:
#   dart-defines.env        required; passed to --dart-define-from-file
#   android.env             optional; KEY=VALUE lines exported to Gradle
#   AppOverrides.xcconfig   optional; installed as ios/Flutter/AppOverrides.xcconfig
#                           for the iOS build, then removed again
set -euo pipefail

usage() {
  echo "usage: $0 CONFIG_DIR [android|ios|all] [debug|release]" >&2
  exit 2
}

fail() {
  echo "Error: $*" >&2
  exit 1
}

[[ $# -ge 1 && $# -le 3 ]] || usage
platform="${2:-all}"
mode="${3:-release}"
case "$platform" in android | ios | all) ;; *) usage ;; esac
case "$mode" in debug | release) ;; *) usage ;; esac

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
[[ -d "$1" ]] || fail "config directory not found: $1"
config_dir="$(cd "$1" && pwd -P)"
dart_defines="$config_dir/dart-defines.env"
android_env="$config_dir/android.env"
ios_overrides="$config_dir/AppOverrides.xcconfig"
installed_overrides="$repo_root/ios/Flutter/AppOverrides.xcconfig"

# Private values must never be committed to this repository. A config
# directory inside the checkout is accepted only when git ignores it.
case "$config_dir/" in
  "$repo_root"/*)
    git -C "$repo_root" check-ignore -q "$config_dir" ||
      fail "$config_dir is inside the repository but not ignored by git; keep distributor config outside the checkout or in an ignored directory"
    ;;
esac

[[ -s "$dart_defines" ]] || fail "$dart_defines is missing or empty"

# Reads KEY=VALUE lines (blank lines and # comments allowed, values may be
# wrapped in matching quotes) without executing the file.
read_env_file() {
  local file="$1" line key value number=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    number=$((number + 1))
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]] && continue
    [[ "$line" =~ ^([A-Z_][A-Z0-9_]*)=(.*)$ ]] ||
      fail "$file:$number: expected KEY=VALUE"
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    if [[ "$value" =~ ^\"(.*)\"$ || "$value" =~ ^\'(.*)\'$ ]]; then
      value="${BASH_REMATCH[1]}"
    fi
    printf '%s\t%s\n' "$key" "$value"
  done < "$file"
}

defines="$(read_env_file "$dart_defines")"
has_define() { printf '%s\n' "$defines" | grep -q "^$1"$'\t'"."; }

android_values=""
[[ ! -e "$android_env" ]] || android_values="$(read_env_file "$android_env")"

# A changed app identity that keeps Buzz's sign-in callback scheme lets a
# sign-in callback open the wrong app on a device that has both installed.
if ! has_define BUZZ_AUTH_CALLBACK_SCHEME; then
  if printf '%s\n' "$android_values" | grep -q "^BUZZ_ANDROID_APPLICATION_ID"$'\t'"." ||
    { [[ -e "$ios_overrides" ]] && grep -Eq '^[[:space:]]*BUNDLE_IDENTIFIER[[:space:]]*=' "$ios_overrides"; }; then
    fail "$dart_defines must set BUZZ_AUTH_CALLBACK_SCHEME when the config changes the app identifier"
  fi
fi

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
    flutter build "$artifact" "--$mode" "--dart-define-from-file=$dart_defines"
  )
}

remove_installed_overrides=false
cleanup() {
  if [[ "$remove_installed_overrides" == true ]]; then
    rm -f "$installed_overrides"
  fi
}
trap cleanup EXIT

build_ios() {
  if [[ -e "$ios_overrides" ]]; then
    if [[ ! -e "$installed_overrides" ]]; then
      cp "$ios_overrides" "$installed_overrides"
      remove_installed_overrides=true
    elif ! cmp -s "$ios_overrides" "$installed_overrides"; then
      fail "$installed_overrides already exists with other settings; move it aside before building from $config_dir"
    fi
  fi
  (
    cd "$repo_root"
    if [[ "$mode" == debug ]]; then
      flutter build ios --debug --no-codesign "--dart-define-from-file=$dart_defines"
    else
      flutter build ipa --release "--dart-define-from-file=$dart_defines"
    fi
  )
  cleanup
  remove_installed_overrides=false
}

unset GIT_DIR GIT_WORK_TREE
[[ "$platform" == ios ]] || build_android
[[ "$platform" == android ]] || build_ios
