#!/bin/sh
# Gets the latest version and rebuilds. "wifi-doctor --update" runs this and passes its own commit.
set -e

stop() { echo "wifi-doctor: $1" >&2; exit 1; }

# A function, so the shell has read all of it before the update replaces this file.
main() {
    cd "$(dirname "$0")"
    [ -e .git ] || stop "$(pwd) is not a git clone, so it can't update itself."
    url=$(git remote get-url origin 2>/dev/null) || stop "this clone has no remote called origin to update from."
    case "$url" in
        http://*) stop "origin ($url) is not encrypted, so someone on this network could change the code on its way here. Use an https address." ;;
    esac
    branch=$(git symbolic-ref --short -q HEAD || echo "no branch")
    [ "$branch" = main ] || stop "this clone is on $branch. Switch to main to update."
    [ -z "$(git status --porcelain --untracked-files=no)" ] || stop "there are uncommitted changes in $(pwd). Commit or undo them first."

    echo "Checking $url"
    git fetch -q origin main || stop "couldn't reach it. Your current version still works."
    old=$(git rev-parse HEAD)
    git merge -q --ff-only FETCH_HEAD 2>/dev/null || stop "main has commits of its own that clash with the ones on origin. Sort that out with git first."

    # Compare with the running program, not just the last pull: an earlier build may have failed.
    if [ "$(git log -1 --abbrev=9 --format=%h)" = "$1" ] && [ -x wifi-doctor ]; then
        echo "Already up to date ($1)."
        return
    fi
    git --no-pager log --no-decorate --format='  %cs  %s' "$old..HEAD"
    echo "Building…"
    ./build.sh || stop "the build failed. Your current version still works."
}

main "$@"
exit
