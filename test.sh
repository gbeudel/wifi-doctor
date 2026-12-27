#!/bin/sh
# Compiles and runs the tests. --show also prints the dashboard for a few broken networks.
set -e
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc $(ls Sources/*.swift | grep -v main.swift) Helper/Shared.swift Tests/main.swift -o "$out/tests"
"$out/tests" "$@"
Tests/update.sh
