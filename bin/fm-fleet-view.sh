#!/usr/bin/env bash
# fm-fleet-view.sh - human renderer over fm-fleet-snapshot.sh.
#
# This command intentionally does not parse fleet state itself.
# It shells out to fm-fleet-snapshot.sh --json and renders that stable
# structured contract for humans.
# The Context column shows used percent, marks ROTATE at the snapshot's
# threshold, shows unknown for an unreadable present endpoint, and shows
# a dash without a confirmed endpoint.
# The default view is compact: Under Way keeps the Current, Endpoint, Context
# and Artifact signals a fleet review acts on, and Done is one count line.
# Missing worktrees are flagged even when their endpoints are present.
# --verbose adds the Backend, Path and Watch columns and the Done table.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
usage: fm-fleet-view.sh [--verbose | --json]

Render a compact human fleet view with missing worktrees flagged.
Use --verbose to add the Backend, Path and Watch columns and the Done table.
Use --json to print the underlying snapshot.
EOF
}

[ "$#" -le 1 ] || { usage >&2; exit 2; }
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --json) "$SCRIPT_DIR/fm-fleet-snapshot.sh" --json; exit $? ;;
  --verbose) VERBOSE=true ;;
  "") VERBOSE=false ;;
  *) usage >&2; exit 2 ;;
esac

command -v jq >/dev/null 2>&1 || { echo "fm-fleet-view: jq not found" >&2; exit 1; }

SNAPSHOT=$("$SCRIPT_DIR/fm-fleet-snapshot.sh" --json) || exit $?

printf '%s\n' "$SNAPSHOT" | jq -r --argjson verbose "$VERBOSE" '
  def dash($v): if $v == null or $v == "" then "-" else $v end;
  def endpoint_exists($t):
    if $t.endpoint.exists == null then "unknown"
    elif $t.endpoint.exists then "present"
    else "absent" end;
  def context_use($t):
    if $t.endpoint.exists != true then "-"
    elif $t.context.used_percent == null then "unknown"
    elif $t.context.rotate then "**\($t.context.used_percent)% - ROTATE (>= \($t.context.threshold_percent)%)**"
    else "\($t.context.used_percent)%" end;
  def artifact($t):
    if $t.pr.url != null then $t.pr.url
    elif $t.paths.report.present then $t.paths.report.path
    else "-" end;
  def task_row($t):
    $t.paths.worktree as $tree
    | ($tree.path != null and ($tree.present | not)) as $missing
    | "| \($t.id) | \($t.current_state.state) / \($t.current_state.source) | \($t.kind) | \(dash($t.backlog.repo // $t.project))"
    + (if $verbose then " | \($t.backend)" elif $missing then " (worktree absent)" else "" end)
    + " | \(endpoint_exists($t)) | \(context_use($t)) | \(artifact($t)) |"
    + (if $verbose then " \(dash($tree.path))\(if $missing then " (absent)" else "" end) | \($t.actions.watch) |" else "" end);
  def blocker($r):
    if ($r.blocked_by // "") == "" then "-"
    elif ($r.blocked_reason // "") == "" then $r.blocked_by
    else "\($r.blocked_by) - \($r.blocked_reason)" end;
  def backlog_row($r):
    "| \($r.id // "-") | \(dash($r.title // $r.raw)) | \(dash($r.repo)) | \(dash($r.kind)) | \(blocker($r)) | \(dash($r.pr_url // $r.report_path // $r.local_note)) |";

  "# Fleet View",
  "",
  "Schema: \(.schema)",
  "Home: \(.fm_home)",
  "",
  "## Under Way",
  (if (.tasks | length) == 0 then
    "No live task metadata found."
   else
    (if $verbose then
      "| ID | Current | Kind | Repo/Project | Backend | Endpoint | Context | Artifact | Path | Watch |",
      "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |"
     else
      "| ID | Current | Kind | Repo/Project | Endpoint | Context | Artifact |",
      "| --- | --- | --- | --- | --- | --- | --- |"
     end),
    (.tasks[] | task_row(.))
   end),
  "",
  "## Queued",
  (if ([.backlog.records[]? | select(.state == "queued")] | length) == 0 then
    "No queued backlog records found."
   else
    "| ID | Title | Repo | Kind | Blocked By | Artifact |",
    "| --- | --- | --- | --- | --- | --- |",
    (.backlog.records[] | select(.state == "queued") | backlog_row(.))
   end),
  "",
  "## Done",
  (([.backlog.records[]? | select(.state == "done")] | length) as $done
   | if $done == 0 then
    "No done backlog records found."
   elif $verbose | not then
    "\($done) done backlog record(s) omitted; --verbose shows them."
   else
    "| ID | Title | Repo | Kind | Blocked By | Artifact |",
    "| --- | --- | --- | --- | --- | --- |",
    (.backlog.records[] | select(.state == "done") | backlog_row(.))
   end)
'
