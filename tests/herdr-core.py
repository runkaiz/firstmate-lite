"""Synthetic Unix socket peers for observable generation-1 contracts."""
from contextlib import redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import socket
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bin/backends"))
from herdr_core import Connection, Grid, Home, close_endpoint, events, observe


def frame(kind, body, channel=1):
    return channel.to_bytes(4, "little") + bytes([kind]) + len(body).to_bytes(4, "little") + body


class Core(unittest.TestCase):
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

    def test_bindings(self):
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
        original = path.read_text()
        for harness in ("agy", "pi", "omp"):
            path.write_text(original.replace("harness=codex", "harness=" + harness))
            with self.assertRaises(ValueError):
                h.meta(t, "fm-item")
        path.write_text(original.replace("harness=codex", "harness=claude"))
        self.assertEqual(h.meta(t)["harness"], "claude")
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

        binding = {"fm.home": hashlib.sha256(os.fsencode(h.home)).digest()[:12].hex(),
                   "fm.task": "93ff67a15a1261b5923d8a64", "fm.token": "a" * 32}

        class Fake:
            info = {"core": {"id": "one"}}
            tags = binding

            def call(self, method, terminal):
                if (method, terminal) != ("terminal.get", "t1b"):
                    raise AssertionError((method, terminal))
                return dict(address="t1b", created_ms=234, pid=4, cwd="/repo",
                            screen="exact", labels=self.tags, keep=False, state="live")

        peer = Fake()
        self.assertEqual(h.get(peer, m)["state"], "live")
        with self.assertRaises(ValueError):
            close_endpoint(h, peer, m)
        for label, foreign_value in (("fm.token", "b" * 32), ("fm.home", "b" * 24),
                                     ("fm.task", "21174f42195ce373d25030e2")):
            with self.subTest(label=label), self.assertRaises(ValueError):
                peer.tags = {**binding, label: foreign_value}
                h.get(peer, m)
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


if __name__ == "__main__":
    unittest.main()
