#!/usr/bin/env bash
# Build Notula from the command line.
#
# Uses a project-local DerivedData so CLI builds never contend with an open
# Xcode session — sharing the default location makes one of them fail with
# "accessing build database ...: database is locked".
# ENABLE_DEBUG_DYLIB=NO below: Xcode's separate debug dylib exists to support
# SwiftUI Previews, and its codesign step fails here with "Notula.debug.dylib:
# No such file or directory". Previews are irrelevant to a command-line build,
# and this is set only here so the Xcode GUI keeps them.
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG="${CONFIG:-Debug}"
ACTION="${1:-build}"

xcodebuild \
  -project Notula.xcodeproj \
  -scheme Notula \
  -configuration "$CONFIG" \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath ./build \
  -allowProvisioningUpdates \
  ENABLE_DEBUG_DYLIB=NO \
  "$ACTION" 2>&1 | tr '\r' '\n' | tee build.log \
  | grep -aE "error:|warning: .*Notula/|BUILD SUCCEEDED|BUILD FAILED|TEST SUCCEEDED|TEST FAILED|Test run with|✘" || true

# Full transcript kept in build.log — the filtered view above hides lock
# errors and other failures that do not match the pattern.

echo "app: $(pwd)/build/Build/Products/$CONFIG/Notula.app"
