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
swiftc -O Sources/*.swift "$tmp/Version.swift" -o "$tmp/wifi-doctor"
mv -f "$tmp/wifi-doctor" wifi-doctor
echo "built $(pwd)/wifi-doctor, version $commit"
