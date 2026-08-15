#!/usr/bin/env bash
# Refresh the vendored GRDB checkout.
#
# GRDB is vendored rather than resolved by SwiftPM because its full history is
# ~225MB and cloning it failed repeatedly on this connection. A shallow clone of
# a single tag is 30MB and takes about 25 seconds.
set -euo pipefail

TAG="${1:-v7.7.1}"
DEST="$(cd "$(dirname "$0")/.." && pwd)/Vendor/GRDB.swift"

echo "Fetching GRDB $TAG…"
rm -rf "$DEST"
git clone --depth 1 --branch "$TAG" https://github.com/groue/GRDB.swift "$DEST"
rm -rf "$DEST/.git"
echo "Vendored GRDB $TAG at $DEST"
