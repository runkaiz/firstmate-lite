Mode: Unknown harness fallback.

This primary harness does not have a verified watcher wake adapter.
Follow the generic supervision contract in `AGENTS.md`.
On the first cycle and each wake, drain, handle all emitted wakes and reconcile open decisions and unread status lines.
Repeat the verified wait only while supervision is required.
Use `bin/fm-watch-arm.sh` only when the harness has a tracked background mechanism that survives the tool call and notifies the model on process exit.
Use a bounded foreground wait over `bin/fm-watch.sh` when that wake mechanism is not verified.
If the drain prints `WAKE_ACK_REQUIRED`, acknowledge once after handling.
- When starting a tracked background wait now, use `bin/fm-watch-arm.sh --ack-through <sequence> --recovery-generation <generation>` with the printed arguments.
  This runs the printed acknowledgement for you.
- Otherwise, run the printed `bin/fm-wake-drain.sh` command directly before a foreground wait or stopping.

Before acknowledgement, interruption leaves the work durable for idempotent re-handling.
Never use shell `&` for watcher supervision.
Failure or missing cycle only: inspect the failure and restore the same verified wait shape.

Record new verification evidence before promoting an unknown harness to a named snippet.
