#!/bin/sh
# Tests install.sh, build.sh and update.sh on throwaway clones, with a stand-in compiler. Run by ./test.sh
set -e
src=$(cd "$(dirname "$0")/.." && pwd)
t=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$t"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

mkdir "$t/tools" "$t/origin"
cat > "$t/tools/swiftc" <<'FAKE'
#!/bin/sh
[ ! -e "$FAIL_BUILD" ] || exit 1
version=/dev/null
for a; do case "$a" in */Version.swift) version=$a ;; esac; out=$a; done
{ echo '#!/bin/sh'; echo "echo '$(cut -d'"' -f2 "$version")'"; } > "$out"; chmod +x "$out"
FAKE
chmod +x "$t/tools/swiftc"
PATH=$t/tools:$PATH FAIL_BUILD=$t/fail
export PATH FAIL_BUILD

cp -R "$src/Sources" "$src/Helper" "$src/build.sh" "$src/update.sh" "$src/install.sh" "$src/.gitignore" "$t/origin"
cd "$t/origin" && git init -q -b main && git add . && git commit -qm "First version"
git clone -q "$t/origin" "$t/clone" && cd "$t/clone"

fail() { echo "FAILED: $1"; echo "$out"; exit 1; }
publish() { (cd "$t/origin" && echo "// $1" >> Sources/main.swift && git commit -qam "$1"); }
head_of() { git -C "$1" log -1 --abbrev=9 --format=%h; }
update() { out=$(./update.sh "$(./wifi-doctor)" 2>&1) && code=0 || code=$?; }
says() { case "$out" in *"$1"*) ;; *) fail "$2" ;; esac; }

out=$(./install.sh "$t/bin")
says "not on your PATH" "install explains PATH"
[ "$(cd / && "$t/bin/wifi-doctor")" = "$(head_of "$t/origin")" ] || fail "the link runs the stamped program"
[ -z "$(git status --porcelain)" ] || fail "building leaves the clone clean"
[ -x network-names.app/Contents/MacOS/network-names ] || fail "the helper is built"
helper() { stat -f %i network-names.app/Contents/MacOS/network-names; }
first=$(helper)

update; [ $code = 0 ] || fail "nothing new is fine"; says "Already up to date" "nothing new"

publish "Second version"
update; [ $code = 0 ] || fail "update works"; says "Second version" "shows what changed"
[ "$("$t/bin/wifi-doctor")" = "$(head_of "$t/origin")" ] || fail "the new version runs through the link"
[ "$(helper)" = "$first" ] || fail "an update leaves the helper alone, or macOS forgets its permission"

(cd "$t/origin" && echo "// changed" >> Helper/main.swift && git commit -qam "Helper changed")
update; [ "$(helper)" != "$first" ] || fail "a changed helper is rebuilt"

before=$(./wifi-doctor); publish "Third version"; touch "$FAIL_BUILD"
update; [ $code = 1 ] && [ "$(./wifi-doctor)" = "$before" ] || fail "a failed build keeps the old version"
rm "$FAIL_BUILD"
update; [ $code = 0 ] && [ "$(./wifi-doctor)" = "$(head_of "$t/origin")" ] || fail "the next update finishes a failed one"

publish "Fourth version"; mv "$t/origin" "$t/away"
update; [ $code = 1 ] || fail "no connection"; says "couldn't reach it" "no connection"
mv "$t/away" "$t/origin"

echo "// mine" >> Sources/Model.swift
update; [ $code = 1 ] || fail "local edits stop it"; says "uncommitted changes" "local edits"
grep -q "// mine" Sources/Model.swift || fail "local edits are kept"
git commit -qam "My own commit"
update; [ $code = 1 ] || fail "clashing commits stop it"; says "commits of its own" "clashing commits"
git switch -qc side
update; says "is on side" "other branch"
git switch -q main && git remote set-url origin http://example.com/x.git
update; [ $code = 1 ] || fail "http is refused"; says "not encrypted" "http is refused"

rm "$t/bin/wifi-doctor"; echo precious > "$t/bin/wifi-doctor"
out=$(./install.sh "$t/bin" 2>&1) && fail "install must not replace a real file"
[ "$(cat "$t/bin/wifi-doctor")" = precious ] || fail "the real file is untouched"
[ -z "$(ls -d .build.* 2>/dev/null)" ] || fail "no temporary folders stay behind"
echo "update and install checks passed"
