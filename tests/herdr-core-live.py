"""Run only through herdr-core-live.test.sh, using an isolated Linux socket."""
import json
import os
from pathlib import Path
import secrets
import shlex
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "bin/backends"))
from herdr_core import Home, FRAME, observe, proc, require, terminal_status

USER_HOME = str(Path.home())
CONFIG = os.environ.get("HC_LAB_CLAUDE", "")
# These run the production launch under the user's own login and keyring.
SPAWNED = ("pi", "omp", "agy")
BUS = os.environ.get("DBUS_SESSION_BUS_ADDRESS", "")
COMMANDS = {
    "claude": ["env", "HOME=" + USER_HOME, "DISABLE_AUTOUPDATER=1",
               *(["CLAUDE_CONFIG_DIR=" + CONFIG] if CONFIG else []),
               "claude", "--dangerously-skip-permissions", "--settings",
               '{"feedbackDrafts":"off","claudeMdExcludes":["**/CLAUDE.md"]}'],
    "codex": ["env", "CODEX_HOME=" + os.environ.get("HC_LAB_CODEX", ""), "codex",
              "--no-daemon", "--disable", "hooks", "--dangerously-bypass-approvals-and-sandbox"]
}


def bash(script, *args, timeout=25):
    return subprocess.run(["bash", "-ec", '''
        . "$1/bin/fm-backend.sh"
        . "$1/bin/fm-task-inbox-lib.sh"
        fm_backend_source herdr-core
        shift
    ''' + script, "hc-lab", ROOT, *args], stdout=subprocess.PIPE, text=True,
        check=True, timeout=timeout).stdout.strip()


def wait_for(predicate, seconds=20):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = predicate()
        if result:
            return result
        time.sleep(.25)
    raise TimeoutError(predicate.__name__)


def test(home):
    name = "hc-test"
    gen = "s123.4"
    work = home.home / "work"
    work.mkdir()
    fields = bash('fm_hc_preflight "$2"; fm_hc run hc-test s123.4 "$1"', work, AGENT)
    values = dict(line.split("=", 1) for line in fields.splitlines())
    window = "hc:" + home.session + ":" + values["hc_address"]
    meta = home.state / "hc-test.meta"
    meta.write_text(f"""kind=scout
backend=herdr-core
window={window}
spawn_gen={gen}
endpoint_task_id={name}
project={home.home}
worktree={work}
harness={AGENT}
{fields}
""")
    (home.state / "hc-test.hc-intent").unlink()
    m = home.meta(window)
    inbox = home.state / "hc-test.inbox"
    (inbox / "handled").mkdir(parents=True)
    release = home.state / (".hc-launch-" + m["hc_token"])
    stage = home.state / "stage"
    stage.write_text(shlex.join(["env", "FM_TASK_INBOX=" + str(inbox), *COMMANDS[AGENT]]) + "\n")
    stage.chmod(0o600)
    stage.rename(release)
    with socket.socket(socket.AF_UNIX) as sock:
        c = home.connect(sock, True, 180)
        def get():
            return home.get(c, m)

        def screen():
            with socket.socket(socket.AF_UNIX) as sock:
                try:
                    fresh = home.connect(sock, True)
                    return observe(fresh, home.get(fresh, m)).render(False)
                except (TimeoutError, ValueError):
                    return ""

        def key(k):
            bash('fm_backend_send_key herdr-core "$1" "$2" fm-hc-test', window, k)

        def verdict():
            return bash('fm_backend_composer_state herdr-core "$1" fm-hc-test 2>/dev/null', window)

        def send(text):
            return bash('fm_backend_send_text_submit herdr-core "$1" "$2" 4 .4 1.2 fm-hc-test',
                        window, text)

        def started():
            return bash('fm_backend_agent_state herdr-core "$1" 2>/dev/null', window) == "alive"

        wait_for(started)
        wait_for(lambda: verdict() == "empty")
        print("verified foreground, styled empty composer", flush=True)
        # Interactive viewer types only a human draft. No adapter DATA input.
        with socket.socket(socket.AF_UNIX) as view:
            client = home.connect(view, True, 150)
            attach = client.call("terminal.attach", terminal=m["hc_address"],
                                 cols=121, rows=41, history=0)
            channel = attach["channel"]
            def human(data):
                client.send(FRAME.pack(channel, 0, len(data)) + data)
            wait_for(lambda: get()["cols"] == 121 and verdict() == "empty")
            human(b"VIEWERDRAFT")
            wait_for(lambda: "VIEWERDRAFT" in screen())
            require(send("UNINTENDED") == "send-failed")
            wait_for(lambda: "VIEWERDRAFT" in screen() and "UNINTENDED" not in screen())
            human(b"\x7f" * 11)
            wait_for(lambda: verdict() == "empty")
            print("draft preserved", flush=True)
            # Reconnect a subscription and verify the scoped snapshot.
            for _ in range(2):
                with socket.socket(socket.AF_UNIX) as event:
                    stream = home.connect(event, seconds=45)
                    snapshot = stream.call("events.subscribe", labels=get()["labels"])
                    require([t["address"] for t in snapshot["terminals"]] == [m["hc_address"]])
            prompt = ("Reply with just the concatenation of HC_ and READY. No tools. "
                      "For a later Firstmate doorbell, follow the read and move instructions "
                      "using the FM_TASK_INBOX environment variable and reply as requested.")
            wait_for(lambda: time.time() - get()["created_ms"]/1000 > 10 and verdict() == "empty")
            require(bash('FM_HC_INITIAL=1 fm_backend_send_text_submit herdr-core "$1" "$2" 8 .4 1.2 fm-hc-test', window, prompt) == "empty")
            wait_for(lambda: "HC_READY" in screen() and verdict() == "empty", 42)
            print("brief processed", flush=True)
            require(get()["cols"] == 121 and get()["rows"] == 41)
            if AGENT == "codex":
                require(send("$5 plus $1. Reply only with the sum as a word.") == "empty")
                wait_for(lambda: "six" in screen().lower() and verdict() == "empty", 35)
                print("dollar submission confirmed", flush=True)
            print("context", subprocess.check_output([ROOT / "bin/fm-context-use.sh", name],
                                                    text=True, timeout=5).strip(), flush=True)
            steer, reply = challenge("HC_OK_")
            bash('''rec=$(fm_task_inbox_write "$FM_HOME/state" hc-test "$2")
                    fm_task_inbox_ring herdr-core "$1" "$rec" fm-hc-test''', window, steer)
            wait_for(lambda: any((inbox / "handled").glob("*.read")) and reply in screen(), 45)
            print("doorbell answered", flush=True)
            wait_for(lambda: verdict() == "empty")
            key("Escape")
            wait_for(started)
            print("Escape delivered", flush=True)
            wait_for(lambda: verdict() == "empty")
            send("/exit" if AGENT == "claude" else "/quit")
            wait_for(lambda: get()["state"] == "finished")
            bash('fm_hc remove "$1" fm-hc-test', window)
            require(not Path("/proc", m["hc_pid"]).exists())
            require(not c.call("terminal.list", all=True)["terminals"])
            print("exit and removal confirmed", flush=True)


def challenge(prefix):
    suffix = secrets.token_hex(4)
    return f"Reply only with the concatenation of {prefix} and {suffix}.", prefix + suffix


def configure_probe(agent, config):
    if agent not in SPAWNED:
        return ""
    model = os.environ.get("HC_LAB_MODEL_" + agent.upper(), "")
    root = os.environ.get("FM_TEST_AMBIENT_PI_CODING_AGENT_DIR")
    if agent == "pi" and root is not None:
        provider, _, name = model.partition("/")
        if not Path(root).is_absolute() or not provider or not name:
            raise ValueError("A selected PI_CODING_AGENT_DIR requires an absolute path and "
                             "HC_LAB_MODEL_PI=<provider>/<id>")
        (config / "pi-account").write_text(f"{root}\n{provider}\n")
    return model


def lifecycle(home, model):
    # A standalone temporary Git repository exercises the real allocator,
    # launch, control and teardown scripts without touching this repository.
    def run(*args):
        return subprocess.check_output(args, text=True, timeout=75)

    for d in ("tools", "home/state", "home/data/hclab", "home/projects"):
        Path(d).mkdir(parents=True)
    Path("home/config/herdr-core-session").write_text(home.session)
    Path("home/config/git-worktree-root").write_text(str(Path.cwd() / "copies") + "\n")
    real = AGENT in SPAWNED
    harness = AGENT if real else "codex"
    Path("home/data/hclab/brief.md").write_text(
        "# Task\n## Captain's intent\nFollow the latest progress note if present. Otherwise "
        "reply with just the concatenation of HC_ and READY, then stop. "
        "Edit nothing.\n\n## Firstmate spec\nFor a later Firstmate doorbell, follow its read and "
        "move instructions, then do exactly what the message asks.\n")
    worker = Path("tools/codex")
    worker.write_text(r'''#!/usr/bin/python3
import os,tty
from pathlib import Path
tty.setraw(0)
assert "--no-daemon" in __import__("sys").argv
os.write(1,b"\033[?2004h"+'› \033[2mAsk Codex to do anything\033[0m\r\n\r\n  Context 43% used · GPT-6 medium\r\n  ← for agents · ? for shortcuts'.encode()+b'\033]7501;state=idle:app=codex\033\\')
while True:
    data=os.read(0,64000)
    with open(Path.home()/"typed","ab") as f:f.write(data)
    if b"/quit" in data:break
    if b"launch-brief" in data:os.write(1,b'\033]7501;state=working:app=codex\033\\')
''')
    worker.chmod(0o700)
    proj = Path("home/projects/demo").resolve()
    run("git", "init", "-q", "-b", "main", proj)
    run("git", "-C", proj, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
        "commit", "-qm", "init", "--allow-empty")
    os.environ.update(FM_HOME=str(Path("home").resolve()), FM_GATE_REFUSE_BYPASS="1",
                      FM_GUARD_READ_ONLY="1")
    def fm(script, *args):
        return run("bash", ROOT / "bin" / ("fm-" + script + ".sh"), "hclab", *args)
    fm("spawn", proj, "--scout", "--backend", "herdr-core", "--harness", harness,
       *(["--model", model] if model else []))
    meta = Path("home/state/hclab.meta")
    prior = meta.read_text()
    if real:
        answered = turns(fm, meta)
        note, reply = challenge("HC_RELAUNCH_")
        note = "The sleep was cancelled. Do not repeat it. " + note
    else:
        require(b"\xe2\x81\xa3FIRSTMATE_OP: v1 launch-brief" in Path("typed").read_bytes())
        require(fm("context-use").strip() == "43%" and "Context 43%" in fm("peek", "65"))
        fm("control", "interrupt")
        note = "fixture"
    fm("control", "relaunch", "--note", note)
    require(not set(line for line in prior.splitlines() if line.startswith(
        ("window=", "hc_token=", "spawn_gen="))).intersection(meta.read_text().splitlines()))
    if real:
        wait_for(lambda: answered(reply), 120)
    fm("control", "exit")
    Path("home/data/hclab/report.md").write_text("## Summary\nComplete.\n")
    Path("home/state/hclab.status").write_text("done: fixture\n")
    run("bash", ROOT / "bin/fm-captain-hold.sh", "complete", "hclab", "--none")
    fm("teardown")
    require(not meta.exists())
    with socket.socket(socket.AF_UNIX) as sock:
        require(not home.connect(sock).call("terminal.list", all=True)["terminals"])
    if real:
        print("Core spawn, steer, interrupt, fresh relaunch, exit and teardown verified")
    else:
        print("Core spawn, 43% context, interrupt, fresh relaunch and teardown verified")


def running_sleep(agent):
    pending = [agent]
    for parent in pending:
        for children in Path(f"/proc/{parent}/task").glob("*/children"):
            try:
                pids = children.read_text().split()
            except (FileNotFoundError, ProcessLookupError):
                continue
            for pid in map(int, pids):
                try:
                    if Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0") == [b"sleep", b"61.7", b""]:
                        return pid
                except (FileNotFoundError, ProcessLookupError):
                    continue
                pending.append(pid)


def turns(fm, meta):
    # A real tool takes its brief, a steer and an interrupt through the
    # same scripts Firstmate uses, on a terminal a viewer has already seen.
    inbox = Path("home/state/hclab.inbox/handled")
    lab = Home(os.environ["FM_HOME"])

    def bound():
        window = [line[7:] for line in meta.read_text().splitlines() if line.startswith("window=")]
        return lab.meta(*window)

    def check(script):
        return bash(script, bound()["window"], AGENT)

    def composer():
        return check('fm_backend_composer_state herdr-core "$1" fm-hclab 2>/dev/null')

    def busy():
        return check('. "$FM_BACKEND_LIB_DIR/fm-busy-lib.sh"\n'
                     'fm_busy_classify_live herdr-core "$1" "$2" hclab "$FM_HOME/state" fm-hclab')

    def shown(text):
        try:
            return text in fm("peek", "60")
        except subprocess.CalledProcessError:
            return False  # a capture taken mid-repaint is refused

    def running():
        level = busy()
        if level.startswith("busy "):
            pid = running_sleep(int(check('fm_hc pid "$1" fm-hclab')))
            if pid:
                print("running turn reads", level, flush=True)
                return pid

    def settled():
        m = bound()
        with socket.socket(socket.AF_UNIX) as sock:
            status = terminal_status(lab.get(lab.connect(sock), m))
        return (status in ("idle", "done") and composer() == "empty"
                and (AGENT == "agy" or busy().startswith("idle ")))

    def answered(reply):
        return shown(reply) and settled()

    wait_for(lambda: answered("HC_READY"), 120)
    print("brief processed, context", fm("context-use").strip(), "busy", busy(), flush=True)
    subprocess.run([EXE, "label", bound()["hc_address"], "herdr.seen=2"], check=True,
                   stdout=subprocess.DEVNULL, timeout=10)
    steer, reply = challenge("HC_OK_")
    fm("send", steer)
    wait_for(lambda: any(inbox.glob("*.msg")) and answered(reply), 120)
    print("viewed worker answered and moved its steer", flush=True)
    fm("send", "Run this shell command now and wait for it: sleep 61.7")
    pid = wait_for(running, 240)
    start = int(proc(pid)[3]) / os.sysconf("SC_CLK_TCK")
    fm("control", "interrupt")
    wait_for(lambda: not Path(f"/proc/{pid}").exists(), 30)
    require(time.clock_gettime(time.CLOCK_BOOTTIME) - start < 60)
    if AGENT == "agy":
        wait_for(lambda: answered("Interrupted ·"), 30)
    else:
        wait_for(settled, 30)
    print("interrupt ended the running turn", flush=True)
    return answered


def untrust(tmp):
    # The launch registers its task copy in agy's trust list. Drop only that.
    source = Path(USER_HOME, ".gemini/antigravity-cli/settings.json")
    if not source.exists():
        return
    store = source.resolve(strict=True)
    require(store.is_file() and store.stat().st_uid == os.getuid() and os.access(store, os.W_OK))
    original = store.read_bytes()
    settings = json.loads(original)
    require(isinstance(settings, dict))
    paths = settings.get("trustedWorkspaces", [])
    require(isinstance(paths, list))
    worktree = str(Path(tmp).resolve() / "copies/hclab/worktree")
    if worktree not in paths:
        return
    settings["trustedWorkspaces"] = [path for path in paths if path != worktree]
    stage = tempfile.NamedTemporaryFile(dir=store.parent, mode="w", delete=False)
    try:
        with stage:
            json.dump(settings, stage, indent=2)
            stage.write("\n")
        if source.resolve(strict=True) != store or store.read_bytes() != original:
            raise RuntimeError(f"{source} changed during cleanup, refusing to overwrite it")
        os.replace(stage.name, store)
        require(worktree not in json.loads(store.read_bytes())["trustedWorkspaces"])
    finally:
        Path(stage.name).unlink(missing_ok=True)


def lab(tmp):
    os.chdir(tmp)
    config = Path("home/config")
    config.mkdir(parents=True)
    model = configure_probe(AGENT, config)
    session = "fmtest-" + secrets.token_hex(5)
    # Keep the holder paths below Unix socket limits even under long TMPDIRs.
    env = dict(HOME=tmp, PATH=os.environ["PATH"], LANG="C.UTF-8", SHELL="/bin/sh",
               XDG_CONFIG_HOME=tmp+"/config", XDG_STATE_HOME=tmp+"/xdg",
               XDG_RUNTIME_DIR=f"/proc/{os.getpid()}/cwd", HERDR_APP_HOME=tmp+"/app",
               HC_SESSION=session, TMPDIR=tmp, FM_HOME=tmp)
    if AGENT == "fixture":
        env["PATH"] = tmp + "/tools:" + env["PATH"]
    if AGENT in SPAWNED:
        env["HOME"] = USER_HOME
        if BUS:
            env["DBUS_SESSION_BUS_ADDRESS"] = BUS
    os.environ.clear()
    os.environ.update(env)
    Path("state").mkdir()
    Path("config").mkdir()
    Path("config/herdr-core-session").write_text(session)
    home = Home(tmp)
    require(home.socket.parent.parent.resolve() == home.home and not home.socket.exists())
    try:
        subprocess.run([EXE, "server", "start"], check=True, stdout=subprocess.DEVNULL, timeout=10)
        if AGENT in COMMANDS:
            test(home)
        else:
            lifecycle(home, model)
    finally:
        try:
            if home.socket.exists():
                require(home.socket.resolve() == home.home / "herdr-core" / (session + ".sock"))
                subprocess.run([EXE, "server", "stop"], check=True, stdout=subprocess.DEVNULL, timeout=10)
                require(not home.socket.exists())
        finally:
            if AGENT == "agy":
                untrust(tmp)


if __name__ == "__main__":
    EXE = str(Path(shutil.which("herdr-core")).resolve())
    AGENT = sys.argv[1]
    with tempfile.TemporaryDirectory() as temp:
        lab(temp)
