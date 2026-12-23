#!/bin/bash
# Builds an ad-hoc signed Release Maccy.app from this checkout.
#
#   ./build-local.sh                build only
#   ./build-local.sh test           run the unit tests first
#   ./build-local.sh install        build, then replace /Applications/Maccy.app
#   ./build-local.sh test install   both
#
# Build products go to $MACCY_BUILD_DIR (default: ../Maccy-build).
set -euo pipefail

cd "$(dirname "$0")"
build_dir="${MACCY_BUILD_DIR:-$PWD/../Maccy-build}"
common=(
  -project Maccy.xcodeproj -scheme Maccy -destination 'platform=macOS'
  -derivedDataPath "$build_dir"
  -clonedSourcePackagesDirPath "$build_dir/SourcePackages"
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
  # An ad-hoc signature has no team, so under the hardened runtime library
  # validation rejects the bundled Sparkle framework and the app won't launch.
  ENABLE_HARDENED_RUNTIME=NO
)

if [[ "${1:-}" == "test" ]]; then
  # A separate bundle identifier keeps the test host away from the installed
  # app's sandbox container.
  xcodebuild test "${common[@]}" -only-testing:MaccyTests \
    PRODUCT_BUNDLE_IDENTIFIER=org.p0deje.Maccy.localtests
  # Don't leave the test host registered as a second Maccy (it shows up in
  # Shortcuts and Spotlight).
  test_app="$build_dir/Build/Products/Debug/Maccy.app"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -u "$test_app" || true
  rm -rf "$test_app"
fi

xcodebuild build "${common[@]}" -configuration Release
app="$build_dir/Build/Products/Release/Maccy.app"
echo "Built $app"

if [[ "${1:-}" == "install" || "${2:-}" == "install" ]]; then
  osascript -e 'quit app id "org.p0deje.Maccy"' || true
  sleep 2
  rm -rf /Applications/Maccy.app
  ditto "$app" /Applications/Maccy.app
  open /Applications/Maccy.app
  echo "Installed and launched /Applications/Maccy.app"
fi
