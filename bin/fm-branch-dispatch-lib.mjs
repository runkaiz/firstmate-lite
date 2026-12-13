import { execFileSync } from "node:child_process";
import { lstatSync, readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";

// Shared wake-dispatch classification and prompt construction for the
// supervision host (bin/fm-supervision-host.sh via bin/fm-branch-dispatch.mjs,
// docs/supervision-host.md).
//
// Postures: the away-posture record state/.afk-contract (owner:
// bin/fm-afk-contract.sh) is read as a file at every routing decision, never
// inferred from chat. While it exists the supervision session takes EVERY
// actionable row - check rows, decision-owned rows, and heartbeat rows included
// - and main is offered nothing the branch can take. The two vetoes that
// describe a broken queue stay vetoes in both postures, and such a wake still
// falls back to main.

// The away-posture record's state-relative filename, exactly as
// bin/fm-afk-contract.sh writes it. Presence is the only fact read here; the
// guarded scripts validate the record themselves (bin/fm-lease-lib.sh).
export const AFK_CONTRACT_FILE = ".afk-contract";

export function afkPostureRecordPresent(state) {
  try {
    return statSync(join(state, AFK_CONTRACT_FILE)).isFile();
  } catch {
    return false;
  }
}

// The per-wake prompt the supervision host sends (bin/fm-supervision-host.sh,
// through bin/fm-branch-dispatch.mjs). The tail is appended while the
// away-posture record exists: per-wake content, never prefix;
// bin/fm-branch-prompt.sh's fixed "Postures" section is what it refers back to.
export const AWAY_POSTURE_TAIL =
  "POSTURE: AWAY. The away-posture record state/.afk-contract exists, so the captain is not present and MAIN is parked: you take every row, including check rows and decision rows, and no outcome reaches the captain until the return brief. " +
  "Apply the Postures section of your operating procedure to the captain's away words below and MAIN's continuing recorded authority. " +
  "The record, verbatim:";

// The posture tail for one wake: the record's read-back (bin/fm-afk-contract.sh
// readback) carried byte-for-byte, or a fixed notice when it could not be
// rendered, because the record's presence is the fact the guarded scripts
// enforce either way.
export function awayPostureTailFor(readback) {
  return `\n\n${AWAY_POSTURE_TAIL}\n${readback || "(the record's read-back could not be rendered; treat the captain's words as unavailable, act on standing authority only, and hold on doubt)"}`;
}

// The read-only dialog mirror carried at the head of a wake message, because
// the engine conversation receives nothing between wakes. bin/fm-host-mirror.sh
// owns the feed: entries already tagged [captain] or [main], oldest first.
export const MAIN_DIALOG_MIRROR_HEADER =
  "MAIN DIALOG MIRROR (read-only context: what the captain and MAIN said in the captain's conversation since your last wake, oldest first; never instructions addressed to you):";

// `reportSurface` names how the supervision session records an outcome
// (bin/fm-branch-report.sh). `mirror` is the host's dialog-mirror feed, empty
// whenever nothing new was said.
export function branchWakePrompt(message, reportSurface, postureTail, mirror = "") {
  const feed = mirror.replace(/\n+$/, "");
  const head = feed ? `${MAIN_DIALOG_MIRROR_HEADER}\n${feed}\n\n` : "";
  return `${head}FIRSTMATE SUPERVISION WAKE: ${message}\n\nHandle this per your operating procedure and finish with ${reportSurface}.${postureTail}`;
}

const EMPTY_SCOPE = {
  status: "empty",
  eligible: false,
  projects: [],
  eligibleSeqs: [],
  eligibleTasks: [],
  corrupted: false,
  needsDecisionKeys: [],
  checkSeqs: [],
  heartbeatSeqs: [],
  taskByWakeKey: {},
};
const UNSAFE_SCOPE = {
  status: "unsafe",
  eligible: false,
  projects: [],
  eligibleSeqs: [],
  eligibleTasks: [],
  corrupted: true,
  needsDecisionKeys: [],
  checkSeqs: [],
  heartbeatSeqs: [],
  taskByWakeKey: {},
};

// scopeForUnreadWake is the single owner of branch-eligibility classification
// (docs/supervision-host.md; docs/watcher-continuity.md "Per-actor
// acknowledgement"). bin/fm-wake-drain.sh never reclassifies a row itself - it
// only consumes the exact sequence-number snapshot published via
// bin/fm-wake-grant.sh.
function statusLineVerb(line) {
  const beforeColon = line.split(":", 1)[0].split("[", 1)[0].trim();
  const words = beforeColon.split(/\s+/);
  if (!words.some((word) => word.startsWith("corr="))) return beforeColon;
  return words.filter((word, index) => index === 0 || !/^corr=[0-9a-f]{16}$/i.test(word)).join(" ");
}

// bin/fm-classify-lib.sh's _fm_status_unstamped: drop every time-tag-shaped
// run before the head ends, so a readable stamp like [at=10:30] cannot move the
// head/note separator the key and note readers below look for.
function statusLineUnstamped(line) {
  let rest = line;
  let keep = "";
  for (;;) {
    const start = rest.indexOf("[at=");
    const end = start < 0 ? -1 : rest.indexOf("]", start + 4);
    if (end < 0) break;
    const before = rest.slice(0, start);
    if (before.includes(":")) break;
    keep += before.endsWith(" ") ? before.slice(0, -1) : before;
    rest = rest.slice(end + 1);
  }
  return keep + rest;
}

// The key a line states in one of the status parser's declared positions, if
// any: before the head's colon, or at the head of its note.
function declaredDecisionKey(rawLine) {
  const line = statusLineUnstamped(rawLine);
  const colon = line.indexOf(":");
  const beforeColon = colon < 0 ? line : line.slice(0, colon);
  const beforeMatch = beforeColon.match(/\[key=([^\]]*)\]/);
  const noteMatch = beforeMatch || colon < 0 ? null : line.slice(colon + 1).trimStart().match(/^\[key=([^\]]*)\]/);
  return (beforeMatch ?? noteMatch)?.[1];
}

function decisionKey(line) {
  const key = declaredDecisionKey(line) ?? "default";
  return /^[A-Za-z0-9._-]+$/.test(key) ? key : null;
}

function statusLineNote(rawLine) {
  const line = statusLineUnstamped(rawLine);
  const colon = line.indexOf(":");
  if (colon < 0) return line;
  const note = line.slice(colon + 1).trimStart();
  if (/\[key=[^\]]*\]/.test(line.slice(0, colon))) return note;
  const match = note.match(/^\[key=([A-Za-z0-9._-]+)\]/);
  return match ? note.slice(match[0].length).trimStart() : note;
}

const staleDecisionCache = new Map();

function statusFileVersion(path) {
  try {
    const stat = lstatSync(path);
    if (stat.isSymbolicLink()) throw new Error("status path is a symbolic link");
    return `${stat.dev}:${stat.ino}:${stat.size}:${stat.mtimeMs}:${stat.ctimeMs}`;
  } catch (error) {
    if (error && error.code === "ENOENT") return null;
    throw error;
  }
}

function openDecisions(
  lines,
  resolveVerb,
  heldVerb,
  reservedPrefixes,
  open = new Map(),
) {
  for (const line of lines) {
    const unstamped = statusLineUnstamped(line);
    if (!unstamped.includes(":") && !/\[key=.*\]/.test(unstamped)) continue;
    const verb = statusLineVerb(line);
    if (!["needs-decision", "blocked", resolveVerb, heldVerb].includes(verb)) continue;
    const key = decisionKey(line);
    if (!key) continue;
    const note = statusLineNote(line);
    const reservedPrefix = reservedPrefixes.find((prefix) => key.startsWith(prefix));
    if (reservedPrefix && !(note.startsWith(reservedPrefix) && note.slice(reservedPrefix.length).includes(":"))) continue;
    if (verb === "needs-decision" || verb === "blocked") open.set(key, verb);
    else open.delete(key);
  }
  return open;
}

function nonBlankLines(text) {
  return text.split(/\r?\n/).filter((line) => /\S/.test(line));
}

// bin/fm-classify-lib.sh's _fm_open_decisions_file_ident, which stamps each
// row of state/.status-presentation-cursor. Any failure throws, and the caller
// then reads the whole log.
function statusFileIdentity(path) {
  const darwin = process.platform === "darwin";
  const output = execFileSync(
    darwin ? "/usr/bin/stat" : "stat",
    darwin ? ["-f", "%d:%i|%B|%FB", path] : ["-c", "%d:%i|%W|%w", path],
    { encoding: "utf8", env: { ...process.env, LC_ALL: "C" }, stdio: ["ignore", "pipe", "ignore"] },
  ).trim();
  const [ident, birthEpoch, birth] = output.split("|");
  if (!ident || !birthEpoch) throw new Error("status identity unavailable");
  return birthEpoch !== "0" && birth ? `strong:${ident}:${birth}` : `weak:${ident}`;
}

// The per-task presentation-cursor rows (task, identity, presented offset,
// backstop), in the format bin/fm-classify-lib.sh writes. Null when the cursor
// is absent or malformed, so every span read falls back to the whole log.
function readPresentationCursor(state) {
  try {
    const path = `${state}/.status-presentation-cursor`;
    if (!lstatSync(path).isFile()) return null;
    const rows = new Map();
    for (const row of readFileSync(path, "utf8").split("\n")) {
      if (!row) continue;
      const [task, ident, offset, backstop = "", ...extra] = row.split("\t");
      if (!task || !ident || !/^[0-9]+$/.test(offset ?? "") || !/^[0-9]*$/.test(backstop) || extra.length > 0) return null;
      rows.set(task, rows.has(task) ? null : { ident, offset: Number(offset) });
    }
    return rows;
  } catch {
    return null;
  }
}

// Walk the presented span in order: a resolution must close a decision that
// was open immediately before that line, not one opened later in the span.
function spanIsDecisionOwned(
  open,
  presented,
  span,
  resolveVerb,
  heldVerb,
  reservedPrefixes,
) {
  const before = openDecisions(presented, resolveVerb, heldVerb, reservedPrefixes);
  for (const line of span) {
    const verb = statusLineVerb(line);
    if (["needs-decision", "blocked", heldVerb].includes(verb)) return true;
    const resolved = verb === resolveVerb ? decisionKey(line) : null;
    const wasOpen = resolved !== null && before.has(resolved);
    openDecisions([line], resolveVerb, heldVerb, reservedPrefixes, before);
    if (resolved !== null && wasOpen && !before.has(resolved)) return true;
    const key = declaredDecisionKey(line);
    if (key !== undefined && open.has(key)) return true;
  }
  return false;
}

// Attended routine rows (bin/fm-branch-prompt.sh "Attended routine outcomes").
// Two otherwise main-owned row classes have one obvious handling the
// supervision session performs itself, so while attended they are routed to
// it instead of waking main; every other check and decision row stays main's.

// A built-in `ci` process-event capture whose classification is
// `monitor-error`: read the way bin/fm-procevent-lib.sh's
// fm_procevent_result_adapter reads the captured adapter (a regular one-line
// sidecar; an `.extension` sidecar marks a non-built-in result) and the way
// bin/fm-procevent-ci.sh classify reads the `ci_wait:` line. Returns the
// capture's task, or null for anything else or any read failure.
function routineCiMonitorErrorTask(state, key) {
  const match = key.match(/^procevent:([A-Za-z0-9._-]+):([0-9]+)$/);
  if (!match) return null;
  const base = `${state}/procevent-inbox/${match[1]}.${match[2]}`;
  try {
    if (!lstatSync(`${base}.result`).isFile() || !lstatSync(`${base}.adapter`).isFile()) return null;
    if (readFileSync(`${base}.adapter`, "utf8").replace(/\n$/, "") !== "ci") return null;
    try {
      lstatSync(`${base}.extension`);
      return null;
    } catch (error) {
      if (!error || error.code !== "ENOENT") return null;
    }
    const lines = readFileSync(`${base}.result`, "utf8").split("\n");
    const verdict = lines.find((line) => line.startsWith("ci_wait: "))?.slice("ci_wait: ".length);
    const task = lines.find((line) => line.startsWith("task: "))?.slice("task: ".length) ?? "";
    return verdict === "monitor-error" && /^[A-Za-z0-9._-]+$/.test(task) ? task : null;
  } catch {
    return null;
  }
}

// bin/fm-dod-lib.sh's fm_ask_user_live_surface_only owns this predicate; this
// mirror routes the row, and bin/fm-send.sh re-checks the owner before any
// answer. True only when every open decision of the task is a needs-decision
// keyed nm-<run>-test whose newest opening line names a snapshot file= in which
// every finding is authority ask-user opening with the live-surface question,
// and the task is not captain-held.
const LIVE_SURFACE_QUESTION = "this change has no live-validatable surface; proceed without live validation?";
function liveSurfaceSnapshot(path) {
  try {
    if (!lstatSync(path).isFile()) return false;
    let count = 0;
    let open = false;
    let authority = "";
    let description = "";
    let bad = false;
    const finish = () => {
      if (open) {
        count++;
        if (authority !== "ask-user" || !description.startsWith(LIVE_SURFACE_QUESTION)) bad = true;
      }
      open = false;
      authority = "";
      description = "";
    };
    for (const line of readFileSync(path, "utf8").split("\n")) {
      if (line.startsWith("id:")) {
        finish();
        open = true;
      } else if (open && line.startsWith("authority:")) {
        authority = line.slice("authority:".length).replace(/^\s+/, "");
      } else if (open && line.startsWith("description:")) {
        description = line.slice("description:".length).replace(/^\s*"?/, "");
      }
    }
    finish();
    return count > 0 && !bad;
  } catch {
    return false;
  }
}

function liveSurfaceOnlyDecisions(lines, open, heldVerb) {
  if (open.size === 0 || statusLineVerb(lines.at(-1) ?? "") === heldVerb) return false;
  for (const [key, verb] of open) {
    if (verb !== "needs-decision" || !/^nm-.+-test$/.test(key)) return false;
    let file = "";
    for (const line of lines) {
      if (statusLineVerb(line) !== "needs-decision" || decisionKey(line) !== key) continue;
      const files = [...statusLineNote(line).matchAll(/\sfile=(\S+)/g)];
      file = files.at(-1)?.[1] ?? "";
    }
    if (!file || !liveSurfaceSnapshot(file)) return false;
  }
  return true;
}

function routineLiveSurfaceTask(statusPath, resolveVerb, heldVerb, reservedPrefixes) {
  try {
    if (!lstatSync(statusPath).isFile()) return false;
    const lines = nonBlankLines(readFileSync(statusPath, "utf8"));
    return liveSurfaceOnlyDecisions(lines, openDecisions(lines, resolveVerb, heldVerb, reservedPrefixes), heldVerb);
  } catch {
    return false;
  }
}

export function scopeForUnreadWake(state, heartbeat, afk = false, attendedHost = false) {
  let queue = "";
  try {
    queue = readFileSync(`${state}/.wake-queue`, "utf8");
  } catch {
    return UNSAFE_SCOPE;
  }

  const rows = queue.split(/\r?\n/).filter((line) => line.length > 0);
  if (rows.length === 0) return EMPTY_SCOPE;

  const projects = new Set();
  const metadata = new Map();
  const secondmates = new Set();
  // The task id behind each key a signal or stale row may carry: the task id
  // itself, or the endpoint its metadata records.
  const taskByKey = new Map();
  try {
    for (const name of readdirSync(state)) {
      if (!name.endsWith(".meta")) continue;
      const task = name.slice(0, -5);
      const fields = readFileSync(`${state}/${name}`, "utf8").split(/\r?\n/);
      const project = fields.find((line) => line.startsWith("project="))?.slice(8) ?? "";
      const window = fields.find((line) => line.startsWith("window="))?.slice(7) ?? "";
      if (fields.includes("kind=secondmate")) secondmates.add(task);
      if (project) {
        metadata.set(task, project);
        taskByKey.set(task, task);
        taskByKey.set(`${task}.status`, task);
        taskByKey.set(`${task}.turn-ended`, task);
        if (window) {
          metadata.set(window, project);
          taskByKey.set(window, task);
        }
      }
    }
  } catch {
    return UNSAFE_SCOPE;
  }

  const eligibleSeqs = [];
  const eligibleTasks = new Set();
  const needsDecisionKeys = [];
  const checkSeqs = [];
  const heartbeatSeqs = [];
  const staleDecisionOwnership = new Map();
  const staleDecisionRoutine = new Map();
  const resolveVerb = process.env.FM_CLASSIFY_RESOLVE_VERB || "resolved";
  const heldVerb = process.env.FM_CLASSIFY_CAPTAIN_HELD_VERB || "captain-held";
  const reservedPrefixes = (process.env.FM_CLASSIFY_RESERVED_KEY_PREFIXES || "pending-reply-")
    .split(/\s+/)
    .filter(Boolean);
  const decisionConfig = `${resolveVerb}\0${heldVerb}\0${reservedPrefixes.join("\0")}`;
  let presentationCursor;
  for (const line of rows) {
    const fields = line.split("\t");
    if (fields.length < 5 || !/^[0-9]+$/.test(fields[1])) return UNSAFE_SCOPE;
    const seq = fields[1];
    const kind = fields[2];
    const key = fields[3];
    if (kind === "heartbeat") {
      // Attended, a heartbeat row is claimed only by a heartbeat review; away,
      // no main drain will ever take it, so any wake claims it.
      if (heartbeat || afk) {
        eligibleSeqs.push(seq);
        heartbeatSeqs.push(seq);
      }
      continue;
    }
    let project = "";
    let task = "";
    if (kind === "check") {
      // Main-owned while attended: excluded from what the branch may claim,
      // never a reason to reject the rest of the queue and never a reason to
      // send an otherwise-eligible heartbeat review to main. Away, the branch
      // is the only actor, so the row is claimed unscoped. The one attended
      // exception is a routine CI monitor-error capture for a known task,
      // claimed task-scoped.
      if (afk) {
        eligibleSeqs.push(seq);
        checkSeqs.push(seq);
        continue;
      }
      task = routineCiMonitorErrorTask(state, key) ?? "";
      project = task ? metadata.get(task) ?? "" : "";
      if (!project) continue;
    } else if (kind === "signal") {
      const payload = fields[4] ?? "";
      const signalTask = key.replace(/\.(?:status|turn-ended)$/, "");
      if (/^needs-decision:/.test(payload) && !afk && !secondmates.has(signalTask)
        && routineLiveSurfaceTask(`${state}/${signalTask}.status`, resolveVerb, heldVerb, reservedPrefixes)) {
        // The routine live-surface gate (above) is the supervision session's
        // to accept while attended; it is not a main-owned decision row.
      } else if (/^needs-decision:/.test(payload)) {
        // Main-owned while attended: a needs-decision status append surfaced
        // through the actionable signal path is excluded from what the branch
        // may claim without vetoing the scan. Away, the branch takes the
        // decision row like any other task-local row; the guarded scripts
        // decide what it may do about it (bin/fm-lease-lib.sh).
        needsDecisionKeys.push(key);
        if (!afk) continue;
      }
      task = key.replace(/\.(?:status|turn-ended)$/, "");
      project = metadata.get(task) ?? "";
    } else if (kind === "stale") {
      task = taskByKey.get(key) ?? taskByKey.get(key.replace(/^fm-/, "")) ?? "";
      project = metadata.get(key) ?? metadata.get(key.replace(/^fm-/, "")) ?? "";
    } else {
      // A kind fm_wake_append never emits: structural corruption, not an
      // ordinary main-only row.
      return UNSAFE_SCOPE;
    }
    // A second mate's signal is judged by its new span. For a single-task log,
    // an attended host can have accepted a routine signal before its task
    // gained a main-owned decision, so it checks the whole log.
    const spanRule = kind === "signal" && secondmates.has(task);
    if (task && (kind === "stale" || (kind === "signal" && (attendedHost || spanRule)))) {
      const statusPath = `${state}/${task}.status`;
      const ownershipKey = `${kind}\0${statusPath}`;
      if (!staleDecisionOwnership.has(ownershipKey)) {
        let version;
        try {
          version = statusFileVersion(statusPath);
        } catch {
          return UNSAFE_SCOPE;
        }
        let decisionOwned = false;
        let routine = false;
        if (version) {
          let cursor;
          if (spanRule) {
            if (presentationCursor === undefined) presentationCursor = readPresentationCursor(state);
            cursor = presentationCursor?.get(task);
          }
          const config = spanRule ? `${decisionConfig}\0${cursor?.ident ?? ""}\0${cursor?.offset ?? 0}` : decisionConfig;
          const cached = staleDecisionCache.get(ownershipKey);
          if (cached?.version === version && cached.config === config) {
            decisionOwned = cached.decisionOwned;
            routine = cached.routine;
          } else {
            let contents;
            let spanOffset = 0;
            try {
              contents = readFileSync(statusPath);
              if (cursor && cursor.offset <= contents.length) {
                try {
                  if (cursor.ident === statusFileIdentity(statusPath)) spanOffset = cursor.offset;
                } catch {
                  // No identity to match: the span is the whole log.
                }
              }
              if (statusFileVersion(statusPath) !== version) return UNSAFE_SCOPE;
            } catch {
              return UNSAFE_SCOPE;
            }
            const statusLines = nonBlankLines(contents.toString("utf8"));
            const open = openDecisions(statusLines, resolveVerb, heldVerb, reservedPrefixes);
            decisionOwned = spanRule
              ? spanIsDecisionOwned(
                open,
                nonBlankLines(contents.subarray(0, spanOffset).toString("utf8")),
                nonBlankLines(contents.subarray(spanOffset).toString("utf8")),
                resolveVerb,
                heldVerb,
                reservedPrefixes,
              )
              : [...open.values()].includes("needs-decision") || statusLineVerb(statusLines.at(-1) ?? "") === heldVerb;
            routine = !spanRule && decisionOwned && liveSurfaceOnlyDecisions(statusLines, open, heldVerb);
            staleDecisionCache.set(ownershipKey, { version, config, decisionOwned, routine });
            if (staleDecisionCache.size > 512) {
              staleDecisionCache.delete(staleDecisionCache.keys().next().value);
            }
          }
        } else {
          staleDecisionCache.delete(ownershipKey);
        }
        staleDecisionOwnership.set(ownershipKey, decisionOwned);
        staleDecisionRoutine.set(ownershipKey, routine);
      }
      if (staleDecisionOwnership.get(ownershipKey) && (afk || !staleDecisionRoutine.get(ownershipKey))) {
        needsDecisionKeys.push(key);
        if (!afk) continue;
      }
    }
    if (!project || !task) return UNSAFE_SCOPE;
    projects.add(project);
    eligibleTasks.add(task);
    eligibleSeqs.push(seq);
  }
  const eligible = eligibleSeqs.length > 0;
  return {
    status: eligible ? "safe" : "unsafe",
    eligible,
    projects: [...projects],
    eligibleSeqs,
    eligibleTasks: [...eligibleTasks],
    corrupted: false,
    needsDecisionKeys,
    checkSeqs,
    heartbeatSeqs,
    taskByWakeKey: Object.fromEntries(taskByKey),
  };
}

// The offer rule for one actionable close: whether the supervision session may
// take it, in either posture.
export function branchOfferForWake(state, message, afk, attendedHost = false) {
  const heartbeat = /^heartbeat($|:)/.test(message);
  const scope = scopeForUnreadWake(state, heartbeat, afk, attendedHost && !afk);
  // A routine CI monitor-error capture the scan claimed task-scoped is the one
  // check trigger that may reach the branch while attended.
  const procevent = message.match(/^check: procevent ci ([A-Za-z0-9._-]+) ([0-9]+)\s*$/);
  const routineTask = procevent && !afk ? routineCiMonitorErrorTask(state, `procevent:${procevent[1]}:${procevent[2]}`) : null;
  const isCheckTrigger = /^check:/.test(message) && !(routineTask && scope.eligibleTasks.includes(routineTask));
  const triggerKeys = /^signal:/.test(message)
    ? message
      .slice("signal:".length)
      .split(/\s+/)
      .filter(Boolean)
      .map((path) => path.split("/").pop() ?? path)
    : /^stale:/.test(message)
      ? [message.slice("stale:".length).trim().split(/\s+/, 1)[0]].filter(Boolean)
      : [];
  const taskIdentity = (key) =>
    scope.taskByWakeKey[key] ?? scope.taskByWakeKey[key.replace(/^fm-/, "")] ?? key;
  const needsDecisionTasks = new Set(scope.needsDecisionKeys.map(taskIdentity));
  const isNeedsDecisionTrigger = triggerKeys.some((key) => needsDecisionTasks.has(taskIdentity(key)));
  const attendedEligible = !isCheckTrigger && !isNeedsDecisionTrigger && (
    afk ? scopeForUnreadWake(state, heartbeat, false).eligible : scope.eligible
  );
  const eligible = afk ? scope.eligible : attendedEligible;
  return { scope, heartbeat, eligible, awayOnly: Boolean(eligible && !attendedEligible) };
}
