"""Run only through herdr-core-live.test.sh, using an isolated Linux socket."""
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
from herdr_core import Home, FRAME, observe, require

EXE = str(Path(shutil.which("herdr-core")).resolve())
AGENT = sys.argv[1]
USER_HOME = str(Path.home())
CONFIG = os.environ.get("HC_LAB_CLAUDE", "")
COMMAND = {
    "fixture": [],
    "claude": ["env", "HOME=" + USER_HOME, "DISABLE_AUTOUPDATER=1",
               *(["CLAUDE_CONFIG_DIR=" + CONFIG] if CONFIG else []),
               "claude", "--dangerously-skip-permissions", "--settings",
               '{"feedbackDrafts":"off","claudeMdExcludes":["**/CLAUDE.md"]}'],
    "codex": ["env", "CODEX_HOME=" + os.environ.get("HC_LAB_CODEX", ""), "codex",
              "--no-daemon", "--disable", "hooks", "--dangerously-bypass-approvals-and-sandbox"],
    "agy": ["env", "HOME=" + USER_HOME, "DBUS_SESSION_BUS_ADDRESS=" +
            os.environ.get("DBUS_SESSION_BUS_ADDRESS", ""), "agy", "--no-server",
            "--dangerously-skip-permissions"]
}[AGENT]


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
        if predicate():
            return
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
    stage.write_text(shlex.join(["env", "FM_TASK_INBOX=" + str(inbox), *COMMAND]) + "\n")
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
        if AGENT == "agy":
            wait_for(lambda: get().get("status") is not None)
            if (get()["status"]["state"] == "blocked" and
                    "Do you trust the contents of this project?" in screen() and
                    "> Yes, I trust this folder" in screen()):
                key("Enter")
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
                      "using the FM_TASK_INBOX environment variable and do nothing else.")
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
            bash('''rec=$(fm_task_inbox_write "$FM_HOME/state" hc-test "Reply OK only.")
                    fm_task_inbox_ring herdr-core "$1" "$rec" fm-hc-test''', window)
            wait_for(lambda: any((inbox / "handled").glob("*.read")), 45)
            print("doorbell read", flush=True)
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


def lifecycle(home):
    # A standalone temporary Git repository exercises the real allocator,
    # launch, control and teardown scripts without touching this repository.
    def run(*args):
        return subprocess.check_output(args, text=True, timeout=75)

    for d in ("tools", "home/state", "home/config", "home/data/hclab", "home/projects"):
        Path(d).mkdir(parents=True)
    Path("home/config/herdr-core-session").write_text(home.session)
    Path("home/config/git-worktree-root").write_text(str(Path.cwd() / "copies") + "\n")
    Path("home/data/hclab/brief.md").write_text(
        "# Task\n## Captain's intent\nRun the fixture.\n\n## Firstmate spec\nNo side effects.\n")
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
    fm("spawn", proj, "--scout", "--backend", "herdr-core", "--harness", "codex")
    meta = Path("home/state/hclab.meta")
    prior = meta.read_text()
    require(b"\xe2\x81\xa3FIRSTMATE_OP: v1 launch-brief" in Path("typed").read_bytes())
    require(fm("context-use").strip() == "43%" and "Context 43%" in fm("peek", "65"))
    fm("control", "interrupt")
    fm("control", "relaunch", "--note", "fixture")
    require(not set(line for line in prior.splitlines() if line.startswith(
        ("window=", "hc_token=", "spawn_gen="))).intersection(meta.read_text().splitlines()))
    fm("control", "exit")
    Path("home/data/hclab/report.md").write_text("## Summary\nComplete.\n")
    Path("home/state/hclab.status").write_text("done: fixture\n")
    run("bash", ROOT / "bin/fm-captain-hold.sh", "complete", "hclab", "--none")
    fm("teardown")
    require(not meta.exists())
    with socket.socket(socket.AF_UNIX) as sock:
        require(not home.connect(sock).call("terminal.list", all=True)["terminals"])
    print("Core spawn, 43% context, interrupt, fresh relaunch and teardown verified")


def lab(tmp):
    os.chdir(tmp)
    session = "fmtest-" + secrets.token_hex(5)
    # Keep the holder paths below Unix socket limits even under long TMPDIRs.
    env = dict(HOME=tmp, PATH=os.environ["PATH"], LANG="C.UTF-8", SHELL="/bin/sh",
               XDG_CONFIG_HOME=tmp+"/config", XDG_STATE_HOME=tmp+"/xdg",
               XDG_RUNTIME_DIR=f"/proc/{os.getpid()}/cwd", HERDR_APP_HOME=tmp+"/app",
               HC_SESSION=session, TMPDIR=tmp, FM_HOME=tmp)
    if AGENT == "fixture":
        env["PATH"] = tmp + "/tools:" + env["PATH"]
    os.environ.clear()
    os.environ.update(env)
    Path("state").mkdir()
    Path("config").mkdir()
    Path("config/herdr-core-session").write_text(session)
    home = Home(tmp)
    require(home.socket.parent.parent.resolve() == home.home and not home.socket.exists())
    try:
        subprocess.run([EXE, "server", "start"], check=True, stdout=subprocess.DEVNULL, timeout=10)
        if AGENT == "fixture":
            lifecycle(home)
        else:
            test(home)
    finally:
        if home.socket.exists():
            require(home.socket.resolve() == home.home / "herdr-core" / (session + ".sock"))
            subprocess.run([EXE, "server", "stop"], check=True, stdout=subprocess.DEVNULL, timeout=10)
            require(not home.socket.exists())


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        lab(temp)
