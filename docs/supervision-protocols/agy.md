Mode: Antigravity CLI background checkpoint.

Away/quiet supervision is unsupported on an agy primary: its idle composer is `unknown`, so the daemon cannot safely deliver escalations.
Refuse `/afk` and `/quiet` with that reason and keep attended checkpoints running.

When this session owns supervision:
1. Drain first with `bin/fm-wake-drain.sh`.
   After handling all emitted wakes and reconciling open decisions and unread status lines, run the exact `--ack-through` command printed as `WAKE_ACK_REQUIRED`.
2. First cycle: run `bin/fm-watch-checkpoint.sh --seconds 180` as its own agy `run_command` call with `WaitMsBeforeAsync: 1000`, `NotificationTimeoutSeconds: 300`, and `IsDaemon: false`.
   When agy says the task is running in the background, end the turn silently and let its completion notification wake you.
3. Ordinary wake: drain first, then read the background task result if needed.
   A quiet `checkpoint:` with exit 124 means the wait reached its bound.
   Drain and handle any queued work, then start the next checkpoint only if supervision is still required.
4. On a failure, drain first and inspect the failure before starting a replacement.
   If the preceding checkpoint is still running, let it finish.
5. Never use shell `&`, pipe or bundle the checkpoint, or use a daemon task for it.

The workspace Stop hook gives the lock owner one recovery turn when work needs supervision and there is no live watcher.
The checkpoint uses the same bounded watcher wait as Codex.
Antigravity's own terminal-tool completion notification delivers the wake in the interactive TUI.
