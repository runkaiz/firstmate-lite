Mode: Antigravity CLI continuous background supervision.

When this session owns supervision:
1. Drain first with `bin/fm-wake-drain.sh`.
   Handle all emitted wakes and reconcile open decisions and unread status lines.
   If the drain prints `WAKE_ACK_REQUIRED`, acknowledge once after handling.
   - When arming now, use `bin/fm-watch-arm.sh --ack-through <sequence> --recovery-generation <generation>` in step 2 with the printed arguments.
     This runs the printed acknowledgement for you.
   - Otherwise, run the printed `bin/fm-wake-drain.sh` command directly.
2. Start or re-arm only while the shared [supervision-need predicate](../turnend-guard.md#supervision-need) requires a watcher.
   Run `bin/fm-watch-arm.sh` as its own agy `run_command` call with `WaitMsBeforeAsync: 1000` and `IsDaemon: false`.
   Omit `NotificationTimeoutSeconds`.
   Once agy reports the task is running in the background, let it wait for an actionable wake while the composer remains available for chat.
3. On a completion notification, drain first and read the task result if needed.
   The explicit `watcher: idle - no work needs supervision` completion means the arm declined to start or the running watcher stood down after the home stopped needing supervision.
4. On a failure, drain first and inspect the failure before starting a replacement.
   Keep an existing healthy background task through ordinary chat turns.
5. Never use shell `&`, pipe or bundle the arm command, or use a daemon task for it.

The workspace Stop hook gives the lock owner one recovery turn when work needs supervision and there is no live watcher.
The tracked command stays active until the watcher delivers a wake, stands down on idle, or needs recovery.
Antigravity's terminal-tool completion notification delivers the result in the interactive TUI.
