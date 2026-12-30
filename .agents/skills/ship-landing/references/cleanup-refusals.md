# Cleanup refusals and leftovers

Read this before running any proposed `--preserve-untracked` command and whenever `bin/fm-teardown.sh` refuses or is interrupted, before any further cleanup command.
The stop-and-escalate boundaries in the skill's `SKILL.md` apply throughout.

Native teardown handles the routine cases in one pass: it stops a worker whose status reads done through task control and discards recognised generated output after the retirement proofs in its header.
For any proposed `--preserve-untracked` command, inspect each listed root read-only and proceed only if every root is a task-owned generated artifact and nothing else blocks cleanup.
With proactive mode on, run the exact proposed command as part of the approved wrap-up without asking.
With it off, report the classification and exact command as the proposed next action.
The teardown script's header owns the size limit, custody check and resume.
If cleanup refuses or is interrupted, retain the task with the exact unresolved resource, refusal evidence and next safe action instead of marking wrap-up complete or repeatedly announcing unchanged idle workers.
Write that next action, including any preservation command, into the backlog item note: the retained task record and In-flight item are what a restarted session reconciles, and it resumes the action from the note rather than re-asking.
