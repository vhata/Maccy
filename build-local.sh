#!/bin/bash
# Builds an ad-hoc signed Release Maccy.app from this checkout.
#
#   ./build-local.sh          build only
#   ./build-local.sh test     run the unit tests first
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
)

if [[ "${1:-}" == "test" ]]; then
  # A separate bundle identifier keeps the test host away from the installed
  # app's sandbox container.
  xcodebuild test "${common[@]}" -only-testing:MaccyTests \
    PRODUCT_BUNDLE_IDENTIFIER=org.p0deje.Maccy.localtests
fi

xcodebuild build "${common[@]}" -configuration Release
echo "Built $build_dir/Build/Products/Release/Maccy.app"
