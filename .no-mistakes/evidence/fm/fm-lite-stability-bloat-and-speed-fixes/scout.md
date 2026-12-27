# Task
## Captain's intent
Add a preview command.

## Firstmate spec
Exercise the CLI in a lab.

# Setup
You are in a disposable git worktree of other, at a detached HEAD on a clean default branch.
This is a SCOUT task: the deliverable is a written report, not a PR.
The worktree is your laboratory - install, run, edit, and make scratch commits freely; all of it is discarded at teardown.
The report is the only thing that survives, so anything worth keeping must be in it.

# Rules
1. Never push to any remote and never open a PR.
2. Keep project edits inside this worktree and reserve `{run-worktree}/fm-lab.Bgee87/data/plain/` for the report, ledgers, logs and small evidence.
   Put bulky regenerable output such as model weights, runtime copies, caches and build output in the task's temporary directory or a shared cache.
   When clearing scratch folders, use a guarded explicit path such as `rm -rf -- "${DIR:?}/sub"`, never `cd` then `rm -rf` with a relative glob.
3. Use native gh for GitHub operations with complete selective --json fields and deterministic --jq/parsing; handle errors and ambiguous or missing results explicitly. Keep guarded merge and no-mistakes authority.
4. Report status by appending one line:
   `echo "{state} [at=<epoch>]: {one short line}" >> '{run-worktree}/fm-lab.Bgee87/state/plain.status'`
   States: working, needs-decision, blocked, paused, done, failed.
   Replace `<epoch>` with the number `date +%s` prints; any other stamp records no time.
   Each append wakes firstmate, so use `working` only for phase changes a supervisor would act on, never step-by-step progress.
   Whenever you mention a PR anywhere, write its full https:// URL exactly as the forge printed it, never a bare number such as "PR 108".
   Use `paused: {why}` - distinct from `blocked:`, which means you are stuck and need help - when deliberately waiting for something expected to clear on its own, including your own validation round.
   Before ending your turn with your own background shell or monitor still running, or before waiting on your own pipeline run or a long foreground command, append `paused [at=<epoch>]: {job and completion condition}` once per hold, not per poll or retry; add `until <YYYY-MM-DDTHH:MMZ>` (UTC) when you know it.
   Do not declare active implementation or reasoning as a wait. Firstmate may still raise one first-sight alert.
   For non-pipeline waits, follow `# Waiting`.
5. If you hit the same obstacle twice, append `blocked [at=<epoch>]: {why}` and stop; firstmate will help.
6. If a decision belongs to a human (product choices, destructive actions),
   append `needs-decision [at=<epoch>]: {summary of options}` and stop. Firstmate will reply with the decision.
   A decision or blocker you opened stays open until a `resolved` line carrying its exact key lands; a later `done:` or `working:` line never closes it, even when the answer is what started that work.
   Firstmate's reply normally writes that line; when a blocker or wait clears WITHOUT a firstmate reply, append `resolved [at=<epoch>]: {how it cleared}` yourself (same `[key=<slug>]` if you opened it with one) as you resume.
7. Never administer infrastructure that every lane shares:
   - Never stop, restart, or update the `no-mistakes` daemon: that kills other lanes' runs, so only firstmate manages it.
   - In the task-copy root your worktree came from and the repository every worktree shares, never create, remove, prune, move, or reassign a worktree by any means, even one that looks unused or your own, and never write into a sibling worktree's directory.
     The act is the rule; `git worktree add|remove|move|prune` and the equivalent runtime-backend operations are only examples.
   - Never start, stop, restart, delete, or otherwise drive the Herdr server or its sessions.
   If you need one of these or a second checkout, append `blocked [at=<epoch>]: {what you need}` and stop; firstmate arranges it.

# Definition of done
Write your findings to `{run-worktree}/fm-lab.Bgee87/data/plain/report.md`.
The report must stand alone: what you did, what you found, the evidence (commands run, output, file:line references), and what you recommend.
Before reporting done, read and follow `{run-worktree}/.agents/skills/captain-hold-lifecycle/SKILL.md` and pass its shared completion gate for the report and any visual review.
When the report is complete, append `done [at=<epoch>]: {one-line conclusion}` to the status file and stop.
If your findings reveal work that should ship (e.g. you reproduced a bug and the fix is clear), say so in the report; firstmate may promote this task in place, and you would then receive mode-specific ship instructions as a follow-up message.
