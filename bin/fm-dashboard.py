"""Bounded projection for fm-dashboard.sh. Never return source diagnostics."""
from concurrent.futures import ThreadPoolExecutor
import datetime
import json
import os
from pathlib import Path
import re
import selectors
import signal
import subprocess
import sys
import time

BIN = Path(__file__).resolve().parent
END = time.monotonic() + 4.5
LIMIT = 128
ENV = {k: os.environ[k] for k in ("HOME", "PATH", "LANG", "XDG_RUNTIME_DIR", "TMPDIR")
       if k in os.environ}
ENV.update(FM_CREW_STATE_NO_FORGE="1", FM_QUEUE_OBSERVE="1", FM_SNAPSHOT_CREW_STATE_TIMEOUT="2", FM_GUARD_READ_ONLY="1")
ATOM = re.compile(r"[A-Za-z0-9_.+-]{1,120}")
URL = re.compile(r"https://[A-Za-z0-9.-]+/[\w.-]+/[\w.-]+/pull/[1-9][0-9]*", re.ASCII)


def homes():
    config = BIN.parent / "config" / "dashboard-homes"
    if config.parent.is_symlink() or config.is_symlink() or not config.is_file():
        raise ValueError
    info = config.stat()
    if info.st_size > 8192 or info.st_uid != os.getuid() or info.st_mode & 0o022:
        raise ValueError
    allowed = []
    for line in config.read_text().splitlines():
        path = Path(line)
        if (not path.is_absolute() or str(path.resolve(strict=True)) != line
                or path.stat().st_uid != os.getuid() or path in allowed
                or any((path / part).is_symlink() for part in ("state", "data", "config"))
                or not (path / "state").is_dir() or not (path / "data").is_dir()):
            raise ValueError
        allowed.append(path)
    if not 1 <= len(allowed) <= 4:
        raise ValueError
    if "FM_HOME" in os.environ:
        choice = os.environ["FM_HOME"]
        if choice not in map(str, allowed):
            raise ValueError
        return [Path(choice)]
    return allowed


def run(home, argv, deadline=END):
    # Bound the process group and bytes, including a stalled child that holds stdout.
    env = dict(ENV, FM_HOME=str(home))
    with subprocess.Popen(argv, cwd=home, env=env, stdin=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          start_new_session=True) as child, selectors.DefaultSelector() as sel:
        sel.register(child.stdout, selectors.EVENT_READ)
        buf = bytearray()
        try:
            while time.monotonic() < deadline and sel.select(deadline - time.monotonic()):
                chunk = os.read(child.stdout.fileno(), 65536)
                if not chunk:
                    if child.wait(timeout=max(0, deadline - time.monotonic())) == 0:
                        return json.loads(buf)
                    break
                buf.extend(chunk)
                if len(buf) > 4 * 1024 * 1024:
                    break
            raise ValueError
        finally:
            if child.poll() is None:
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass


def quota(home):
    # The native two-minute cache invalidates on credential selection changes.
    data = run(home, ["/bin/bash", "-c", '''
        . "$1/fm-quota-axi-lib.sh" || exit 1
        data=$(quota-axi --json --no-credential-refresh --max-age 2m) || exit 1
        fm_quota_json_valid <<< "$data" && printf '%s' "$data"
    ''', "dashboard-quota", BIN], END - 1)
    rows = []
    lanes = {}
    for p in data["providers"]:
        provider = p["provider"]
        if provider not in ("claude", "codex", "agy", "gemini"):
            continue
        lanes[provider] = lanes.get(provider, 0) + 1
        windows = {w["id"]: w.get("resetsAt") for w in p.get("windows", [])}
        for scope in p["quotaSemantics"]["effectiveAvailability"]:
            name = scope["scope"]
            if not re.fullmatch(r"[\w.:/+-]{1,96}", name, re.ASCII):
                raise ValueError
            reset = next((windows[k] for k in scope.get("limitingWindowIds", [])
                          if windows.get(k)), None)
            if reset and not re.fullmatch(r"[\dT:.+Z-]{10,40}", reset):
                raise ValueError
            remaining = scope.get("effectivePercentRemaining")
            if p.get("error") or p.get("stale") or scope["status"] != "known":
                remaining = None
            rows.append(dict(provider=provider, lane=lanes[provider], scope=name,
                             remaining=remaining, resets_at=reset))
    if not rows:
        raise ValueError
    return rows


def project(home, snap, bearings, result):
    name = str(home)
    calls = {r["id"] for r in bearings["decisions_open"] if r["deferred"] is False}
    elapsed = {r["id"]: r["elapsed_seconds"] for r in bearings["in_flight"]}
    if snap["fm_home"] != name:
        raise ValueError
    for r in snap["backlog"]["records"]:
        if r.get("captain_actionable") is True:
            calls.add(r["id"])
    for task in snap["tasks"]:
        ident, backend = task["id"], task["backend"]
        if not ATOM.fullmatch(ident) or backend not in ("herdr", "herdr-core"):
            result["omitted"]["workers"] += 1
            continue
        endpoint, current = task["endpoint"], task["current_state"]
        window, gen = endpoint["target"], task["spawn_gen"]
        if not re.fullmatch(r"[\w:@%+.-]{1,160}", window or "", re.ASCII):
            window = None
        if not ATOM.fullmatch(gen or ""):
            gen = None
        address = None
        if backend == "herdr-core" and endpoint["exists"] is True and gen and window:
            match = re.fullmatch(r"hc:[A-Za-z0-9_-]+:(t[a-z0-9]+)", window)
            if match:
                address = match[1]
        project_name = Path(task["project"]).name
        result["workers"].append(dict(home=name, id=ident, generation=gen, backend=backend,
            project=project_name if ATOM.fullmatch(project_name) else None,
            window=window, address=address, binding="verified" if address else "unconfirmed",
            current_state=current["state"], context_used=task["context"]["used_percent"],
            elapsed=elapsed.get(ident)))
        pr = task["pr"]
        url = pr["url"]
        if (task["kind"] != "ship" or current["state"] != "done" or pr["source"] != "meta"
                or not URL.fullmatch(url or "") or len(url) > 512):
            continue
        if ((current["source"] == "status-log" and
             re.match(r"PR (?:ready )?" + re.escape(url) + r"(?:\s|$)", current["detail"])) or
            (current["source"] == "run-step" and current["detail"].startswith(
                ("checks green: PR ready for review", "checks green: PR handed off for review")))):
            result["reviews"].append(dict(home=name, id=ident, url=url))
    for ident in sorted(calls):
        if ATOM.fullmatch(ident):
            result["decisions"].append(dict(home=name, id=ident))


def read_source(home, source_name, cmd):
    data = run(home, [BIN / cmd[0], *cmd[1:]])
    if source_name == "fleet":
        if data["schema"] != "fm-fleet-snapshot.v1" or data["fm_home"] != str(home):
            raise ValueError
    elif source_name == "bearings":
        if data["schema"] != "fm-bearings.v1":
            raise ValueError
    elif not isinstance(data["tasks"], list) or not all(
            isinstance(t["held"], bool) and isinstance(t["blocked"], bool) for t in data["tasks"]):
        raise ValueError
    return data


def main():
    selected = homes()
    result = dict(schema="fm-dashboard.v1", generated_at=datetime.datetime.now(
        datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        home=str(selected[0]) if len(selected) == 1 else None, homes=list(map(str, selected)),
        workers=[], decisions=[], reviews=[], quota=[], errors=[], queue=None,
        omitted=dict(workers=0, decisions=0, reviews=0, quota=0))
    jobs = {}
    commands = dict(fleet=["fm-fleet-snapshot.sh", "--json"],
                    bearings=["fm-bearings-snapshot.sh", "--json", "--all-decisions", "--all-in-flight"],
                    ready=["fm-queue.sh", "ready", "--json"],
                    queued=["fm-queue.sh", "list", "--state", "queued", "--json"])
    with ThreadPoolExecutor(max_workers=12) as pool:
        jobs[selected[0], "quota"] = pool.submit(quota, selected[0])
        for home in selected:
            for source, cmd in commands.items():
                jobs[home, source] = pool.submit(read_source, home, source, cmd)
    values = {}
    for key, job in jobs.items():
        if job.exception() is not None:
            result["errors"].append(dict(home=str(key[0]), source=key[1]))
        else:
            values[key] = job.result()
    result["quota"] = values.get((selected[0], "quota"), [])
    counts = dict(ready=0, queued=0, blocked=0, held=0)
    for home in selected:
        snap = values.get((home, "fleet"))
        bearings = values.get((home, "bearings"), dict(decisions_open=[], in_flight=[]))
        if not snap:
            snap = dict(fm_home=str(home), tasks=[], backlog={"records": []})
        project(home, snap, bearings, result)
        if counts is not None and (home, "ready") in values and (home, "queued") in values:
            queued = values[home, "queued"]["tasks"]
            counts["ready"] += len(values[home, "ready"]["tasks"])
            counts["queued"] += len(queued)
            counts["held"] += sum(t["held"] for t in queued)
            counts["blocked"] += sum(t["blocked"] and not t["held"] for t in queued)
        else:
            counts = None
    result["queue"] = counts
    for key in result["omitted"]:
        result["omitted"][key] += max(0, len(result[key]) - LIMIT)
        result[key] = result[key][:LIMIT]
    raw = json.dumps(result, allow_nan=False, separators=(",", ":"))
    if len(raw) >= 1024 * 1024:
        raise ValueError
    print(raw)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        sys.exit("fm-dashboard: invalid allowlist, home or source")
