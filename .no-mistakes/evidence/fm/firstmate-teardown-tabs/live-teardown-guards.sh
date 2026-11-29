#!/usr/bin/env bash
set -euo pipefail
ROOT=$PWD
EVIDENCE=/home/runkai/.no-mistakes/evidence/01M8MHTXZB5YT5VB8EM8KX13Z0
RUN="$ROOT/.test-live-teardown"
LIVE_PIDS=()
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
  for process in "${LIVE_PIDS[@]}"; do kill "$process" 2>/dev/null || true; wait "$process" 2>/dev/null || true; done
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


new_task compatibility-patterns
names=(node_modules __pycache__ .next .nuxt .svelte-kit .turbo .parcel-cache .pytest_cache .mypy_cache .ruff_cache .hypothesis .tox .nox .venv .gradle pkg.egg-info)
files=(mod.pyc mod.pyo app.tsbuildinfo .eslintcache)
for name in "${names[@]}"; do mkdir -p "$WT/scripts/$name"; printf 'generated:%s\n' "$name" > "$WT/scripts/$name/output"; done
for name in "${files[@]}"; do printf 'generated:%s\n' "$name" > "$WT/scripts/$name"; done
for name in "${names[@]}" "${files[@]}"; do if git -C "$WT" check-ignore -q "scripts/$name"; then echo "ERROR: compatibility fixture unexpectedly ignored: $name"; exit 1; fi; done
teardown
retired
for name in "${names[@]}"; do test "$(cat "$FM_HOME/data/$id/preserved-artifacts/files/scripts/$name/output")" = "generated:$name"; done
for name in "${files[@]}"; do test "$(cat "$FM_HOME/data/$id/preserved-artifacts/files/scripts/$name")" = "generated:$name"; done
cat "$FM_HOME/data/$id/preserved-artifacts/receipt"
echo 'SCENARIO PASS: all previously supported unignored generated directory and file patterns auto-preserve through real teardown'

for location in copy scratch; do
  new_task "process-$location"
  printf 'unique work\n' > "$WT/README.md"
  process_root=$WT
  if [ "$location" = scratch ]; then
    process_root="$RUN/task-temp"
    mkdir -p "$process_root"
    printf 'tasktmp=%s\n' "$process_root" >> "$FM_HOME/state/$id.meta"
  fi
  bash -c 'cd "$1"; printf ready > "$2"; exec sleep 300' _ "$process_root" "$RUN/process-ready" &
  process=$!
  LIVE_PIDS+=("$process")
  for n in $(seq 1 40); do test ! -f "$RUN/process-ready" || break; sleep .05; done
  rm "$RUN/process-ready"
  echo "INDEPENDENT PROCESS: $process location=$location cwd=$process_root"
  lsof -a -p "$process" -d cwd
  refuse
  retained
  lab pane get "$pane"
  kill -0 "$process"
  test "$(cat "$WT/README.md")" = 'unique work'
  kill "$process"; wait "$process" 2>/dev/null || true
  LIVE_PIDS=()
  refuse
  retained; gone
  git -C "$WT" restore README.md
  teardown
  retired
  echo "SCENARIO PASS: independent $location process blocks refused endpoint closure, remains alive, and removing only that process allows safe closure and retry"
done

new_task archive-conflict scout
for args in '--force' '--retain-branch'; do
  refuse --archive-scout-head "$args"
  retained
  lab pane get "$pane" >/dev/null
  test "$(git -C "$WT" rev-parse HEAD)" = "$BASE"
done
echo 'SCENARIO PASS: archive refuses incompatible force and branch-retention options before endpoint or copy changes'
echo 'ALL ADDITIONAL LIVE SCENARIOS COMPLETE'
