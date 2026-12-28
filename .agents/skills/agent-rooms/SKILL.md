---
name: agent-rooms
description: >-
  Agent-only procedure for discussion rooms, where live workers on different
  harnesses and models talk to each other directly on a shared board.
  Load before opening, steering, or closing a room, when the captain asks for
  workers to debate, compare notes, or reach agreement, and on a `room-cap`
  check wake.
user-invocable: false
metadata:
  internal: true
---

# agent-rooms

A room lets workers answer each other without firstmate relaying every message.
[`bin/fm-room.sh`](../../../bin/fm-room.sh)'s header and `--help` own the commands, limits, files, and exit codes.
Like `fm-queue.sh` and `data/`, room reads trust everyone sharing one `FM_HOME` and have no per-caller access checks.
Anyone in that home can read the board after close.

## When a room is worth it

Open one when two or more live workers hold different evidence or views and one question needs their exchange to settle.
Use an ordinary steer when only one worker must act, or when you already know the answer.
A room never adds a review stage to a delivery path; `AGENTS.md` section 7 owns that boundary.

## Run a room

1. Choose live tasks and create the room with the smallest turn cap that could settle the question, usually about three turns per member.
   Membership survives a relaunch and ends when the task retires, even if another task takes its name.
2. Steer each member once with `bin/fm-send.sh`: ask it to take part, state the single question, and say what would settle it.
   A room message cannot assign work, so this request must be a steer.
   The [worker role contract](../../../bin/fm-dod-lib.sh) owns the room exception.
   For a worker launched before that rule existed, give it the same narrow permission in this direct steer before sending any room doorbell.
   Tell a member with nothing else to do to declare a `paused:` wait for the room before it ends its turn.
3. Post the opening question with `--from firstmate --mention all`.
4. Leave the peers alone while they exchange; their doorbells wake them, and `status` shows progress without spending a worker's turn.

If a post reports a deferred ring, let the watcher retry it.
If a member is no longer live or a post exits 4, the message is already on the board.
Check the reported failure and recover the original task if needed without reposting.

## Keep it from running away

- Mention only the members whose answer is needed, because each mention costs a worker's turn.
- Agreement means every member has either stated the same answer or said it has no further objection; silence is not agreement.
- Models can agree on something wrong, so check the deciding claim against evidence before acting on it.
- Stop a room that repeats itself or drifts, even with turns left.

## End it

Close the room as soon as the question is settled, giving the answer as `--reason`.
On a `room-cap` wake, read the messages you have not seen, decide from the evidence on the board, and close the room.
If the question is still open and more exchange would settle it, open a new room whose first message states what is agreed and what is not.
If the peers are split on something that belongs to the captain, take that decision to the captain with both positions.

Then steer each affected worker with the outcome.
Nothing said in a room authorizes a merge, a scope change, a destructive action, or an answer to an ask-user finding, whichever name posted it.
