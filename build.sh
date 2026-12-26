#!/bin/sh
# Builds ./wifi-doctor. Needs only the Xcode command line tools.
set -e
cd "$(dirname "$0")"
swiftc -O Sources/*.swift -o wifi-doctor
echo "built $(pwd)/wifi-doctor"
