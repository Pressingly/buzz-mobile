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
#   brand/                  optional; files that replace this checkout's own at
#                           the same paths while the build runs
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

# brand/ mirrors this repository: each file in it replaces the tracked file at
# the same path during the build. While files are replaced, $swap_dir inside the
# git directory holds a copy of each original and each replacement, so putting
# them back needs neither the config nor the git index, which may change
# meanwhile. A $swap_dir that outlives its build is how the next one knows to
# clean up.
brand_dir="$config_dir/brand"
brand_base="$brand_dir/base.txt"
brand_files=()
git_dir="$(git -C "$repo_root" rev-parse --absolute-git-dir 2> /dev/null || true)"
swap_dir="$git_dir/distributor-brand"

# Prints the blob ID of PATH when it is a tracked regular file, or nothing. The
# path is compared because git also lists what a directory of that name holds.
tracked_blob() {
  local entries mode blob stage path
  entries="$(git -C "$repo_root" -c core.quotePath=false ls-files --stage -- ":(literal)$1")" || return 1
  while read -r mode blob stage path; do
    [[ "$path" != "$1" || "$mode" != 100* || "$stage" != 0 ]] || printf '%s' "$blob"
  done <<< "${entries//$'\t'/ }"
}

# Prints the blob ID FILE would have at PATH. Read from the content, because
# git status can be told to overlook changes (git update-index
# --assume-unchanged).
content_blob() { git -C "$repo_root" hash-object --path="$1" -- "$2"; }

# Prints the blob ID base.txt records for PATH, or nothing.
recorded_blob() {
  local blob path
  [[ -e "$brand_base" ]] || return 0
  while read -r blob path || [[ -n "$blob" ]]; do
    [[ "$path" != "$1" ]] || printf '%s' "$blob"
  done < "$brand_base"
}

# Puts COPY in place of PATH in one step, so an interruption cannot leave half a
# file there. It gets a new modification time, so incremental builds notice.
install_file() {
  local target="$repo_root/$2"
  cp -p "$swap_dir/original/$2" "$target.distributor-brand" &&
    cat "$1" > "$target.distributor-brand" &&
    mv -f "$target.distributor-brand" "$target"
}

# Puts every original back. The files and the git index must then be exactly as
# they were before the build; otherwise it returns 1 and keeps $swap_dir, which
# holds the originals and stops the next build.
restore_originals() {
  local path target original original_blob result=0
  # No list yet means that nothing was replaced yet.
  if [[ -e "$swap_dir/paths" ]]; then
    while IFS= read -r path; do
      target="$repo_root/$path"
      original="$swap_dir/original/$path"
      rm -f "$target.distributor-brand" || result=1
      if cmp -s "$swap_dir/brand/$path" "$target"; then
        install_file "$original" "$path" || {
          echo "Error: could not restore $path; it still holds the config's version. The original is $original" >&2
          result=1
        }
      elif ! cmp -s "$original" "$target"; then
        echo "Error: $path was edited while it held the config's version, which may be private. Keep what you need elsewhere, then put the original back: cp '$original' '$target'" >&2
        result=1
      fi
      original_blob="$(content_blob "$path" "$original")"
      if [[ -z "$original_blob" || "$(tracked_blob "$path")" != "$original_blob" ]]; then
        echo "Error: git no longer has $path as it was before the build. If the config's version was staged or committed, take it out before pushing, for example: git restore --staged -- '$path'" >&2
        result=1
      fi
    done < "$swap_dir/paths" || result=1
  fi
  [[ "$result" != 0 ]] || rm -rf "$swap_dir" || result=1
  return "$result"
}

if [[ -n "$git_dir" && -d "$swap_dir" ]]; then
  other_build="$(cat "$swap_dir/pid" 2> /dev/null || true)"
  if [[ -n "$other_build" ]] && kill -0 "$other_build" 2> /dev/null; then
    fail "another distributor build (process $other_build) is using this checkout; wait for it to end. If that is not a build, delete $swap_dir/pid"
  fi
  restore_originals || fail "an earlier build could not put everything back; fix the above and build again, or delete $swap_dir if every file is as you want it"
fi

if [[ -d "$brand_dir" ]]; then
  [[ -n "$git_dir" ]] || fail "replacing files with $brand_dir needs a git checkout"
  # Listed first, so that an unreadable directory stops the build.
  brand_list="$(cd "$brand_dir" && find . ! -type d | LC_ALL=C sort)" ||
    fail "could not read $brand_dir"
  while IFS= read -r path; do
    path="${path#./}"
    case "$path" in '' | base.txt | .DS_Store | */.DS_Store) continue ;; esac
    [[ -f "$brand_dir/$path" && ! -L "$brand_dir/$path" ]] ||
      fail "brand/$path is not a regular file"
    blob="$(tracked_blob "$path")"
    [[ -n "$blob" ]] ||
      fail "brand/$path replaces nothing: this checkout has no such file (renamed or removed?)"
    if [[ ! -f "$repo_root/$path" || -L "$repo_root/$path" ]] ||
      [[ "$(content_blob "$path" "$repo_root/$path")" != "$blob" ]]; then
      fail "$path has local changes and the config replaces it; commit them, or discard them with: git checkout -- '$path'"
    fi
    # Upstream may redraw an image at any time and the replacement still fits.
    # Other files must be updated by hand when the file they replace changes.
    case "$path" in
      *.png | *.jpg | *.jpeg | *.gif | *.webp | *.svg) ;;
      *)
        recorded="$(recorded_blob "$path")"
        [[ -n "$recorded" ]] ||
          fail "brand/base.txt must record which version brand/$path is based on; if it is the current one, add: $blob $path"
        [[ "$recorded" == "$blob" ]] ||
          fail "$path has changed since brand/$path was written. See what changed with: git diff $recorded $blob; then update brand/$path and record in brand/base.txt: $blob $path"
        ;;
    esac
    [[ "$(content_blob "$path" "$brand_dir/$path")" == "$blob" ]] || brand_files+=("$path")
  done <<< "$brand_list" || fail "could not go through the files in $brand_dir"
fi

remove_installed_overrides=false
swapping=false
cleanup() {
  local status=$?
  # A second Ctrl-C must not leave the files half restored.
  trap '' HUP INT TERM
  if [[ "$remove_installed_overrides" == true ]]; then
    rm -f "$installed_overrides" || status=1
  fi
  if [[ "$swapping" == true ]]; then
    restore_originals || status=1
  fi
  exit "$status"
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

if [[ ${#brand_files[@]} -gt 0 ]]; then
  mkdir "$swap_dir" || fail "another distributor build just started in this checkout"
  swapping=true
  echo "$$" > "$swap_dir/pid"
  for path in "${brand_files[@]}"; do
    mkdir -p "$(dirname "$swap_dir/original/$path")" "$(dirname "$swap_dir/brand/$path")"
    cp -p "$repo_root/$path" "$swap_dir/original/$path"
    cp "$brand_dir/$path" "$swap_dir/brand/$path"
  done
  printf '%s\n' "${brand_files[@]}" > "$swap_dir/paths"
  for path in "${brand_files[@]}"; do
    # Checked again, in case it was edited since.
    cmp -s "$swap_dir/original/$path" "$repo_root/$path" || fail "$path changed just now; build again"
    install_file "$swap_dir/brand/$path" "$path"
  done
fi

[[ "$platform" == ios ]] || build_android
[[ "$platform" == android ]] || build_ios

for path in ${brand_files[@]+"${brand_files[@]}"}; do
  cmp -s "$swap_dir/brand/$path" "$repo_root/$path" ||
    fail "$path changed during the build, so the app may carry the wrong file; do not ship it, build again"
done
