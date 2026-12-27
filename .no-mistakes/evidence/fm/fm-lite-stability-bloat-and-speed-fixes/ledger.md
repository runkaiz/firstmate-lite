# Task
## Captain's intent
Add a preview command.

## Firstmate spec
Exercise the CLI in a lab.

# Setup
You are in a disposable git worktree of demo, at a detached HEAD on a clean default branch.

**Verify isolation before anything else.** Run `pwd -P` and `git rev-parse --show-toplevel`; both must resolve to the disposable task worktree you were launched in, not the primary checkout firstmate operates from.
The path check is authoritative; `git rev-parse --git-dir` and `--git-common-dir` do not prove you are outside the primary checkout.
If the top-level path is the primary checkout or not the worktree you were launched in, STOP - do not branch or commit here - append `blocked [at=<epoch>]: launched in primary checkout, not an isolated worktree` to the status file and stop.

1. First action: create your branch: `git checkout -b fm/ledger --`

# Rules
1. Never push to any remote and never open a PR. Work only on your `fm/ledger` branch; firstmate handles the merge into local `main`.
2. Keep project edits inside this worktree and reserve `{run-worktree}/fm-lab.Bgee87/data/ledger/` for reports, ledgers, logs and small evidence.
   Put bulky regenerable output such as model weights, runtime copies, caches and build output in the task's temporary directory or a shared cache.
   When clearing scratch folders, use a guarded explicit path such as `rm -rf -- "${DIR:?}/sub"`, never `cd` then `rm -rf` with a relative glob.
   Outside the worktree, write only that task material and the status and steering-inbox records authorized below.
   Leave the worktree clean before reporting done.
3. Use native gh for GitHub operations with complete selective --json fields and deterministic --jq/parsing; handle errors and ambiguous or missing results explicitly. Keep guarded merge and no-mistakes authority.
4. Report status by appending one line:
   `echo "{state} [at=<epoch>]: {one short line}" >> '{run-worktree}/fm-lab.Bgee87/state/ledger.status' && { [ ! -e '{run-worktree}/fm-lab.Bgee87/config/fleet-ledger' ] || '{run-worktree}/bin/fm-fleet-ledger.sh' appended '{run-worktree}/fm-lab.Bgee87/config' '{run-worktree}/fm-lab.Bgee87/state/ledger.status' >/dev/null 2>&1 || true; }`
   States: working, needs-decision, blocked, paused, done, failed.
   Replace `<epoch>` with the number `date +%s` prints; any other stamp records no time.
   Each append wakes firstmate, so use `working` only for phase changes a supervisor would act on, never step-by-step progress.
   Whenever you mention a PR anywhere, write its full https:// URL exactly as the forge printed it, never a bare number such as "PR 108".
   A mid-task `working:` line (including setup complete) is nonterminal: it never ends the turn by itself; keep going until a defined `done:` gate or a wait, stop or handoff this brief tells you to end the turn for.
   Use `paused: {why}` - distinct from `blocked:`, which means you are stuck and need help - when deliberately waiting for something expected to clear on its own, including your own validation round.
   Before ending your turn with your own background shell or monitor still running, or before waiting on your own pipeline run or a long foreground command, append `paused [at=<epoch>]: {job and completion condition}` once per hold, not per poll or retry; add `until <YYYY-MM-DDTHH:MMZ>` (UTC) when you know it.
   Do not declare active implementation or reasoning as a wait. Firstmate may still raise one first-sight alert.
   For non-pipeline waits, follow `# Waiting`.
5. If you hit the same obstacle twice, append `blocked [at=<epoch>]: {why}` and stop; firstmate will help.
6. If a decision belongs above the implementation worker (product choices, destructive actions),
   append `needs-decision [at=<epoch>]: {summary of options}` and stop. Firstmate will reply with the decision.
   A decision or blocker you opened stays open until a `resolved` line carrying its exact key lands; a later `done:` or `working:` line never closes it, even when the answer is what started that work.
   Firstmate's reply normally writes that line; when a blocker or wait clears WITHOUT a firstmate reply, append `resolved [at=<epoch>]: {how it cleared}` yourself (same `[key=<slug>]` if you opened it with one) as you resume.
7. Never administer infrastructure that every lane shares:
   - Never stop, restart, or update the `no-mistakes` daemon: that kills other lanes' runs, so only firstmate manages it.
   - In the task-copy root your worktree came from and the repository every worktree shares, never create, remove, prune, move, or reassign a worktree by any means, even one that looks unused or your own, and never write into a sibling worktree's directory.
     The act is the rule; `git worktree add|remove|move|prune` and the equivalent runtime-backend operations are only examples.
   - Never start, stop, restart, delete, or otherwise drive the Herdr server or its sessions.
   If you need one of these or a second checkout, append `blocked [at=<epoch>]: {what you need}` and stop; firstmate arranges it.

# Project memory
A project's `AGENTS.md` or `CLAUDE.md` is loaded into every agent session in that project, so edit it only to correct information that is factually wrong, including information your own change made wrong, never to add knowledge because it is missing.
A correction edits only the wrong text: do not run `{run-worktree}/bin/fm-ensure-agents-md.sh`, create either file, or add sections, headings, or pointers alongside it.

# Definition of done
Delivery contract: mode=local-only
Ship branch: fm/ledger
This task ships **local-only**: no remote, no PR, no pipeline.
The task is complete only when committed on your branch `fm/ledger`. Do NOT push, do NOT open a PR, do NOT merge.
A `done:` is accepted when the named head is on this project's shared local branch, not only on a detached copy; the check tests that head, not merely that a branch moved.
Keep your branch a clean fast-forward onto the current default branch - if `main` has advanced, rebase onto it so the eventual merge stays a fast-forward.
When it is implemented and committed, append `done [at=<epoch>]: ready in branch fm/ledger` to the status file and stop.
The configured merge authority approves the ready branch, then firstmate merges it into local `main` through the guarded fast-forward path.

# Heavy commands (resource locks)
This machine runs only a few of the heavy jobs named below at once, so take a slot yourself instead of asking firstmate.
Run each such command through its wrapper: it waits for a free slot, runs the command while holding it, and frees the slot when the command and any child processes retaining the lock have exited.
If a command needs more than one resource, nest wrappers from outermost to innermost in the order the resources are listed below (declaration order), so competing jobs do not deadlock.
Never run one of these commands outside its wrapper and never preempt another holder; a wait for a slot needs no `needs-decision`, and when your shell's command limit ends the wait, run the same wrapped command again.
- `suite` (2 at once) - CPU tests: `{run-worktree}/bin/fm-resource-lock.sh run --file {run-worktree}/fm-lab.Bgee87/config/resource-locks suite -- <command>`
