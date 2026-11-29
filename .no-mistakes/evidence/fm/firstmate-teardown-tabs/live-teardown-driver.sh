#!/usr/bin/env bash
set -euo pipefail
ROOT=$PWD
EVIDENCE=/home/runkai/.no-mistakes/evidence/01M8MHTXZB5YT5VB8EM8KX13Z0
RUN="$ROOT/.test-live-teardown"
export FM_HERDR_LAB_STATE_DIR="$RUN/herdr-state"
mkdir -p "$RUN"
export HERDR_LAB_SESSION=$(bash "$ROOT/bin/fm-herdr-lab.sh" name teardown-gate)
printf "%s\n" "$HERDR_LAB_SESSION" > "$RUN/session"
export HERDR_LAB_HELPER="$ROOT/bin/fm-herdr-lab.sh"
export HERDR_ORIGINAL_PATH=$PATH
unset FM_ROOT_OVERRIDE FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE FM_GATE_REFUSE_BYPASS FM_TASK_ID TASKS_AXI_FILE TASKS_AXI_BACKEND HERDR_ENV HERDR_PANE_ID HERDR_TAB_ID HERDR_WORKSPACE_ID HERDR_SOCKET_PATH HERDR_SESSION
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Lab GIT_AUTHOR_EMAIL=lab@example.invalid GIT_COMMITTER_NAME=Lab GIT_COMMITTER_EMAIL=lab@example.invalid
lab() { env PATH="$HERDR_ORIGINAL_PATH" bash "$HERDR_LAB_HELPER" run "$HERDR_LAB_SESSION" "$@"; }
cleanup() {
  result=$?
  trap - EXIT
  env PATH="$HERDR_ORIGINAL_PATH" bash "$HERDR_LAB_HELPER" teardown "$HERDR_LAB_SESSION" || result=1
  if [ "$result" = 0 ]; then echo 'CLEANUP: lab session deleted; default-session tripwire unchanged'; fi
  rm -rf "$RUN"
  exit "$result"
}
trap cleanup EXIT
bash "$HERDR_LAB_HELPER" provision "$HERDR_LAB_SESSION"
bash "$HERDR_LAB_HELPER" viewer start "$HERDR_LAB_SESSION"
mkdir -p "$RUN/shim"
cat > "$RUN/shim/herdr" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --session) [ "${2:-}" = "$HERDR_LAB_SESSION" ] || exit 9; shift 2 ;;
    --session=*) [ "${1#*=}" = "$HERDR_LAB_SESSION" ] || exit 9; shift ;;
    *) args+=("$1"); shift ;;
  esac
done
exec env PATH="$HERDR_ORIGINAL_PATH" bash "$HERDR_LAB_HELPER" run "$HERDR_LAB_SESSION" "${args[@]}"
SH
chmod +x "$RUN/shim/herdr"
export PATH="$RUN/shim:$PATH"
export FM_HOME="$RUN/home"
bash bin/fm-lab-home.sh create "$FM_HOME"
printf 'manual\n' > "$FM_HOME/config/backlog-backend"
printf 'git\n' > "$FM_HOME/config/worktree-allocator"
printf '%s\n' "$RUN/copies" > "$FM_HOME/config/git-worktree-root"
PROJ="$RUN/project"
mkdir "$PROJ"
git -C "$PROJ" init -q -b main
mkdir "$PROJ/scripts" "$PROJ/web"
printf 'initial\n' > "$PROJ/README.md"
printf 'print(1)\n' > "$PROJ/scripts/run.py"
printf '{}\n' > "$PROJ/web/package.json"
printf '/.cache/\n/build/\n/web/out/\n/web/next-env.d.ts\n' > "$PROJ/.gitignore"
git -C "$PROJ" add .
git -C "$PROJ" commit -qm initial
OLDER=$(git -C "$PROJ" rev-parse HEAD)
git -C "$PROJ" commit --allow-empty -qm newer
BASE=$(git -C "$PROJ" rev-parse HEAD)
. "$ROOT/bin/fm-git-worktree-lib.sh"
lab status --json > "$EVIDENCE/herdr-version.json"
anchor=$(lab workspace create --cwd "$RUN" --label teardown-lab-anchor --no-focus)
WS=$(jq -er '.result.workspace.workspace_id' <<< "$anchor")
ANCHOR=$(jq -er '.result.root_pane.pane_id' <<< "$anchor")
printf '%s\n' "$anchor"
new_task() {
  id=$1; kind=${2:-ship}
  BASE=$(git -C "$PROJ" rev-parse refs/heads/main)
  fm_git_worktree_allocate "$FM_HOME/state" "$id" "$FM_HOME" "$PROJ" "$RUN/copies" "$BASE" refs/heads/main
  WT=$FM_GIT_WORKTREE_PATH
  mkdir -p "$FM_HOME/data/$id"
  create=$(lab tab create --workspace "$WS" --cwd "$WT" --label "fm-$id" --no-focus)
  pane=$(jq -er '.result.root_pane.pane_id // .result.pane.pane_id' <<< "$create")
  tab=$(jq -er '.result.tab.tab_id' <<< "$create")
  cat > "$FM_HOME/state/$id.meta" <<META
window=$HERDR_LAB_SESSION:$pane
endpoint_task_id=$id
backend=herdr
herdr_session=$HERDR_LAB_SESSION
herdr_workspace_id=$WS
herdr_tab_id=$tab
herdr_pane_id=$pane
worktree=$WT
project=$PROJ
kind=$kind
mode=local-only
spawn_gen=s1795986126.123.456
allocator=git
decisions_reviewed=1
META
  printf 'done: delivered\n' > "$FM_HOME/state/$id.status"
  if [ "$kind" = scout ]; then printf 'Completed isolated investigation.\n' > "$FM_HOME/data/$id/report.md"; fi
  for n in $(seq 1 40); do
    if lab pane process-info --pane "$pane" | jq -e '.result' >/dev/null; then break; fi
    sleep .1
  done
  echo "TASK $id: pane=$pane copy=$WT"
}
teardown() {
  echo "COMMAND: FM_HOME=<disposable-home> bash bin/fm-teardown.sh $id $*"
  local rc=0
  bash "$ROOT/bin/fm-teardown.sh" "$id" "$@" > "$RUN/last-output" 2>&1 || rc=$?
  cat "$RUN/last-output"
  echo "EXIT: $rc"
  return "$rc"
}
refuse() { if teardown "$@"; then echo 'ERROR: expected refusal'; exit 1; fi; }
gone() { if lab pane get "$pane" > "$RUN/presence" 2>&1; then echo 'ERROR: pane remains'; exit 1; fi; cat "$RUN/presence"; }
retained() { test -d "$WT"; test -f "$FM_HOME/state/$id.meta"; test -f "$FM_HOME/state/$id.git-worktree"; }
retired() { test ! -e "$WT"; test ! -e "$FM_HOME/state/$id.meta"; test ! -e "$FM_HOME/state/$id.git-worktree"; gone; lab pane get "$ANCHOR" >/dev/null; }

# Actual reported combined layout: old known names deliberately unignored.
new_task generated
mkdir -p "$WT/.cache" "$WT/build" "$WT/scripts/__pycache__" "$WT/web/node_modules" "$WT/web/out" "$WT/web/.next"
for f in .cache/cache build/Game.class scripts/__pycache__/mod.pyc web/node_modules/pkg web/out/index.html web/.next/cache web/next-env.d.ts; do printf 'generated:%s\n' "$f" > "$WT/$f"; done
lab tab list --workspace "$WS" > "$EVIDENCE/generated-tabs-before.json"
for f in scripts/__pycache__/mod.pyc web/node_modules/pkg web/.next/cache; do if git -C "$WT" check-ignore -q "$f"; then echo "ERROR: compatibility path unexpectedly ignored $f"; exit 1; fi; done
teardown
retired
for f in .cache/cache build/Game.class scripts/__pycache__/mod.pyc web/node_modules/pkg web/out/index.html web/.next/cache web/next-env.d.ts; do test "$(cat "$FM_HOME/data/$id/preserved-artifacts/files/$f")" = "generated:$f"; done
cat "$FM_HOME/data/$id/preserved-artifacts/receipt"
lab tab list --workspace "$WS" > "$EVIDENCE/generated-tabs-after.json"
echo 'SCENARIO PASS: combined generated layout automatically preserved exactly, copy/records/tab retired, anchor survives'

new_task dirty-refusal
printf 'unique tracked work\n' > "$WT/README.md"
sha=$(git -C "$WT" rev-parse HEAD)
refuse
retained; gone
test "$(cat "$WT/README.md")" = 'unique tracked work'
test "$(git -C "$WT" rev-parse HEAD)" = "$sha"
git -C "$WT" restore README.md
teardown
retired
echo 'SCENARIO PASS: dirty refusal closes only idle endpoint; work and records survive; retry retires missing endpoint'

new_task child-guard
printf 'working: unfinished worker\n' > "$FM_HOME/state/$id.status"
printf 'unique tracked work\n' > "$WT/README.md"
lab pane run "$pane" 'sleep 300' >/dev/null
sleep .3
lab pane process-info --pane "$pane"
refuse
retained
lab pane get "$pane"
test "$(cat "$WT/README.md")" = 'unique tracked work'
lab pane send-keys "$pane" ctrl+c >/dev/null
sleep .2
printf 'done: delivered\n' > "$FM_HOME/state/$id.status"
git -C "$WT" restore README.md
teardown
retired
echo 'SCENARIO PASS: live child prevents endpoint close and copy removal'

# Ambiguous names need project ignore, never merely global ignore.
new_task ambiguous
printf '' > "$WT/.gitignore"
git -C "$WT" add .gitignore
git -C "$WT" commit -qm 'fixture no ignores'
# Land fixture configuration so the dirt refusal tests only leftovers.
git -C "$PROJ" merge --ff-only "$(git -C "$WT" rev-parse HEAD)" >/dev/null
for d in .cache build web/out; do mkdir -p "$WT/$d"; printf 'ambiguous private file\n' > "$WT/$d/manual"; done
printf '.cache/\nbuild/\nout/\n' > "$RUN/global-ignore"
git -C "$WT" config core.excludesFile "$RUN/global-ignore"
refuse
retained; gone
for d in .cache build web/out; do test "$(cat "$WT/$d/manual")" = 'ambiguous private file'; done
printf '/.cache/\n/build/**\n!/build/manual\n/web/out/\n' > "$PROJ/.git/info/exclude"
refuse
retained
test -f "$WT/build/manual"
printf '/.cache/\n/build/\n/web/out/\n' > "$PROJ/.git/info/exclude"
teardown
retired
for d in .cache build web/out; do test "$(cat "$FM_HOME/data/$id/preserved-artifacts/files/$d/manual")" = 'ambiguous private file'; done
echo 'SCENARIO PASS: global-only ignores and re-included manual file refuse; project-ignored ambiguous outputs auto-preserve'

# Reset fixture source without a force/reset; newly allocated copies retain original base.
git -C "$PROJ" config --unset core.excludesFile
new_task nested-repo
mkdir -p "$WT/web/node_modules"
git -C "$WT/web/node_modules" init -q -b main
printf 'unique nested work\n' > "$WT/web/node_modules/unique"
git -C "$WT/web/node_modules" add unique
git -C "$WT/web/node_modules" commit -qm unique
nested_head=$(git -C "$WT/web/node_modules" rev-parse HEAD)
printf '/web/node_modules/\n' >> "$PROJ/.git/info/exclude"
refuse
retained; gone
test "$(git -C "$WT/web/node_modules" rev-parse HEAD)" = "$nested_head"
echo 'SCENARIO PASS: project-ignored generated name containing unique nested repository retains exact nested HEAD'

for scenario in committed historical; do
  new_task "scout-$scenario" scout
  if [ "$scenario" = committed ]; then
    git -C "$WT" checkout -qb scout-diagnostic
    printf 'throwaway diagnostic\n' > "$WT/diagnostic.txt"
    git -C "$WT" add diagnostic.txt
    git -C "$WT" commit -qm diagnostic
    refuse
    retained; gone
    grep -F -- '--archive-scout-head' "$RUN/last-output"
  else
    git -C "$WT" checkout -q --detach "$OLDER"
  fi
  moved=$(git -C "$WT" rev-parse HEAD)
  printf 'untracked observations\n' > "$WT/observations.txt"
  refuse --archive-scout-head
  retained
  test "$(git -C "$WT" rev-parse HEAD)" = "$moved"
  teardown --archive-scout-head --preserve-untracked observations.txt
  retired
  bundle=$(printf '%s\n' "$FM_HOME/data/$id"/scout-head.*/head.bundle)
  cp "$bundle" "$EVIDENCE/$id.bundle"
  recovery="$RUN/recovery-$scenario"
  git init -q "$recovery"
  git -C "$recovery" fetch "$bundle" HEAD
  test "$(git -C "$recovery" rev-parse FETCH_HEAD)" = "$moved"
  git -C "$recovery" show --stat FETCH_HEAD
  test "$(cat "$FM_HOME/data/$id/preserved-artifacts/files/observations.txt")" = 'untracked observations'
  if [ "$scenario" = committed ]; then test "$(git -C "$PROJ" rev-parse refs/heads/scout-diagnostic)" = "$moved"; fi
  echo "SCENARIO PASS: $scenario scout archived exact moved HEAD, independently fetched bundle, kept report/scratch/branch, retired copy/records/tab"
done

for scenario in unfinished no-report ship; do
  kind=scout; [ "$scenario" != ship ] || kind=ship
  new_task "ineligible-$scenario" "$kind"
  git -C "$WT" checkout -q --detach "$OLDER"
  case "$scenario" in
    unfinished) printf 'working: investigating\n' > "$FM_HOME/state/$id.status" ;;
    no-report) rm "$FM_HOME/data/$id/report.md" ;;
  esac
  refuse --archive-scout-head
  retained
  test "$(git -C "$WT" rev-parse HEAD)" = "$OLDER"
  test -z "$(find "$FM_HOME/data/$id" -name head.bundle -print)"
  echo "SCENARIO PASS: $scenario task refuses archive without moving HEAD or removing records"
done
lab pane get "$ANCHOR" >/dev/null
lab tab list --workspace "$WS" > "$EVIDENCE/final-lab-tabs.json"
echo 'ALL LIVE SCENARIOS COMPLETE'
