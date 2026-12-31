#!/usr/bin/env bash
# Native allocation/reservation/source and conservative removal regressions.
set -u
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# shellcheck source=bin/fm-git-worktree-lib.sh disable=SC1091
. "$ROOT/bin/fm-git-worktree-lib.sh"
TMP_ROOT=$(fm_test_tmproot fm-git-worktree)
fm_test_minimal_perl "$TMP_ROOT/minimal-perl"

# The manifest is a stored format: an interrupted preservation compares one
# written earlier with one made now, so these expectations are exact bytes.
manifest_row() {  # <path> <escaped-name> <kind>
  printf '%s\t%s\t%s\n' "$2" "$(perl -e 'my @s = lstat($ARGV[0]) or die; print "$s[1]\t$s[2]"' "$1")" "$3"
}
file_kind() {  # <path> <size>
  printf 'f:%s:%s' "$2" "$(perl -MDigest::SHA -e 'print Digest::SHA->new(256)->addfile(*STDIN)->hexdigest' < "$1")"
}
test_preservation_manifest_bytes() {
  local dir="$TMP_ROOT/manifest" name inode raw_path
  mkdir -p "$dir/sub dir/empty"
  printf 'hi' > "$dir/plain"
  chmod 4751 "$dir/plain"
  ln "$dir/plain" "$dir/hard"
  : > "$dir/zero"
  chmod 0600 "$dir/zero"
  ln -s plain "$dir/link"
  ln -s 'sub dir' "$dir/linkdir"
  ln -s $'gone\\\n' "$dir/dangling"
  mkfifo "$dir/fifo"
  name=$'sub dir/n\nl "q"\'\\\t'
  printf 'x' > "$dir/$name"
  printf 'y' > "$dir/café"
  {
    manifest_row "$dir" . d
    manifest_row "$dir/plain" ./plain "$(file_kind "$dir/plain" 2)"
    manifest_row "$dir/hard" ./hard "$(file_kind "$dir/hard" 2)"
    manifest_row "$dir/zero" ./zero "$(file_kind "$dir/zero" 0)"
    manifest_row "$dir/link" ./link l:plain
    manifest_row "$dir/linkdir" ./linkdir 'l:sub dir'
    manifest_row "$dir/dangling" ./dangling 'l:gone\x5c\x0a'
    manifest_row "$dir/fifo" ./fifo o
    manifest_row "$dir/sub dir" './sub dir' d
    manifest_row "$dir/sub dir/empty" './sub dir/empty' d
    manifest_row "$dir/$name" './sub dir/n\x0al "q"'\''\x5c\x09' "$(file_kind "$dir/$name" 1)"
    manifest_row "$dir/café" ./café "$(file_kind "$dir/café" 1)"
    # Not valid UTF-8; some filesystems refuse such a name.
    if (: > "$dir/"$'bad\xff') 2>/dev/null; then
      manifest_row "$dir/"$'bad\xff' $'./bad\xff' "$(file_kind "$dir/zero" 0)"
    fi
  } | LC_ALL=C sort > "$TMP_ROOT/manifest.want"
  PATH="$TMP_ROOT/node-only" fm_git_worktree_manifest "$dir" > "$TMP_ROOT/manifest.got" \
    || fail 'manifest failed with only node on PATH'
  cmp "$TMP_ROOT/manifest.want" "$TMP_ROOT/manifest.got" || fail 'manifest bytes changed'
  raw_path="$dir/"$'bad\xff'
  if [ -f "$raw_path" ]; then
    manifest_row "$raw_path" . "$(file_kind "$raw_path" 0)" > "$TMP_ROOT/manifest.want.raw"
    fm_git_worktree_manifest "$raw_path" > "$TMP_ROOT/manifest.got" || fail 'manifest failed for an invalid UTF-8 root'
    cmp "$TMP_ROOT/manifest.want.raw" "$TMP_ROOT/manifest.got" || fail 'manifest changed the invalid UTF-8 root'
  fi
  for name in plain linkdir dangling; do
    case "$name" in plain) inode=$(file_kind "$dir/plain" 2) ;; linkdir) inode='l:sub dir' ;; *) inode='l:gone\x5c\x0a' ;; esac
    assert_equals "$(manifest_row "$dir/$name" . "$inode")" "$(fm_git_worktree_manifest "$dir/$name")" \
      "single-entry manifest of $name changed"
  done
  # Same content under a new inode is not the preserved original.
  cp -p "$dir/plain" "$dir/copy" && mv "$dir/copy" "$dir/plain"
  fm_git_worktree_manifest "$dir" > "$TMP_ROOT/manifest.got" || fail 'manifest failed after replacement'
  if cmp -s "$TMP_ROOT/manifest.want" "$TMP_ROOT/manifest.got"; then fail 'manifest ignored a replaced file'; fi
  pass 'preservation manifest bytes cover links, unusual names, modes, hardlinks and inode identity'
}

test_preservation_refuses_uninspectable_entries() {
  local dir="$TMP_ROOT/unreadable" mode out
  mkdir -p "$dir/copy/keep/locked"
  printf 'only copy' > "$dir/copy/keep/locked/file"
  if out=$(fm_git_worktree_manifest "$dir/missing" 2>&1); then fail 'a missing root produced a manifest'; fi
  if out=$(fm_git_worktree_preservation_budget "$dir/copy" "$dir/kept" gone 2>&1); then fail 'a missing leftover was sized'; fi
  if [ "$(id -u)" = 0 ]; then
    echo 'skip: root bypasses file modes; unreadable-entry cases not run'
    return 0
  fi
  for mode in 000 111 444; do
    chmod "$mode" "$dir/copy/keep/locked"
    if out=$(fm_git_worktree_manifest "$dir/copy/keep" 2>/dev/null); then fail "mode $mode directory passed the manifest"; fi
    [ -z "$out" ] || fail "mode $mode directory produced a partial manifest"
    if out=$(fm_git_worktree_preservation_budget "$dir/copy" "$dir/kept" keep 2>&1); then
      fail "mode $mode directory passed the budget"
    fi
    assert_contains "$out" 'cannot inspect' "mode $mode refusal did not say what was unreadable"
  done
  chmod 755 "$dir/copy/keep/locked"
  chmod 000 "$dir/copy/keep/locked/file"
  if out=$(fm_git_worktree_manifest "$dir/copy/keep" 2>&1); then fail 'an unreadable file passed the manifest'; fi
  assert_contains "$out" 'EACCES' 'refusal did not report a permission error'
  assert_contains "$out" "$dir/copy/keep/locked/file" 'refusal did not name the unreadable file'
  # End to end: the refusal must leave the leftover where it is.
  make_case unreadable-preserve
  allocate unreadable-preserve || fail 'unreadable fixture allocation failed'
  mkdir "$FM_GIT_WORKTREE_PATH/keep"
  printf 'only copy' > "$FM_GIT_WORKTREE_PATH/keep/file"
  chmod 000 "$FM_GIT_WORKTREE_PATH/keep/file"
  if out=$(fm_git_worktree_preserve "$FM_GIT_WORKTREE_PATH" "$CASE/kept" keep 2>&1); then fail 'an unreadable leftover was preserved'; fi
  assert_contains "$out" 'it stays in the copy' 'refusal did not say the leftover stayed'
  assert_absent "$CASE/kept/files/keep" 'an unreadable leftover was moved'
  chmod 600 "$FM_GIT_WORKTREE_PATH/keep/file"
  assert_equals 'only copy' "$(cat "$FM_GIT_WORKTREE_PATH/keep/file")" 'refusal lost the unreadable leftover'
  pass 'preservation refuses entries it cannot list or read and moves nothing'
}

test_preservation_budget_limits() {
  local copy="$TMP_ROOT/budget/copy" kept="$TMP_ROOT/budget/kept" out n directory_size many_size
  mkdir -p "$copy/many" "$kept"
  truncate_to() { perl -e 'open my $f, ">", $ARGV[0] or die $!; truncate($f, $ARGV[1]) or die $!' "$1" "$2"; }
  truncate_to "$copy/limit" $((64 * 1024 * 1024))
  out=$(PATH="$TMP_ROOT/node-only" fm_git_worktree_preservation_budget "$copy" "$kept" limit 2>&1) \
    || fail "exactly 64 MiB was refused with only node on PATH: $out"
  [ -z "$out" ] || fail "an accepted budget printed: $out"
  # One empty file more is one 4096-byte block over.
  : > "$copy/empty"
  if out=$(fm_git_worktree_preservation_budget "$copy" "$kept" limit empty 2>&1); then fail 'one block over was accepted'; fi
  assert_equals "REFUSED: untracked preservation exceeds 64 MiB (67112960 estimated bytes); nothing moved. Largest paths:
  67108864 bytes  limit
  4096 bytes  empty" "$out" 'budget refusal text changed'
  for n in 1 2 3; do : > "$copy/many/$n"; done
  ln "$copy/many/1" "$copy/many/hard"
  ln -s "$copy/limit" "$copy/many/link"
  directory_size=$(perl -e 'my @s = lstat($ARGV[0]) or die $!; print $s[7]' "$copy/many") \
    || fail 'could not stat the budget fixture directory'
  [ "$directory_size" -ge 4096 ] || directory_size=4096
  many_size=$((directory_size + 5 * 4096))
  : > "$copy/a"
  : > "$copy/b"
  # An already moved path is sized from its preserved location.
  truncate_to "$kept/moved" 8192
  if out=$(fm_git_worktree_preservation_budget "$copy" "$kept" limit b many a moved empty 2>&1); then fail 'oversize was accepted'; fi
  assert_contains "$out" "  67108864 bytes  limit
  $many_size bytes  many
  8192 bytes  moved
  4096 bytes  a
  4096 bytes  b" 'budget must charge every entry, not follow links, and rank ties by name'
  assert_not_contains "$out" 'empty' 'budget must list only the five largest paths'
  pass 'preservation budget charges every entry and refuses above exactly 64 MiB'
}

make_case() {
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  PROJ="$CASE/project"
  COPY_ROOT="$CASE/copies"
  fm_test_spawn_home "$HOME_DIR" codex
  fm_git_init_commit "$PROJ"
  BASE=$(git -C "$PROJ" rev-parse HEAD)
  MAIN=$(git -C "$PROJ" symbolic-ref --short HEAD)
  printf 'git\n' > "$HOME_DIR/config/worktree-allocator"
  printf '%s\n' "$COPY_ROOT" > "$HOME_DIR/config/git-worktree-root"
  printf -- '- project [local-only]\n' > "$HOME_DIR/data/projects.md"
}

allocate() {
  fm_git_worktree_allocate "$HOME_DIR/state" "$1" "$HOME_DIR" "$PROJ" "$COPY_ROOT" "$BASE" "refs/heads/$MAIN"
}
remove_copy() {
  fm_git_worktree_remove "$HOME_DIR/state" "$1" "$HOME_DIR" "$PROJ" "$COPY_ROOT/$1/worktree"
}
# A Herdr endpoint whose pane is gone: the missing-endpoint verdict teardown
# accepts before it reaches the native removal checks.
missing_herdr_endpoint() {  # <fakebin>
  cat > "$1/herdr" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  'pane get') printf '%s\n' '{"error":{"code":"pane_not_found"}}'; exit 1 ;;
  'session list') printf '{"sessions":[{"name":"native-fixture","running":true,"socket_path":"%s"}]}\n' "$0.sock" ;;
  'status --json') printf '%s\n' '{"server":{"running":true}}' ;;
  'workspace list') printf '%s\n' '{"result":{"workspaces":[]}}' ;;
  'pane process-info') exit 1 ;;
esac
SH
  chmod +x "$1/herdr"
}
write_native_meta() {  # <meta> <id> <kind>
  fm_write_meta "$1" \
    "window=native-fixture:w1:p1" "endpoint_task_id=$2" 'backend=herdr' \
    'herdr_session=native-fixture' 'herdr_workspace_id=w1' 'herdr_tab_id=w1:t1' 'herdr_pane_id=w1:p1' \
    "worktree=$WT" "project=$PROJ" "kind=$3" 'mode=local-only' \
    'spawn_gen=s1792922400.123.456' 'allocator=git'
}

mkdir "$TMP_ROOT/node-only"
ln -s "$(command -v node)" "$TMP_ROOT/node-only/node"
test_preservation_manifest_bytes
test_preservation_refuses_uninspectable_entries
test_preservation_budget_limits

for layout in xdg home; do
  CASE="$TMP_ROOT/default-$layout"
  user_home="$CASE/user"
  data_home="$user_home/.local/share"
  [ "$layout" != xdg ] || data_home="$CASE/data"
  HOME_DIR="$user_home/firstmate"
  PROJ="$data_home/firstmate"
  fm_test_spawn_home "$HOME_DIR" codex
  rm "$HOME_DIR/config/git-worktree-root"
  fm_git_init_commit "$PROJ"
  BASE=$(git -C "$PROJ" rev-parse HEAD)
  MAIN=$(git -C "$PROJ" symbolic-ref --short HEAD)
  xdg_home=$data_home
  [ "$layout" != home ] || xdg_home=
  COPY_ROOT=$(HOME="$user_home" XDG_DATA_HOME="$xdg_home" fm_git_worktree_root "$HOME_DIR/config") \
    || fail "could not resolve the $layout default copy root"
  allocate defaultcopy || fail "$layout default could not allocate against the shared installation"
  WT=$FM_GIT_WORKTREE_PATH
  [ -z "$(git -C "$PROJ" status --porcelain)" ] || fail "$layout default dirtied the shared installation"
  case "$WT/" in "$PROJ/"*|"$HOME_DIR/"*) fail "$layout default copy is inside the installation or home" ;; esac
  remove_copy defaultcopy || fail "$layout default copy could not be retired"
  printf '%s\n' "$CASE/custom-copies" > "$HOME_DIR/config/git-worktree-root"
  [ "$(HOME="$user_home" XDG_DATA_HOME="$xdg_home" fm_git_worktree_root "$HOME_DIR/config")" = "$CASE/custom-copies" ] \
    || fail "$layout default overrode the configured root"
done
pass 'native default copies stay outside the shared installation and operational home'

make_case resume
allocate resumed || fail 'initial native allocation failed'
WT=$FM_GIT_WORKTREE_PATH
git -C "$PROJ" worktree list --porcelain > "$CASE/before"
# Repeating after a caller interruption reuses the reservation/copy, not add.
allocate resumed || fail 'interrupted allocation did not resume'
git -C "$PROJ" worktree list --porcelain > "$CASE/after"
cmp "$CASE/before" "$CASE/after" || fail 'recovery created another copy'
[ "$WT" = "$FM_GIT_WORKTREE_PATH" ] || fail 'recovery changed identity'
printf 'worktree=%s\n' "$WT" > "$CASE/inconsistent.meta"
if fm_git_worktree_meta_allocator "$CASE/inconsistent.meta" "$HOME_DIR/state/resumed.git-worktree"; then
  fail 'missing allocator could route native copy through pooled cleanup'
fi
printf 'allocator=git\nallocator=treehouse\n' > "$CASE/inconsistent.meta"
if fm_git_worktree_meta_allocator "$CASE/inconsistent.meta" "$HOME_DIR/state/resumed.git-worktree"; then
  fail 'ambiguous allocator metadata was accepted'
fi
alternate=$(printf 'different source\n' | git -C "$PROJ" -c user.name='Firstmate Tests' \
  -c user.email=tests@example.invalid commit-tree "$BASE^{tree}" -p "$BASE")
if fm_git_worktree_allocate "$HOME_DIR/state" resumed "$HOME_DIR" "$PROJ" "$COPY_ROOT" "$alternate" "refs/heads/$MAIN"; then
  fail 'recovery silently rebased a reserved source'
fi
[ "$(git -C "$WT" rev-parse HEAD)" = "$BASE" ] || fail 'changed-source refusal moved HEAD'
git -C "$PROJ" update-ref "refs/heads/$MAIN" "$alternate"
fm_git_worktree_allocate "$HOME_DIR/state" resumed "$HOME_DIR" "$PROJ" "$COPY_ROOT" "$alternate" "refs/heads/$MAIN" \
  || fail 'fast-forward source advance wedged an unpublished reservation'
[ "$(git -C "$WT" rev-parse HEAD)" = "$BASE" ] || fail 'fast-forward recovery moved the reserved HEAD'
[ "$(fm_git_worktree_field "$HOME_DIR/state/resumed.git-worktree" base)" = "$BASE" ] || fail 'recovery rewrote the reserved base'
[ ! -e "$HOME_DIR/state/resumed.meta" ] || fail 'library recovery published task metadata'
rewritten=$(printf 'unrelated history\n' | git -C "$PROJ" -c user.name='Firstmate Tests' \
  -c user.email=tests@example.invalid commit-tree "$BASE^{tree}")
git -C "$PROJ" update-ref "refs/heads/$MAIN" "$rewritten"
if fm_git_worktree_allocate "$HOME_DIR/state" resumed "$HOME_DIR" "$PROJ" "$COPY_ROOT" "$rewritten" "refs/heads/$MAIN"; then
  fail 'rewritten source history adopted reservation'
fi
git -C "$PROJ" update-ref "refs/heads/$MAIN" "$BASE"
git -C "$PROJ" branch alternate-source "$BASE"
if fm_git_worktree_allocate "$HOME_DIR/state" resumed "$HOME_DIR" "$PROJ" "$COPY_ROOT" "$BASE" refs/heads/alternate-source; then
  fail 'different source ref adopted reservation'
fi
mkdir "$CASE/other-copies"
if fm_git_worktree_allocate "$HOME_DIR/state" resumed "$HOME_DIR" "$PROJ" "$CASE/other-copies" "$BASE" "refs/heads/$MAIN"; then
  fail 'changed root adopted reservation'
fi
fm_git_init_commit "$CASE/other-project"
other_base=$(git -C "$CASE/other-project" rev-parse HEAD)
other_main=$(git -C "$CASE/other-project" symbolic-ref --short HEAD)
if fm_git_worktree_allocate "$HOME_DIR/state" resumed "$HOME_DIR" "$CASE/other-project" "$COPY_ROOT" "$other_base" "refs/heads/$other_main"; then
  fail 'foreign project adopted reservation'
fi
printf 'worktree=%s\n' "$WT" > "$HOME_DIR/state/resumed.meta"
if allocate resumed; then fail 'published reservation was reused by a fresh allocation'; fi
rm "$HOME_DIR/state/resumed.meta"
mkdir "$CASE/foreign-home"
if fm_git_worktree_allocate "$HOME_DIR/state" resumed "$CASE/foreign-home" "$PROJ" "$COPY_ROOT" "$BASE" "refs/heads/$MAIN"; then
  fail 'foreign home adopted reservation'
fi
remove_copy resumed || fail 'clean accepted copy did not remove'
[ ! -e "$WT" ] && [ ! -e "$HOME_DIR/state/resumed.git-worktree" ] || fail 'cleanup retained live reservation'
pass 'native reservation resumes one copy, rejects foreign ownership and removes clean accepted copy'

for stage in reservation container empty partial; do
  make_case "interrupt-$stage"
  mkdir() {
    if [ "$stage" = reservation ] && [ "${*: -1}" = "$COPY_ROOT/interrupted" ]; then return 1; fi
    command mkdir "$@"
  }
  git() {
    if [ "${3:-} ${4:-}" = 'worktree add' ]; then
      case "$stage" in
        container) return 1 ;;
        empty) command mkdir -m 700 "$6"; return 1 ;;
        partial) command git -C "$2" worktree add --detach --no-checkout "$6" "$7"; return 1 ;;
      esac
    fi
    command git "$@"
  }
  if allocate interrupted; then fail "fault $stage did not interrupt creation"; fi
  unset -f mkdir git
  [ -f "$HOME_DIR/state/interrupted.git-worktree" ] || fail "$stage lost reservation"
  [ ! -e "$HOME_DIR/state/interrupted.meta" ] || fail "$stage published metadata"
  if [ "$stage" = reservation ]; then
    [ ! -e "$COPY_ROOT/interrupted" ] || fail 'reservation was published after task directory creation'
  fi
  if [ "$stage" = partial ]; then
    git -C "$COPY_ROOT/interrupted/worktree" status --porcelain > "$CASE/before"
    if allocate interrupted; then fail 'partial checkout was treated as clean'; fi
    git -C "$COPY_ROOT/interrupted/worktree" status --porcelain > "$CASE/after"
    cmp "$CASE/before" "$CASE/after" || fail 'partial checkout refusal changed work'
  else
    allocate interrupted || fail "$stage reservation could not resume"
    [ "$(git -C "$FM_GIT_WORKTREE_PATH" rev-parse HEAD)" = "$BASE" ] || fail "$stage recovery changed base"
    remove_copy interrupted || fail "$stage resumed copy could not be removed"
  fi
  pass "native $stage interruption preserves ownership and resumes only clean creation"
done

make_case branch
allocate branch || fail 'branch fixture allocation failed'
git -C "$FM_GIT_WORKTREE_PATH" switch -qc user-branch
if allocate branch; then fail 'recovery adopted a changed branch at the same base'; fi
[ "$(git -C "$FM_GIT_WORKTREE_PATH" symbolic-ref --short HEAD)" = user-branch ] || fail 'branch refusal changed user branch'
pass 'native recovery preserves a user branch even at the recorded base'

make_case live
allocate live || fail 'live fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
bash -c 'cd "$1" && printf ready > "$2" && exec sleep 60' _ "$WT" "$CASE/ready" &
owner=$!
for _ in $(seq 1 100); do [ ! -f "$CASE/ready" ] || break; sleep 0.01; done
if [ ! -f "$CASE/ready" ]; then kill "$owner"; wait "$owner" || true; fail 'live owner did not start'; fi
if allocate live; then kill "$owner"; wait "$owner" || true; fail 'live process owner was ignored'; fi
kill "$owner"
wait "$owner" || true
fakebin=$(fm_fakebin "$CASE/fake")
printf '#!/usr/bin/env bash\nexit 1\n' > "$fakebin/lsof"
chmod +x "$fakebin/lsof"
if PATH="$fakebin:$PATH" allocate live; then fail 'unverifiable process ownership was accepted'; fi
allocate live || fail 'clean reservation could not resume after owner exited'
pass 'native recovery refuses live and unverified owners'

make_case collisions
mkdir -p "$COPY_ROOT/collision"
printf 'preserve\n' > "$COPY_ROOT/collision/sentinel"
if allocate collision; then fail 'existing unrelated task path was overwritten'; fi
[ "$(cat "$COPY_ROOT/collision/sentinel")" = preserve ] || fail 'collision lost bytes'
if fm_git_worktree_allocate "$HOME_DIR/state" nested "$HOME_DIR" "$PROJ" "$PROJ/unsafe" "$BASE" "refs/heads/$MAIN"; then
  fail 'allocator accepted a root inside primary'
fi
[ ! -e "$PROJ/unsafe" ] || fail 'unsafe root preflight wrote inside primary'
pass 'native allocation refuses existing paths and primary roots before writing them'

make_case content
allocate content || fail 'content fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
printf 'untracked\n' > "$WT/untracked"
if allocate content; then fail 'untracked copy was resumed'; fi
if remove_copy content; then fail 'untracked content was discarded'; fi
[ "$(cat "$WT/untracked")" = untracked ] || fail 'untracked bytes lost'
rm "$WT/untracked"
printf 'ignored\n' >> "$PROJ/.git/info/exclude"
printf 'private\n' > "$WT/ignored"
if allocate content; then fail 'ignored content was resumed'; fi
if remove_copy content; then fail 'ignored untracked content was discarded'; fi
[ "$(cat "$WT/ignored")" = private ] || fail 'ignored bytes lost'
rm "$WT/ignored"
printf 'tracked edit\n' >> "$WT/README.md"
if allocate content; then fail 'tracked dirt was resumed'; fi
if remove_copy content; then fail 'tracked dirt was discarded'; fi
git -C "$WT" add README.md
git -C "$WT" -c user.name='Firstmate Tests' -c user.email=tests@example.invalid commit -qm unlanded
git -C "$WT" branch retained-unlanded
if allocate content; then fail 'changed HEAD was resumed'; fi
if remove_copy content; then fail 'unlanded committed work was discarded'; fi
[ -d "$WT" ] && [ -f "$HOME_DIR/state/content.git-worktree" ] || fail 'refusal lost copy/record'
pass 'native cleanup preserves untracked, ignored, dirty and unlanded content'

# Generated-output classification names nested and file-pattern roots and
# refuses a clean copy, an unrecognised root, or a tracked change.
make_case generated-names
allocate generated-names || fail 'generated-name fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
mkdir -p "$WT/scripts"
printf 'print(1)\n' > "$WT/scripts/run.py"
git -C "$WT" add scripts/run.py
git -C "$WT" -c user.name=Tests -c user.email=tests@example.invalid commit -qm scripts
for name in node_modules __pycache__ .next .nuxt .svelte-kit .turbo .parcel-cache .pytest_cache \
  .mypy_cache .ruff_cache .hypothesis .tox .nox .venv .gradle pkg.egg-info; do
  path="$WT/scripts/$name"
  mkdir "$path"
  printf 'generated\n' > "$path/output"
  roots=$(fm_git_worktree_generated_roots "$WT") || fail "unignored $name directory was not classified"
  [ "$roots" = "scripts/$name" ] || fail "unexpected $name root: $roots"
  rm -rf -- "$path"
  printf 'work\n' > "$path"
  if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail "$name regular file was classified as a directory"; fi
  rm -- "$path"
  ln -s "$CASE" "$path"
  if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail "$name symlink was classified as a directory"; fi
  rm -- "$path"
done
for name in mod.pyc mod.pyo app.tsbuildinfo .eslintcache; do
  path="$WT/scripts/$name"
  printf 'generated\n' > "$path"
  roots=$(fm_git_worktree_generated_roots "$WT") || fail "unignored $name file was not classified"
  [ "$roots" = "scripts/$name" ] || fail "unexpected $name root: $roots"
  rm -- "$path"
  mkdir "$path"
  printf 'work\n' > "$path/notes"
  if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail "$name directory was classified as a file"; fi
  rm -rf -- "$path"
  ln -s "$WT/scripts/run.py" "$path"
  if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail "$name symlink was classified as a file"; fi
  rm -- "$path"
done
exclude=$(git -C "$WT" rev-parse --path-format=absolute --git-path info/exclude)
git -C "$WT" config core.excludesFile "$CASE/global-ignore"
for name in build .cache out dist target model-weights runtime-copy next-env.d.ts; do
  path="$WT/scripts/$name"
  if [ "$name" = next-env.d.ts ]; then
    printf 'generated\n' > "$path"
  else
    mkdir "$path"
    printf 'generated\n' > "$path/output"
  fi
  if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail "unignored $name was classified"; fi
  printf '/scripts/%s\n' "$name" > "$CASE/global-ignore"
  if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail "global ignore classified $name"; fi
  printf '/scripts/%s\n' "$name" > "$exclude"
  roots=$(fm_git_worktree_generated_roots "$WT") || fail "project-ignored $name was not classified"
  [ "$roots" = "scripts/$name" ] || fail "unexpected ignored $name root: $roots"
  rm -rf -- "$path"
  if [ "$name" = next-env.d.ts ]; then
    mkdir "$path"
    printf 'work\n' > "$path/notes"
  else
    printf 'work\n' > "$path"
  fi
  if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail "wrong file type classified for $name"; fi
  rm -rf -- "$path"
  ln -s "$WT/scripts/run.py" "$path"
  if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail "$name symlink was classified"; fi
  rm -- "$path"
  : > "$exclude"
  : > "$CASE/global-ignore"
done
pass 'native generated names classify unignored output while ambiguous names require project ignores and valid types'

make_case generated
allocate generated || fail 'generated fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'a clean copy classified as generated leftovers'; fi
mkdir -p "$WT/docs" "$WT/docs/.next/cache" "$WT/pkg.egg-info"
printf 'tracked\n' > "$WT/docs/index.md"
git -C "$WT" add docs/index.md
git -C "$WT" -c user.name='Firstmate Tests' -c user.email=tests@example.invalid commit -qm docs
printf 'page\n' > "$WT/docs/.next/cache/page"
printf 'meta\n' > "$WT/pkg.egg-info/PKG-INFO"
printf 'build\n' > "$WT/docs/app.tsbuildinfo"
roots=$(fm_git_worktree_generated_roots "$WT") || fail 'recognised generated leftovers were not classified'
[ "$roots" = "$(printf '%s\n' docs/.next docs/app.tsbuildinfo pkg.egg-info)" ] || fail "unexpected generated roots: $roots"
fm_git_init_commit "$WT/docs/.next/cache/clone"
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'a recognised root holding a nested repository was classified as generated'; fi
rm -rf -- "${WT:?}/docs/.next/cache/clone"
fm_git_init_commit "$CASE/cache-origin"
git clone -q "$CASE/cache-origin" "$WT/docs/.next/cache/clone"
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'an unignored nested clone was classified'; fi
printf '.next/\n' > "$CASE/global-ignore"
git -C "$WT" config core.excludesFile "$CASE/global-ignore"
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'global ignore authorized a nested clone'; fi
exclude=$(git -C "$WT" rev-parse --path-format=absolute --git-path info/exclude)
printf '.next/\n' >> "$exclude"
fm_git_worktree_generated_roots "$WT" >/dev/null || fail 'project-ignored clone without unique commits was not classified'
git -C "$WT/docs/.next/cache/clone" -c user.name=Tests -c user.email=tests@example.invalid commit --allow-empty -qm unique
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'project ignore authorized unique nested commits'; fi
rm -rf -- "${WT:?}/docs/.next/cache/clone"
printf 'mine\n' > "$WT/docs/draft.md"
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'an unrecognised leftover root was classified as generated'; fi
rm "$WT/docs/draft.md"
printf 'edit\n' >> "$WT/docs/index.md"
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'generated leftovers beside a tracked change were classified'; fi
git -C "$WT" checkout -q -- docs/index.md
# Generic build-output names count only where the project's own ignore rules
# ignore that exact path (the Weave layout: /build/ at the top, /out/ under web).
mkdir -p "$WT/build/lib" "$WT/web/out"
printf '{}\n' > "$WT/web/package.json"
git -C "$WT" add web/package.json
git -C "$WT" -c user.name='Firstmate Tests' -c user.email=tests@example.invalid commit -qm web
printf 'artifact\n' > "$WT/build/lib/a.o"
printf 'page\n' > "$WT/web/out/index.html"
printf 'types\n' > "$WT/web/next-env.d.ts"
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'unignored build-output names were classified as generated'; fi
exclude=$(git -C "$WT" rev-parse --path-format=absolute --git-path info/exclude)
mkdir -p -- "${exclude%/*}"
printf '/build/**\n!/build/manual.txt\n/web/out/\n/web/next-env.d.ts\n' >> "$exclude"
roots=$(fm_git_worktree_generated_roots "$WT") || fail 'project-ignored build output was not classified'
[ "$roots" = "$(printf '%s\n' build docs/.next docs/app.tsbuildinfo pkg.egg-info web/next-env.d.ts web/out)" ] || fail "unexpected ignored build-output roots: $roots"
printf 'manual work\n' > "$WT/build/manual.txt"
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'a re-included file was treated as generated'; fi
rm -- "$WT/build/manual.txt"
mkdir -p "$WT/dist"
printf 'mine\n' > "$WT/dist/notes"
if fm_git_worktree_generated_roots "$WT" >/dev/null; then fail 'an unignored dist directory was classified as generated'; fi
rm -rf -- "${WT:?}/dist" "${WT:?}/build" "${WT:?}/web/out" "${WT:?}/web/next-env.d.ts"
pass 'native generated-output classification names recognised roots and refuses clean, unrecognised, unignored, or tracked-change copies'

for source in local remote; do
  make_case "replaced-base-$source"
  ref="refs/heads/$MAIN"
  if [ "$source" = remote ]; then
    git clone -q --bare "$PROJ" "$CASE/origin.git"
    git -C "$PROJ" remote add origin "$CASE/origin.git"
    git -C "$PROJ" fetch -q origin
    ref="refs/remotes/origin/$MAIN"
  fi
  fm_git_worktree_allocate "$HOME_DIR/state" unchanged "$HOME_DIR" "$PROJ" "$COPY_ROOT" "$BASE" "$ref" || fail 'base fixture failed'
  WT=$FM_GIT_WORKTREE_PATH
  rewritten=$(printf 'replacement\n' | git -C "$PROJ" -c user.name=Tests -c user.email=tests@example.invalid commit-tree "$BASE^{tree}")
  git -C "$PROJ" update-ref "$ref" "$rewritten"
  [ "$source" != remote ] || git -C "$CASE/origin.git" update-ref "refs/heads/$MAIN" "$rewritten"
  printf 'ignored\n' > "$WT/.gitignore"
  printf 'evidence\n' > "$WT/ignored"
  if remove_copy unchanged; then fail 'unchanged-base shortcut discarded dirty or ignored artifacts'; fi
  rm "$WT/.gitignore" "$WT/ignored"
  if fm_git_worktree_safe "$HOME_DIR/state" unchanged "$HOME_DIR" "$PROJ" "$WT" missing_proof; then
    fail 'unchanged-base shortcut bypassed explicit delivery contract'
  fi
  remove_copy unchanged || fail 'clean unchanged base stranded after source replacement'
  [ "$(git -C "$PROJ" rev-parse "refs/firstmate/retained-bases/$BASE")" = "$BASE" ] || fail 'original base lost commit custody'
  [ "$(git -C "$PROJ" rev-parse "$ref")" = "$rewritten" ] || fail 'cleanup rewrote source history'
  pass "unchanged $source base retires after source replacement while retaining original commit custody"
done

make_case remote-landing
git clone -q --bare "$PROJ" "$CASE/origin.git"
git -C "$PROJ" remote add origin "file://$CASE/origin.git"
git -C "$CASE/origin.git" branch other "$BASE"
git -C "$PROJ" fetch -q origin
fm_git_worktree_allocate "$HOME_DIR/state" landed "$HOME_DIR" "$PROJ" "$COPY_ROOT" "$BASE" "refs/remotes/origin/$MAIN" \
  || fail 'remote landing fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
printf 'merged change\n' > "$WT/merged"
git -C "$WT" add merged
git -C "$WT" -c user.name='Firstmate Tests' -c user.email=tests@example.invalid commit -qm merged
merged=$(git -C "$WT" rev-parse HEAD)
git -C "$CASE/origin.git" fetch -q "$WT" "HEAD:refs/heads/$MAIN" HEAD:refs/heads/other
[ "$(git -C "$PROJ" rev-parse "refs/remotes/origin/$MAIN")" = "$BASE" ] || fail 'remote landing fixture did not leave a stale tracking ref'
fm_git_worktree_safe "$HOME_DIR/state" landed "$HOME_DIR" "$PROJ" "$WT" || fail 'merged remote source was not refreshed before native ancestry proof'
[ "$(git -C "$PROJ" rev-parse "refs/remotes/origin/$MAIN")" = "$merged" ] || fail 'recorded remote source did not advance'
[ "$(git -C "$PROJ" rev-parse refs/remotes/origin/other)" = "$BASE" ] || fail 'native safety fetched an unrelated remote ref'
git -C "$PROJ" remote set-url origin "$CASE/missing-remote"
if remove_copy landed; then fail 'native removal trusted cached ancestry after a failed fetch'; fi
[ -d "$WT" ] && [ -f "$HOME_DIR/state/landed.git-worktree" ] || fail 'failed remote refresh lost native work'
git -C "$PROJ" remote set-url origin "file://$CASE/origin.git"
remove_copy landed || fail 'native merged remote copy could not retire'
pass 'native safety refreshes only its recorded remote ref and fails closed on refresh failure'

make_case rebased-delivery
allocate rebased || fail 'rebased fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
printf 'delivered\n' > "$WT/delivered"
git -C "$WT" add delivered
git -C "$WT" -c user.name=test -c user.email=test@example.invalid commit -qm original
original=$(git -C "$WT" rev-parse HEAD)
printf 'new base\n' > "$PROJ/new-base"
git -C "$PROJ" add new-base
git -C "$PROJ" -c user.name=test -c user.email=test@example.invalid commit -qm advance
git -C "$PROJ" -c user.name=test -c user.email=test@example.invalid cherry-pick "$original" >/dev/null
if remove_copy rebased; then fail 'default native source gate accepted non-ancestral HEAD'; fi
native_delivered() {
  [ "$(git -C "$WT" merge-tree --write-tree "refs/heads/$MAIN" HEAD)" = "$(git -C "$PROJ" rev-parse 'HEAD^{tree}')" ]
}
if fm_git_worktree_safe "$HOME_DIR/state" rebased "$HOME_DIR" "$PROJ" "$WT" missing_proof; then
  fail 'missing landed proof was accepted'
fi
printf 'private evidence\n' > "$WT/private"
if fm_git_worktree_safe "$HOME_DIR/state" rebased "$HOME_DIR" "$PROJ" "$WT" native_delivered; then
  fail 'landed proof bypassed untracked preservation'
fi
rm "$WT/private"
fm_git_worktree_remove "$HOME_DIR/state" rebased "$HOME_DIR" "$PROJ" "$WT" native_delivered \
  || fail 'proved rebased delivery could not be removed'
[ ! -e "$WT" ] && [ ! -e "$HOME_DIR/state/rebased.git-worktree" ] || fail 'rebased cleanup left resources'
pass 'native cleanup accepts an explicit landed-work proof without weakening default ancestry or dirt gates'

for kind in ship scout remote; do
  make_case "source-$kind"
  # Local and origin share a base but then diverge, matching the recurrence.
  git clone -q --bare "$PROJ" "$CASE/origin.git"
  git -C "$PROJ" remote add origin "file://$CASE/origin.git"
  remote=$(printf 'remote divergence\n' | git -C "$PROJ" -c user.name='Firstmate Tests' -c user.email=tests@example.invalid commit-tree "$BASE^{tree}" -p "$BASE")
  git -C "$PROJ" update-ref refs/heads/remote-fixture "$remote"
  git -C "$CASE/origin.git" fetch -q "$PROJ" "refs/heads/remote-fixture:refs/heads/$MAIN"
  printf 'accepted locally\n' > "$PROJ/local-only"
  git -C "$PROJ" add local-only
  git -C "$PROJ" -c user.name='Firstmate Tests' -c user.email=tests@example.invalid commit -qm local-accepted
  local_head=$(git -C "$PROJ" rev-parse HEAD)
  id="native-$kind-$$"
  FM_TEST_CLEANUP_DIRS+=("/tmp/fm-$id")
  fm_test_spawn_brief "$HOME_DIR" "$id"
  fakebin=$(make_spawn_fakebin "$CASE/fake")
  WT="$COPY_ROOT/$id/worktree"
  args=(--mode local-only --yolo off)
  [ "$kind" != scout ] || args=(--scout)
  [ "$kind" != remote ] || args=(--mode no-mistakes --yolo off)
  if [ "$kind" = remote ]; then
    git -C "$PROJ" fetch -q origin
    fm_git_worktree_allocate "$HOME_DIR/state" "$id" "$HOME_DIR" "$PROJ" "$COPY_ROOT" "$remote" "refs/remotes/origin/$MAIN" \
      || fail 'remote reservation fixture failed'
    advanced=$(printf 'remote advance\n' | git -C "$PROJ" -c user.name='Firstmate Tests' \
      -c user.email=tests@example.invalid commit-tree "$remote^{tree}" -p "$remote")
    git -C "$PROJ" update-ref refs/heads/remote-fixture "$advanced"
    git -C "$CASE/origin.git" fetch -q "$PROJ" "refs/heads/remote-fixture:refs/heads/$MAIN"
  fi
  out=$(fm_test_run_spawn "$HOME_DIR" "$WT" "$fakebin" "$id" "$PROJ" 'sh -c true' "${args[@]}" 2>&1)
  rc=$?
  expect_code 0 "$rc" "native $kind spawn failed: $out"
  expected=$local_head
  [ "$kind" != remote ] || expected=$remote
  [ "$(git -C "$WT" rev-parse HEAD)" = "$expected" ] || fail "$kind chose the wrong source"
  assert_contains "$out" "base=$expected" 'spawn reported a different base than the actual reserved copy'
  assert_grep 'allocator=git' "$HOME_DIR/state/$id.meta" 'native identity was not recorded'
  if out=$(fm_test_run_spawn "$HOME_DIR" "$WT" "$fakebin" "$id" "$PROJ" 'sh -c true' "${args[@]}" 2>&1); then
    fail 'duplicate task spawn started another worker'
  fi
  [ "$(git -C "$PROJ" worktree list --porcelain | grep -c '^worktree ')" = 2 ] || fail 'duplicate spawn allocated another copy'
  pass "native $kind selects exact accepted source on divergence and refuses duplicate spawn"
done

for scenario in herdr-manual herdr-rebased herdr-sibling herdr-c2 herdr-spend herdr-close herdr-retain; do
  backend=${scenario%%-*}
  retirement=${scenario#*-}
  case "$retirement" in rebased|sibling|c2|spend) retirement=manual ;; esac
  make_case "missing-$scenario"
  printf 'manual\n' > "$HOME_DIR/config/backlog-backend"
  id=missing-endpoint
  if [ "$retirement" != manual ]; then
    printf 'markdown\n' > "$HOME_DIR/config/backlog-backend"
    fm_test_tasks_toml "$HOME_DIR/.tasks.toml"
    printf '# Backlog\n\n## In flight\n\n## Queued\n\n## Done\n' > "$HOME_DIR/data/backlog.md"
    tasks-axi add "$id" fixture --kind ship --file "$HOME_DIR/data/backlog.md" >/dev/null || fail 'could not seed native backlog'
    tasks-axi start "$id" --file "$HOME_DIR/data/backlog.md" >/dev/null || fail 'could not start native backlog row'
    if [ "$retirement" = retain ]; then
      tasks-axi hold "$id" --reason 'captain decision pending' --kind captain --file "$HOME_DIR/data/backlog.md" >/dev/null || fail 'could not hold native backlog row'
    fi
  fi
  allocate "$id" || fail 'missing endpoint fixture allocation failed'
  WT=$FM_GIT_WORKTREE_PATH
  native_mode=local-only
  native_pr_head=
  native_merge_head=
  if [ "$scenario" = herdr-sibling ] || [ "$scenario" = herdr-c2 ]; then
    git clone -q --bare "$PROJ" "$CASE/origin.git"
    git -C "$PROJ" remote add origin https://github.com/fixture/project.git
    git -C "$PROJ" config "url.file://$CASE/origin.git.insteadOf" https://github.com/fixture/project.git
    git -C "$PROJ" fetch -q origin
    printf 'producer delivery\n' > "$WT/delivered"
    git -C "$WT" add delivered
    git -C "$WT" -c user.name=test -c user.email=test@example.invalid commit -qm producer
    original=$(git -C "$WT" rev-parse HEAD)
    if [ "$scenario" = herdr-c2 ]; then
      # Model a pre-local-source-selection reservation, with accepted local
      # main ahead of origin. Only local ancestry may authorize retirement.
      sed "s|^source_ref=.*|source_ref=refs/remotes/origin/$MAIN|" "$HOME_DIR/state/$id.git-worktree" > "$CASE/legacy-reservation"
      cp "$CASE/legacy-reservation" "$HOME_DIR/state/$id.git-worktree"
      git -C "$PROJ" merge --ff-only "$original" >/dev/null
    else
      native_pr_head=$(printf 'publisher\n' | git -C "$PROJ" -c user.name=test -c user.email=test@example.invalid commit-tree "$original^{tree}" -p "$original")
      native_merge_head=$(printf 'squashed publisher\n' | git -C "$PROJ" -c user.name=test -c user.email=test@example.invalid commit-tree "$native_pr_head^{tree}" -p "$BASE")
      git -C "$CASE/origin.git" fetch -q "$PROJ" "$native_merge_head:refs/heads/$MAIN" "$native_pr_head:refs/pull/1/head"
    fi
  fi
  if [ "$scenario" = herdr-spend ]; then
    : > "$HOME_DIR/config/pipeline-spend"
    git -C "$WT" switch -qc "fm/$id"
  fi
  if [ "$scenario" = herdr-rebased ]; then
    native_mode=no-mistakes
    git clone -q --bare "$PROJ" "$CASE/origin.git"
    git -C "$PROJ" remote add origin "$CASE/origin.git"
    git -C "$PROJ" fetch -q origin
    printf 'original delivery\n' > "$WT/delivered"
    git -C "$WT" add delivered
    git -C "$WT" -c user.name=test -c user.email=test@example.invalid commit -qm original
    original=$(git -C "$WT" rev-parse HEAD)
    git -C "$WT" push -q origin HEAD:refs/heads/original-submission
    git -C "$PROJ" fetch -q origin
    printf 'new base\n' > "$PROJ/advance"
    git -C "$PROJ" add advance
    git -C "$PROJ" -c user.name=test -c user.email=test@example.invalid commit -qm advance
    git -C "$PROJ" -c user.name=test -c user.email=test@example.invalid cherry-pick "$original" >/dev/null
    native_pr_head=$(git -C "$PROJ" rev-parse HEAD)
    git -C "$PROJ" push -q origin "$MAIN"
  fi
  fakebin=$(fm_fakebin "$CASE/fake")
  cat > "$fakebin/gh" <<'SH'
#!/usr/bin/env bash
if [ "$1 $2" = 'pr view' ]; then
  if [ -n "${FM_TEST_NATIVE_MERGE_HEAD:-}" ]; then
    printf '{"state":"%s","url":"%s","headRefOid":"%s","baseRefName":"%s","mergeCommit":{"oid":"%s"}}\n' \
      "${FM_TEST_NATIVE_PR_STATE:-MERGED}" "${FM_TEST_PR_URL:-https://github.com/fixture/project/pull/1}" \
      "${FM_TEST_PR_VIEW_HEAD:-$FM_TEST_NATIVE_PR_HEAD}" "${FM_TEST_PR_VIEW_BASE:-$FM_TEST_NATIVE_BASE}" "${FM_TEST_PR_VIEW_MERGE:-$FM_TEST_NATIVE_MERGE_HEAD}"
  else
    printf '%s\t%s\thttps://example.invalid/fixture/project/pull/1\n' "${FM_TEST_NATIVE_PR_STATE:-MERGED}" "${FM_TEST_NATIVE_PR_HEAD:?}"
  fi
else
  exit 1
fi
SH
  chmod +x "$fakebin/gh"
  cat > "$fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
# Model the detached update checker observed in no-mistakes v1.84.0.
if [ "$*" = axi ] && [ "${NO_MISTAKES_NO_UPDATE_CHECK:-}" != 1 ]; then
  (exec sleep 1) </dev/null >/dev/null 2>&1 &
fi
exit 0
SH
  cat > "$fakebin/herdr" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  'pane get')
    if [ "${FM_TEST_ENDPOINT_UNREADABLE:-0}" = 1 ]; then
      printf 'not-json\n'
    else
      printf '%s\n' '{"error":{"code":"pane_not_found"}}'
    fi
    exit 1 ;;
  'session list') printf '{"sessions":[{"name":"native-fixture","running":true,"socket_path":"%s"}]}\n' "${FM_TEST_HERDR_SOCKET:?}" ;;
  'status --json') printf '%s\n' '{"server":{"running":true}}' ;;
  'workspace list') printf '%s\n' '{"result":{"workspaces":[]}}' ;;
  'pane process-info') exit 1 ;;
esac
SH
  chmod +x "$fakebin/no-mistakes" "$fakebin/herdr"
  target=native-fixture:w1:p1
  fm_write_meta "$HOME_DIR/state/$id.meta" \
    "window=$target" "endpoint_task_id=$id" "backend=$backend" \
    "worktree=$WT" "project=$PROJ" 'kind=ship' "mode=$native_mode" \
    'spawn_gen=s1792922400.123.456' 'allocator=git'
  if [ "$scenario" = herdr-rebased ]; then
    printf 'pr=https://example.invalid/fixture/project/pull/1\n' >> "$HOME_DIR/state/$id.meta"
  fi
  if [ "$backend" = herdr ]; then
    printf '%s\n' 'herdr_session=native-fixture' 'herdr_workspace_id=w1' \
      'herdr_tab_id=w1:t1' 'herdr_pane_id=w1:p1' >> "$HOME_DIR/state/$id.meta"
  fi
  run_native_teardown() {
    local sibling_args=()
    if [ "$scenario" = herdr-sibling ]; then
      sibling_args=(--landed-pr https://github.com/fixture/project/pull/1 --landed-head "$native_pr_head" --preserve-untracked generated)
    fi
    env PATH="$fakebin:$PATH" FM_HOME="$HOME_DIR" FM_ROOT_OVERRIDE="$ROOT" \
      FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
      FM_CONFIG_OVERRIDE="$HOME_DIR/config" FM_TEARDOWN_GUARD_DONE=1 \
      FM_TEST_HERDR_SOCKET="$CASE/herdr.sock" \
      FM_TEST_NATIVE_PR_HEAD="${native_pr_head:-}" \
      FM_TEST_NATIVE_MERGE_HEAD="${native_merge_head:-}" FM_TEST_NATIVE_BASE="$MAIN" \
      bash "$ROOT/bin/fm-teardown.sh" "$id" "${sibling_args[@]+"${sibling_args[@]}"}"
  }
  if [ "$scenario" = herdr-manual ]; then
    cp "$HOME_DIR/state/$id.meta" "$CASE/archived.meta"
    rm "$HOME_DIR/state/$id.meta"
    out=$(env PATH="$fakebin:$PATH" FM_HOME="$HOME_DIR" FM_ROOT_OVERRIDE="$ROOT" \
      FM_BOOTSTRAP_DETECT_ONLY=1 FM_BOOTSTRAP_NETWORK=skip bash "$ROOT/bin/fm-bootstrap.sh" 2>&1)
    assert_contains "$out" "native reservation without task record: $HOME_DIR/state/$id.git-worktree" 'startup missed orphan native reservation'
    [ ! -e "$HOME_DIR/state/$id.meta" ] || fail 'orphan diagnosis restored metadata automatically'
    restore_record() {
      env FM_HOME="$HOME_DIR" bash "$ROOT/bin/fm-task-record-restore.sh" "$id" "$CASE/archived.meta" \
        "$1" s1792922400.123.456 "$2"
    }
    digest=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$CASE/archived.meta")
    if restore_record "${digest%?}x" "$target"; then fail 'restoration accepted wrong digest'; fi
    if PYTHONOPTIMIZE=1 restore_record "${digest%?}x" "$target"; then fail 'optimized Python bypassed digest validation'; fi
    if restore_record "$digest" 'other:fm-missing-endpoint'; then fail 'restoration accepted another endpoint'; fi
    if env FM_HOME="$HOME_DIR" bash "$ROOT/bin/fm-task-record-restore.sh" "$id" "$CASE/archived.meta" "$digest" another-generation "$target"; then
      fail 'restoration accepted another spawn incarnation'
    fi
    printf 'successor-busy-generation\n' > "$HOME_DIR/state/$id.busy-gen"
    if restore_record "$digest" "$target"; then fail 'restoration adopted successor busy incarnation'; fi
    rm "$HOME_DIR/state/$id.busy-gen"
    mkdir "$HOME_DIR/state/.control-$id.lock"
    printf '%s\n' "$$" > "$HOME_DIR/state/.control-$id.lock/pid"
    if restore_record "$digest" "$target"; then fail 'restoration ignored lifecycle lock'; fi
    rm "$HOME_DIR/state/.control-$id.lock/pid"
    rmdir "$HOME_DIR/state/.control-$id.lock"
    cp "$HOME_DIR/state/$id.git-worktree" "$CASE/reservation-before-restore"
    sed 's/^task=.*/task=foreign/' "$CASE/reservation-before-restore" > "$HOME_DIR/state/$id.git-worktree"
    if restore_record "$digest" "$target"; then fail 'restoration accepted foreign reservation'; fi
    cp "$CASE/reservation-before-restore" "$HOME_DIR/state/$id.git-worktree"
    [ ! -e "$HOME_DIR/state/$id.meta" ] || fail 'refused restore published metadata'
    restore_record "$digest" "$target" || fail 'valid archived native metadata could not be restored'
    cmp "$CASE/archived.meta" "$HOME_DIR/state/$id.meta" || fail 'restoration changed original contract bytes'
    ln "$HOME_DIR/state/$id.meta" "$HOME_DIR/state/.$id.restore.interrupted"
    restore_record "$digest" "$target" || fail 'interrupted metadata publication could not replay'
    [ ! -e "$HOME_DIR/state/.$id.restore.interrupted" ] || fail 'publication replay retained staging link'
    printf 'changed-contract=true\n' >> "$HOME_DIR/state/$id.meta"
    if restore_record "$digest" "$target"; then fail 'restoration replaced a changed existing record'; fi
    cp "$CASE/archived.meta" "$HOME_DIR/state/$id.meta"
    pass 'archived native metadata restoration binds exact bytes, generation, endpoint and reservation'
  fi
  if out=$(FM_TEST_ENDPOINT_UNREADABLE=1 run_native_teardown 2>&1); then
    fail "$backend unreadable endpoint permitted native removal"
  fi
  assert_contains "$out" 'live or unverified endpoint' "$backend refused for the wrong reason"
  if [ "$scenario" = herdr-sibling ]; then
    for proof_fault in open wrong-url wrong-head wrong-base wrong-merge private-divergence; do
      case "$proof_fault" in
        open) out=$(FM_TEST_NATIVE_PR_STATE=OPEN run_native_teardown 2>&1); rc=$? ;;
        wrong-url) out=$(FM_TEST_PR_URL=https://github.com/foreign/project/pull/1 run_native_teardown 2>&1); rc=$? ;;
        wrong-head) out=$(FM_TEST_PR_VIEW_HEAD="$BASE" run_native_teardown 2>&1); rc=$? ;;
        wrong-base) out=$(FM_TEST_PR_VIEW_BASE=another-branch run_native_teardown 2>&1); rc=$? ;;
        wrong-merge) out=$(FM_TEST_PR_VIEW_MERGE="$original" run_native_teardown 2>&1); rc=$? ;;
        private-divergence)
          printf 'private change\n' > "$WT/private"
          git -C "$WT" add private
          git -C "$WT" -c user.name=test -c user.email=test@example.invalid commit -qm private
          out=$(run_native_teardown 2>&1); rc=$?
          git -C "$WT" branch retained-private HEAD
          git -C "$WT" checkout -q --detach "$original"
          ;;
      esac
      [ "$rc" != 0 ] || fail "sibling proof accepted $proof_fault"
      [ -f "$HOME_DIR/state/$id.meta" ] && [ -d "$WT" ] || fail 'sibling refusal removed ownership'
      assert_contains "$out" 'sibling PR landing is not proven' 'sibling proof failed for wrong reason'
    done
  fi
  if [ "$scenario" = herdr-rebased ]; then
    if out=$(FM_TEST_NATIVE_PR_STATE=OPEN run_native_teardown 2>&1); then
      fail 'native teardown accepted an unmerged rebased PR'
    fi
    assert_contains "$out" 'not proven landed' 'open PR failed for an unrelated reason'
    git -C "$WT" switch -qc retained-unique-work
    printf 'unique work\n' > "$WT/unique"
    git -C "$WT" add unique
    git -C "$WT" -c user.name=test -c user.email=test@example.invalid commit -qm unique
    git -C "$WT" push -q origin HEAD:refs/heads/unique-published
    git -C "$PROJ" fetch -q origin
    if out=$(run_native_teardown 2>&1); then
      fail 'native teardown discarded unique work beside the merged patch'
    fi
    assert_contains "$out" 'not proven landed' 'unique commit failed for an unrelated reason'
    [ -f "$WT/unique" ] && [ -f "$HOME_DIR/state/$id.meta" ] || fail 'unique-work refusal lost evidence'
    git -C "$WT" checkout -q --detach "$original"
  fi
  if [ "$scenario" = herdr-sibling ]; then
    printf 'generated/\n' > "$CASE/ignore-generated"
    git -C "$PROJ" config core.excludesFile "$CASE/ignore-generated"
    mkdir "$WT/generated"
    printf 'owned evidence\n' > "$WT/generated/result"
  fi
  bash -c 'cd "$1" && printf ready > "$2" && exec sleep 60' _ "$WT" "$CASE/ready" &
  owner=$!
  for _ in $(seq 1 100); do [ ! -f "$CASE/ready" ] || break; sleep 0.01; done
  [ -f "$CASE/ready" ] || { kill "$owner"; wait "$owner" || true; fail 'copy owner did not start'; }
  rc=0
  out=$(run_native_teardown 2>&1) || rc=$?
  alive=0
  kill -0 "$owner" 2>/dev/null && alive=1
  kill "$owner" 2>/dev/null || true
  wait "$owner" 2>/dev/null || true
  [ "$rc" != 0 ] && [ "$alive" = 1 ] || fail "$backend missing endpoint discarded a live copy"
  assert_contains "$out" 'native copy still has processes' "$backend never reached native process proof"
  [ -d "$WT" ] && [ -f "$HOME_DIR/state/$id.meta" ] && [ -f "$HOME_DIR/state/$id.git-worktree" ] \
    || fail "$backend process refusal lost copy or records"
  bash "$ROOT/bin/fm-busy-event.sh" arm "$HOME_DIR/state" "$id" >/dev/null || fail 'could not arm retirement fixture'
  real_rm=$(command -v rm)
  cat > "$fakebin/rm" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ -n "${FM_TEST_RETIRE_PATH:-}" ] && [ "$arg" = "$FM_TEST_RETIRE_PATH" ]; then
    printf 'fixture retirement failure\n' >&2
    exit 1
  fi
done
exec "${FM_TEST_REAL_RM:?}" "$@"
SH
  chmod +x "$fakebin/rm"
  cp "$fakebin/rm" "$CASE/rm-shim"
  for artifact in busy-gen meta; do
    rc=0
    out=$(FM_TEST_REAL_RM="$real_rm" FM_TEST_RETIRE_PATH="$HOME_DIR/state/$id.$artifact" run_native_teardown 2>&1) || rc=$?
    [ "$rc" != 0 ] || fail "$backend $artifact fault did not fail teardown"
    case "$artifact" in
      busy-gen) assert_contains "$out" 'busy-state retirement failed' 'busy fault did not reach busy retirement' ;;
      meta) assert_contains "$out" 'task record could not be removed' 'metadata fault did not reach record retirement' ;;
    esac
    [ ! -e "$WT" ] && [ -f "$HOME_DIR/state/$id.meta" ] && [ -f "$HOME_DIR/state/$id.git-worktree" ] \
      || fail "$backend $artifact failure lost retry ownership evidence"
  done
  run_native_replay() {
    env PATH="$fakebin:$PATH" FM_HOME="$HOME_DIR" FM_ROOT_OVERRIDE="$ROOT" \
      FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
      FM_CONFIG_OVERRIDE="$HOME_DIR/config" FM_BOOTSTRAP_NETWORK=skip \
      FM_TEST_HERDR_SOCKET="$CASE/herdr.sock" bash "$ROOT/bin/fm-bootstrap.sh"
  }
  real_queue=$(command -v tasks-axi)
  if [ "$retirement" != manual ]; then
    cat > "$fakebin/tasks-axi" <<'SH'
#!/usr/bin/env bash
case "$1" in done|reopen) echo 'fixture queue retirement failure' >&2; exit 1 ;; esac
exec "${FM_TEST_REAL_QUEUE:?}" "$@"
SH
    chmod +x "$fakebin/tasks-axi"
  fi
  rc=0
  out=$(FM_TEST_REAL_RM="$real_rm" FM_TEST_REAL_QUEUE="$real_queue" \
    FM_TEST_RETIRE_PATH="$HOME_DIR/state/$id.git-worktree" run_native_teardown 2>&1) || rc=$?
  [ "$rc" != 0 ] && [ ! -e "$HOME_DIR/state/$id.meta" ] \
    && [ -f "$HOME_DIR/state/$id.git-worktree" ] && [ -f "$HOME_DIR/state/$id.backlog-close" ] \
    || fail "$scenario did not retain retirement evidence after metadata disappeared: $out"
  "$real_rm" -f "$fakebin/rm" "$fakebin/tasks-axi"
  if allocate "$id"; then fail 'pending retirement was reused as an unpublished reservation'; fi
  cp "$HOME_DIR/state/$id.git-worktree" "$CASE/reservation"
  alternate=$(printf 'other base\n' | git -C "$PROJ" -c user.name=Tests -c user.email=tests@example.invalid commit-tree "$BASE^{tree}" -p "$BASE")
  sed "s/^base=.*/base=$alternate/" "$CASE/reservation" > "$HOME_DIR/state/$id.git-worktree"
  out=$(run_native_replay 2>&1)
  [ -f "$HOME_DIR/state/$id.git-worktree" ] && [ -f "$HOME_DIR/state/$id.backlog-close" ] \
    || fail "$scenario replay retired changed ownership evidence"
  cp "$CASE/reservation" "$HOME_DIR/state/$id.git-worktree"
  mkdir -p "$WT"
  printf 'preserve\n' > "$WT/sentinel"
  out=$(run_native_replay 2>&1)
  [ -f "$WT/sentinel" ] && [ -f "$HOME_DIR/state/$id.git-worktree" ] \
    || fail "$scenario replay removed a reappeared unknown path"
  rm "$WT/sentinel"
  rmdir "$WT" "${WT%/worktree}"
  cp "$CASE/rm-shim" "$fakebin/rm"
  out=$(FM_TEST_REAL_RM="$real_rm" FM_TEST_RETIRE_PATH="$HOME_DIR/state/$id.backlog-close" run_native_replay 2>&1)
  [ ! -e "$HOME_DIR/state/$id.git-worktree" ] && [ -f "$HOME_DIR/state/$id.backlog-close" ] \
    || fail "$scenario did not preserve replay after reservation retirement"
  "$real_rm" "$fakebin/rm"
  if allocate "$id"; then fail 'pending final retirement marker allowed task reuse'; fi
  out=$(run_native_replay 2>&1)
  expect_code 0 "$?" "$scenario native retirement replay failed: $out"
  [ ! -e "$WT" ] && [ ! -e "$HOME_DIR/state/$id.meta" ] && [ ! -e "$HOME_DIR/state/$id.git-worktree" ] \
    || fail "$backend missing endpoint cleanup left copy or records"
  [ ! -e "$HOME_DIR/state/$id.backlog-close" ] || fail "$scenario replay left its retirement marker"
  if [ "$scenario" = herdr-sibling ]; then
    [ "$(git -C "$PROJ" rev-parse "refs/heads/$MAIN")" = "$BASE" ] || fail 'sibling proof merged private local history'
    git -C "$PROJ" show-ref --verify --quiet refs/heads/retained-private || fail 'sibling cleanup deleted retained private lineage'
    [ "$(cat "$HOME_DIR/data/$id/preserved-artifacts/files/generated/result")" = 'owned evidence' ] || fail 'sibling retirement lost generated artifacts'
    pass 'exact sibling PR landing retires a contained local producer without merging private divergence'
  elif [ "$scenario" = herdr-c2 ]; then
    [ "$(git -C "$PROJ" rev-parse "refs/heads/$MAIN")" = "$original" ] || fail 'legacy local-only retirement changed accepted local history'
    pass 'legacy native local-only reservation accepts documented local default ancestry'
  fi
  git -C "$PROJ" update-ref "refs/heads/$MAIN" "$alternate"
  BASE=$alternate
  allocate "$id" || fail "$scenario replay stranded future allocation"
  [ "$(git -C "$FM_GIT_WORKTREE_PATH" rev-parse HEAD)" = "$BASE" ] || fail 'completed task reused its retired base'
  remove_copy "$id" || fail 'fresh post-retirement allocation did not clean up'
  pass "native $backend teardown retries a missing endpoint but preserves unreadable and live owners"
done

make_case preserve
printf 'manual\n' > "$HOME_DIR/config/backlog-backend"
id=preserve-leftovers
allocate "$id" || fail 'preservation fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
KEEP="$HOME_DIR/data/$id/preserved-artifacts"
fakebin=$(fm_fakebin "$CASE/fake")
missing_herdr_endpoint "$fakebin"
cat > "$fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$fakebin/no-mistakes"
write_native_meta "$HOME_DIR/state/$id.meta" "$id" ship
browser_dir="$fakebin/browser"
mkdir "$browser_dir"
printf '%s\n' '{"autoConnect":true,"sessionName":"shared"}' > "$browser_dir/host.json"
cat > "$fakebin/agent-browser" <<'SH'
#!/usr/bin/env bash
browser_dir="${0%/*}/browser"
[ "$1" = --config ] && jq -e '. == {}' "$2" >/dev/null || exit 1
shift 2
if env | grep -Eq '^AGENT_BROWSER_(CDP|CONFIG|AUTO_CONNECT|PROFILE|RESTORE|SESSION_NAME|STATE)='; then exit 1; fi
json=true
if [ "${1:-}" = --json ]; then json=$2; shift 2; fi
if [ "$*" = 'session id --scope worktree --prefix task' ]; then
  echo "session id" >> "$browser_dir/log"
  session="task-$(git rev-parse --show-toplevel | cksum | cut -d' ' -f1)"
  if [ "$json" != false ]; then
    printf '{"success":true,"data":{"session":"%s"}}\n' "$session"
  else
    echo "$session"
  fi
  exit 0
fi
session=default
[ "${1:-}" != --session ] || { session=$2; shift 2; }
[ "$*" = close ] || { echo "unexpected agent-browser call: $*" >> "$browser_dir/log"; exit 2; }
[ "${AGENT_BROWSER_SOCKET_DIR:-}" = "$HOME/.agent-browser" ] && [ "${AGENT_BROWSER_NAMESPACE:-}" = firstmate ] \
  || { echo 'No session running'; exit 0; }
echo "close $session" >> "$browser_dir/log"
[ ! -e "$browser_dir/fail" ] || exit 1
[ -e "$browser_dir/$session" ] || { echo 'No session running'; exit 0; }
pid=$(cat "$browser_dir/$session")
kill "$pid" || exit 1
rm "$browser_dir/$session"
SH
chmod +x "$fakebin/agent-browser"
browser_session_id() {
  (cd "$1" && env -i PATH="$PATH" "$fakebin/agent-browser" --config "$ROOT/bin/fm-browser.json" \
    --json false session id --scope worktree --prefix task)
}
assert_browser_close_attempt() {
  assert_equals "session id
close $1" "$(cat "$browser_dir/log")" "$id teardown must look up and close only its own session once"
}
run_preserve_teardown() {
  : > "$browser_dir/log"
  env PATH="$fakebin:$PATH" HOME="$HOME_DIR" FM_HOME="$HOME_DIR" FM_ROOT_OVERRIDE="$ROOT" \
    XDG_RUNTIME_DIR="$CASE/runtime" AGENT_BROWSER_SOCKET_DIR="$CASE/other" AGENT_BROWSER_NAMESPACE=other AGENT_BROWSER_JSON=1 \
    AGENT_BROWSER_CONFIG="$browser_dir/host.json" AGENT_BROWSER_CDP=9222 AGENT_BROWSER_AUTO_CONNECT=1 \
    AGENT_BROWSER_PROFILE=shared AGENT_BROWSER_RESTORE=login AGENT_BROWSER_SESSION_NAME=shared AGENT_BROWSER_STATE=shared.json \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_CONFIG_OVERRIDE="$HOME_DIR/config" FM_TEARDOWN_GUARD_DONE=1 \
    bash "$ROOT/bin/fm-teardown.sh" "$id" "$@"
}
printf '__pycache__/\n' >> "$PROJ/.git/info/exclude"
mkdir -p "$WT/__pycache__" "$WT/.cache"
printf 'bytecode\n' > "$WT/__pycache__/mod.pyc"
fm_git_init_commit "$WT/.cache/clone"
clone_head=$(git -C "$WT/.cache/clone" rev-parse HEAD)
leftovers_intact() {
  [ "$(cat "$WT/__pycache__/mod.pyc")" = bytecode ] && [ -d "$WT/.cache/clone/.git" ] \
    && [ -f "$HOME_DIR/state/$id.meta" ]
}
if out=$(run_preserve_teardown 2>&1); then fail 'leftover generated artifacts were discarded'; fi
assert_contains "$out" '--preserve-untracked' 'clean refusal did not name the guarded next action'
leftovers_intact || fail 'plain refusal changed leftovers or task records'
printf 'branch=%s\n' "$MAIN" >> "$HOME_DIR/state/$id.meta"
for proof in retain sibling; do
  retry_args=(--retain-branch)
  [ "$proof" != sibling ] || retry_args=(--landed-pr https://github.com/fixture/project/pull/1 --landed-head "$BASE")
  if out=$(run_preserve_teardown "${retry_args[@]}" 2>&1); then
    fail "$proof retry fixture discarded leftovers"
  fi
  retry_cmd=$(printf '%s\n' "$out" | sed -n '/^  FM_HOME=/p')
  assert_contains "$retry_cmd" "${retry_args[*]} --preserve-untracked" "$proof retry lost original options"
  leftovers_intact || fail "$proof retry advice changed leftovers or task records"
done
if out=$(run_preserve_teardown --retain-branch --preserve-untracked __pycache__ 2>&1); then fail 'an unnamed leftover was left behind'; fi
assert_contains "$out" 'not named' 'partial naming refused for the wrong reason'
retry_cmd=$(printf '%s\n' "$out" | sed -n '/^  FM_HOME=/p')
assert_contains "$retry_cmd" '--retain-branch --preserve-untracked' 'partial naming retry lost original options'
leftovers_intact && [ ! -e "$KEEP/files" ] || fail 'partial naming moved something before refusing'
printf 'unique edit\n' >> "$WT/README.md"
if out=$(run_preserve_teardown --preserve-untracked .cache --preserve-untracked __pycache__ 2>&1); then
  fail 'tracked unique work was retired beside generated artifacts'
fi
assert_contains "$out" 'tracked changes are unique work' 'tracked edit refused for the wrong reason'
leftovers_intact && grep -q 'unique edit' "$WT/README.md" && [ ! -e "$KEEP/files" ] \
  || fail 'unique-work refusal moved or lost content'
git -C "$WT" checkout -q -- README.md
for name in ../outside README.md /abs .cache/../__pycache__; do
  if out=$(run_preserve_teardown --preserve-untracked "$name" 2>&1); then fail "unsafe name $name was accepted"; fi
  leftovers_intact && [ ! -e "$KEEP/files" ] || fail "unsafe name $name moved content"
done
if out=$(run_preserve_teardown --force --preserve-untracked .cache 2>&1); then fail 'preservation combined with force'; fi
real_mv=$(command -v mv)
cat > "$fakebin/mv" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ "$arg" = "${FM_TEST_FAIL_MV_TARGET:-}" ]; then printf 'fixture interruption\n' >&2; exit 1; fi
done
exec "${FM_TEST_REAL_MV:?}" "$@"
SH
chmod +x "$fakebin/mv"
if out=$(FM_TEST_REAL_MV="$real_mv" FM_TEST_FAIL_MV_TARGET="$KEEP/receipt" \
  run_preserve_teardown --preserve-untracked .cache --preserve-untracked __pycache__ 2>&1); then
  fail 'interrupted preservation reported completion'
fi
"$real_mv" "$fakebin/mv" "$CASE/mv-shim"
[ -d "$WT" ] && [ -f "$HOME_DIR/state/$id.meta" ] && [ -f "$HOME_DIR/state/$id.git-worktree" ] \
  || fail 'interrupted preservation retired the task before the copy was removed'
[ ! -e "$WT/.cache" ] && [ -d "$KEEP/files/.cache/clone/.git" ] && [ ! -e "$KEEP/receipt" ] \
  || fail 'interruption fixture did not stop between move and receipt'
[ "$(cat "$WT/__pycache__/mod.pyc")" = bytecode ] || fail 'interruption moved past the failed path'
mkdir -p "$KEEP/files/__pycache__"
printf 'stale\n' > "$KEEP/files/__pycache__/mod.pyc"
if out=$(run_preserve_teardown --preserve-untracked .cache --preserve-untracked __pycache__ 2>&1); then
  fail 'preservation overwrote an existing destination'
fi
assert_contains "$out" 'nothing overwritten' 'existing destination refused for the wrong reason'
[ "$(cat "$WT/__pycache__/mod.pyc")" = bytecode ] && [ "$(cat "$KEEP/files/__pycache__/mod.pyc")" = stale ] \
  || fail 'no-overwrite refusal changed either copy'
rm -r "$KEEP/files/__pycache__"
copy_session=$(browser_session_id "$WT")
out=$(run_preserve_teardown --preserve-untracked .cache --preserve-untracked __pycache__ 2>&1)
expect_code 0 "$?" "restarted preservation did not complete teardown: $out"
assert_browser_close_attempt "$copy_session"
[ ! -e "$WT" ] && [ ! -e "$HOME_DIR/state/$id.meta" ] && [ ! -e "$HOME_DIR/state/$id.git-worktree" ] \
  || fail 'restarted preservation left the copy or task records'
[ "$(git -C "$KEEP/files/.cache/clone" rev-parse HEAD)" = "$clone_head" ] \
  || fail 'preserved clone lost its unique commit'
assert_absent "$KEEP/files/__pycache__" 'generated bytecode was preserved after successful retry'
[ "$(cut -f3 "$KEEP/receipt")" = '.cache' ] \
  || fail "receipt does not record each preserved path once: $(cat "$KEEP/receipt")"
pass 'native teardown preserves named leftovers through interruption before discarding generated output'

for scenario in reported generated explicit no-report no-inventory unfinished commits untracked unmerged patch-write-failure; do
  make_case "scout-$scenario"
  printf 'manual\n' > "$HOME_DIR/config/backlog-backend"
  id=scout-scratch
  allocate "$id" || fail 'scout allocation failed'
  WT=$FM_GIT_WORKTREE_PATH
  task_data="$HOME_DIR/data/$id"
  meta="$HOME_DIR/state/$id.meta"
  write_native_meta "$meta" "$id" scout
  if [ "$scenario" != unfinished ]; then
    printf 'done: scout report delivered\n' > "$HOME_DIR/state/$id.status"
  fi
  mkdir -p "$task_data"
  [ "$scenario" = no-report ] || printf 'Scout report.\n' > "$task_data/report.md"
  [ "$scenario" = no-inventory ] || printf 'decisions_reviewed=1\n' >> "$meta"
  if [ "$scenario" = commits ]; then
    git -C "$WT" -c user.name=Tests -c user.email=tests@example.invalid commit --allow-empty -qm scratch
    git -C "$PROJ" merge -q --ff-only "$(git -C "$WT" rev-parse HEAD)"
  fi
  printf 'staged scratch\n' >> "$WT/README.md"
  git -C "$WT" add README.md
  printf 'unstaged scratch\n' >> "$WT/README.md"
  if [ "$scenario" = generated ] || [ "$scenario" = explicit ] || [ "$scenario" = untracked ]; then
    printf 'build/\n' >> "$PROJ/.git/info/exclude"
    mkdir -p "$WT/build" "$WT/__pycache__"
    printf 'build artifact\n' > "$WT/build/output"
    printf 'bytecode\n' > "$WT/__pycache__/mod.pyc"
  fi
  if [ "$scenario" = explicit ] || [ "$scenario" = untracked ]; then
    printf 'scratch test\n' > "$WT/scratch-test.py"
  fi
  if [ "$scenario" = unmerged ]; then
    base_blob=$(git -C "$WT" rev-parse HEAD:README.md)
    stage_blob=$(git -C "$WT" rev-parse :README.md)
    printf '0 %s\tREADME.md\n100644 %s 1\tREADME.md\n100644 %s 2\tREADME.md\n' \
      "${base_blob//?/0}" "$base_blob" "$stage_blob" | git -C "$WT" update-index --index-info
  fi
  if [ "$scenario" = patch-write-failure ]; then
    printf 'existing evidence\n' > "$task_data/scratch"
  fi
  copy_session=$(browser_session_id "$WT")
  scout_args=()
  if [ "$scenario" = explicit ]; then
    scout_args=(--preserve-untracked scratch-test.py)
  fi
  rc=0
  out=$(run_preserve_teardown ${scout_args[@]+"${scout_args[@]}"} 2>&1) || rc=$?
  if [ "$scenario" = reported ] || [ "$scenario" = generated ] || [ "$scenario" = explicit ]; then
    expect_code 0 "$rc" "finished scout cleanup failed: $out"
    assert_browser_close_attempt "$copy_session"
    assert_absent "$WT" 'finished scout copy was retained'
    assert_absent "$meta" 'finished scout record was retained'
    assert_present "$task_data/report.md" 'cleanup removed the report'
    git -C "$PROJ" apply --index "$task_data"/scratch/teardown.*/staged.patch \
      || fail 'saved staged scratch patch could not be reapplied'
    git -C "$PROJ" apply "$task_data"/scratch/teardown.*/unstaged.patch \
      || fail 'saved unstaged scratch patch could not be reapplied'
    assert_contains "$(git -C "$PROJ" show :README.md)" 'staged scratch' 'staged scratch was lost'
    assert_contains "$(cat "$PROJ/README.md")" 'unstaged scratch' 'unstaged scratch was lost'
    if [ "$scenario" != reported ]; then
      assert_absent "$task_data/preserved-artifacts/files/build" 'scout teardown preserved build output'
      assert_absent "$task_data/preserved-artifacts/files/__pycache__" 'scout teardown preserved bytecode'
    fi
    if [ "$scenario" = explicit ]; then
      assert_contains "$(cat "$task_data/preserved-artifacts/files/scratch-test.py")" 'scratch test' 'named scratch file was lost'
    fi
  else
    expect_code 1 "$rc" "$scenario scout cleanup should refuse: $out"
    case "$scenario" in
      no-report) diagnostic='has no report' ;;
      no-inventory) diagnostic='has not passed the captain-call completion gate' ;;
      unfinished) diagnostic='has not reported completion' ;;
      commits) diagnostic='recorded base' ;;
      untracked) diagnostic='unclassified leftovers' ;;
      unmerged) diagnostic='unmerged paths' ;;
      patch-write-failure) diagnostic='could not preserve tracked scout scratch' ;;
    esac
    assert_contains "$out" "$diagnostic" "$scenario refused for the wrong reason"
    assert_present "$meta" "$scenario retired the scout record"
    assert_present "$HOME_DIR/state/$id.git-worktree" "$scenario retired the reservation"
    case "$scenario" in
      unmerged) assert_contains "$(git -C "$WT" show :2:README.md)" 'staged scratch' 'cleanup changed the unmerged index' ;;
      *) assert_contains "$(git -C "$WT" show :README.md)" 'staged scratch' "$scenario changed the index" ;;
    esac
    assert_contains "$(cat "$WT/README.md")" 'unstaged scratch' "$scenario changed scratch bytes"
    if [ "$scenario" = untracked ]; then
      assert_contains "$out" '--preserve-untracked scratch-test.py' 'refusal omitted the naming command'
      assert_contains "$(cat "$WT/scratch-test.py")" 'scratch test' 'unnamed scratch file was lost'
      assert_absent "$task_data/scratch" 'leftover refusal saved patches before its proof passed'
    fi
  fi
done
pass 'native scout cleanup preserves tracked scratch after completion and refuses missing proof or failed preservation'

for scenario in committed historical unfinished no-report ship; do
  make_case "archive-$scenario"
  printf 'manual\n' > "$HOME_DIR/config/backlog-backend"
  id=scout-archive
  kind=scout
  [ "$scenario" != ship ] || kind=ship
  if [ "$scenario" = historical ]; then
    older=$BASE
    git -C "$PROJ" -c user.name=Tests -c user.email=tests@example.invalid commit --allow-empty -qm newer
    BASE=$(git -C "$PROJ" rev-parse HEAD)
  fi
  allocate "$id" || fail 'scout archive allocation failed'
  WT=$FM_GIT_WORKTREE_PATH
  task_data="$HOME_DIR/data/$id"
  meta="$HOME_DIR/state/$id.meta"
  mkdir -p "$task_data"
  write_native_meta "$meta" "$id" "$kind"
  printf 'decisions_reviewed=1\n' >> "$meta"
  [ "$scenario" = unfinished ] || printf 'done: scout report delivered\n' > "$HOME_DIR/state/$id.status"
  [ "$scenario" = no-report ] || printf 'Scout report.\n' > "$task_data/report.md"
  if [ "$scenario" = historical ]; then
    git -C "$WT" checkout -q --detach "$older"
  else
    git -C "$WT" checkout -qb scout-diagnostic
    printf 'diagnostic commit\n' > "$WT/diagnostic.txt"
    git -C "$WT" add diagnostic.txt
    git -C "$WT" -c user.name=Tests -c user.email=tests@example.invalid commit -qm diagnostic
  fi
  moved=$(git -C "$WT" rev-parse HEAD)
  printf 'untracked scratch\n' > "$WT/observations.txt"
  case "$scenario" in
    unfinished|no-report|ship)
      if out=$(run_preserve_teardown --archive-scout-head --preserve-untracked observations.txt 2>&1); then
        fail "ineligible $scenario copy was retired"
      fi
      case "$scenario" in
        unfinished) diagnostic='has not reported completion' ;;
        no-report) diagnostic='has no report' ;;
        ship) diagnostic='only to finished local native scouts' ;;
      esac
      assert_contains "$out" "$diagnostic" "$scenario archive refused for the wrong reason"
      [ "$(git -C "$WT" rev-parse HEAD)" = "$moved" ] || fail "$scenario lost its HEAD"
      assert_present "$WT/observations.txt" "$scenario lost its untracked scratch"
      assert_present "$meta" "$scenario lost its task record"
      continue ;;
    committed)
      if out=$(run_preserve_teardown --preserve-untracked observations.txt 2>&1); then fail 'scout HEAD archived without opt-in'; fi
      assert_contains "$out" 'unlanded HEAD' 'ordinary teardown did not preserve the unlanded scout HEAD'
      assert_contains "$out" '--archive-scout-head' 'refusal did not offer the guarded next action' ;;
  esac
  if out=$(run_preserve_teardown --archive-scout-head 2>&1); then fail 'archive discarded an unnamed leftover'; fi
  assert_contains "$out" '--archive-scout-head --preserve-untracked observations.txt' 'retry command lost the explicit archive flag'
  [ "$(git -C "$WT" rev-parse HEAD)" = "$moved" ] || fail 'leftover refusal moved HEAD'
  copy_session=$(browser_session_id "$WT")
  out=$(run_preserve_teardown --archive-scout-head --preserve-untracked observations.txt 2>&1) \
    || fail "could not archive $scenario scout: $out"
  assert_browser_close_attempt "$copy_session"
  assert_absent "$WT" 'archived scout copy was retained'
  assert_absent "$meta" 'archived scout task record was retained'
  assert_present "$task_data/report.md" 'archive removed the report'
  assert_contains "$(cat "$task_data/preserved-artifacts/files/observations.txt")" 'untracked scratch' 'archive lost leftover content'
  git init -q "$CASE/recovery"
  git -C "$CASE/recovery" fetch -q "$task_data"/scout-head.*/head.bundle HEAD || fail 'bundle could not be restored independently'
  [ "$(git -C "$CASE/recovery" rev-parse FETCH_HEAD)" = "$moved" ] || fail 'bundle did not recover the exact moved HEAD'
  if [ "$scenario" = committed ]; then
    [ "$(git -C "$PROJ" rev-parse refs/heads/scout-diagnostic)" = "$moved" ] || fail 'cleanup moved the scout branch'
  fi
done
pass 'explicit native scout archive preserves exact committed or historical HEAD and leftovers and refuses ineligible tasks'

make_case weave
printf 'manual\n' > "$HOME_DIR/config/backlog-backend"
mkdir -p "$PROJ/web" "$PROJ/scripts" "$PROJ/docs"
printf '{}\n' > "$PROJ/web/package.json"
printf 'print(1)\n' > "$PROJ/scripts/run.py"
printf 'notes\n' > "$PROJ/docs/notes.md"
git -C "$PROJ" add web scripts docs
git -C "$PROJ" -c user.name=Tests -c user.email=tests@example.invalid commit -qm 'project layout'
BASE=$(git -C "$PROJ" rev-parse HEAD)
id=weave-leftovers
allocate "$id" || fail 'weave fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
KEEP="$HOME_DIR/data/$id/preserved-artifacts"
write_native_meta "$HOME_DIR/state/$id.meta" "$id" ship
printf '.cache/\n' >> "$PROJ/.git/info/exclude"
mkdir -p "$WT/.cache/jdk" "$WT/.cache/CoffeeMud" "$WT/build" "$WT/web/out" "$WT/web/node_modules/pkg/lib" \
  "$WT/web/.next/cache" "$WT/scripts/__pycache__"
for f in .cache/jdk/a .cache/jdk/b .cache/CoffeeMud/c build/out.bin web/out/index.html \
  web/node_modules/pkg/index.js web/node_modules/pkg/lib/x.js web/next-env.d.ts web/.next/cache/y \
  scripts/__pycache__/run.pyc; do
  printf 'generated %s\n' "$f" > "$WT/$f"
done
weave_intact() {
  [ "$(cat "$WT/web/node_modules/pkg/lib/x.js")" = 'generated web/node_modules/pkg/lib/x.js' ] \
    && [ -f "$WT/.cache/jdk/a" ] && [ -f "$HOME_DIR/state/$id.meta" ] && [ ! -e "$KEEP/files" ]
}
expected_cmd="--preserve-untracked .cache --preserve-untracked build --preserve-untracked scripts/__pycache__ --preserve-untracked web/.next --preserve-untracked web/next-env.d.ts --preserve-untracked web/node_modules --preserve-untracked web/out"
if out=$(run_preserve_teardown 2>&1); then fail 'weave leftovers were discarded'; fi
assert_contains "$out" '.cache (3 files)' 'refusal did not collapse the cache root with its count'
assert_contains "$out" 'web/node_modules (2 files)' 'refusal did not collapse a nested leftover root'
assert_contains "$out" 'web/next-env.d.ts (1 file)' 'refusal did not name a single-file root'
assert_contains "$out" "$expected_cmd" 'refusal did not print the exact preservation command for every root'
assert_contains "$out" "FM_HOME=$HOME_DIR" 'printed command does not name this home'
case "$out" in *pkg/lib/x.js*) fail "refusal dumped individual leftover files: $out" ;; esac
list="$HOME_DIR/data/$id/teardown-leftovers.txt"
if [ "$(wc -l < "$list" | tr -d ' ')" != 10 ] || ! grep -Fxq web/node_modules/pkg/lib/x.js "$list"; then
  fail "full leftover list is missing or incomplete: $(cat "$list" 2>/dev/null)"
fi
weave_intact || fail 'summarized refusal changed leftovers or task records'
if out=$(run_preserve_teardown --preserve-untracked .cache/jdk --preserve-untracked .cache/CoffeeMud 2>&1); then
  fail 'partially named weave leftovers were accepted'
fi
assert_contains "$out" '7 leftover(s) above are not named' 'partial naming refused for the wrong reason'
assert_contains "$out" 'web/out (1 file)' 'uncovered leftovers were not summarized by root'
assert_contains "$out" "$expected_cmd" 'partial refusal did not print the corrected command'
case "$out" in *pkg/lib/x.js*) fail "partial refusal dumped individual leftover files: $out" ;; esac
weave_intact || fail 'partial naming moved something before refusing'
if out=$(run_preserve_teardown --preserve-untracked docs --preserve-untracked web --preserve-untracked .cache \
  --preserve-untracked build --preserve-untracked scripts 2>&1); then
  fail 'a tracked directory with no leftovers was accepted'
fi
assert_contains "$out" "'docs' names tracked content and holds no leftovers" 'empty tracked directory refused for the wrong reason'
weave_intact || fail 'empty tracked directory refusal moved content'
pass 'native teardown summarizes leftovers by root, keeps the full list, and prints the exact preservation command'

all_weave_names=(--preserve-untracked web --preserve-untracked .cache --preserve-untracked build --preserve-untracked scripts)
copy_session=$(browser_session_id "$WT")
sibling_session=$(browser_session_id "$PROJ")
[ "$copy_session" != "$sibling_session" ] || fail 'the session fixture does not separate copies'
start_weave_process() {
  (cd "$1" && exec sleep 300) &
  weave_pid=$!
  fm_test_track_process "$weave_pid"
  if [ -n "${2:-}" ]; then printf '%s\n' "$weave_pid" > "$browser_dir/$2"; fi
}
wait_for_browser_close() {
  if kill -0 "$1" 2>/dev/null; then fail 'teardown left the browser session of the copy running'; fi
  wait "$1"
  expect_code 143 "$?" 'the browser session did not exit on SIGTERM'
}
start_weave_process "$PROJ" "$sibling_session"
start_weave_process "$CASE" default
start_weave_process "$WT" "$copy_session"
copy_pid=$weave_pid
start_weave_process "$WT"
helper_pid=$weave_pid
if out=$(run_preserve_teardown "${all_weave_names[@]}" 2>&1); then fail "a non-browser copy process was ignored: $out"; fi
assert_contains "$out" 'native copy still has processes; nothing preserved' 'mixed processes refused for the wrong reason'
assert_browser_close_attempt "$copy_session"
wait_for_browser_close "$copy_pid"
kill -0 "$helper_pid" 2>/dev/null || fail 'teardown stopped the unrelated copy process'
weave_intact || fail 'mixed process refusal moved content'
kill "$helper_pid"
wait "$helper_pid" || true
start_weave_process "$WT" "$copy_session"
copy_pid=$weave_pid
touch "$browser_dir/fail"
if out=$(run_preserve_teardown "${all_weave_names[@]}" 2>&1); then fail "a browser that would not close was ignored: $out"; fi
assert_contains "$out" "could not close agent-browser session of $WT" 'a failed close was not reported'
assert_contains "$out" 'native copy still has processes; nothing preserved' 'a live browser did not refuse removal'
assert_browser_close_attempt "$copy_session"
weave_intact || fail 'failed browser close moved content'
rm "$browser_dir/fail"
out=$(run_preserve_teardown "${all_weave_names[@]}" 2>&1)
rc=$?
expect_code 0 "$rc" "closing the browser session and directory preservation did not complete teardown: $out"
wait_for_browser_close "$copy_pid"
assert_browser_close_attempt "$copy_session"
for session in "$sibling_session" default; do
  pid=$(cat "$browser_dir/$session") || fail "teardown stopped browser session $session"
  kill "$pid" || fail "teardown stopped browser session $session"
  wait "$pid" || true
done
assert_contains "$out" "'web' holds tracked content; naming its leftover roots instead" 'directory expansion was not reported'
[ ! -e "$WT" ] && [ ! -e "$HOME_DIR/state/$id.meta" ] || fail 'browser session teardown left the copy or task record'
for f in web/next-env.d.ts web/out/index.html build/out.bin; do
  [ "$(cat "$KEEP/files/$f")" = "generated $f" ] || fail "preserved artifact $f lost content"
done
[ ! -e "$KEEP/files/web/package.json" ] && [ ! -e "$KEEP/files/scripts/run.py" ] || fail 'tracked files were moved with leftovers'
[ "$(cut -f3 "$KEEP/receipt" | LC_ALL=C sort | tr '\n' ' ')" = 'build web/next-env.d.ts web/out ' ] \
  || fail "receipt did not record only the preserved roots: $(cat "$KEEP/receipt")"
for dir in .cache scripts/__pycache__ web/.next web/node_modules; do
  assert_absent "$KEEP/files/$dir" "explicit naming preserved generated directory $dir"
done
pass 'native teardown expands a named tracked directory to its leftover roots and closes only the browser session of its copy'

browserless_path=$(fm_test_base_path_sans "$PATH" agent-browser)
for scenario in idle absent; do
  id="browser-$scenario"
  allocate "$id" || fail "$scenario browser fixture allocation failed"
  WT=$FM_GIT_WORKTREE_PATH
  write_native_meta "$HOME_DIR/state/$id.meta" "$id" ship
  if [ "$scenario" = absent ]; then
    mv "$fakebin/agent-browser" "$browser_dir/agent-browser"
    out=$(PATH="$browserless_path" run_preserve_teardown 2>&1)
  else
    copy_session=$(browser_session_id "$WT")
    out=$(run_preserve_teardown 2>&1)
  fi
  rc=$?
  expect_code 0 "$rc" "$scenario browser blocked teardown: $out"
  if [ "$scenario" = idle ]; then assert_browser_close_attempt "$copy_session"; fi
  assert_absent "$WT" "$scenario browser teardown left the copy"
  assert_not_contains "$out" 'agent-browser' "$scenario browser teardown reported a browser problem"
done
mv "$browser_dir/agent-browser" "$fakebin/agent-browser"

id=browser-copy-gone
allocate "$id" || fail 'gone copy fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
write_native_meta "$HOME_DIR/state/$id.meta" "$id" ship
git -C "$PROJ" worktree remove "$WT" || fail 'could not remove the gone copy fixture'
out=$(run_preserve_teardown 2>&1)
rc=$?
expect_code 0 "$rc" "an already removed copy blocked teardown: $out"
[ ! -s "$browser_dir/log" ] || fail "teardown closed a browser session for a copy that is gone: $(cat "$browser_dir/log")"
pass 'native teardown completes without a running browser session, without agent-browser and without the copy'

id=ignored-weave-output
allocate "$id" || fail 'ignored output fixture allocation failed'
WT=$FM_GIT_WORKTREE_PATH
KEEP="$HOME_DIR/data/$id/preserved-artifacts"
write_native_meta "$HOME_DIR/state/$id.meta" "$id" ship
printf '/build/\n/web/out/\n/web/next-env.d.ts\n' >> "$PROJ/.git/info/exclude"
cp -R -- "$HOME_DIR/data/weave-leftovers/preserved-artifacts/files/." "$WT/"
printf '/model-weights/\n/game-runtime/\n' >> "$PROJ/.git/info/exclude"
mkdir -p "$WT/model-weights" "$WT/web/node_modules"
printf 'package\n' > "$WT/web/node_modules/package.json"
fm_git_init_commit "$CASE/runtime-source"
git clone -q "$CASE/runtime-source" "$WT/game-runtime"
# Oversize generated output must not count toward the preservation budget.
perl -e 'open my $f, ">", $ARGV[0] or die $!; truncate($f, 80 * 1024 * 1024) or die $!' "$WT/model-weights/model.safetensors"
printf 'runtime note\n' > "$WT/game-runtime/unique.txt"
if out=$(run_preserve_teardown 2>&1); then fail 'cleanup discarded an untracked file in a runtime clone'; fi
assert_present "$WT/game-runtime/unique.txt" 'cleanup lost untracked work in a runtime clone'
rm -- "$WT/game-runtime/unique.txt"
printf 'unlanded source\n' > "$WT/source.txt"
git -C "$WT" add source.txt
git -C "$WT" -c user.name=Tests -c user.email=tests@example.invalid commit -qm unlanded
if out=$(run_preserve_teardown 2>&1); then fail 'generated-only cleanup accepted an unlanded commit'; fi
assert_present "$WT/model-weights/model.safetensors" 'unlanded refusal discarded weights'
assert_absent "$KEEP" 'unlanded refusal created preservation data'
git -C "$PROJ" merge -q --ff-only "$(git -C "$WT" rev-parse HEAD)"

printf 'small evidence\n' > "$WT/notes.txt"
for entry in largest.bin:40 second.bin:30; do
  perl -e 'open my $f, ">", $ARGV[0] or die $!; truncate($f, $ARGV[1] * 1024 * 1024) or die $!' \
    "$WT/${entry%:*}" "${entry#*:}"
done
if out=$(run_preserve_teardown --preserve-untracked notes.txt --preserve-untracked second.bin --preserve-untracked largest.bin 2>&1); then
  fail 'cleanup accepted an oversized aggregate preservation request'
fi
assert_contains "$out" 'preservation exceeds 64 MiB' 'budget refusal lacked the limit'
assert_contains "$out" $'  41943040 bytes  largest.bin\n  31457280 bytes  second.bin' 'budget refusal did not rank the largest paths'
assert_absent "$KEEP" 'budget refusal created preservation data'
for path in notes.txt largest.bin second.bin model-weights/model.safetensors game-runtime/README.md; do
  assert_present "$WT/$path" "budget refusal lost $path"
done
rm -- "$WT/largest.bin" "$WT/second.bin"
out=$(run_preserve_teardown --preserve-untracked notes.txt --preserve-untracked model-weights/model.safetensors 2>&1) \
  || fail "generated output and small evidence blocked cleanup: $out"
assert_absent "$WT" 'cleanup did not retire the copy'
[ "$(cat "$KEEP/files/notes.txt")" = 'small evidence' ] || fail 'small evidence was lost'
[ "$(cut -f3 "$KEEP/receipt")" = notes.txt ] || fail 'cleanup preserved generated output'
pass 'native teardown bounds preservation and discards generated weights, runtime copies and caches only after the safety checks'

