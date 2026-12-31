"""Bounded local Core generation 1 reader. No CLI calls or implicit startup."""
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import stat
import struct
import subprocess
import sys
import time
from time import monotonic
import unicodedata

VERIFIED_HARNESSES = ("claude", "codex", "pi", "omp", "agy")
# Antigravity's launcher resolves to either executable name.
PROCESS_NAMES = {"agy": ("agy", "antigravity")}
FRAME = struct.Struct("<IBI")
MAX = 2 ** 20


def require(condition):
    if not condition:
        raise ValueError("unverified Core response or binding")


class Missing(Exception):
    pass


class Connection:
    def __init__(self, sock, seconds=2):
        self.sock = sock
        self.end = monotonic() + seconds
        self.remaining = 4 * MAX
        self.buffer = bytearray()
        self.serial = 0
        self.framed = False

    def timeout(self):
        left = self.end - monotonic()
        if left <= 0:
            raise TimeoutError
        self.sock.settimeout(left)

    def read(self, size=None):
        while True:
            if size is None:
                pos = self.buffer.find(b"\n")
                if pos >= 0:
                    size = pos + 1
            if size is not None and len(self.buffer) >= size:
                data = bytes(self.buffer[:size])
                del self.buffer[:size]
                return data
            require(len(self.buffer) <= MAX and self.remaining > 0)
            self.timeout()
            data = self.sock.recv(min(65536, self.remaining))
            require(data)
            self.remaining -= len(data)
            self.buffer.extend(data)

    def frame(self, channel):
        number, kind, length = FRAME.unpack(self.read(FRAME.size))
        require(number == channel and length <= MAX)
        return kind, self.read(length)

    def send(self, data):
        self.timeout()
        self.sock.sendall(data)

    def call(self, method, **params):
        self.serial += 1
        payload = json.dumps(dict(jsonrpc="2.0", id=self.serial, method=method,
                                  params=params)).encode()
        if self.framed:
            self.send(FRAME.pack(0, 0, len(payload)) + payload)
            kind, reply = self.frame(0)
            require(kind == 0)
        else:
            self.send(payload + b"\n")
            reply = self.read()
        msg = json.loads(reply)
        require(msg["id"] == self.serial and msg["jsonrpc"] == "2.0")
        if "error" in msg:
            error = msg["error"]
            if (method == "terminal.get" and "result" not in msg and
                    error["code"] == -32000 and error["data"]["kind"] == "not_found"):
                raise Missing
            raise ValueError("RPC refused")
        return msg["result"]

    def hello(self, framed):
        result = self.call("hello", generation=1, framed=framed)
        require(result["generation"] == 1 and result["framed"] is framed)
        require(tuple(map(int, result["version"].split("."))) >= (0, 1, 23))
        require({"terminal.get", "terminal.attach"} <= set(result["methods"]))
        require("resize_notifications" in result["features"])
        self.framed = framed
        return result


# Decode the VT subset in Core's initial repaint, never incremental history.
# Reject unknown cursor controls instead of guessing where text landed.
CSI = re.compile(r"\x1b\[([0-9;:?=>! ]*)([@-~])")
OSC = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
END = re.compile(rb"\x1b\[\?9001[hl](?:\x1b\][^\x07\x1b]*(?:\x07|\x1b\\))*\Z")


class Grid:
    def __init__(self, cols, rows):
        require(1 <= cols <= 500 and 1 <= rows <= 300)
        self.cols, self.rows = cols, rows
        self.alt = False
        self.visible = True
        self.reset()

    def reset(self):
        self.x = self.y = 0
        self.style = ""
        self.cells = [[(None, "")] * self.cols for _ in range(self.rows)]

    def csi(self, raw, op):
        if op in "hl" and re.fullmatch(r"\??[0-9;]+", raw):
            if raw in ("?1049", "?1047", "?47"):
                self.alt = op == "h"
                self.reset()
            if raw == "?25":
                self.visible = op == "h"
            return
        if op == "m" and raw.startswith(">4"):
            return  # xterm modifyOtherKeys
        if op == "m" and re.fullmatch(r"[0-9;:]*", raw):
            self.style = "" if raw in ("", "0") else self.style + "\033[" + raw + "m"
            require(len(self.style) < 512)
            return
        if op in "gupq" or (op == "r" and not raw):
            return  # tabs, keyboard mode, soft reset, cursor style, margins
        args = [int(n or 0) for n in raw.split(";")]
        n = args[0] or 1
        if op in "Hf":
            self.y, self.x = n - 1, ((args + [1])[1] or 1) - 1
        elif op == "G":
            self.x = n - 1
        elif op == "C":
            self.x += n
        elif op == "J" and raw in ("2", "3"):
            if raw == "2":
                self.reset()
        elif op == "K" and raw in ("", "0"):
            self.cells[self.y][self.x:] = [(None, "")] * (self.cols - self.x)
        else:
            raise ValueError("unsupported repaint control")

    def paint(self, data):
        require(data.startswith(b"\x18\x1b[!p") and END.search(data))
        text = data[1:].decode()
        i = 0
        while i < len(text):
            c = text[i]
            i += 1
            if c == "\033":
                match = CSI.match(text, i - 1)
                if match:
                    self.csi(*match.groups())
                    i = match.end()
                elif text.startswith("(B", i):
                    i += 2  # designate US-ASCII in G0 (already active)
                elif text.startswith("H", i):
                    i += 1
                else:
                    match = OSC.match(text, i - 1)
                    require(match)
                    i = match.end()
            elif c == "\r":
                self.x = 0
            elif c == "\n":
                self.y += 1
            else:
                require(unicodedata.category(c) not in ("Cc", "Cs"))
                if unicodedata.combining(c) or c in ("\ufe0f", "\u2063"):
                    j = self.x - 1
                    if j > 0 and self.cells[self.y][j][0] == "":
                        j -= 1
                    if j >= 0:
                        glyph, style = self.cells[self.y][j]
                        self.cells[self.y][j] = ((glyph or " ") + c, style)
                    continue
                width = 2 if unicodedata.east_asian_width(c) in "WF" else 1
                if self.x + width > self.cols:
                    self.x, self.y = 0, self.y + 1
                require(self.y < self.rows and self.x + width <= self.cols)
                self.cells[self.y][self.x] = (c, self.style)
                if width == 2:
                    self.cells[self.y][self.x+1] = ("", self.style)
                self.x += width
            require(0 <= self.x <= self.cols and 0 <= self.y < self.rows)
        return self

    def render(self, styled):
        lines = []
        for row in self.cells:
            parts, active = [], ""
            end = len(row)
            while end and row[end - 1][0] is None:
                end -= 1
            for char, style in row[:end]:
                if styled and style != active:
                    parts.append(("\033[0m" if active else "") + style)
                    active = style
                parts.append(" " if char is None else char)
            if active:
                parts.append("\033[0m")
            line = "".join(parts)
            lines.append(line if styled else line.rstrip(" "))
        return "\n".join(lines)


def observe(conn, terminal):
    cols, rows = terminal["cols"], terminal["rows"]
    grid = Grid(cols, rows)
    result = conn.call("terminal.attach", terminal=terminal["address"], cols=cols,
                       rows=rows, observe=True, history=0, resize_notifications=True)
    channel = result["channel"]
    require(channel > 0 and result["resize_notifications"] is True)
    require(all(result["terminal"].get(k) == terminal[k] for k in
                ("address", "created_ms", "labels", "cols", "rows", "screen", "state", "pid")))
    require(conn.frame(channel) == (3, struct.pack("<HH", cols, rows)))
    data = bytearray()
    while True:
        kind, chunk = conn.frame(channel)
        require(kind == 0 and chunk and len(data) + len(chunk) <= MAX)
        data.extend(chunk)
        conn.send(FRAME.pack(channel, 1, 4) + struct.pack("<I", len(chunk)))
        if END.search(data):
            break
        if re.search(rb"\x1b\[\?9001[hl]", data):
            raise ValueError("output changed during repaint")
    conn.send(FRAME.pack(channel, 2, 0))
    require(conn.frame(channel) == (2, b""))
    return grid.paint(data)


def digest(s):
    return hashlib.sha256(s.encode()).hexdigest()[:24]


def labels(home, task, gen, token):
    return {"fm.home": digest(str(home)), "fm.task": digest(task + ":" + gen),
            "fm.token": token}


def owned(found, expected):
    # Herdr App records the turn a person last viewed as herdr.seen. Every
    # other addition, removal or change still revokes ownership.
    if not isinstance(found, dict):
        return False
    rest = found.copy()
    seen = rest.pop("herdr.seen", "0")
    return (rest == expected and type(seen) is str
            and re.fullmatch("[0-9]{1,20}", seen) is not None)


def proc(pid):
    base = Path("/proc") / str(pid)
    fields = (base / "stat").read_text().rsplit(")", 1)[1].split()
    require(fields[0] != "Z" and base.stat().st_uid == os.getuid())
    return int(fields[1]), int(fields[2]), int(fields[5]), fields[19]


def process(t, m):
    # The launcher is the foreground group leader. Follow only its own
    # foreground children, never another terminal or a detached job.
    root = t["pid"]
    fg = t.get("foreground") or {}
    require(fg.get("pid") == root and str(root) == m["hc_pid"])
    _, group, foreground, start = proc(root)
    require(group == foreground == root and start == m["hc_start"])
    cwd = Path(m["worktree"]).resolve(strict=True)
    require(Path(f"/proc/{root}/cwd").resolve(strict=True) == cwd)
    accepted = PROCESS_NAMES.get(m["harness"], (m["harness"],))
    todo = [root]
    for pid in todo:
        path = Path(f"/proc/{pid}")
        parent, group, foreground, _ = proc(pid)
        require(pid == root or parent in todo)
        if group != root or foreground != root:
            continue
        name = (path / "comm").read_text().strip()
        argv = (path / "cmdline").read_bytes().split(b"\0")
        names = [name, os.fsdecode(argv[0])]
        if name in ("node", "bun", "python3") and len(argv) > 1:
            names.append(os.fsdecode(argv[1]))
        for arg in names:
            if Path(arg).name in accepted:
                require(Path(path / "cwd").resolve(strict=True) == cwd)
                subprocess.run(["/bin/bash", "-c",
                                '. "$1" && test "$(fm_agent_process_classify "$2" "$3")" = agent',
                                "hc", str(Path(__file__).resolve().parents[1] / "fm-agent-process-lib.sh"),
                                name, arg], check=True, timeout=1, env={"PATH": "/usr/bin:/bin"},
                               stdin=subprocess.DEVNULL)
                require(proc(root)[3] == start)
                return pid
        if name in ("bash", "dash", "sh", "env", "node", "python3"):
            todo.extend(map(int, (path / "task" / str(pid) / "children").read_text().split()))
            require(len(todo) < 64)
    return None


def read_meta(path):
    require(path.is_file() and not path.is_symlink() and path.stat().st_size < MAX)
    result = {}
    for line in path.read_text().splitlines():
        k, _, v = line.partition("=")
        if k.startswith("hc_") or k in ("window", "backend", "endpoint_task_id", "spawn_gen",
                                       "worktree", "project", "kind", "harness"):
            require(k not in result)
            result[k] = v
    return result


class Home:
    def __init__(self, home):
        self.home = Path(home).resolve(strict=True)
        self.state = self.home / "state"
        require(not self.state.is_symlink())
        config = self.home / "config" / "herdr-core-session"
        require(not config.is_symlink())
        self.session = config.read_text().rstrip("\n") if config.exists() else "default"
        require(re.fullmatch("[a-zA-Z0-9_-]{1,32}", self.session))
        runtime = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
        require(runtime.is_absolute())
        self.socket = runtime / "herdr-core" / (self.session + ".sock")
        require(os.environ.get("HC_SESSION", self.session) == self.session)
        require(os.environ.get("HC_SOCKET", str(self.socket)) == str(self.socket))

    def connect(self, sock, framed=False, seconds=2):
        parent = self.socket.parent
        require(not parent.is_symlink() and parent.stat().st_uid == os.getuid()
                and parent.stat().st_mode & 0o077 == 0)
        endpoint = self.socket.lstat()
        require(stat.S_ISSOCK(endpoint.st_mode) and endpoint.st_uid == os.getuid())
        sock.settimeout(1)
        sock.connect(str(self.socket))
        pid, uid, _ = struct.unpack("3i", sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        require(uid == os.getuid())
        binary = Path(f"/proc/{pid}/exe").resolve(strict=True)
        executable = shutil.which("herdr-core")
        require(executable and os.path.isabs(executable)
                and Path(executable).resolve(strict=True) == binary
                and binary.name == "herdr-core" and binary.stat().st_uid in (0, uid)
                and not binary.stat().st_mode & 0o022)
        conn = Connection(sock, seconds)
        conn.info = conn.hello(framed)
        return conn

    def meta(self, window, expected=""):
        prefix = "hc:" + self.session + ":"
        require(window.startswith(prefix) and re.fullmatch("t[a-z0-9]+", window[len(prefix):]))
        matches = []
        for path in self.state.glob("*.meta"):
            require(not path.is_symlink() and path.is_file() and path.stat().st_size < MAX)
            if "window=" + window in path.read_text().splitlines():
                matches.append(path)
        require(len(matches) == 1)
        path = matches[0]
        m = read_meta(path)
        task = path.stem
        require(not expected or expected == "fm-" + task)
        require(m["backend"] == "herdr-core" and m["endpoint_task_id"] == task
                and m.get("kind", "") in ("", "ship", "scout")
                and m["hc_session"] == self.session and m["hc_address"] == window[len(prefix):]
                and m["window"] == window and m["hc_home"] == str(self.home)
                and m["hc_socket"] == str(self.socket.resolve())
                and m["project"] and m["worktree"].startswith("/")
                and re.fullmatch("[a-zA-Z0-9_.-]+", task) and re.fullmatch(r"s[0-9.]+", m["spawn_gen"])
                and re.fullmatch("[0-9a-f]{32}", m["hc_token"])
                and m["harness"] in VERIFIED_HARNESSES)
        for k in ("hc_created_ms", "hc_pid", "hc_start"):
            require(re.fullmatch("[1-9][0-9]*", m[k]))
        require(m["hc_core"] and not (self.state / (task + ".hc-intent")).exists())
        return m

    def get(self, c, m):
        require(c.info["core"]["id"] == m["hc_core"])
        t = c.call("terminal.get", terminal=m["hc_address"])
        require(t["address"] == m["hc_address"] and t["created_ms"] == int(m["hc_created_ms"])
                and t["pid"] == int(m["hc_pid"]) and t["screen"] == "exact"
                and t["cwd"] == str(Path(m["worktree"]).resolve())
                and owned(t["labels"], labels(self.home, m["endpoint_task_id"], m["spawn_gen"],
                                              m["hc_token"]))
                and t.get("keep") is False and t.get("parent") is None
                and not t.get("template") and not t.get("rm"))
        if t["state"] == "finished":
            require(t["reason"] in ("exited", "killed") and t["finished_ms"])
        else:
            require(t["state"] == "live" and not t.get("reason"))
        return t


def terminal_status(t):
    root = t.get("status") or {}
    if any(s.get("state") == "blocked" for s in t.get("records", {}).values()):
        return "blocked"
    return root["state"] if root else "unknown"


def active_status(t):
    state = terminal_status(t)
    return state if state in ("working", "blocked") else "unknown"


def allocate(home, conn, task, generation, worktree):
    require(re.fullmatch("[a-zA-Z0-9_.-]+", task))
    cwd = str(Path(worktree).resolve(strict=True))
    token = secrets.token_hex(16)
    tags = labels(home.home, task, generation, token)
    intent = home.state / (task + ".hc-intent")
    journal = dict(home=str(home.home), generation=generation, task=task, cwd=cwd,
                   token=token, core=conn.info["core"]["id"], session=home.session)
    stage = home.state / (".hc-" + token)
    with stage.open("x") as out:
        json.dump(journal, out)
    try:
        os.link(stage, intent)
    finally:
        stage.unlink()
    argv = [sys.executable, "-I", str(Path(__file__).resolve()), "launcher", str(intent), token]
    try:
        t = conn.call("terminal.run", argv=argv, cwd=cwd, labels=tags,
                      size=dict(cols=160, rows=60), wait=False, no_parent=True,
                      no_notify=True, keep=False, rm=False)
    except (OSError, ValueError):
        with socket.socket(socket.AF_UNIX) as sock:
            other = home.connect(sock)
            require(other.info["core"]["id"] == journal["core"])
            t, = other.call("terminal.list", all=True, labels=tags)["terminals"]
        conn.end = monotonic() + 2
    require(t["state"] == "live" and not t.get("reason") and t["cwd"] == cwd
            and t["argv"] == argv and t["labels"] == tags and not t.get("parent")
            and t["keep"] is False and t["rm"] is False and t["notify"] is False
            and re.fullmatch("t[a-z0-9]+", t["address"]))
    pid = t["pid"]
    root = Path(f"/proc/{pid}")
    require((root / "cwd").resolve(strict=True) == Path(cwd))
    require((root / "cmdline").read_bytes().split(b"\0")[:-1] == list(map(os.fsencode, argv)))
    require(re.fullmatch("[a-zA-Z0-9_-]+", journal["core"]))
    ready = home.state / (".hc-ready-" + token)
    while not ready.exists():
        conn.timeout()
        time.sleep(.025)
    require(proc(pid)[1] == pid)
    ready.unlink()
    fields = dict(hc_session=home.session, hc_address=t["address"], hc_created_ms=t["created_ms"],
                  hc_core=journal["core"], hc_home=home.home, hc_socket=home.socket.resolve(),
                  hc_pid=pid, hc_start=proc(pid)[3], hc_token=token)
    for key, value in fields.items():
        require(not re.search(r"[\r\n]", str(value)))
        print(f"{key}={value}")


def launcher(intent, token):
    path = Path(intent)
    j = json.loads(path.read_text())
    require(j["token"] == token and j["cwd"] == os.getcwd())
    release = path.parent / (".hc-launch-" + token)
    ready = path.parent / (".hc-ready-" + token)
    ready.touch(exist_ok=False)
    deadline = monotonic() + 45
    while not release.exists():
        require(monotonic() < deadline)
        time.sleep(.05)
    fd = os.open(release, os.O_RDONLY | os.O_NOFOLLOW)
    info = os.fstat(fd)
    require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_mode & 0o077 == 0)
    release.unlink()
    os.set_inheritable(fd, True)
    env = {k: v for k, v in os.environ.items() if k not in ("BASH_ENV", "ENV", "SHELLOPTS")
           if not k.startswith(("FM_", "HERDR_", "HC_", "CODEX_THREAD_", "CLAUDECODE", "PI_CODING_AGENT"))}
    os.execve("/bin/bash", ["bash", "--noprofile", "--norc", f"/proc/self/fd/{fd}"], env)


def verify(home, conn, m):
    require(home.meta(m["window"]) == m)
    t = home.get(conn, m)
    require(t["state"] == "live" and process(t, m))
    return t


def close_endpoint(home, conn, m):
    try:
        require(home.meta(m["window"]) == m)
        t = home.get(conn, m)
        require(t["state"] == "finished" and not Path("/proc", m["hc_pid"]).exists())
        result = conn.call("terminal.rm", terminal=m["hc_address"])
        require(result["removed"] == m["hc_address"])
        home.get(conn, m)
        raise ValueError("still present")
    except Missing:
        require(not Path("/proc", m["hc_pid"]).exists() and home.meta(m["window"]) == m)
        (home.state / (".hc-launch-" + m["hc_token"])).unlink(missing_ok=True)


def events(home, conn, timeout, windows):
    # An edge only shortens the poll. Never authorize a wake from OSC data
    # without a fresh generation, process and status check by the watcher.
    bound = {}
    for window in windows:
        m = home.meta(window)
        require(m["hc_core"] == conn.info["core"]["id"])
        bound[m["hc_address"]] = m
    result = conn.call("events.subscribe", labels={"fm.home": digest(str(home.home))})
    seq = result["seq"]
    require(type(seq) is int)
    for t in result["terminals"]:
        m = bound.get(t["address"])
        if not m or t["created_ms"] != int(m["hc_created_ms"]):
            continue
        require(t["labels"].get("fm.token") == m["hc_token"])
        if active_status(t) == "blocked":
            key = m["window"].replace(":", "_")
            marker = home.state / (".hc-blocked-" + key)
            if not marker.exists() or marker.read_text().strip() != m["spawn_gen"]:
                print(m["window"])
                return
    conn.end = monotonic() + timeout
    while True:
        try:
            conn.timeout()
            msg = json.loads(conn.read())
        except TimeoutError:
            return
        params = msg["params"]
        if msg["method"] == "heartbeat":
            continue
        # A discontinuity or missed snapshot forces immediate full polling.
        if msg["method"] != "event" or params["seq"] != seq + 1:
            return
        seq += 1
        if params.get("terminal") in bound:
            m = bound[params["terminal"]]
            require(home.meta(m["window"]) == m)
            print(m["window"])
            return


def main(op, root, *args):
    if op == "launcher":
        return launcher(root, *args)
    home = Home(root)
    if op == "validate":
        home.meta(*args)
        return
    if op == "probe":
        harness, = args
        if harness not in VERIFIED_HARNESSES:
            sys.exit(f"herdr-core: {harness} has no live-verified Core launch")
    elif op not in ("run", "events"):
        window, expected, *extra = args
        m = home.meta(window, expected)
    with socket.socket(socket.AF_UNIX) as sock:
        capture = op in ("plain", "composer", "pi-trust")
        conn = home.connect(sock, capture, 6 if op in ("send", "run", "keys") else 2)
        if op == "probe":
            methods = {method["name"] for method in conn.call("rpc.discover")["methods"]}
            require({"terminal.get", "terminal.list", "terminal.attach", "terminal.send",
                     "terminal.keys", "terminal.run", "terminal.rm",
                     "events.subscribe"} <= methods)
            return
        if op == "run":
            return allocate(home, conn, *args)
        if op == "events":
            return events(home, conn, min(300, float(args[0])), args[1:])
        address = m["hc_address"]
        if op == "remove":
            return close_endpoint(home, conn, m)
        try:
            t = home.get(conn, m)
        except Missing:
            require(op in ("state", "activity") and not Path("/proc", m["hc_pid"]).exists())
            print("missing")
            return
        if op == "exists":
            require(t["state"] == "live" and process(t, m))
            return
        if t["state"] == "finished":
            require(op in ("state", "activity") and not Path("/proc", m["hc_pid"]).exists())
            print("dead")
            return
        pid = process(t, m)
        if not pid:
            require(op in ("state", "activity"))
            print("ambiguous")
            return
        if op in ("composer", "send"):
            require(terminal_status(t) != "blocked")
        if capture:
            grid = observe(conn, t)
            after = verify(home, conn, m)
            require((grid.cols, grid.rows) == (after["cols"], after["rows"]))
            if op == "pi-trust":
                require(m["harness"] == "pi" and t["turn"] == after["turn"]
                        and all(terminal_status(frame) in ("idle", "done", "unknown", "blocked")
                                for frame in (t, after)))
                rows = [line.strip() for line in grid.render(False).splitlines() if line.strip()]
                # Pi can frame the dialog with full-width rules around the heading and footer.
                if rows and rows[0] == rows[-1] == "─" * grid.cols:
                    rows = rows[1:-1]
                heading = rows.index("Trust project folder?")
                choices = rows[heading + 2:-1]
                require(rows[heading + 1] == t["cwd"] and "Do not trust" in choices
                        and [row for row in choices if row.startswith("→")] == ["→ Trust"]
                        and rows[-1].split() == "↑↓ navigate enter select escape/ctrl+c cancel".split())
                conn.call("terminal.keys", terminal=address, keys=["enter"])
                return
            if op == "composer":
                # idle/done only corroborates verified separator shapes.
                identity = terminal_status(after)
                require(identity in ("unknown", "idle", "done", "working"))
                print(m["harness"], identity, after["turn"], sep="\t")
            print(grid.render(op == "composer"))
        elif op == "state":
            print("alive")
        elif op == "pid":
            print(pid)
        elif op == "activity":
            print(active_status(t))
        elif op == "keys":
            key, *retry = extra
            require(key in ("esc", "ctrl+c", "enter"))
            after = verify(home, conn, m)
            if retry:
                require(key == "enter" and len(retry) == 1)
                for observed in (t, after):
                    require(type(observed["turn"]) is int and str(observed["turn"]) == retry[0]
                            and terminal_status(observed) in ("unknown", "idle", "done"))
            conn.call("terminal.keys", terminal=address, keys=[key])
        elif op == "send":
            text = sys.stdin.read(MAX + 1)
            require(0 < len(text) <= MAX and not re.search(r"[\0-\x08\x0b-\x1f\x7f-\x9f]", text))
            require(terminal_status(verify(home, conn, m)) != "blocked")
            result = conn.call("terminal.send", terminal=address, text=text, wait=False)
            require(type(result["turn"]) is int)
            print("started" if result.get("started") is True else "sent")
        else:
            raise ValueError("unknown operation")


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main(*sys.argv[1:])
    except (OSError, ValueError, TypeError, IndexError, KeyError, Missing, RecursionError,
            AttributeError, subprocess.SubprocessError) as error:
        print(f"herdr-core: {sys.argv[1]} refused ({type(error).__name__})", file=sys.stderr)
        sys.exit(2)
