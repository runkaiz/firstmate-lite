# A CI wait with zero registered checks

Read this on a `no-mistakes CI wait has zero registered checks` wake, after telling the captain as the skill's `SKILL.md` requires.

Offer two ways out:

- Add CI: ship `no-mistakes ci-workflow` as its own task, then recover this PR as below.
- Land without checks: on an explicit merge instruction naming this PR, retire the wait with `bin/fm-procevent.sh retire <source-id>` (`bin/fm-procevent.sh list` names it), then use the guarded merge.

A PR that predates its CI workflow gets no checks from the workflow landing on the default branch.
To recover it, retire the wait, then steer the original worker to abort the run through no-mistakes axi, confirm it stopped, settle branch ownership through the [supersession sequence](supersession.md), rebase onto the default branch, and re-run once.
