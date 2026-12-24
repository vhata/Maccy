#!/bin/bash
# Builds an ad-hoc signed Release Maccy.app from this checkout.
#
#   ./build-local.sh                build only
#   ./build-local.sh test           run the unit tests first
#   ./build-local.sh install        build, then replace the installed app
#   ./build-local.sh test install   both
#   ./build-local.sh rollback       reinstall the app that the last install replaced
#
# Build products go to $MACCY_BUILD_DIR (default: ../Maccy-build).
# The app is installed to $MACCY_INSTALL_PATH (default: /Applications/Maccy.app).
# With any other install path the running Maccy is left alone and the
# installed copy is not launched.
set -euo pipefail

run_tests=false
install=false
rollback=false
for arg in "$@"; do
  case "$arg" in
    test) run_tests=true ;;
    install) install=true ;;
    rollback) rollback=true ;;
    *) echo "usage: $0 [test] [install] | rollback" >&2; exit 2 ;;
  esac
done
if $rollback && { $run_tests || $install; }; then
  echo "rollback cannot be combined with test or install" >&2
  exit 2
fi

cd "$(dirname "$0")"
build_dir="${MACCY_BUILD_DIR:-$PWD/../Maccy-build}"
default_target=/Applications/Maccy.app
target="${MACCY_INSTALL_PATH:-$default_target}"
bundle_id=org.p0deje.Maccy
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
common=(
  -project Maccy.xcodeproj -scheme Maccy -destination 'platform=macOS'
  -derivedDataPath "$build_dir"
  -clonedSourcePackagesDirPath "$build_dir/SourcePackages"
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
  # An ad-hoc signature has no team, so under the hardened runtime library
  # validation rejects the bundled Sparkle framework and the app won't launch.
  ENABLE_HARDENED_RUNTIME=NO
)

live=false
[[ "$target" == "$default_target" ]] && live=true
# The app replaced by the last install, kept for `rollback`. Installs to a
# custom path keep theirs apart, so they never change what the real
# install rolls back to.
if $live; then
  previous="$build_dir/Previous/Maccy.app"
else
  previous="$build_dir/Previous-custom-path/Maccy.app"
fi

is_maccy_app() {
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null)" == "$bundle_id" ]]
}

# The install path gets moved and removed, so refuse anything that is not
# a Maccy.app.
if [[ "$(basename "$target")" != "Maccy.app" ]]; then
  echo "Install path must be named Maccy.app: $target" >&2
  exit 2
fi
if [[ -e "$target" ]] && ! is_maccy_app "$target"; then
  echo "$target exists and is not Maccy; refusing to replace it" >&2
  exit 2
fi
staging=""
rollback_source=""
# True from the moment the new app is in place. Until then a failure throws
# the fresh rollback copy away; after it, the copy is the only way back.
keep_backup=false

# Don't leave the test host registered as a second Maccy (it shows up in
# Shortcuts and Spotlight).
remove_test_host() {
  local test_app="$build_dir/Build/Products/Debug/Maccy.app"
  if [[ -d "$test_app" ]]; then
    "$lsregister" -u "$test_app" >/dev/null 2>&1 || true
    rm -rf "$test_app"
  fi
}

# Runs on every exit, so a failing test run or install cleans up too.
cleanup() {
  $run_tests && remove_test_host
  if [[ -n "$staging" ]]; then
    # An install that died halfway must not take the old app with it.
    if [[ -d "$staging/old.app" && ! -e "$target" ]]; then
      mv "$staging/old.app" "$target"
      if $live; then open "$target" || true; fi
    fi
    rm -rf "$staging"
  fi
  $keep_backup || rm -rf "$previous.new"
  [[ -n "$rollback_source" ]] && rm -rf "$rollback_source"
  return 0
}
trap cleanup EXIT

is_running() {
  pgrep -f "^$target/Contents/MacOS/Maccy" >/dev/null
}

# Replaces $target with a copy of the app at $1. The old app is moved aside
# and only discarded once the new one is in place (and, for the real install
# path, has stayed running), so a failed copy or a build that won't launch
# never leaves the machine without Maccy.
install_app() {
  local source="$1"
  if [[ ! -x "$source/Contents/MacOS/Maccy" ]] || ! is_maccy_app "$source"; then
    echo "$source is not a built Maccy.app; leaving $target untouched" >&2
    return 1
  fi

  # Same volume as the target, so the swap is two renames.
  staging="$(mktemp -d "$(dirname "$target")/.maccy-install.XXXXXX")"
  ditto "$source" "$staging/new.app"
  codesign --verify --deep --strict "$staging/new.app"

  # Copy the current app for `rollback` before anything is moved. It only
  # replaces the kept copy once the install has succeeded.
  rm -rf "$previous.new"
  if [[ -e "$target" ]]; then
    mkdir -p "$(dirname "$previous")"
    ditto "$target" "$previous.new"
  fi

  if $live; then
    osascript -e "quit app id \"$bundle_id\"" >/dev/null 2>&1 || true
    for _ in {1..20}; do
      is_running || break
      sleep 0.5
    done
    if is_running; then
      echo "Maccy did not quit; leaving $target untouched" >&2
      return 1
    fi
  fi

  [[ -e "$target" ]] && mv "$target" "$staging/old.app"
  if ! mv "$staging/new.app" "$target"; then
    restore_old
    echo "Install failed; restored the previous app" >&2
    return 1
  fi
  keep_backup=true

  if $live; then
    # A failed launch is caught by the check below, which restores the old app.
    open "$target" || true
    for _ in {1..20}; do
      is_running && break
      sleep 0.5
    done
    sleep 3
    if ! is_running; then
      restore_old
      echo "The new app did not stay running; restored the previous app" >&2
      return 1
    fi
  fi

  # Keep the replaced app outside /Applications, so it is not picked up as
  # a second Maccy.
  if [[ -d "$previous.new" ]]; then
    if ! { rm -rf "$previous" && mv "$previous.new" "$previous"; }; then
      echo "Could not replace $previous; the rollback copy is at $previous.new" >&2
    fi
  fi
  echo "Installed $target"
}

restore_old() {
  rm -rf "$target"
  if [[ -d "$staging/old.app" ]]; then
    mv "$staging/old.app" "$target"
    if $live; then open "$target" || true; fi
  fi
  keep_backup=false
  rm -rf "$previous.new"
  return 0
}

if $rollback; then
  # Copy first: installing replaces $previous with the app being rolled back.
  # A copy left at .new is newer: its promotion failed or was interrupted.
  rollback_from="$previous.new"
  [[ -d "$rollback_from" ]] || rollback_from="$previous"
  if [[ ! -d "$rollback_from" ]]; then
    echo "No previous app at $previous" >&2
    exit 1
  fi
  rollback_source="$(mktemp -d "$build_dir/.maccy-rollback.XXXXXX")"
  ditto "$rollback_from" "$rollback_source/Maccy.app"
  install_app "$rollback_source/Maccy.app"
  exit 0
fi

if $run_tests; then
  # A separate bundle identifier keeps the test host away from the installed
  # app's sandbox container.
  xcodebuild test "${common[@]}" -only-testing:MaccyTests \
    PRODUCT_BUNDLE_IDENTIFIER="$bundle_id.localtests"
  remove_test_host
fi

xcodebuild build "${common[@]}" -configuration Release
app="$build_dir/Build/Products/Release/Maccy.app"
echo "Built $app"

if $install; then
  install_app "$app"
fi
