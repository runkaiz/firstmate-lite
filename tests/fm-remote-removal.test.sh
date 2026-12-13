#!/usr/bin/env bash
# Retired remote-worker selectors must never create a local task by accident.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
unset FM_GATE_REFUSE_BYPASS
TMP_ROOT=$(fm_test_tmproot fm-remote-removal)
LAB="$TMP_ROOT/home"
"$ROOT/bin/fm-lab-home.sh" create "$LAB" >/dev/null
export FM_HOME="$LAB"

for selector in --machine --machine=retired; do
  args=("$selector")
  [ "$selector" != --machine ] || args+=(retired)
  for entry in brief spawn; do
    id="$entry-${selector#--}"
    id=${id%%=*}
    case "$entry" in
      brief) command_args=("$ROOT/bin/fm-brief.sh" "$id" demo --mode local-only) ;;
      spawn) command_args=("$ROOT/bin/fm-spawn.sh" "$id" "$TMP_ROOT/project" --mode local-only --yolo off) ;;
    esac
    rc=0
    out=$("${command_args[@]}" "${args[@]}" 2>&1) || rc=$?
    [ "$rc" -ne 0 ] || fail "$entry accepted retired selector $selector"
    assert_contains "$out" 'remote workers are no longer supported' "$entry must explain the removed selector"
    assert_absent "$LAB/data/$id/brief.md" "rejected selector created a local brief"
    assert_absent "$LAB/state/$id.meta" "rejected selector created worker metadata"
  done
done
pass "retired remote selectors refuse before creating a brief or worker"

"$ROOT/bin/fm-brief.sh" local-proof demo --mode local-only >/dev/null
assert_present "$LAB/data/local-proof/brief.md" "ordinary local scaffolding must still work"
pass "ordinary local scaffolding remains available"
