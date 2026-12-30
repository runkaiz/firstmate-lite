---
name: scout-completion
description: Load when a scout reports completion, presents a visual artifact for iteration, or is being considered for promotion to implementation.
user-invocable: false
metadata:
  internal: true
---

# Scout outcome and promotion

A completed scout must leave a self-contained report before its scratch worktree can be discarded.
Read the report's opening `## Summary` first with `bin/fm-report.sh <id>` and read the body only as needed through its `--section` or `--full`, including when an older report has no summary or the evidence is needed to resolve an open question.
Relay the findings, then use the task cleanup owner in [ship-landing](../ship-landing/SKILL.md) before recording completion and re-evaluating the queue.
A report may recommend implementation but does not authorize it.
Before treating the investigation or any visual review as complete, load `captain-hold-lifecycle`; teardown enforces that shared completion gate.
When a scout's deliverable is a visual artifact the captain will iterate on, keep the scout alive and relay the artifact's location and the scout's text summary; route the captain's feedback back through an ordinary steer.
When implementation is separately authorized, promote the existing scout through `bin/fm-promote.sh` rather than creating a duplicate task.
The promoted worker must inventory scratch state, return to a clean copy of the task's base (its recorded base branch, else the default branch), carry over only intended fix changes, create the ship branch, and follow the project's selected delivery path while leaving scratch commits and debug edits behind and turning a reproduced bug into the regression test.
