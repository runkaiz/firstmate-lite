# `when` and `quota` wake outcomes

Read this on a `procevent when` or `procevent quota` wake, after the durable result read and before the generic handled acknowledgement the skill's `SKILL.md` owns.

## `when`

A `when` wake carries the watch's one terminal captured outcome and may be re-announced until handled: `bin/fm-procevent-when.sh classify <result-file>` returns `fired` (relay the success and its output); `action-failed` (relay the captured error and decide recovery); `condition-error`, `never-true`, or `rejected` (the watch stopped safely without acting - report why and decide whether to re-arm); or `ambiguous` (the action was claimed but its outcome was never captured - verify its effect manually before anything else).
Every `when` outcome is terminal and the action is never retried automatically, so after handling and the generic acknowledgement, run `bin/fm-procevent-when.sh retire <name>` to clean the watch's private records before any re-arm.

## `quota`

A `quota` wake carries one terminal quota-check outcome: `bin/fm-procevent-quota.sh classify <result-file>` returns `low`, `exhausted`, `error`, or `unknown`.
Report the provider and captured quota state, decide whether the active work should continue or move, then use the generic acknowledgement.
Re-arm explicitly if continued monitoring is needed.
