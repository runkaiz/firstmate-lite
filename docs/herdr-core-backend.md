# Herdr Core workers and dashboard

Use this opt-in backend for headless Claude, Codex, Pi, OMP and AGY workers on a Linux host with local process inspection.
A second computer can display the same fleet by reading the dashboard on that host.
See [configuration](configuration.md#backend-selection-order) for selection and [runtime verification](verification/runtime-backends.md#herdr-core) for tested versions and limits.

## Setup

1. Install `herdr-core` 0.1.23 or newer on the host with Python 3.9+, Bash and jq.
2. Start the intended local Core separately.
   Its executable must match the absolute `herdr-core` resolved on PATH.
   Workers inherit a filtered server environment, so start Core where each tool can reach its own login, such as the desktop keyring AGY reads.
   Core's launcher strips inherited `PI_CODING_AGENT_DIR`, so use a [worker account pin](configuration.md#worker-account-pin-configclaude-account-configpi-account) to select a specific Pi login.
   Core must provide generation 1 with framed attach, observer resize notifications and the required RPC methods.
3. The session defaults to `default`.
   To use another session, put its single name in the home's `config/herdr-core-session` before launching workers.
   Use the standard socket under `$XDG_RUNTIME_DIR/herdr-core` or `/run/user/<uid>/herdr-core` with a private directory.
   Clear conflicting `HC_SESSION` or `HC_SOCKET` variables.
4. Select `--backend herdr-core` for one launch or set `config/backend` for new workers in that home.
   Only the canonical launch templates for the verified tools are enabled.
   Firstmate adds `--no-daemon` to the Codex launch.
   AGY requires successful workspace trust registration before launch or relaunch.
   Firstmate passes the spawning process's resolved `HOME` to AGY so it reads the registered settings store even when Core started under a different home.
   Firstmate withholds initial input from the launch command for every harness, including OMP's positional brief and AGY's `--prompt-interactive` argument.
   It submits that input once through the empty composer after verifying the foreground worker.
   On Pi startup, Firstmate accepts the project trust dialog once if it shows the bound worktree and selects `Trust`.
   If the dialog cannot be confirmed or cleared, the launch fails with the binding retained and the brief withheld.
   Inspect the terminal, resolve the dialog and use [task control](agent-control.md#transactional-relaunch) to relaunch with a progress note.
   Clearing the dialog alone does not submit the brief.
   Keep custom commands on [legacy Herdr](herdr-backend.md).

Changing the selection leaves existing workers on their recorded backend.
To roll back, select `herdr` for new launches and keep the Core session and socket available until its workers finish.
Never stop a shared server to clean up a worker.

## Ownership and supervision

The adapter uses a private one-shot launcher, with no parent, notification, keep, automatic removal or desktop placement.
Avoid adopting or parking a worker in a desktop tab.
Firstmate requires a labels object with the original `fm.home`, `fm.task` and `fm.token` values.
After launch, the only optional label is Herdr App's `herdr.seen`, a string of 1 to 20 ASCII digits that records the last viewed turn.
A native peek can update that label and leave the terminal at a different size after the overlay closes.
Adoption, pinning, keeping the worker, an unexpected process, a pending launch or a lost holder still prevents automated control.
The physical home, task generation, Core identity, socket, address, creation time, launch token and local process evidence must agree.
Before delivery, Firstmate checks that the launcher and foreground harness are in the recorded worktree.
The token is a correlator visible to other clients of the same account.
Keep the socket local and private.

A remaining `state/<id>.hc-intent` signals an unconfirmed launch.
Inspect the matching session and task record before recovery.
A stopped socket proves nothing about surviving processes.
Relaunch reuses the isolated task copy and binds a fresh terminal only after confirming the prior worker is gone.
Cleanup removes only the exact finished record and retains task files on uncertainty.
Do not infer that detached jobs stopped when a terminal exited.

Passive reads use the visible initial paint and discard partial or changing captures.
The VT reader supports Core's repaint controls and physical rows, including styled hints and alternate screens.
Unsupported sequences refuse capture.
No scrollback is requested.
Worker-emitted OSC 7501 reports supplement process and hook evidence.
A scoped event subscription shortens the watcher's polling wait and each wake requires a fresh level check.

Ordinary steering still uses the [task inbox](../bin/fm-task-inbox-lib.sh).
After an empty composer check, Core serializes a single paste and submission with `terminal.send`.
A pending slash command or Codex dollar invocation can receive one additional Enter after settling and matching the exact command on a single styled composer row.
Pending inbox doorbells never receive an automatic Enter.
An uncertain result requires inspection before another send.
Keep Core's draft protection enabled.
The composer check and server call are separate, so avoid simultaneous editing during delivery.
Explicit keys can affect a draft.
OMP returns a submitted prompt to its composer when an interrupt lands before the first model output.
Core sends no clear key, so exit and relaunch refuse until a person clears that draft.
Use [task control](agent-control.md) for interrupts and exit.

## Read-only dashboard

On the worker host create a regular, owner-controlled `config/dashboard-homes` under the code installation.
List one to four distinct absolute physical home paths owned by the invoking user, one per line.
Each home needs real `state` and `data` directories.
The installation and home `config` directories and the allowlist file must not be symlinks.
Run `bin/fm-dashboard.sh --json` there, optionally with `FM_HOME` set to exactly one listed path.
Other Firstmate path overrides are ignored.
The helper runs no remote commands.
A remote viewer must invoke this same fixed command on the worker host and treat a disconnect as stale.

The `fm-dashboard.v1` result identifies the homes and UTC generation time.
Worker rows carry the reconciled state, context percent and elapsed seconds, with null for unavailable readings.
Only verified local Core addresses support a viewer join.
The top-level `peek_safe` flag signals support for [native peeks](#ownership-and-supervision).
Open a peek only when `peek_safe` is `true` and the worker row has `binding` set to `verified` with a non-null `address`.
Decisions identify actionable holds and unresolved worker requests by home and task.
Reviews use the local `pr.review_ready` flag from the [fleet snapshot](../bin/fm-fleet-snapshot.sh).
The dashboard does not query the forge.
Queued totals include held and dependency-blocked rows, with holds counted first.
The quota reader uses quota-axi's two-minute cache and disables credential renewal.
Lane numbers separate accounts within one response and are not stable identifiers.
Treat nulls, per-source errors and omissions as unavailable evidence.
The helper caps each row list at 128 and output below 1 MiB.
It never records a dashboard visit and uses [read-only queue observation](queue.md).
