#!/usr/bin/env bash
# Behavior tests for fm-bootstrap.sh reporting and session-start clone refresh bounds.
#
# Bootstrap prints one block or line per actionable problem, optional verbose
# BOOTSTRAP_INFO fact, or completed bootstrap no-action fact and is silent when
# all is well. firstmate consumes the exact 'MISSING: tasks-axi (install: ...)',
# 'MISSING: quota-axi (install: ...)', and 'BOOTSTRAP_INFO: ...' lines, so those
# contracts are pinned verbatim. The cases are table-driven over the inputs that
# vary: which (if any) tasks-axi version is on PATH, whether
# tasks-axi update advertises --archive-body, whether its mv help advertises
# multi-ID moves, whether quota-axi is on PATH,
# whether the local backend config opts out of tasks-axi backlog mutations,
# and which no-mistakes version is on PATH.
# Dedicated fleet-sync cases pin the computed bootstrap timeout, explicit
# override, blank-env defaulting, partial-output relay, and pre-launch timeout
# scan.
# Dedicated network-phase cases pin FM_BOOTSTRAP_NETWORK as a true partition of
# one run into its local and network halves, and native queue independence from
# legacy tasks-axi compatibility verdicts.
set -u

# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BASE_PATH=${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}
TMP_ROOT=$(fm_test_tmproot fm-bootstrap-tests)

# Hermetic runtime-backend detection. These cases pin the backend per-home via
# config/backend; the dev shell's ambient Herdr markers must not leak into a
# case - the same hermeticity discipline as pinning PATH via BASE_PATH.
unset HERDR_ENV HERDR_PANE_ID HERDR_SESSION HERDR_SOCKET_PATH FM_BACKEND 2>/dev/null || true

# A fake toolchain where every required tool is present and gh is authenticated.
make_fake_toolchain() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  fm_fake_exit0 "$fakebin" herdr node lsof agent-browser
  add_real_jq "$fakebin"
  cat > "$fakebin/gh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = auth ] && [ "${2:-}" = status ]; then
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/gh"
  cat > "$fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' "${FM_FAKE_NO_MISTAKES_VERSION:-no-mistakes version v1.46.0 (fake) 2026-06-27T00:02:18Z}"
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/no-mistakes"
  add_tasks_axi "$fakebin" "0.2.6"
  add_quota_axi "$fakebin"
  printf '%s\n' "$fakebin"
}

add_quota_axi() {
  local fakebin=$1
  cat > "$fakebin/quota-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' "${FM_FAKE_QUOTA_AXI_VERSION:-0.1.51}"
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/quota-axi"
}

add_tasks_axi() {
  local fakebin=$1 version=$2 archive_body=${3:-yes} multi_id=${4:-yes} archive_line mv_usage
  archive_line=""
  [ "$archive_body" = yes ] && archive_line='  --archive-body'
  mv_usage='usage: tasks-axi mv <id> [<id>...] --to <path-or-dir>'
  [ "$multi_id" = yes ] || mv_usage='usage: tasks-axi mv <id> --to <path-or-dir>'
  cat > "$fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = --version ]; then
  printf '%s\n' '$version'
  exit 0
fi
if [ "\${1:-}" = update ] && [ "\${2:-}" = --help ]; then
  printf '%s\n' 'usage: tasks-axi update <id> [flags]'
  printf '%s\n' '  --body-file <path>'
  [ -z '$archive_line' ] || printf '%s\n' '$archive_line'
  exit 0
fi
if [ "\${1:-}" = mv ] && [ "\${2:-}" = --help ]; then
  printf '%s\n' '$mv_usage'
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/tasks-axi"
}

add_real_jq() {
  local fakebin=$1 real_jq
  real_jq=$(command -v jq 2>/dev/null) || fail "jq is required for dispatch profile validation tests"
  cat > "$fakebin/jq" <<SH
#!/usr/bin/env bash
exec '$real_jq' "\$@"
SH
  chmod +x "$fakebin/jq"
}

make_fake_fleet_sync_root() {
  local dir=$1 fake_root
  fake_root="$dir/fake-root"
  mkdir -p "$fake_root/bin"
  cat > "$fake_root/bin/fm-fleet-sync.sh" <<'SH'
#!/usr/bin/env bash
[ -z "${FM_FAKE_FLEET_SYNC_STARTED_MARKER:-}" ] || : > "$FM_FAKE_FLEET_SYNC_STARTED_MARKER"
printf '%s\n' 'alpha: synced'
printf '%s\n' 'beta: skipped: no origin remote'
exec perl -e 'sleep 300'
SH
  chmod +x "$fake_root/bin/fm-fleet-sync.sh"
  printf '%s\n' "$fake_root"
}

add_origin_backed_projects() {
  local home=$1 count=$2 i repo
  mkdir -p "$home/projects"
  i=1
  while [ "$i" -le "$count" ]; do
    repo=$(printf '%s/projects/repo-%02d' "$home" "$i")
    git init -q "$repo"
    git -C "$repo" remote add origin "file://$home/remotes/repo-$i.git"
    i=$((i + 1))
  done
}

add_no_origin_projects() {
  local home=$1 count=$2 i repo
  mkdir -p "$home/projects"
  i=1
  while [ "$i" -le "$count" ]; do
    repo=$(printf '%s/projects/local-%02d' "$home" "$i")
    git init -q "$repo"
    i=$((i + 1))
  done
}

run_bootstrap_timeout_case() {
  local home=$1 fake_root=$2 fakebin=$3 override started_marker git_record wait_for_marker
  override=__unset__
  started_marker=${5:-}
  git_record=${6:-}
  wait_for_marker=${7:-0}
  [ "$#" -lt 4 ] || override=$4
  (
    # shellcheck disable=SC2317,SC2329 # Exported and invoked by the bootstrap subprocess.
    sleep() {
      local inc=${1:-1}
      SECONDS=$((SECONDS + inc))
      # Advance fake time quickly, but yield on every tick so the background
      # fleet-sync process can deterministically write its partial output before
      # the simulated timeout kills it, even on a busy full-suite runner.
      command sleep 0.01
    }
    # shellcheck disable=SC2317,SC2329 # Exported and invoked by the bootstrap subprocess.
    git() {
      local tries
      if [ "${FM_FAKE_GIT_WAIT_FOR_FLEET_START:-}" = 1 ] && [ -n "${FM_FAKE_FLEET_SYNC_STARTED_MARKER:-}" ]; then
        tries=0
        while [ "$tries" -lt 5 ] && [ ! -e "$FM_FAKE_FLEET_SYNC_STARTED_MARKER" ]; do
          command sleep 0.01
          tries=$((tries + 1))
        done
      fi
      if [ -n "${FM_FAKE_GIT_SYNC_STARTED_RECORD:-}" ] && [ -n "${FM_FAKE_FLEET_SYNC_STARTED_MARKER:-}" ] && [ -e "$FM_FAKE_FLEET_SYNC_STARTED_MARKER" ]; then
        printf '%s\n' "$*" >> "$FM_FAKE_GIT_SYNC_STARTED_RECORD"
      fi
      command git "$@"
    }
    export -f sleep
    export -f git
    if [ "$override" = __unset__ ]; then
      PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$fake_root" \
        FM_FAKE_FLEET_SYNC_STARTED_MARKER="$started_marker" \
        FM_FAKE_GIT_SYNC_STARTED_RECORD="$git_record" \
        FM_FAKE_GIT_WAIT_FOR_FLEET_START="$wait_for_marker" \
        "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null
    else
      PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$fake_root" \
        FM_FLEET_SYNC_BOOTSTRAP_TIMEOUT="$override" \
        FM_FAKE_FLEET_SYNC_STARTED_MARKER="$started_marker" \
        FM_FAKE_GIT_SYNC_STARTED_RECORD="$git_record" \
        FM_FAKE_GIT_WAIT_FOR_FLEET_START="$wait_for_marker" \
        "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null
    fi
  )
}

assert_timeout_report() {
  local out=$1 expected_timeout=$2 timing timeout elapsed
  timing=$(printf '%s\n' "$out" | sed -n 's/^FLEET_SYNC: fleet: skipped: bootstrap refresh timed out (timeout=\([0-9][0-9]*\)s elapsed=\([0-9][0-9]*\)s)$/\1 \2/p')
  [ -n "$timing" ] || fail "missing fleet-sync timeout report"
  timeout=${timing%% *}
  elapsed=${timing#* }
  [ "$timeout" -eq "$expected_timeout" ] || fail "expected timeout=${expected_timeout}s, got timeout=${timeout}s"
  [ "$elapsed" -ge "$timeout" ] || fail "expected elapsed >= timeout, got elapsed=${elapsed}s timeout=${timeout}s"
}

# Each row (fields are '^'-separated; the install URL contains a literal '|'):
#   <label>^<tasks-axi version or ->^<quota 1/0>^<backend or ->^<mode>^<expect>^<notcontains>
#   mode=empty -> output must be empty (expect/notcontains ignored)
#   mode=exact -> output must equal <expect>
#   mode=grep  -> output must contain <expect> (fixed string); <notcontains> must not appear
test_bootstrap_reporting() {
  local label tasks quota backend mode expect notcontains case_dir fakebin out n archive_body multi_id
  n=0
  while IFS='^' read -r label tasks quota backend mode expect notcontains; do
    [ -n "$label" ] || continue
    n=$((n + 1))
    case_dir="$TMP_ROOT/case-$n"
    mkdir -p "$case_dir/home"
    if [ "$backend" != "-" ]; then
      mkdir -p "$case_dir/home/config"
      printf '%s\n' "$backend" > "$case_dir/home/config/backlog-backend"
    fi
    fakebin=$(make_fake_toolchain "$case_dir")
    if [ "$tasks" = "-" ]; then
      rm -f "$fakebin/tasks-axi"
    else
      archive_body=yes
      multi_id=yes
      case "$tasks" in
        *:noarchive)
          archive_body=no
          tasks=${tasks%:noarchive}
          ;;
      esac
      case "$tasks" in
        *:nomulti)
          multi_id=no
          tasks=${tasks%:nomulti}
          ;;
      esac
      add_tasks_axi "$fakebin" "$tasks" "$archive_body" "$multi_id"
    fi
    if [ "$quota" = "0" ]; then
      rm -f "$fakebin/quota-axi"
    fi
    # FM_ROOT_OVERRIDE points the worktree-tangle check at the non-git home dir so
    # it stays inert: this suite pins tool detection, not the tangle guard, and the
    # ambient checkout (CI runs on a feature branch) must not leak a TANGLE line in.
    out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
      "$ROOT/bin/fm-bootstrap.sh")
    case "$mode" in
      empty)
        [ -z "$out" ] || fail "$label: expected silence, got: $out" ;;
      exact)
        [ "$out" = "$expect" ] || fail "$label: expected '$expect', got: $out" ;;
      grep)
        printf '%s\n' "$out" | grep -Fx "$expect" >/dev/null || fail "$label: missing '$expect' (got: $out)"
        if [ -n "$notcontains" ]; then
          printf '%s\n' "$out" | grep -F "$notcontains" >/dev/null && fail "$label: unexpected '$notcontains' in: $out"
        fi
        ;;
    esac
  done <<'ROWS'
a complete toolchain is silent^0.2.6^1^manual^empty^^
compatible tasks-axi is silent by default^0.2.6^1^-^empty^^
missing external tasks-axi does not gate native queue^-^1^-^empty^^
old external tasks-axi does not gate native queue^0.1.0^1^-^empty^^
external archive-body feature does not gate native queue^0.2.6:noarchive^1^-^empty^^
external mv feature does not gate native queue^0.2.6:nomulti^1^-^empty^^
inactive routing does not require quota-axi^0.2.6^0^manual^empty^^
manual backlog needs no tasks-axi^-^1^manual^empty^^
manual backlog backend suppresses tasks-axi availability^0.2.6^1^manual^empty^^
ROWS
  pass "bootstrap reports tasks-axi/quota-axi bootstrap contracts"
}

test_bootstrap_checks_perl_modules() {
  local dir="$TMP_ROOT/perl-modules" home fakebin out tool
  home="$dir/home"
  mkdir -p "$home/config" "$home/data"
  printf '%s\n' manual > "$home/config/backlog-backend"
  printf '%s\n' '- local [local-only] - fixture' > "$home/data/projects.md"
  fakebin=$(make_fake_toolchain "$dir")
  run_perl_bootstrap() {
    FM_HOME="$home" FM_ROOT_OVERRIDE="$home" FM_BOOTSTRAP_DETECT_ONLY=1 "$ROOT/bin/fm-bootstrap.sh"
  }
  out=$(
    export PATH="$fakebin:$BASE_PATH"
    fm_test_minimal_perl "$dir/minimal" && run_perl_bootstrap
  ) || fail "the minimal Perl fixture or bootstrap failed: $out"
  [ -z "$out" ] || fail "a Perl without JSON::PP and File::Find was reported: $out"

  mkdir -p "$dir/blocked/Digest" "$dir/blocked/Time"
  printf 'die "blocked\\n";\n' | tee "$dir/blocked/Digest/SHA.pm" > "$dir/blocked/Time/HiRes.pm"
  out=$(PERL5LIB="$dir/blocked" PATH="$fakebin:$BASE_PATH" run_perl_bootstrap)
  assert_equals "MISSING: perl modules Digest::SHA Time::HiRes (interpreter: $(PATH="$fakebin:$BASE_PATH" command -v perl); install them for that perl with the platform's package manager, or put a complete perl first on PATH)" \
    "$out" "missing Perl modules must name the modules and the interpreter"

  printf '#!/bin/sh\nexit 1\n' > "$fakebin/perl"
  chmod +x "$fakebin/perl"
  out=$(PATH="$fakebin:$BASE_PATH" run_perl_bootstrap)
  assert_contains "$out" "(interpreter: $fakebin/perl;" "a perl that cannot run must be reported by path"
  rm "$fakebin/perl"

  mkdir "$dir/no-perl"
  for tool in /usr/bin /bin; do
    ln -sf "$tool"/* "$dir/no-perl/" 2>/dev/null
  done
  rm -f "$dir/no-perl/perl"
  out=$(PATH="$fakebin:$dir/no-perl" run_perl_bootstrap 2>/dev/null)
  assert_equals "MISSING: perl (use the platform's package manager to install Perl)" "$out" \
    "an absent Perl must be reported once with installation guidance"
  pass "bootstrap names missing Perl modules with their interpreter and accepts a minimal Perl"
}

test_bootstrap_checks_perl_before_task_records() {
  local dir="$TMP_ROOT/perl-preflight" home fakebin interpreter suffix out
  home="$dir/home"
  mkdir -p "$home/config" "$home/state" "$home/data" "$dir/blocked"
  printf 'die "blocked\n";\n' > "$dir/blocked/Cwd.pm"
  printf '%s\n' '- local [local-only] - fixture' > "$home/data/projects.md"
  fakebin=$(make_fake_toolchain "$dir")
  interpreter=$(PATH="$fakebin:$BASE_PATH" command -v perl) || fail "fixture Perl is missing"

  for suffix in meta backlog-close; do
    printf 'kind=ship\nmode=local-only\n' > "$home/state/sample.$suffix"
    out=$(PATH="$fakebin:$BASE_PATH" PERL5LIB="$dir/blocked" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
      FM_BOOTSTRAP_DETECT_ONLY=0 FM_BOOTSTRAP_NETWORK=skip "$ROOT/bin/fm-bootstrap.sh" 2>&1) \
      || fail "bootstrap failed before reporting missing Cwd for $suffix: $out"
    assert_contains "$out" 'MISSING: perl modules Cwd' "missing Cwd was not reported for $suffix"
    assert_contains "$out" "(interpreter: $interpreter;" "the Perl diagnostic for $suffix omitted the interpreter"
    assert_equals 1 "$(printf '%s\n' "$out" | wc -l | tr -d '[:space:]')" \
      "bootstrap must report the missing module once before checking $suffix"
    assert_absent "$home/config/startup-memory-budget" "bootstrap mutated setup without Cwd"
    [ -f "$home/state/sample.$suffix" ] || fail "bootstrap removed the $suffix record without Cwd"
    rm "$home/state/sample.$suffix"
  done

  out=$(PATH="$fakebin:$BASE_PATH" PERL5LIB="$dir/blocked" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_DETECT_ONLY=1 FM_BOOTSTRAP_NETWORK=only "$ROOT/bin/fm-bootstrap.sh" 2>&1) \
    || fail "network-only bootstrap failed with Cwd blocked: $out"
  [ -z "$out" ] || fail "network-only bootstrap reported a local preflight problem: $out"
  pass "Perl preflight precedes worker and pending-close checks and stays local"
}

test_bootstrap_refuses_to_install_perl() {
  local dir="$TMP_ROOT/perl-install" fakebin out status=0
  fakebin=$(fm_fakebin "$dir")
  printf '#!/usr/bin/env bash\nprintf "brew was invoked\\n"\n' > "$fakebin/brew"
  chmod +x "$fakebin/brew"
  out=$(PATH="$fakebin:$BASE_PATH" "$ROOT/bin/fm-bootstrap.sh" install perl 2>&1) || status=$?
  assert_equals 1 "$status" "bootstrap accepted Perl as an installer target"
  assert_equals 'error: unknown tool perl' "$out" "bootstrap did not refuse Perl before calling the package manager"
  pass "bootstrap refuses the Perl installer target"
}

test_bootstrap_requires_only_selected_workflow_tools() {
  local dir home fakebin out tool bash_env
  dir="$TMP_ROOT/selected-workflow"; home="$dir/home"
  mkdir -p "$home/config" "$home/data" "$home/state"
  printf '%s\n' manual > "$home/config/backlog-backend"
  printf '%s\n' '- local [local-only] - fixture' > "$home/data/projects.md"
  fakebin=$(make_fake_toolchain "$dir")
  for tool in gh no-mistakes quota-axi tasks-axi; do
    cat > "$fakebin/$tool" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$0 $*" >> "$FM_UNUSED_TOOL_LOG"
exit 99
SH
    chmod +x "$fakebin/$tool"
  done
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_DETECT_ONLY=1 FM_UNUSED_TOOL_LOG="$dir/calls" "$ROOT/bin/fm-bootstrap.sh")
  [ -z "$out" ] || fail "local/manual home required unused workflow dependencies: $out"
  [ ! -s "$dir/calls" ] || fail "local/manual startup probed unused tools: $(cat "$dir/calls")"
  fm_write_meta "$home/state/legacy.meta" 'kind=legacy'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_DETECT_ONLY=1 FM_UNUSED_TOOL_LOG="$dir/calls" "$ROOT/bin/fm-bootstrap.sh")
  [ -z "$out" ] || fail "an unsupported-kind record revived setup requirements: $out"
  [ ! -s "$dir/calls" ] || fail "an unsupported-kind record probed unused tools"


  printf '%s\n' '- remote [direct-PR] - fixture' >> "$home/data/projects.md"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_DETECT_ONLY=1 FM_UNUSED_TOOL_LOG="$dir/calls" "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$out" 'NEEDS_GH_AUTH' "direct-PR must require GitHub tooling"
  assert_contains "$out" 'NEEDS_GH_AUTH' "direct-PR must retain authentication checks"
  assert_not_contains "$out" 'MISSING: no-mistakes' "direct-PR must not require validation daemon"

  printf '%s\n' '- local [local-only] - fixture' > "$home/data/projects.md"
  fm_write_meta "$home/state/in-flight.meta" 'kind=ship' 'mode=no-mistakes'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_DETECT_ONLY=1 FM_UNUSED_TOOL_LOG="$dir/calls" "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$out" 'MISSING: no-mistakes' "in-flight validation must keep its dependencies after registry changes"
  rm "$home/state/in-flight.meta"
  printf '%s\n' '{"rules":[],"default":{"harness":"codex"}}' > "$home/config/crew-dispatch.json"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_DETECT_ONLY=1 FM_UNUSED_TOOL_LOG="$dir/calls" "$ROOT/bin/fm-bootstrap.sh")
  assert_not_contains "$out" 'MISSING: quota-axi' "single-profile routing must not require quota-axi"
  bash_env="$dir/no-jq.bash"
  cat > "$bash_env" <<'SH'
command() {
  if [ "${1:-}" = -v ] && [ "${2:-}" = jq ]; then
    return 1
  fi
  builtin command "$@"
}
jq() {
  return 127
}
SH
  out=$(PATH="$fakebin:$BASE_PATH" BASH_ENV="$bash_env" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_DETECT_ONLY=1 FM_UNUSED_TOOL_LOG="$dir/calls" "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$out" 'MISSING: jq' "configured routing must report missing jq"
  assert_not_contains "$out" 'MISSING: quota-axi' "missing jq must not imply a quota-axi requirement"
  assert_no_grep 'quota-axi' "$dir/calls" "single-profile startup must not probe quota-axi without jq"
  printf '%s\n' '{"rules":[{"when":"x","use":[{"harness":"codex"},{"harness":"claude"}],"why":"y"}],"default":{"harness":"codex"}}' > "$home/config/crew-dispatch.json"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_DETECT_ONLY=1 FM_UNUSED_TOOL_LOG="$dir/calls" "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$out" 'MISSING: quota-axi' "profile-array routing must retain quota compatibility checks"
  rm "$home/config/backlog-backend"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_DETECT_ONLY=1 FM_UNUSED_TOOL_LOG="$dir/calls" "$ROOT/bin/fm-bootstrap.sh")
  assert_not_contains "$out" 'MISSING: tasks-axi' "native queue incorrectly required external installation"
  assert_no_grep 'tasks-axi' "$dir/calls" "native startup probed an unused external executable"
  pass "bootstrap follows local, remote, in-flight, routing and backlog workflow requirements"
}

test_no_mistakes_min_version() {
  local label version mode case_dir fakebin out missing n
  missing='MISSING: no-mistakes (install: curl -fsSL https://raw.githubusercontent.com/kunchenguid/no-mistakes/main/docs/install.sh | sh)'
  n=0
  while IFS='^' read -r label version mode; do
    [ -n "$label" ] || continue
    n=$((n + 1))
    case_dir="$TMP_ROOT/no-mistakes-$n"
    mkdir -p "$case_dir/home"
    mkdir -p "$case_dir/home/config"
    printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
    fakebin=$(make_fake_toolchain "$case_dir")
    out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
      FM_FAKE_NO_MISTAKES_VERSION="$version" "$ROOT/bin/fm-bootstrap.sh")
    case "$mode" in
      empty)
        [ -z "$out" ] || fail "$label: expected silence, got: $out" ;;
      missing)
        [ "$out" = "$missing" ] || fail "$label: expected '$missing', got: $out" ;;
    esac
  done <<'ROWS'
minimum no-mistakes version is accepted^no-mistakes version v1.46.0 (fake)^empty
newer no-mistakes minor is accepted^no-mistakes version v1.47.0 (fake)^empty
newer no-mistakes major is accepted^no-mistakes version v2.0.0 (fake)^empty
older no-mistakes patch reports an upgrade^no-mistakes version v1.45.4 (fake)^missing
unparseable no-mistakes version reports an upgrade^no-mistakes development build^missing
ROWS
  pass "bootstrap enforces no-mistakes minimum version"
}

test_tasks_axi_min_version() {
  local label version mode case_dir fakebin out missing n archive_body multi_id
  missing='MISSING: tasks-axi (install: npm install -g tasks-axi)'
  n=0
  while IFS='^' read -r label version mode; do
    [ -n "$label" ] || continue
    n=$((n + 1))
    case_dir="$TMP_ROOT/tasks-axi-$n"
    mkdir -p "$case_dir/home/config"
    # This case selects the automatic backlog backend whose floor it tests.
    fakebin=$(make_fake_toolchain "$case_dir")
    archive_body=yes
    multi_id=yes
    case "$version" in
      *:noarchive)
        archive_body=no
        version=${version%:noarchive}
        ;;
    esac
    case "$version" in
      *:nomulti)
        multi_id=no
        version=${version%:nomulti}
        ;;
    esac
    add_tasks_axi "$fakebin" "$version" "$archive_body" "$multi_id"
    out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
      "$ROOT/bin/fm-bootstrap.sh")
    case "$mode" in
      empty)
        [ -z "$out" ] || fail "$label: expected silence, got: $out" ;;
      missing)
        [ "$out" = "$missing" ] || fail "$label: expected '$missing', got: $out" ;;
    esac
  done <<'ROWS'
minimum tasks-axi version is accepted^0.2.6^empty
newer tasks-axi patch is accepted^0.2.7^empty
newer tasks-axi minor is accepted^0.3.0^empty
newer tasks-axi major is accepted^1.0.0^empty
older tasks-axi with features does not gate native queue^0.1.1^empty
the patch just below the floor does not gate native queue^0.2.5^empty
unparseable tasks-axi version does not gate native queue^tasks-axi development build^empty
tasks-axi at floor without archive-body does not gate native queue^0.2.6:noarchive^empty
tasks-axi at floor without multi-id does not gate native queue^0.2.6:nomulti^empty
ROWS
  pass "bootstrap does not gate native storage on external CLI versions"
}

# These rows exercise the real bootstrap check with a fake quota-axi answering
# --version: below the floor produces MISSING, while at or above is silent.
test_quota_axi_min_version() {
  local label version mode case_dir fakebin out missing n
  missing='MISSING: quota-axi (install: npm install -g quota-axi)'
  n=0
  while IFS='^' read -r label version mode; do
    [ -n "$label" ] || continue
    n=$((n + 1))
    case_dir="$TMP_ROOT/quota-axi-$n"
    mkdir -p "$case_dir/home/config"
    printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
    printf '%s\n' '{"rules":[],"default":[{"harness":"codex"},{"harness":"claude"}]}' > "$case_dir/home/config/crew-dispatch.json"
    fakebin=$(make_fake_toolchain "$case_dir")
    out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
      FM_FAKE_QUOTA_AXI_VERSION="$version" "$ROOT/bin/fm-bootstrap.sh")
    case "$mode" in
      empty)
        [ -z "$out" ] || fail "$label: expected silence, got: $out" ;;
      missing)
        [ "$out" = "$missing" ] || fail "$label: expected '$missing', got: $out" ;;
    esac
  done <<'ROWS'
minimum quota-axi version is accepted^0.1.51^empty
newer quota-axi patch is accepted^0.1.52^empty
newer quota-axi minor is accepted^0.2.0^empty
newer quota-axi major is accepted^1.0.0^empty
the patch just below the floor reports an upgrade^0.1.50^missing
much older quota-axi minor reports an upgrade^0.0.9^missing
unparseable quota-axi version reports an upgrade^quota-axi development build^missing
ROWS
  pass "bootstrap enforces quota-axi minimum version"
}

test_universal_tools_have_supported_install_instructions() {
  local case_dir fakebin bash_env out expected tool
  for tool in git lsof agent-browser; do
    case_dir="$TMP_ROOT/$tool-required"
    mkdir -p "$case_dir/home/config"
    printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
    fakebin=$(make_fake_toolchain "$case_dir")
    bash_env="$case_dir/no-tool.bash"
    cat > "$bash_env" <<'SH'
command() {
  if [ "${1:-}" = -v ] && [ "${2:-}" = "$FM_MISSING_TOOL" ]; then
    return 1
  fi
  builtin command "$@"
}
SH
    out=$(PATH="$fakebin:$BASE_PATH" BASH_ENV="$bash_env" FM_MISSING_TOOL="$tool" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
      "$ROOT/bin/fm-bootstrap.sh")
    case "$tool" in
      agent-browser) expected='MISSING: agent-browser (install: npm install -g agent-browser && agent-browser install)' ;;
      *) expected="MISSING: $tool (install: brew install $tool  # or the platform's package manager)" ;;
    esac
    [ "$out" = "$expected" ] || fail "missing $tool should report the supported install instruction, got: $out"
  done
  pass "bootstrap requires universal tools with install instructions"
}

# With Herdr and jq present, bootstrap is silent: no other terminal backend is
# ever required.
test_herdr_home_requires_only_its_own_tools() {
  local case_dir fakebin out
  case_dir="$TMP_ROOT/herdr-complete"
  mkdir -p "$case_dir/home/config"
  printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
  printf '%s\n' herdr > "$case_dir/home/config/backend"
  fakebin=$(make_fake_toolchain "$case_dir")
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    "$ROOT/bin/fm-bootstrap.sh")
  [ -z "$out" ] || fail "a herdr home with its own deps present should be silent, got: $out"
  pass "bootstrap: a herdr home requires only herdr, jq, and the common toolchain"
}

test_herdr_home_gates_its_own_cli() {
  local case_dir fakebin out
  case_dir="$TMP_ROOT/herdr-missing-cli"
  mkdir -p "$case_dir/home/config"
  printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
  fakebin=$(make_fake_toolchain "$case_dir")
  rm -f "$fakebin/herdr"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$out" "MISSING_MANUAL: herdr (instructions: https://herdr.dev)" \
    "a home without the herdr CLI must fail closed on it"
  assert_not_contains "$out" "MISSING: herdr (install:" \
    "herdr must not advertise manual guidance as an executable install command"
  pass "bootstrap: a missing herdr CLI is reported with manual install guidance"
}

test_herdr_install_requires_manual_action() {
  local out status
  out=$("$ROOT/bin/fm-bootstrap.sh" install herdr 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "install herdr should fail instead of evaluating its manual-install hint"
  [ "$out" = "error: herdr requires manual installation (instructions: https://herdr.dev)" ] \
    || fail "install herdr should return actionable manual-install guidance, got: $out"
  pass "bootstrap: Herdr manual-install guidance is never executed as a shell command"
}

test_unknown_backend_reports_invalid_configuration() {
  local case_dir fakebin out
  case_dir="$TMP_ROOT/unknown-backend"
  mkdir -p "$case_dir/home/config"
  printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
  printf '%s\n' bogus > "$case_dir/home/config/backend"
  fakebin=$(make_fake_toolchain "$case_dir")
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$out" "BACKEND_INVALID: bogus (known: herdr herdr-core)" \
    "bootstrap should report an unknown resolved backend"
  pass "bootstrap: unknown resolved backends fail closed with an actionable diagnostic"
}

test_removed_backend_reports_switch_instruction() {
  local backend case_dir fakebin out
  for backend in tmux zellij cmux orca; do
    case_dir="$TMP_ROOT/removed-backend-$backend"
    mkdir -p "$case_dir/home/config"
    printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
    printf '%s\n' "$backend" > "$case_dir/home/config/backend"
    fakebin=$(make_fake_toolchain "$case_dir")
    out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
      "$ROOT/bin/fm-bootstrap.sh")
    assert_contains "$out" "BACKEND_INVALID: $backend (removed; switch config/backend or FM_BACKEND to herdr)" \
      "bootstrap should tell a $backend home to switch to herdr"
  done
  pass "bootstrap: a home configured for a removed backend is told to switch to herdr"
}

test_herdr_home_requires_jq() {
  local case_dir fakebin bash_env out
  # herdr parses its backend's JSON output, so jq is a genuine dep.
  # jq lives in a system BASE_PATH dir on many hosts, so force it missing with a
  # command()/jq() override (the same technique the git-required case uses) to keep
  # the assertion host-independent.
  case_dir="$TMP_ROOT/herdr-missing-jq"
  mkdir -p "$case_dir/home/config"
  printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
  printf '%s\n' herdr > "$case_dir/home/config/backend"
  fakebin=$(make_fake_toolchain "$case_dir")
  rm -f "$fakebin/jq"
  bash_env="$case_dir/no-jq.bash"
  cat > "$bash_env" <<'SH'
command() {
  if [ "${1:-}" = -v ] && [ "${2:-}" = jq ]; then
    return 1
  fi
  builtin command "$@"
}
jq() {
  return 127
}
SH
  out=$(PATH="$fakebin:$BASE_PATH" BASH_ENV="$bash_env" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$out" "MISSING: jq" "a herdr home must fail closed on missing jq"
  pass "bootstrap: a herdr home requires jq, its genuine JSON dependency"
}

test_fleet_sync_timeout_scales_with_origin_backed_project_count() {
  local case_dir home fakebin fake_root out
  case_dir="$TMP_ROOT/fleet-timeout-scaled"
  home="$case_dir/home"
  mkdir -p "$home/config"
  printf '%s\n' manual > "$home/config/backlog-backend"
  add_origin_backed_projects "$home" 18
  add_no_origin_projects "$home" 3
  fakebin=$(make_fake_toolchain "$case_dir")
  fake_root=$(make_fake_fleet_sync_root "$case_dir")

  out=$(run_bootstrap_timeout_case "$home" "$fake_root" "$fakebin")

  assert_contains "$out" $'FLEET_SYNC: alpha: synced\nFLEET_SYNC: beta: skipped: no origin remote' "bootstrap timeout should relay partial fleet-sync output first"
  assert_timeout_report "$out" 59
  pass "bootstrap computes a fleet-size-aware default timeout and preserves partial fleet-sync output"
}

test_fleet_sync_timeout_floor_preserves_small_fleets() {
  local case_dir home fakebin fake_root out
  case_dir="$TMP_ROOT/fleet-timeout-small"
  home="$case_dir/home"
  mkdir -p "$home/config"
  printf '%s\n' manual > "$home/config/backlog-backend"
  add_origin_backed_projects "$home" 2
  fakebin=$(make_fake_toolchain "$case_dir")
  fake_root=$(make_fake_fleet_sync_root "$case_dir")

  out=$(run_bootstrap_timeout_case "$home" "$fake_root" "$fakebin")

  assert_timeout_report "$out" 20
  pass "bootstrap keeps the quick 20s default for small fleets"
}

test_fleet_sync_timeout_explicit_override_wins() {
  local case_dir home fakebin fake_root out
  case_dir="$TMP_ROOT/fleet-timeout-override"
  home="$case_dir/home"
  mkdir -p "$home/config"
  printf '%s\n' manual > "$home/config/backlog-backend"
  add_origin_backed_projects "$home" 18
  fakebin=$(make_fake_toolchain "$case_dir")
  fake_root=$(make_fake_fleet_sync_root "$case_dir")

  out=$(run_bootstrap_timeout_case "$home" "$fake_root" "$fakebin" 7)

  assert_timeout_report "$out" 7
  assert_not_contains "$out" "timeout=59s" "explicit override should not be replaced by the computed timeout"
  pass "bootstrap preserves FM_FLEET_SYNC_BOOTSTRAP_TIMEOUT as an explicit override"
}

test_fleet_sync_timeout_empty_override_uses_default() {
  local case_dir home fakebin fake_root out
  case_dir="$TMP_ROOT/fleet-timeout-empty-override"
  home="$case_dir/home"
  mkdir -p "$home/config"
  printf '%s\n' manual > "$home/config/backlog-backend"
  add_origin_backed_projects "$home" 18
  fakebin=$(make_fake_toolchain "$case_dir")
  fake_root=$(make_fake_fleet_sync_root "$case_dir")

  out=$(run_bootstrap_timeout_case "$home" "$fake_root" "$fakebin" "")

  assert_timeout_report "$out" 59
  assert_not_contains "$out" "timeout=20s" "blank timeout env should not force the legacy floor on a large fleet"
  pass "bootstrap treats a blank timeout override as unset"
}

test_fleet_sync_timeout_is_computed_before_launch() {
  local case_dir home fakebin fake_root out started_marker git_record
  case_dir="$TMP_ROOT/fleet-timeout-launch-order"
  home="$case_dir/home"
  started_marker="$case_dir/fleet-started"
  git_record="$case_dir/git-after-start"
  mkdir -p "$home/config"
  printf '%s\n' manual > "$home/config/backlog-backend"
  add_origin_backed_projects "$home" 3
  fakebin=$(make_fake_toolchain "$case_dir")
  fake_root=$(make_fake_fleet_sync_root "$case_dir")

  out=$(run_bootstrap_timeout_case "$home" "$fake_root" "$fakebin" __unset__ "$started_marker" "$git_record" 1)

  [ ! -s "$git_record" ] || fail "fleet sync launched before timeout scan finished: $(tr '\n' ';' < "$git_record")"
  assert_contains "$out" $'FLEET_SYNC: alpha: synced\nFLEET_SYNC: beta: skipped: no origin remote' "launch-order case should relay partial fleet-sync output before reporting its timeout"
  assert_timeout_report "$out" 20
  pass "bootstrap computes the timeout before launching fleet sync"
}

make_routine_bootstrap_fixture() {
  local case_dir=$1 fakebin root home
  root="$case_dir/root"
  home="$case_dir/home"
  fm_git_identity
  mkdir -p "$home/config" "$home/state"
  printf '%s\n' codex > "$home/config/crew-harness"
  printf '%s\n' '{"rules":[{"when":"normal work","use":{"harness":"codex"}}],"default":{"harness":"claude","effort":"low"}}' \
    > "$home/config/crew-dispatch.json"
  git init -q -b main "$root"
  {
    printf '%s\n' 'config/crew-harness'
    printf '%s\n' 'config/crew-dispatch.json'
    printf '%s\n' 'config/startup-memory-budget'
  } > "$root/.gitignore"
  printf '%s\n' 'instructions' > "$root/AGENTS.md"
  mkdir -p "$root/bin" "$root/.agents/skills"
  printf '%s\n' 'echo ok' > "$root/bin/fm-spawn.sh"
  printf '%s\n' 'skill' > "$root/.agents/skills/example.md"
  git -C "$root" add -A
  git -C "$root" commit -qm initial
  fakebin=$(make_fake_toolchain "$case_dir")
  add_real_jq "$fakebin"
  printf '%s|%s|%s\n' "$root" "$home" "$fakebin"
}

run_routine_bootstrap_fixture() {
  local shell=$1 case_dir=$2 fixture root home fakebin
  fixture=$(make_routine_bootstrap_fixture "$case_dir")
  root=${fixture%%|*}
  fixture=${fixture#*|}
  home=${fixture%%|*}
  fakebin=${fixture#*|}
  PATH="$fakebin:$BASE_PATH" FM_BACKEND=herdr FM_HOME="$home" FM_ROOT_OVERRIDE="$root" \
    "$shell" "$ROOT/bin/fm-bootstrap.sh"
}

test_routine_bootstrap_confirmations_are_silent() {
  local out
  out=$(run_routine_bootstrap_fixture bash "$TMP_ROOT/routine-silent")
  [ -z "$out" ] || fail "routine bootstrap confirmations should be silent, got: $out"
  pass "bootstrap keeps routine tasks-axi, harness, and dispatch confirmations silent"
}

test_routine_bootstrap_contract_runs_under_system_bash() {
  local out
  [ -x /bin/bash ] || { pass "bootstrap routine contract skipped without /bin/bash"; return; }
  out=$(run_routine_bootstrap_fixture /bin/bash "$TMP_ROOT/routine-bash")
  [ -z "$out" ] || fail "routine bootstrap contract should be silent under /bin/bash, got: $out"
  pass "bootstrap routine contract runs under system /bin/bash"
}

# FM_BOOTSTRAP_NETWORK splits one bootstrap run into its local and network
# halves so a session start can compose its digest from the local half alone and
# run the network half concurrently. The property that has to hold is that the
# split is a PARTITION: `skip` plus `only` together do exactly what `all` does,
# with no step dropped and no step run twice.
test_network_phase_partitions_the_run() {
  local case_dir fakebin all_out skip_out only_out combined phase_path gh_calls
  case_dir="$TMP_ROOT/network-phase"
  mkdir -p "$case_dir/home/config"
  printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
  fakebin=$(make_fake_toolchain "$case_dir")
  # Break the two diagnostics that stand for the two halves: a local tool floor
  # and the network GitHub-auth probe.
  rm -f "$fakebin/node"
  cat > "$fakebin/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FM_TEST_GH_CALLS:-/dev/null}"
exit 1
SH
  chmod +x "$fakebin/gh"
  phase_path="$fakebin:$(fm_test_base_path_sans "$BASE_PATH" node)"

  all_out=$(PATH="$phase_path" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$all_out" "MISSING: node (install:" "the unsplit run lost its local diagnostic"
  assert_contains "$all_out" "NEEDS_GH_AUTH" "the unsplit run lost its network diagnostic"

  skip_out=$(PATH="$phase_path" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    FM_BOOTSTRAP_NETWORK=skip "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$skip_out" "MISSING: node (install:" "the local half lost its own diagnostic"
  assert_not_contains "$skip_out" "NEEDS_GH_AUTH" "the local half still made a network call"

  only_out=$(PATH="$phase_path" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    FM_BOOTSTRAP_NETWORK=only "$ROOT/bin/fm-bootstrap.sh")
  assert_contains "$only_out" "NEEDS_GH_AUTH" "the network half lost its own diagnostic"
  assert_not_contains "$only_out" "MISSING: node" "the network half repeated the local half's work"

  combined=$(printf '%s\n%s\n' "$skip_out" "$only_out" | LC_ALL=C sort)
  [ "$combined" = "$(printf '%s\n' "$all_out" | LC_ALL=C sort)" ] \
    || fail "skip + only is not the same set of findings as an unsplit run"$'\n'"all:      $all_out"$'\n'"skip:     $skip_out"$'\n'"only:     $only_out"

  # A typo must never silently drop a safety sweep, so anything unrecognized
  # resolves to the complete run.
  [ "$(PATH="$phase_path" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    FM_BOOTSTRAP_NETWORK=sikp "$ROOT/bin/fm-bootstrap.sh")" = "$all_out" ] \
    || fail "an unrecognized FM_BOOTSTRAP_NETWORK value did not fall back to the complete run"
  pass "bootstrap: FM_BOOTSTRAP_NETWORK partitions one run into local and network halves"

  mkdir -p "$case_dir/blocked" "$case_dir/home/state" "$case_dir/home/data"
  printf 'die "blocked\n";\n' > "$case_dir/blocked/Cwd.pm"
  printf '%s\n' '- local [local-only] - fixture' > "$case_dir/home/data/projects.md"
  fm_write_meta "$case_dir/home/state/in-flight.meta" 'kind=ship' 'mode=direct-PR'
  gh_calls="$case_dir/gh.calls"
  run_with_cwd_blocked() {
    PATH="$phase_path" PERL5LIB="$case_dir/blocked" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
      FM_TEST_GH_CALLS="$gh_calls" FM_BOOTSTRAP_NETWORK="$1" "$ROOT/bin/fm-bootstrap.sh" 2>&1
  }
  all_out=$(run_with_cwd_blocked all) || fail "unsplit bootstrap failed with Cwd blocked: $all_out"
  skip_out=$(run_with_cwd_blocked skip) || fail "local bootstrap failed with Cwd blocked: $skip_out"
  only_out=$(run_with_cwd_blocked only) || fail "network bootstrap failed with Cwd blocked: $only_out"
  assert_equals "NEEDS_GH_AUTH" "$only_out" "network-only bootstrap should report expired authentication"
  assert_contains "$(printf '%s\n' "$skip_out" | head -n 1)" 'MISSING: perl modules Cwd' \
    "local bootstrap must report Perl readiness before other diagnostics"
  assert_contains "$skip_out" 'MISSING: node (install:' "a Perl failure masked another local tool diagnostic"
  assert_equals 1 "$(printf '%s\n' "$skip_out" | grep -c '^MISSING: perl')" \
    "local bootstrap repeated the Perl diagnostic"
  assert_equals "$skip_out"$'\n'"$only_out" "$all_out" "failed Perl preflight broke the phase partition"
  assert_equals $'auth status\nauth status' "$(cat "$gh_calls")" \
    "a direct-PR record should select GitHub only in all and only modes"
  pass "bootstrap retains local tools and network auth diagnostics with a missing Perl module"

  : > "$gh_calls"
  fm_write_meta "$case_dir/home/state/in-flight.meta" 'kind=ship' 'mode=local-only'
  all_out=$(run_with_cwd_blocked all) || fail "unsplit local-only bootstrap failed: $all_out"
  only_out=$(run_with_cwd_blocked only) || fail "network-only bootstrap for a local task failed: $only_out"
  assert_equals "$skip_out" "$all_out" "a local-only record changed the local diagnostics"
  assert_equals "" "$only_out" "network-only bootstrap reported a problem for a local-only record"
  [ ! -s "$gh_calls" ] || fail "a missing Perl module forced a GitHub call for a local-only task"
  pass "bootstrap leaves GitHub inactive for local-only tasks with a missing Perl module"
}

test_network_sweeps_recheck_lock_ownership() {
  local case_dir fakebin fake_root marker out
  case_dir="$TMP_ROOT/network-lock-handoff"
  mkdir -p "$case_dir/home/config" "$case_dir/home/projects" "$case_dir/home/state"
  printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
  printf '222222\n' > "$case_dir/home/state/.lock"
  fakebin=$(make_fake_toolchain "$case_dir")
  fake_root="$case_dir/root"
  marker="$case_dir/fleet-sync.started"
  mkdir -p "$fake_root/bin"
  cat > "$fake_root/bin/fm-fleet-sync.sh" <<'SH'
#!/usr/bin/env bash
: > "${FM_FAKE_FLEET_SYNC_STARTED_MARKER:?}"
SH
  chmod +x "$fake_root/bin/fm-fleet-sync.sh"

  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$fake_root" \
    FM_BOOTSTRAP_NETWORK=only \
    FM_BOOTSTRAP_NETWORK_LOCK_PID=111111 FM_FAKE_FLEET_SYNC_STARTED_MARKER="$marker" \
    "$ROOT/bin/fm-bootstrap.sh")
  assert_absent "$marker" "a stale worker refreshed project clones after lock handoff"
  assert_contains "$out" "changed before project clone refresh" \
    "the stale worker did not report the refused clone refresh"
  pass "bootstrap: every deferred mutating sweep rechecks fleet-lock ownership"
}

# The verdict costs three subprocesses, so a caller that already has it can hand
# it over - but only one hop, and never onward into a spawned agent's
# environment, where it could outlive a tasks-axi upgrade.
# assert_timing_record <log> <scope> <name> <detail> <msg>: one bin/fm-timing-lib.sh
# record with exactly these fields must exist. Field-exact rather than a substring
# match, so a detail that landed in the wrong column cannot pass.
assert_timing_record() {
  local log=$1 scope=$2 name=$3 detail=$4 msg=$5
  awk -F'\t' -v s="$scope" -v n="$name" -v d="$detail" '
    $1 == "v1" && $2 == s && $3 == n && $6 == d { found = 1 }
    END { exit found ? 0 : 1 }
  ' "$log" || fail "$msg"$'\n'"$(cat "$log")"
}

# The deferred network stage publishes ONE started/finished pair, so a slow run
# used to be unattributable without re-running it by hand. These are the records
# that make it attributable, and they must come from the real sweeps rather than
# a stand-in: what is being pinned is that each network owner is actually wrapped.
# bin/fm-timing-lib.sh stays inert unless FM_TIMING_LOG names a file, so an
# ordinary bootstrap run is unaffected either way, which is asserted here too.
test_network_phases_record_per_step_elapsed_times() {
  local case_dir fakebin log fields
  case_dir="$TMP_ROOT/network-timings"
  mkdir -p "$case_dir/home/config" "$case_dir/home/state" "$case_dir/home/data" "$case_dir/home/projects"
  printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
  printf '%s\n' $$ > "$case_dir/home/state/.lock"
  fakebin=$(make_fake_toolchain "$case_dir")
  # A real clone with a real origin, so fm-fleet-sync.sh genuinely iterates it.
  fm_git_init_commit "$case_dir/home/projects/alpha"
  fm_git_add_origin "$case_dir/home/projects/alpha" "$case_dir/alpha-origin"

  log="$case_dir/timings.tsv"
  PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$ROOT" \
    FM_BOOTSTRAP_NETWORK=only \
    FM_BOOTSTRAP_NETWORK_LOCK_PID=$$ FM_TIMING_LOG="$log" FM_TIMING_EPOCH_MS=0 \
    "$ROOT/bin/fm-bootstrap.sh" >/dev/null 2>&1

  assert_present "$log" "the network phase recorded no elapsed times at all"
  assert_timing_record "$log" phase gh-auth '' "the GitHub auth probe was not timed"
  assert_timing_record "$log" phase fleet-sync '' "the project clone refresh was not timed"
  assert_timing_record "$log" clone sync alpha \
    "the clone refresh was not attributed to the individual clone it refreshed"

  # Every record carries a start offset and an elapsed time, both numeric, so the
  # artifact can be read as a timeline rather than a bag of durations.
  fields=$(awk -F'\t' '$4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+$/ { n++ } END { print n+0 }' "$log")
  [ "$fields" = "$(grep -c . "$log")" ] \
    || fail "some records lack a numeric start offset and elapsed time: $(cat "$log")"

  # And an ordinary run - the local half, or any caller that never asked for
  # timings - writes nothing anywhere.
  rm -f "$log"
  PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$ROOT" \
    FM_BOOTSTRAP_NETWORK=only \
    FM_BOOTSTRAP_NETWORK_LOCK_PID=$$ \
    "$ROOT/bin/fm-bootstrap.sh" >/dev/null 2>&1
  assert_absent "$log" "a run that never asked for timings recorded them anyway"
  pass "bootstrap: each deferred network phase and clone records its own elapsed time"
}

test_native_queue_ignores_external_compatibility_verdicts() {
  local case_dir fakebin log out verdict
  case_dir="$TMP_ROOT/tasks-axi-handoff"
  mkdir -p "$case_dir/home/config"
  fakebin=$(make_fake_toolchain "$case_dir")
  log="$case_dir/tasks-axi.log"
  cat > "$fakebin/tasks-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FM_FAKE_TASKS_AXI_LOG:?}"
exit 97
SH
  chmod +x "$fakebin/tasks-axi"
  for verdict in '' 0 1 yes; do
    : > "$log"
    out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
      FM_FAKE_TASKS_AXI_LOG="$log" \
      FM_TASKS_AXI_COMPATIBLE="$verdict" "$ROOT/bin/fm-bootstrap.sh") || fail "native bootstrap failed"
    assert_not_contains "$out" 'MISSING: tasks-axi' 'external compatibility verdict affected native availability'
    assert_not_contains "$out" 'MISSING: native queue' 'legacy verdict hid the available native queue'
    [ ! -s "$log" ] || fail "native bootstrap executed an external queue probe"
  done
  pass "bootstrap ignores external compatibility verdicts without running that tool"
}

test_failed_launch_recovery_does_not_start_backlog_items() {
  local case_dir home fakebin kind out row
  case_dir="$TMP_ROOT/failed-launch-recovery"
  home="$case_dir/home"
  mkdir -p "$home/config" "$home/data" "$home/state"
  printf '%s\n' herdr > "$home/config/backend"
  fm_test_tasks_toml "$home/.tasks.toml"
  fakebin=$(make_fake_toolchain "$case_dir")
  for kind in ship scout; do
    fm_write_meta "$home/state/recovery-$kind.meta" "kind=$kind" 'cleanup_recovery=orca'
  done
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_DATA_OVERRIDE="$home/missing-data" FM_BOOTSTRAP_NETWORK=skip \
    FM_QUEUE_TEST_CLI='' "$ROOT/bin/fm-bootstrap.sh" 2>&1) \
    || fail "failed-launch recovery incorrectly required backlog access: $out"

  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$home/data/backlog.md"
  for kind in ship scout; do
    "$ROOT/bin/fm-queue.py" add "recovery-$kind" "failed $kind launch" \
      --kind "$kind" --file "$home/data/backlog.md" >/dev/null || fail "could not seed recovery item"
  done
  "$ROOT/bin/fm-queue.py" add ordinary-ship 'launched worker' \
    --kind ship --file "$home/data/backlog.md" >/dev/null || fail "could not seed ordinary item"
  fm_write_meta "$home/state/ordinary-ship.meta" 'kind=ship'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_BOOTSTRAP_NETWORK=skip FM_QUEUE_TEST_CLI='' "$ROOT/bin/fm-bootstrap.sh" 2>&1) \
    || fail "mixed worker recovery failed: $out"
  for kind in ship scout; do
    row=$("$ROOT/bin/fm-queue.py" show "recovery-$kind" --file "$home/data/backlog.md")
    assert_contains "$row" 'state: queued' "failed $kind launch was advanced to In flight"
    assert_present "$home/state/recovery-$kind.meta" "recovery record was removed"
  done
  row=$("$ROOT/bin/fm-queue.py" show ordinary-ship --file "$home/data/backlog.md")
  assert_contains "$row" 'state: in_flight' 'ordinary worker was not reconciled'
  pass "bootstrap excludes failed-launch recovery from backlog gating and reconciliation"
}

test_crew_dispatch_active_rules_are_verbose_bootstrap_info() {
  local case_dir fakebin out expect
  case_dir="$TMP_ROOT/dispatch-active"
  mkdir -p "$case_dir/home/config"
  printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
  printf '%s\n' '{"rules":[{"when":"fresh news","use":{"harness":"agy"},"why":"current context"},{"when":"big feature","use":[{"harness":"claude","model":"claude-sonnet-5","effort":"high"},{"harness":"codex","model":"gpt-5.5","effort":"high"}]},{"when":"legacy feature","use":[{"harness":"claude"},{"harness":"codex"}],"select":"quota-balanced"}],"default":[{"harness":"pi","model":"anthropic/claude-sonnet-5","effort":"high"},{"harness":"agy","model":"gemini-3.8-flash-high","effort":"high"}]}' > "$case_dir/home/config/crew-dispatch.json"
  fakebin=$(make_fake_toolchain "$case_dir")
  add_real_jq "$fakebin"

  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    "$ROOT/bin/fm-bootstrap.sh")
  [ -z "$out" ] || fail "active dispatch profile should be silent by default, got: $out"

  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    FM_BOOTSTRAP_VERBOSE_FACTS=1 "$ROOT/bin/fm-bootstrap.sh")

  expect=$'BOOTSTRAP_INFO: crew dispatch active config/crew-dispatch.json\nBOOTSTRAP_INFO: crew dispatch rule: fresh news -> agy\nBOOTSTRAP_INFO: crew dispatch rule: big feature -> quota-balanced[claude/claude-sonnet-5/high, codex/gpt-5.5/high]\nBOOTSTRAP_INFO: crew dispatch rule: legacy feature -> quota-balanced[claude, codex]\nBOOTSTRAP_INFO: crew dispatch default: quota-balanced[pi/anthropic/claude-sonnet-5/high, agy/gemini-3.8-flash-high/high]'
  [ "$out" = "$expect" ] || fail "active dispatch verbose info block mismatch"$'\n'"expected: $expect"$'\n'"actual:   $out"
  pass "bootstrap surfaces active crew-dispatch rules only as verbose BOOTSTRAP_INFO"
}

test_crew_dispatch_validation() {
  local label body expect mode case_dir fakebin out n
  n=0
  while IFS='^' read -r label body mode expect; do
    [ -n "$label" ] || continue
    n=$((n + 1))
    case_dir="$TMP_ROOT/dispatch-$n"
    mkdir -p "$case_dir/home/config"
    printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
    printf '%s\n' "$body" > "$case_dir/home/config/crew-dispatch.json"
    fakebin=$(make_fake_toolchain "$case_dir")
    add_real_jq "$fakebin"
    out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
      "$ROOT/bin/fm-bootstrap.sh")
    case "$mode" in
      empty)
        [ -z "$out" ] || fail "$label: expected silence, got: $out" ;;
      exact)
        [ "$out" = "$expect" ] || fail "$label: expected '$expect', got: $out" ;;
      grep)
        printf '%s\n' "$out" | grep -Fx "$expect" >/dev/null || fail "$label: missing '$expect' (got: $out)" ;;
    esac
  done <<'ROWS'
malformed dispatch config is flagged^{"rules":[^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - malformed JSON
unverified dispatch harness is flagged^{"rules":[{"when":"anything","use":{"harness":"spaceship"}}],"default":{"harness":"codex"}}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unverified harness: spaceship
codex Luna max effort is accepted^{"rules":[{"when":"big feature","use":{"harness":"codex","model":"gpt-5.6-luna","effort":"max"}}]}^empty^
codex unsupported model max effort is flagged^{"rules":[{"when":"big feature","use":{"harness":"codex","model":"gpt-5","effort":"max"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - invalid effort: codex:max
removed grok harness is flagged^{"rules":[{"when":"deep current work","use":{"harness":"grok"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unverified harness: grok
removed cursor harness is flagged^{"rules":[{"when":"cursor work","use":{"harness":"cursor"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unverified harness: cursor
removed opencode harness is flagged^{"rules":[{"when":"opencode work","use":{"harness":"opencode"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unverified harness: opencode
removed kimi harness is flagged^{"rules":[{"when":"kimi work","use":{"harness":"kimi"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unverified harness: kimi
removed gemini harness is flagged^{"rules":[{"when":"gemini work","use":{"harness":"gemini"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unverified harness: gemini
removed muse harness is flagged^{"rules":[{"when":"muse work","use":{"harness":"muse"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unverified harness: muse
removed rovo harness is flagged^{"rules":[{"when":"rovo work","use":{"harness":"rovo"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unverified harness: rovo
removed devin harness is flagged^{"rules":[{"when":"devin work","use":{"harness":"devin"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unverified harness: devin
native pi ultra is accepted^{"rules":[],"default":{"harness":"pi","model":"codex-native/gpt-6-astra","effort":"ultra","provider":"codex"}}^empty^
ordinary pi ultra is refused^{"default":{"harness":"pi","model":"openai-codex/gpt-6-astra","effort":"ultra","provider":"codex"}}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - invalid effort: pi:ultra
missing native model ultra is refused^{"default":{"harness":"pi","effort":"ultra","provider":"codex"}}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - invalid effort: pi:ultra
empty native model ultra is refused^{"default":{"harness":"pi","model":"codex-native/","effort":"ultra","provider":"codex"}}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - invalid effort: pi:ultra
codex harness ultra is refused^{"default":{"harness":"codex","model":"codex-native/gpt-6-astra","effort":"ultra"}}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - invalid effort: codex:ultra
pi max effort is accepted^{"rules":[{"when":"deep coding","use":{"harness":"pi","model":"openai-codex/gpt-5.6-sol","effort":"max","provider":"codex"}}]}^empty^
omp shared efforts are accepted^{"rules":[{"when":"omp low","use":{"harness":"omp","effort":"low"}},{"when":"omp high","use":{"harness":"omp","effort":"high"}},{"when":"omp xhigh","use":{"harness":"omp","effort":"xhigh"}}]}^empty^
agy model profile is accepted^{"rules":[{"when":"agy work","use":{"harness":"agy","model":"gemini-3.8-flash-high"}}]}^empty^
agy low medium high efforts are accepted^{"rules":[{"when":"agy low","use":{"harness":"agy","effort":"low"}},{"when":"agy medium","use":{"harness":"agy","effort":"medium"}},{"when":"agy high","use":{"harness":"agy","effort":"high"}}]}^empty^
unsupported agy xhigh effort is flagged^{"rules":[{"when":"agy xhigh","use":{"harness":"agy","effort":"xhigh"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - invalid effort: agy:xhigh
unsupported agy max effort is flagged^{"rules":[{"when":"agy max","use":{"harness":"agy","effort":"max"}}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - invalid effort: agy:max
array use with quota-balanced is accepted^{"rules":[{"when":"big feature","use":[{"harness":"claude","model":"claude-sonnet-5","effort":"high"},{"harness":"codex","model":"gpt-5.5","effort":"high"}],"select":"quota-balanced"}]}^empty^
array use without select is accepted^{"rules":[{"when":"big feature","use":[{"harness":"claude"},{"harness":"codex"}]}]}^empty^
one-element array use is accepted^{"rules":[{"when":"focused feature","use":[{"harness":"claude"}]}]}^empty^
default array is accepted^{"default":[{"harness":"pi","model":"anthropic/claude-sonnet-5"},{"harness":"agy"}]}^empty^
provider-less multi-provider profile remains accepted without opt-in^{"rules":[{"when":"cross-provider work","use":{"harness":"omp","model":"openai-codex/gpt-5.6-sol"}}],"default":{"harness":"pi","model":"anthropic/claude-sonnet-5"}}^empty^
one-element default array is accepted^{"default":[{"harness":"codex"}]}^empty^
empty array use is flagged^{"rules":[{"when":"big feature","use":[]}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - each rule needs at least one use profile
array profile without harness is flagged^{"rules":[{"when":"big feature","use":[{"model":"gpt-5.5"}]}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - each use profile needs harness
array profile with malformed model is flagged^{"rules":[{"when":"big feature","use":[{"harness":"codex","model":5}]}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - use profile model and effort must be non-empty strings when present
retired dispatch-resolver fields are ignored^{"rules":[{"when":"hard design","approval":"captain","floor":{"scope":"model:fable","min_percent":20,"provider":"claude"},"use":[{"harness":"pi","model":"openai-codex/gpt-5.6-sol","provider":"codex"},{"harness":"codex","model":"gpt-5.6-sol","floor":{"scope":"all_models","min_percent":50}}]}],"default":[{"harness":"pi","model":"kimi-code/k3","provider":"kimi","floor":{"scope":"all_models","min_percent":10}}]}^empty^
rule min_confidence is accepted^{"rules":[{"when":"hard design","min_confidence":0.9,"use":{"harness":"claude"}}]}^empty^
unknown select is flagged^{"rules":[{"when":"big feature","use":[{"harness":"claude"},{"harness":"codex"}],"select":"mystery"}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - unknown select: mystery
array profile codex max without Luna model is flagged^{"rules":[{"when":"big feature","use":[{"harness":"codex","effort":"max"}]}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - invalid effort: codex:max
empty default array is flagged^{"default":[]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - default needs at least one profile
non-object default array entry is flagged^{"default":["codex"]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - each default profile must be an object
default array profile without harness is flagged^{"default":[{"model":"gpt-5.5"}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - each default profile needs harness
default array malformed effort is flagged^{"default":[{"harness":"codex","effort":3}]}^exact^CREW_DISPATCH: invalid config/crew-dispatch.json - default profile model and effort must be non-empty strings when present
ROWS

  case_dir="$TMP_ROOT/dispatch-retired-fields"
  mkdir -p "$case_dir/home/config"
  printf '%s\n' manual > "$case_dir/home/config/backlog-backend"
  fakebin=$(make_fake_toolchain "$case_dir")
  add_real_jq "$fakebin"

  printf '%s\n' '{"rules":[{"when":"legacy metadata","approval":"firstmate","floor":{"scope":"all_models","min_percent":200,"provider":"CLAUDE"},"use":{"harness":"claude","provider":"Anthropic","floor":{"scope":"all_models"}}}]}' > "$case_dir/home/config/crew-dispatch.json"
  printf '%s\n' 'TYPESAFE_API_KEY=test-key' > "$case_dir/home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    TYPESAFE_API_KEY=test-key "$ROOT/bin/fm-bootstrap.sh")
  [ -z "$out" ] || fail "retired resolver-only fields must stay inert even with a leftover key, got: $out"

  printf '%s\n' '{"default":{"harness":"agy","model":"gemini-3.8-flash-high"}}' > "$case_dir/home/config/crew-dispatch.json"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$case_dir/home" FM_ROOT_OVERRIDE="$case_dir/home" \
    "$ROOT/bin/fm-bootstrap.sh")
  [ -z "$out" ] || fail "bootstrap must accept the verified agy worker adapter, got: $out"
  pass "bootstrap validates dispatch profiles and ignores retired resolver fields"
}

test_bootstrap_reporting
test_bootstrap_checks_perl_modules
test_bootstrap_checks_perl_before_task_records
test_bootstrap_refuses_to_install_perl
test_bootstrap_requires_only_selected_workflow_tools
test_no_mistakes_min_version
test_tasks_axi_min_version
test_quota_axi_min_version
test_universal_tools_have_supported_install_instructions
test_herdr_home_requires_only_its_own_tools
test_herdr_home_gates_its_own_cli
test_herdr_install_requires_manual_action
test_unknown_backend_reports_invalid_configuration
test_removed_backend_reports_switch_instruction
test_herdr_home_requires_jq
test_fleet_sync_timeout_scales_with_origin_backed_project_count
test_fleet_sync_timeout_floor_preserves_small_fleets
test_fleet_sync_timeout_explicit_override_wins
test_fleet_sync_timeout_empty_override_uses_default
test_fleet_sync_timeout_is_computed_before_launch
test_routine_bootstrap_confirmations_are_silent
test_routine_bootstrap_contract_runs_under_system_bash
test_network_phase_partitions_the_run
test_network_sweeps_recheck_lock_ownership
test_network_phases_record_per_step_elapsed_times
test_native_queue_ignores_external_compatibility_verdicts
test_failed_launch_recovery_does_not_start_backlog_items
test_crew_dispatch_active_rules_are_verbose_bootstrap_info
test_crew_dispatch_validation
