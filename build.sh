#!/bin/sh
# Builds ./wifi-doctor. Needs only the Xcode command line tools.
set -e
cd "$(dirname "$0")"

# Stamp the commit into the program, for --version and --update.
commit=unknown date=
if [ -e .git ]; then
    commit=$(git log -1 --abbrev=9 --format=%h)
    date=$(git log -1 --format=%cs)
    [ -z "$(git status --porcelain --untracked-files=no)" ] || commit="$commit+changes"
fi

# Build next to the old program and swap at the end, so a failed build leaves the old one working.
tmp=$(mktemp -d .build.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
printf 'let buildCommit = "%s", buildDate = "%s"\n' "$commit" "$date" > "$tmp/Version.swift"
swiftc -O Sources/*.swift Helper/Shared.swift "$tmp/Version.swift" -o "$tmp/wifi-doctor"

# The small app that may see network names. macOS ties that permission to its exact build, so it is left alone
# as long as its own source is the same.
source=$(cat Helper/* | shasum)
if [ "$(cat network-names.app/Contents/Resources/source 2>/dev/null)" != "$source" ]; then
    app=$tmp/network-names.app
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp Helper/Info.plist "$app/Contents"
    echo "$source" > "$app/Contents/Resources/source"
    swiftc -O Helper/*.swift -o "$app/Contents/MacOS/network-names"
    codesign --force --sign - "$app" 2> "$tmp/log" || { cat "$tmp/log" >&2; exit 1; }
    rm -rf network-names.app
    mv "$app" network-names.app
fi
mv -f "$tmp/wifi-doctor" wifi-doctor
echo "built $(pwd)/wifi-doctor, version $commit"
