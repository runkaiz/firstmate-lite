"""Synthetic Unix socket peers for observable generation-1 contracts."""
from contextlib import redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import pty
import runpy
import signal
import socket
import sys
import time
import unittest
from unittest.mock import Mock, call, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bin/backends"))
from herdr_core import (Connection, Grid, Home, Missing, close_endpoint, events, main, observe,
                        proc, process)


def frame(kind, body, channel=1):
    return channel.to_bytes(4, "little") + bytes([kind]) + len(body).to_bytes(4, "little") + body


class Core(unittest.TestCase):
    def test_live_probe_selection(self):
        config = Path(os.environ["FM_HOME"]) / "config"
        configure = runpy.run_path(str(Path(__file__).with_name("herdr-core-live.py")))["configure_probe"]
        with patch.dict(os.environ, FM_TEST_AMBIENT_PI_CODING_AGENT_DIR="/accounts/work"):
            for agent in ("fixture", "claude", "codex", "omp", "agy"):
                os.environ["HC_LAB_MODEL_" + agent.upper()] = "provider/model"
                self.assertEqual(configure(agent, config), "provider/model" if agent in ("omp", "agy") else "")
            for model in ("", "unqualified", "provider/"):
                os.environ["HC_LAB_MODEL_PI"] = model
                with self.assertRaises(ValueError):
                    configure("pi", config)
            self.assertFalse((config / "pi-account").exists())
            del os.environ["FM_TEST_AMBIENT_PI_CODING_AGENT_DIR"]
            del os.environ["HC_LAB_MODEL_PI"]
            self.assertEqual(configure("pi", config), "")
            self.assertFalse((config / "pi-account").exists())

    def test_agy_cleanup(self):
        home = Path(os.environ["FM_HOME"])
        with patch.dict(os.environ, HOME=str(home)):
            untrust = runpy.run_path(str(Path(__file__).with_name("herdr-core-live.py")))["untrust"]
        store = home / ".gemini/antigravity-cli/settings.json"
        store.parent.mkdir(parents=True)
        target = home / "settings"
        store.symlink_to(target)
        worktree = str(home / "copies/hclab/worktree")
        settings = {"model": "original", "trustedWorkspaces": ["/other", worktree]}
        target.write_text(json.dumps(settings))
        untrust(home)
        self.assertTrue(store.is_symlink())
        self.assertEqual(json.loads(target.read_bytes()), {"model": "original", "trustedWorkspaces": ["/other"]})
        self.assertEqual(target.stat().st_mode & 0o077, 0)

        target.write_text(json.dumps(settings))
        updated = dict(settings, model="new")
        dump = json.dump

        def concurrent_write(*args, **kwargs):
            target.write_text(json.dumps(updated))
            dump(*args, **kwargs)

        with patch("json.dump", concurrent_write), self.assertRaises(RuntimeError):
            untrust(home)
        self.assertEqual(json.loads(store.read_bytes()), updated)

    def capture(self, suffix, credits=()):
        term = dict(cols=16, rows=3, state="live", pid=4, address="t1b",
                    created_ms=123, screen="exact", labels={})
        answer = dict(jsonrpc="2.0", id=1, result=dict(terminal=term, channel=1,
                                                      resize_notifications=True))
        a, b = socket.socketpair()
        with a, b:
            b.sendall(frame(0, json.dumps(answer).encode(), 0)
                      + frame(3, bytes.fromhex("10 00 03 00")) + suffix)
            b.shutdown(socket.SHUT_WR)
            c = Connection(a)
            c.framed = True
            grid = observe(c, term)
            a.shutdown(socket.SHUT_WR)
            with b.makefile("rb") as wire:
                self.assertEqual(wire.read(5), bytes.fromhex("00 00 00 00 00"))
                size = int.from_bytes(wire.read(4), "little")
                request = json.loads(wire.read(size))
                for count in credits:
                    self.assertEqual(wire.read(13), bytes.fromhex("01 00 00 00 01 04 00 00 00")
                                     + count.to_bytes(4, "little"))
                self.assertEqual(wire.read(), bytes.fromhex("01 00 00 00 02 00 00 00 00"))
            self.assertEqual(request["method"], "terminal.attach")
            self.assertEqual(request["params"], dict(terminal="t1b", cols=16, rows=3,
                             observe=True, history=0, resize_notifications=True))
            return grid

    def test_paint(self):
        data = ("\x18\033[!p\033[?1049h\033[2mdim\033[0m\033[38;5;8mpal"
                "\033[0m\033[38;2;75;75;75mgrey\033[0m界123456\033[2;3H\033(B\033[?9001l").encode()
        i = data.index("界".encode()) + 1
        g = self.capture(frame(0, data[:i]) + frame(0, data[i:]) + frame(2, b""),
                         (i, len(data) - i))
        self.assertTrue(g.alt)
        self.assertEqual((g.x, g.y), (2, 1))
        self.assertEqual(g.render(False), "dimpalgrey界1234\n56\n")
        for style in ("2", "38;5;8", "38;2;75;75;75"):
            self.assertIn("\033[" + style + "m", g.render(True))

    def test_painted_spaces(self):
        grid = Grid(16, 1).paint(b"\x18\033[!p/exit  \033[?9001l")
        self.assertEqual(grid.render(True), "/exit  ")

    def test_refusals(self):
        for bad in (frame(0, b"partial")[:-1], frame(2, b"{}"), frame(3, b""),
                    frame(0, b"", 5), bytes.fromhex("01 00 00 00 00 00 00 00 02"),
                    frame(0, b"\x18\033[!p\033[?9001l") + frame(3, b"")):
            with self.assertRaises(ValueError):
                self.capture(bad)
        with self.assertRaises(ValueError):
            Grid(80, 24).paint(b"\033[2mhalf")

    def bound_task(self):
        h = Home(os.environ["FM_HOME"])
        t = "hc:default:t1b"
        path = h.state / "item.meta"
        path.write_text(f"""backend=herdr-core
hc_session=default
hc_address=t1b
window={t}
hc_pid=4
hc_start=123
hc_home={h.home}
hc_socket={h.socket}
hc_created_ms=234
hc_token={'a'*32}
hc_core=one
worktree=/repo
project=repo
endpoint_task_id=item
spawn_gen=s333.1
harness=codex
""")
        binding = {"fm.home": hashlib.sha256(os.fsencode(h.home)).digest()[:12].hex(),
                   "fm.task": "93ff67a15a1261b5923d8a64", "fm.token": "a" * 32}
        terminal = dict(address="t1b", created_ms=234, pid=4, cwd="/repo", screen="exact",
                        labels=binding, keep=False, state="live", turn=7, status={"state": "idle"})
        return h, t, path, terminal

    def test_blocked_record_overrides_root(self):
        h, window, _, terminal = self.bound_task()
        idle = dict(terminal, cols=16, rows=3)
        blocked = dict(idle, records={"agent": {"state": "blocked"}})
        peer = Mock(info={"core": {"id": "one"}})
        peer.call.return_value = {"seq": 1, "terminals": [blocked]}
        peer.read.side_effect = TimeoutError
        with redirect_stdout(io.StringIO()) as out:
            events(h, peer, 1, [window])
        self.assertEqual(out.getvalue().strip(), window)

        grid = Grid(16, 3).paint("\x18\033[!p› \033[?9001l".encode())
        with patch.object(Home, "connect", return_value=peer), patch("herdr_core.process", return_value=4), \
                patch("herdr_core.observe", return_value=grid):
            for observation, expected in ((idle, "unknown"), (blocked, "blocked"),
                                          (dict(blocked, status={"state": "working"}), "blocked")):
                peer.call.return_value = observation
                with redirect_stdout(io.StringIO()) as out:
                    main("activity", h.home, window, "fm-item")
                self.assertEqual(out.getvalue().strip(), expected)
            for op in ("composer", "send"):
                for reads in ((idle, blocked), (blocked, idle)):
                    with self.subTest(op=op, reads=reads), patch("sys.stdin", io.StringIO("hello")):
                        peer.call.reset_mock()
                        peer.call.side_effect = [*reads, {"turn": 8}]
                        with self.assertRaises(ValueError):
                            main(op, h.home, window, "fm-item")
                        self.assertNotIn("terminal.send", [c.args[0] for c in peer.call.call_args_list])
            peer.call.side_effect = [idle, idle, idle, idle, {"turn": 8}]
            with redirect_stdout(io.StringIO()) as out, patch("sys.stdin", io.StringIO("hello")):
                main("composer", h.home, window, "fm-item")
                main("send", h.home, window, "fm-item")
            self.assertIn("codex\tidle\t7\n", out.getvalue())
            peer.call.assert_called_with("terminal.send", terminal="t1b", text="hello", wait=False)

    def test_pi_project_trust(self):
        h, window, path, terminal = self.bound_task()
        original = path.read_text()
        path.write_text(original.replace("harness=codex", "harness=pi"))
        dialog = (" Trust project folder?\r\n /repo\r\n\r\n"
                  " \033[32m→ Trust\033[0m\r\n   Trust parent folder (/)\r\n"
                  "   Trust (this session only)\r\n   Do not trust\r\n"
                  "   Do not trust (this session only)\r\n"
                  " ↑↓ navigate  enter select  escape/ctrl+c cancel")
        blocked = dict(terminal, cols=80, rows=16, status={"state": "blocked"})
        peer = Mock(info={"core": {"id": "one"}})
        enter = call("terminal.keys", terminal="t1b", keys=["enter"])
        with patch.object(Home, "connect", return_value=peer), patch("herdr_core.process", return_value=4), \
                patch("herdr_core.observe") as capture:
            def answer(screen, after=blocked):
                peer.call.reset_mock()
                peer.call.side_effect = [blocked, after, {}]
                capture.return_value = Grid(80, 16).paint(("\x18\033[!p" + screen + "\033[?9001l").encode())
                main("pi-trust", h.home, window, "fm-item")

            answer(dialog)
            self.assertEqual(peer.call.call_args_list[-1], enter)
            border = "─" * blocked["cols"]
            bordered = border + "\r\n\r\n" + dialog + "\r\n\r\n" + border
            answer(bordered)
            self.assertEqual(peer.call.call_args_list[-1], enter)
            for screen in (dialog.replace("/repo", "/other"), dialog.replace("→ Trust", "→ Trust parent folder (/)"),
                           bordered + "\r\nDraft", bordered.replace("/repo", "/other"),
                           dialog.replace("Trust parent folder", "→ Trust parent folder"),
                           dialog.replace("Do not trust", "Other"), dialog + "\r\nDraft"):
                with self.assertRaises(ValueError):
                    answer(screen)
                self.assertNotIn(enter, peer.call.call_args_list)
            with self.assertRaises(ValueError):
                answer(dialog, dict(blocked, turn=8))
            self.assertNotIn(enter, peer.call.call_args_list)
            path.write_text(original)
            with self.assertRaises(ValueError):
                answer(dialog)
            self.assertNotIn(enter, peer.call.call_args_list)

    def test_key_delivery(self):
        h, window, _, idle = self.bound_task()
        blocked = dict(idle, status={"state": "blocked"})
        get = call("terminal.get", terminal="t1b")
        enter = call("terminal.keys", terminal="t1b", keys=["enter"])
        peer = Mock(info={"core": {"id": "one"}})
        with patch.object(Home, "connect", return_value=peer), patch("herdr_core.process", return_value=4):
            for changed in (blocked, dict(idle, turn=8), dict(idle, status={"state": "working"}),
                            dict(idle, records={"agent": {"state": "blocked"}})):
                for reads in ((idle, changed), (changed, idle)):
                    with self.subTest(reads=reads):
                        peer.call.reset_mock()
                        peer.call.side_effect = [*reads, {}]
                        with self.assertRaises(ValueError):
                            main("keys", h.home, window, "fm-item", "enter", "7")
                        self.assertEqual(peer.call.call_args_list, [get, get])
            for terminal, args in ((idle, ("enter", "7")), (blocked, ("enter",)),
                                   (dict(idle, records={"agent": {"state": "blocked"}}), ("enter",))):
                peer.call.reset_mock()
                peer.call.side_effect = [terminal, terminal, {}]
                main("keys", h.home, window, "fm-item", *args)
                self.assertEqual(peer.call.call_args_list, [get, get, enter])
            peer.call.reset_mock()
            peer.call.side_effect = [idle, idle, {}]
            with self.assertRaises(ValueError):
                main("keys", h.home, window, "fm-item", "ctrl+u")
            self.assertNotIn("terminal.keys", [c.args[0] for c in peer.call.call_args_list])

    def test_unconsumed_release(self):
        h, window, path, terminal = self.bound_task()
        path.write_text(path.read_text().replace("hc_pid=4", "hc_pid=999999999"))
        finished = dict(terminal, pid=999999999, state="finished", reason="exited", finished_ms=456)
        removed = {"removed": "t1b"}
        release = h.state / (".hc-launch-" + "a" * 32)
        other = h.state / (".hc-launch-" + "b" * 32)
        other.touch(mode=0o600)
        peer = Mock(info={"core": {"id": "one"}})
        with patch.object(Home, "connect", return_value=peer):
            release.touch(mode=0o600)
            peer.call.side_effect = [finished, removed, finished]
            with self.assertRaises(ValueError):
                main("remove", h.home, window, "fm-item")
            self.assertTrue(release.exists())
            for replies in ([finished, removed, Missing()], [Missing()]):
                release.touch(mode=0o600)
                peer.call.side_effect = replies
                main("remove", h.home, window, "fm-item")
                self.assertFalse(release.exists())
                self.assertTrue(other.exists())
            peer.call.side_effect = [Missing()]
            main("remove", h.home, window, "fm-item")
            self.assertTrue(other.exists())

    def test_bindings(self):
        h, t, path, terminal = self.bound_task()
        original = path.read_text()
        for harness in ("grok", "opencode", "antigravity", "sh", ""):
            path.write_text(original.replace("harness=codex", "harness=" + harness))
            with self.assertRaises(ValueError):
                h.meta(t, "fm-item")
        for harness in ("claude", "pi", "omp", "agy"):
            path.write_text(original.replace("harness=codex", "harness=" + harness))
            self.assertEqual(h.meta(t)["harness"], harness)
        path.write_text(original)
        m = h.meta(t, "fm-item")
        class Stream:
            info = {"core": {"id": "one"}}
            def call(self, method, **kwargs):
                assert method == "events.subscribe" and "fm.home" in kwargs["labels"]
                return {"seq": 4, "terminals": []}

            def timeout(self):
                pass

            def read(self):
                return json.dumps(next(self.edges))

        stream = Stream()
        for edge, expected in (
            ({"method": "event", "params": {"seq": 5, "terminal": "t1b"}}, t),
            ({"method": "event", "params": {"seq": 8, "terminal": "t1b"}}, ""),
            ({"method": "missed", "params": {"seq": 9}}, ""),
        ):
            stream.edges = iter([edge])
            out = io.StringIO()
            with redirect_stdout(out):
                events(h, stream, 1, [t])
            self.assertEqual(out.getvalue().strip(), expected)

        peer = Mock(info={"core": {"id": "one"}})
        peer.call.return_value = terminal
        self.assertEqual(h.get(peer, m)["state"], "live")
        peer.call.assert_called_once_with("terminal.get", terminal="t1b")
        with self.assertRaises(ValueError):
            close_endpoint(h, peer, m)
        self.assertEqual(peer.call.call_args_list, [call("terminal.get", terminal="t1b")] * 2)
        for label, foreign_value in (("fm.token", "b" * 32), ("fm.home", "b" * 24),
                                     ("fm.task", "21174f42195ce373d25030e2")):
            with self.subTest(label=label), self.assertRaises(ValueError):
                peer.call.return_value = dict(terminal, labels={**terminal["labels"], label: foreign_value})
                h.get(peer, m)
        # A viewer may add only the turn it last showed.
        for seen in ("0", "1", "42", "9" * 20):
            with self.subTest(seen=seen):
                peer.call.return_value = dict(terminal, labels={**terminal["labels"], "herdr.seen": seen})
                self.assertEqual(h.get(peer, m)["labels"]["herdr.seen"], seen)
        peer.call.return_value = dict(terminal, state="finished", reason="exited", finished_ms=456,
                                      labels={**terminal["labels"], "herdr.seen": "7"})
        self.assertEqual(h.get(peer, m)["state"], "finished")
        refused = [{**terminal["labels"], "herdr.seen": seen} for seen in (
            "", "abc", "-1", "+1", "1 ", " 1", "1\n", "1.0", "0x1", "\u0661", "9" * 21, 1, 1.0,
            True, None, ["1"], {"1": 1})]
        refused += [{**terminal["labels"], key: "1"} for key in (
            "herdr.space", "herdr.tab", "herdr.pinned", "herdr.seen ", "Herdr.seen", "foo", "")]
        pairs = [[key, value] for key, value in terminal["labels"].items()]
        refused += [{**terminal["labels"], "herdr.seen": "1", "herdr.pinned": "1"},
                    {"herdr.seen": "1"}, {}, None, [], "labels", pairs,
                    [["fm.token", "b" * 32], *pairs, ["herdr.seen", "1"]]]
        for missing in terminal["labels"]:
            for seen in ({}, {"herdr.seen": "1"}):
                refused.append({k: v for k, v in terminal["labels"].items() if k != missing} | seen)
                refused.append({**terminal["labels"], missing: "", **seen})
        for label, foreign_value in (("fm.token", "b" * 32), ("fm.home", "b" * 24),
                                     ("fm.task", "21174f42195ce373d25030e2")):
            refused.append({**terminal["labels"], label: foreign_value, "herdr.seen": "1"})
        for tags in refused:
            with self.subTest(labels=tags), self.assertRaises(ValueError):
                peer.call.return_value = dict(terminal, labels=tags)
                h.get(peer, m)
        seen = {**terminal["labels"], "herdr.seen": "1"}
        for change in (dict(keep=True), dict(keep=None), dict(parent="t9"), dict(template="codex"),
                       dict(rm=True), dict(screen="approximate"), dict(cwd="/other"),
                       dict(pid=5), dict(created_ms=235), dict(address="t1c"),
                       dict(state="parked"), dict(reason="lost"),
                       dict(state="finished", reason="lost", finished_ms=456)):
            for tags in (terminal["labels"], seen):
                with self.subTest(change=change, labels=tags), self.assertRaises(ValueError):
                    peer.call.return_value = dict(terminal, labels=tags, **change)
                    h.get(peer, m)
        other = Mock(info={"core": {"id": "two"}})
        other.call.return_value = dict(terminal, labels=seen)
        with self.assertRaises(ValueError):
            h.get(other, m)
        other.call.assert_not_called()
        # A viewed, resized worker keeps capture, steering and exact removal.
        peer.call.reset_mock()
        viewed = dict(terminal, labels=seen, cols=132, rows=43)
        grid = Grid(132, 43).paint("\x18\033[!p› \033[?9001l".encode())
        with patch.object(Home, "connect", return_value=peer), patch("herdr_core.process", return_value=4), \
                patch("herdr_core.observe", return_value=grid) as attach:
            peer.call.side_effect = [viewed, viewed, viewed, viewed, {"turn": 8}, viewed, viewed, {}]
            with redirect_stdout(io.StringIO()) as out, patch("sys.stdin", io.StringIO("hello")):
                main("composer", h.home, t, "fm-item")
                main("send", h.home, t, "fm-item")
                main("keys", h.home, t, "fm-item", "esc")
            self.assertIn("codex\tidle\t7\n", out.getvalue())
            self.assertEqual(attach.call_args.args[1]["labels"], seen)
            self.assertEqual([c.args[0] for c in peer.call.call_args_list],
                             ["terminal.get"] * 4 + ["terminal.send"] + ["terminal.get"] * 2
                             + ["terminal.keys"])
            for resized in (dict(viewed, cols=160, rows=60), dict(viewed, labels=dict(seen, foo="1"))):
                peer.call.reset_mock()
                peer.call.side_effect = [viewed, resized]
                with self.subTest(after=resized), self.assertRaises(ValueError):
                    main("plain", h.home, t, "fm-item")
        with patch.object(Home, "connect", return_value=peer):
            gone = dict(terminal, labels=seen, pid=999999999, state="finished", reason="exited",
                        finished_ms=456)
            path.write_text(original.replace("hc_pid=4", "hc_pid=999999999"))
            peer.call.reset_mock()
            peer.call.side_effect = [gone, {"removed": "t1b"}, Missing()]
            main("remove", h.home, t, "fm-item")
            self.assertEqual([c.args[0] for c in peer.call.call_args_list],
                             ["terminal.get", "terminal.rm", "terminal.get"])
            path.write_text(original)
        peer.call.side_effect = None
        for foreign in ("hc:default:remote/t1b", "hc:other:t1b"):
            with self.assertRaises(ValueError):
                h.meta(foreign)
        with self.assertRaises(ValueError):
            h.meta(t, "fm-other")
        twin = h.state / "other.meta"
        twin.write_text(path.read_text())
        with self.assertRaises(ValueError):
            h.meta(t)
        twin.unlink()
        path.write_text(path.read_text().replace("hc_home=", "hc_home=/other"))
        with self.assertRaises(ValueError):
            h.meta(t)

    def test_viewed_harnesses(self):
        # Every verified tool keeps capture, steering, keys and exact removal
        # on a terminal a viewer has marked and resized.
        h, t, path, terminal = self.bound_task()
        original = path.read_text()
        seen = {**terminal["labels"], "herdr.seen": "3"}
        viewed = dict(terminal, labels=seen, cols=132, rows=43)
        gone = dict(viewed, pid=999999999, state="finished", reason="exited", finished_ms=456)
        grid = Grid(132, 43).paint("\x18\033[!p> \033[?9001l".encode())
        peer = Mock(info={"core": {"id": "one"}})
        for harness in ("pi", "omp", "agy"):
            with self.subTest(harness=harness), patch.object(Home, "connect", return_value=peer):
                path.write_text(original.replace("harness=codex", "harness=" + harness))
                peer.call.reset_mock()
                peer.call.side_effect = [viewed, viewed, viewed, viewed, {"turn": 8, "started": True},
                                         viewed, viewed, {}]
                with patch("herdr_core.process", return_value=4), \
                        patch("herdr_core.observe", return_value=grid), \
                        redirect_stdout(io.StringIO()) as out, patch("sys.stdin", io.StringIO("/quit")):
                    main("composer", h.home, t, "fm-item")
                    main("send", h.home, t, "fm-item")
                    main("keys", h.home, t, "fm-item", "esc")
                shown = out.getvalue()
                self.assertTrue(shown.startswith(harness + "\tidle\t7\n> \n") and shown.endswith("\nstarted\n"))
                self.assertEqual(peer.call.call_args_list[4],
                                 call("terminal.send", terminal="t1b", text="/quit", wait=False))
                self.assertEqual(peer.call.call_args_list[-1],
                                 call("terminal.keys", terminal="t1b", keys=["esc"]))
                with patch("herdr_core.process", return_value=None):
                    peer.call.side_effect = [dict(viewed, labels=dict(seen, foo="1"))]
                    with self.assertRaises(ValueError):
                        main("exists", h.home, t, "fm-item")
                path.write_text(path.read_text().replace("hc_pid=4", "hc_pid=999999999"))
                peer.call.reset_mock()
                peer.call.side_effect = [gone, {"removed": "t1b"}, Missing()]
                main("remove", h.home, t, "fm-item")
                self.assertEqual([c.args[0] for c in peer.call.call_args_list],
                                 ["terminal.get", "terminal.rm", "terminal.get"])

    @unittest.skipUnless(sys.platform == "linux", "process evidence reads Linux /proc")
    def test_foreground_harness(self):
        # Real process trees in the shape Core holds: the launcher's shell
        # leads the terminal's foreground group and the tool is its child.
        base = Path(os.environ["FM_HOME"])
        work, other, tools = base / "work", base / "other", base / "tools"
        for folder in (work, other, tools):
            folder.mkdir()
        for name in ("pi", "omp", "agy", "antigravity", "ompd"):
            delay = "61.7" if name == "agy" else "30"
            (tools / name).write_text(f"#!/bin/sh\nsleep {delay}\n")
            (tools / name).chmod(0o700)

        def tree(name, folder=work):
            pid, fd = pty.fork()
            if pid == 0:
                os.chdir(work)
                os.execv("/bin/bash", ["bash", "--noprofile", "--norc", "-c",
                                       'cd "$1" && "$0"; :', str(tools / name), str(folder)])
            self.addCleanup(os.close, fd)
            self.addCleanup(os.waitpid, pid, 0)
            self.addCleanup(os.killpg, pid, signal.SIGKILL)
            deadline = time.monotonic() + 10
            while True:
                children = Path(f"/proc/{pid}/task/{pid}/children").read_text().split()
                if children and Path(f"/proc/{children[0]}/comm").read_text().strip() == name:
                    return pid, int(children[0])
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.02)

        def found(root, harness, cwd=work):
            m = dict(hc_pid=str(root), hc_start=proc(root)[3], worktree=str(cwd), harness=harness)
            return process(dict(pid=root, foreground={"pid": root}), m)

        for harness, name in (("pi", "pi"), ("omp", "omp"), ("agy", "agy"), ("agy", "antigravity")):
            with self.subTest(harness=harness, name=name):
                root, tool = tree(name)
                self.assertEqual(found(root, harness), tool)
                for foreign in {"claude", "codex", "pi", "omp", "agy"} - {harness}:
                    self.assertIsNone(found(root, foreign))
                with self.assertRaises(ValueError):
                    found(root, harness, other)
                stale = dict(hc_pid=str(root), hc_start="1", worktree=str(work), harness=harness)
                with self.assertRaises(ValueError):
                    process(dict(pid=root, foreground={"pid": root}), stale)
                with self.assertRaises(ValueError):
                    process(dict(pid=root, foreground={"pid": tool}), dict(stale, hc_start=proc(root)[3]))
        live = runpy.run_path(str(Path(__file__).with_name("herdr-core-live.py")))
        _, worker = tree("agy")
        _, other_worker = tree("omp")
        sleep = live["wait_for"](lambda: live["running_sleep"](worker))
        self.assertEqual(proc(sleep)[0], worker)
        self.assertIsNone(live["running_sleep"](other_worker))
        # A longer name sharing the prefix is another program.
        self.assertIsNone(found(tree("ompd")[0], "omp"))
        # A tool that left the task copy is not the bound worker.
        root, _ = tree("pi", other)
        with self.assertRaises(ValueError):
            found(root, "pi")


if __name__ == "__main__":
    unittest.main()
