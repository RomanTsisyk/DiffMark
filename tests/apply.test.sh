#!/bin/zsh
# Checks `DiffMark --check-apply` on real repositories. Run ./build.sh --no-install first.
set -euo pipefail
BIN="${0:A:h:h}/build/DiffMark.app/Contents/MacOS/DiffMark"
T=$(mktemp -d); trap 'rm -rf $T' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
R=$T/repo; mkdir -p $R/src "$R/with space"; cd $R; git init -q -b main
seq 1 100 > src/a.txt; seq 1 30 > "with space/b.txt"; seq 1 30 > src/old.txt
git add -A; git commit -qm base; git branch base
sed -i '' 's/^10$/ten/; s/^50$/fifty/; s/^90$/ninety/' src/a.txt; git commit -qam 'one'
sed -i '' 's/^10$/x/; s/^ten$/TEN/' src/a.txt; git commit -qam 'two'
git mv src/old.txt src/new.txt; echo -- dash >> src/new.txt; echo hi > src/added.txt; sed -i '' 's/^3$/three/' "with space/b.txt"; git add -A; git commit -qm 'three'
git format-patch -q base -o $T/p1; git format-patch -q --no-prefix base -o $T/p0
git checkout -q base
fail=0
expect() { # name, wanted text, output
  if [[ "$3" == *"$2"* ]]; then echo "ok   $1"; else echo "FAIL $1\n  wanted: $2\n  got: $3"; fail=1; fi }
state() { git status --porcelain; find .git -type f | sort | xargs shasum; }
before=$(state)
expect "single"            "This patch applies"                 "$($BIN --check-apply $R $T/p1/0001*)"
expect "subfolder"         "This patch applies"                 "$($BIN --check-apply $R/src $T/p1/0001*)"
expect "series"            "All 3 patches apply"                "$($BIN --check-apply $R $T/p1/*)"
expect "series no-prefix"  "All 3 patches apply"                "$($BIN --check-apply $R $T/p0/*)"
out=$($BIN --check-apply $R $T/p1/0002* || true)
expect "out of order"      "src/a.txt: 1 of 1 hunks do not match. Hunks: 1" "$out"
sed -i '' 's/^51$/changed/' src/a.txt
out=$($BIN --check-apply $R $T/p0/* || true)
expect "one bad hunk"      "src/a.txt: 1 of 3 hunks do not match. Hunks: 2" "$out"
expect "names the patch"   "0001-one.patch does not apply"      "$out"
git checkout -q src/a.txt
sed -i '' 's/^4$/changed/' "with space/b.txt"; rm src/old.txt
out=$($BIN --check-apply $R $T/p1/* || true)
expect "third fails"       "0003-three.patch does not apply"    "$out"
expect "count before"      "The first 2 patches apply"          "$out"
expect "path with space"   "with space/b.txt: 1 of 1 hunks"     "$out"
expect "missing file"      "src/old.txt: The file does not exist" "$out"
git checkout -q .
echo x > src/added.txt
expect "file exists"       "src/added.txt: The patch creates this file" "$($BIN --check-apply $R $T/p1/0003* || true)"
rm src/added.txt
git checkout -q main
expect "already applied"   "This patch is already applied"      "$($BIN --check-apply $R $T/p1/0003* || true)"
expect "series applied"    "These patches are already applied"  "$($BIN --check-apply $R $T/p1/* || true)"
git checkout -q base
echo "not a patch" > $T/x.patch
expect "not a patch"       "No valid patches"                   "$($BIN --check-apply $R $T/x.patch || true)"
mkdir $T/plain; cp -R src $T/plain/
expect "folder without git" "This patch applies"                "$($BIN --check-apply $T/plain $T/p1/0001*)"
before=$(state); $BIN --check-apply $R $T/p1/0002* >/dev/null || true
expect "repository untouched" "$before" "$(state)"
exit $fail
