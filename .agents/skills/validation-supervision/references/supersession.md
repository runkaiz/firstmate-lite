# Superseding a run the captain invalidated

## Abort and branch custody

Read this section before any authorized abort of an active run.
The worker cancels the active run through no-mistakes axi's supported abort command and confirms through axi status that the run has stopped before changing any code.
The worker then follows `branch_sync.next_action` from structured axi status: use axi sync's supported guarded recovery only when its code is `recover_custody`, and otherwise proceed only when structured status confirms that branch ownership is already returned and no recovery is required.

## Replacement and final validation after mid-run invalidation only

Once ownership returns, build the replacement from the correct pre-invalidation base.
Exclude the obsolete run's pipeline-fix commits and validate exactly once against the final replacement head.
