"""The engine's pipe for the Flutter UI: protocol, handlers, and a real named pipe (Windows only)."""
import os
import json
import sys
import threading
import time
import uuid

import pytest

from nobadfind import engine
from nobadfind.api import Api
from nobadfind.rpc import handlers, protocol
from nobadfind.rpc.events import Events

WIN = sys.platform == "win32"


class FakeApi:
    def __init__(self):
        self.calls = []

    def search(self, text, filters=None, client=None, channel="main"):
        self.calls.append(("search", text, filters))
        return {"results": [{"id": 7, "name": "notes \u2028 r\u00e9sum\u00e9.txt", "dir": "C:\\x", "kind": "text"}],
                "ms": 3}

    def open(self, file_id):
        self.calls.append(("open", file_id))
        return {"ok": True}

    def reveal(self, file_id):
        self.calls.append(("reveal", file_id))
        return {"ok": True}

    def thumbnail(self, file_id):
        return {"url": ""}

    def status_brief(self):
        return {"level": "gentle", "reason": "Gentle: you're using the PC", "phase": "names", "files": 12,
                "paused": ""}

    def downloads(self):
        return {}

    def hide(self):
        self.calls.append(("hide",))
        return {"ok": True}

    def ui_shown(self):
        self.calls.append(("ui_shown",))
        return {"ok": True}


def call(methods, method, params=None, rid=1):
    req = {"jsonrpc": "2.0", "id": rid, "method": method}
    if params is not None:
        req["params"] = params
    return protocol.handle_line(json.dumps(req), methods)


# ---------- protocol ----------
def test_parse_error_and_invalid_requests():
    m = handlers.methods(FakeApi())
    assert protocol.handle_line(b"{nope", m)["error"]["code"] == protocol.PARSE_ERROR
    assert protocol.handle_line(b"\xff\xfe", m)["error"]["code"] == protocol.PARSE_ERROR
    assert protocol.handle_line("[1, 2]", m)["error"]["code"] == protocol.INVALID_REQUEST
    assert protocol.handle_line('{"id": 1, "method": "hello"}', m)["error"]["code"] == protocol.INVALID_REQUEST
    r = protocol.handle_line('{"jsonrpc": "2.0", "id": true, "method": "hello"}', m)
    assert r["error"]["code"] == protocol.INVALID_REQUEST and r["id"] is None
    r = protocol.handle_line('{"jsonrpc": "2.0", "id": [1], "method": "hello"}', m)
    assert r["error"]["code"] == protocol.INVALID_REQUEST


def test_unknown_method_and_bad_params():
    m = handlers.methods(FakeApi())
    assert call(m, "rm_rf")["error"]["code"] == protocol.METHOD_NOT_FOUND
    assert call(m, "open", {"id": "C:\\Windows\\notepad.exe"})["error"]["code"] == protocol.INVALID_PARAMS
    assert call(m, "open", {"id": True})["error"]["code"] == protocol.INVALID_PARAMS
    assert call(m, "open", [5])["error"]["code"] == protocol.INVALID_PARAMS
    assert call(m, "search", {"text": 5})["error"]["code"] == protocol.INVALID_PARAMS
    assert call(m, "search", {"text": "x", "filters": "kind=pdf"})["error"]["code"] == protocol.INVALID_PARAMS


def test_notifications_get_no_reply():
    api = FakeApi()
    m = handlers.methods(api)
    assert protocol.handle_line('{"jsonrpc": "2.0", "method": "open", "params": {"id": 3}}', m) is None
    assert protocol.handle_line('{"jsonrpc": "2.0", "method": "nope"}', m) is None
    assert api.calls == [("open", 3)]


def test_a_failing_handler_is_an_internal_error():
    def boom(params, conn=None):
        raise RuntimeError("secret path C:\\Users\\x")
    r = call({"boom": boom}, "boom")
    assert r["error"] == {"code": protocol.INTERNAL_ERROR, "message": "Internal error"}


def test_methods_call_the_api():
    api = FakeApi()
    m = handlers.methods(api)
    assert call(m, "hello")["result"]["protocol"] == protocol.PROTOCOL
    assert call(m, "search", {"text": "tax", "filters": {"kind": "pdf"}})["result"]["results"][0]["id"] == 7
    assert call(m, "open", {"id": 7})["result"] == {"ok": True, "error": ""}
    assert call(m, "reveal", {"id": 7}, rid="r")["id"] == "r"
    assert call(m, "status")["result"]["files"] == 12
    assert api.calls[0] == ("search", "tax", {"kind": "pdf"})


def test_encode_is_one_ascii_line():
    line = protocol.encode({"name": "a\u2028b\nc\u00e9"})
    assert line.endswith(b"\n") and line.count(b"\n") == 1
    assert json.loads(line) == {"name": "a\u2028b\nc\u00e9"}


def test_line_buffer_splits_and_caps():
    b = protocol.LineBuffer(cap=10)
    assert b.feed(b'{"a":1}\n{"b"') == [b'{"a":1}']
    assert b.feed(b":2}\r\n\n") == [b'{"b":2}']
    with pytest.raises(ValueError):
        b.feed(b"x" * 11)
    with pytest.raises(ValueError):
        protocol.LineBuffer(cap=4).feed(b"12345\n")


# ---------- events ----------
class FakeConn:
    def __init__(self, ok=True):
        self.events, self.shown, self.sent, self.ok = set(), set(), [], ok

    def send(self, obj):
        self.sent.append(obj)
        return self.ok


def test_events_go_only_to_subscribers_and_bad_clients_are_dropped():
    a, b, bad = FakeConn(), FakeConn(), FakeConn(ok=False)
    dropped = []
    ev = Events(lambda: [a, b, bad], dropped.append, FakeApi())
    assert ev.subscribe(a, ["status", "show", "everything"]) == ["show", "status"]
    ev.subscribe(bad, ["show"])
    assert ev.push("show", {"what": "bar"}) == 1
    assert a.sent == [{"jsonrpc": "2.0", "method": "show", "params": {"what": "bar"}}]
    assert b.sent == [] and dropped == [bad]


def test_subscribe_method():
    a = FakeConn()
    ev = Events(lambda: [a], lambda c: None, FakeApi())
    m = handlers.methods(FakeApi(), ev)
    r = protocol.handle_line('{"jsonrpc":"2.0","id":1,"method":"subscribe","params":{"events":["status"]}}', m, a)
    assert r["result"] == {"events": ["status"]} and a.events == {"status"}
    r = protocol.handle_line('{"jsonrpc":"2.0","id":1,"method":"subscribe","params":{"events":"status"}}', m, a)
    assert r["error"]["code"] == protocol.INVALID_PARAMS


def test_status_events_tick():
    a = FakeConn()
    a.events.add("status")
    ev = Events(lambda: [a], lambda c: None, FakeApi(), every=0.05)
    ev.start()
    try:
        deadline = time.time() + 3
        while not a.sent and time.time() < deadline:
            time.sleep(0.02)
    finally:
        ev.stop()
    assert a.sent and a.sent[0]["method"] == "status" and a.sent[0]["params"]["level"] == "gentle"


# ---------- Api.status_brief ----------
class _Ind:
    status = {"phase": "text", "files": 42, "paused": "", "level": "light", "reason": "Light: on battery"}


class _Gov:
    class decision:
        level, reason = "gentle", "Gentle: you're using the PC"


def test_status_brief():
    api = Api.__new__(Api)
    api._indexer, api._governor = _Ind(), None
    assert api.status_brief() == {"level": "light", "reason": "Light: on battery", "phase": "text", "files": 42,
                                  "paused": ""}
    api._governor = _Gov()
    assert api.status_brief()["level"] == "gentle"


# ---------- the engine's main hotkey: show, then "here" ----------
class _Ev:
    def __init__(self):
        self.sent = []

    def show(self, what, text=None):
        self.sent.append(("show", what))

    def here(self, path):
        self.sent.append(("here", path))


def test_main_hotkey_shows_then_finds_here():
    api, ev, later = FakeApi(), _Ev(), []
    api.here = "C:\\old"
    press = engine.here_finder(api, ev, lambda: {77}, foreground=lambda: 5, window_pid=lambda h: 1234,
                               folder=lambda h: "C:\\Users\\me\\Downloads", spawn=later.append)
    press()
    assert ev.sent == [("show", "main")] and api.here == ""
    later.pop()()
    assert ev.sent[-1] == ("here", "C:\\Users\\me\\Downloads") and api.here == "C:\\Users\\me\\Downloads"


def test_main_hotkey_over_our_own_window_keeps_here():
    api, ev, later = FakeApi(), _Ev(), []
    api.here = "C:\\kept"
    press = engine.here_finder(api, ev, lambda: {1234}, foreground=lambda: 5, window_pid=lambda h: 1234,
                               folder=lambda h: "C:\\other", spawn=later.append)
    press()
    assert ev.sent == [("show", "main")] and api.here == "C:\\kept" and later == []


def test_a_newer_hotkey_press_wins():
    api, ev, later = FakeApi(), _Ev(), []
    fronts = iter([5, 6])
    folders = {5: "C:\\first", 6: "C:\\second"}
    press = engine.here_finder(api, ev, lambda: set(), foreground=lambda: next(fronts), window_pid=lambda h: 1,
                               folder=folders.get, spawn=later.append)
    press()
    press()
    later[1]()
    later[0]()                          # the first press's lookup ends last: it's ignored
    assert api.here == "C:\\second" and ev.sent.count(("here", "C:\\first")) == 0


# ---------- engine single-instance rule ----------
def test_engine_lock_name():
    assert engine.lock_name("C:\\U\\NOBAD\\Find", "C:\\U\\NOBAD\\Find") == "Local\\NOBAD-Find"
    other = engine.lock_name("D:\\tmp\\find-measure", "C:\\U\\NOBAD\\Find")
    assert other.startswith("Local\\NOBAD-Find-engine-") and other != engine.lock_name("D:\\x", "C:\\U\\NOBAD\\Find")


# ---------- the real pipe ----------
win_only = pytest.mark.skipif(not WIN, reason="named pipes are Windows only")


@pytest.fixture
def served():
    from nobadfind.rpc import Rpc
    from nobadfind.rpc import server as srv
    name = srv.pipe_name() + "-test-" + uuid.uuid4().hex[:8]      # never the real engine's pipe
    api = FakeApi()
    rpc = Rpc(api, name=name, status_every=0.1)
    assert rpc.start()
    yield rpc, name, api
    rpc.stop()


class Client:
    def __init__(self, name):
        deadline = time.time() + 5
        while True:
            try:
                self.f = open(name, "r+b", buffering=0)
                break
            except OSError:
                if time.time() > deadline:
                    raise
                time.sleep(0.05)
        self.buf = b""

    def send(self, obj_or_bytes):
        data = obj_or_bytes if isinstance(obj_or_bytes, bytes) else (json.dumps(obj_or_bytes) + "\n").encode()
        self.f.write(data)

    def line(self):
        while b"\n" not in self.buf:
            chunk = self.f.read(65536)
            if not chunk:
                raise EOFError
            self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        return json.loads(line)

    def reply(self, rid):
        while True:
            msg = self.line()
            if msg.get("id") == rid:
                return msg

    def close(self):
        self.f.close()


@win_only
def test_pipe_round_trip(served):
    rpc, name, api = served
    c = Client(name)
    try:
        c.send({"jsonrpc": "2.0", "id": 1, "method": "hello"})
        assert c.reply(1)["result"]["protocol"] == 1
        c.send({"jsonrpc": "2.0", "id": 2, "method": "search", "params": {"text": "notes"}})
        r = c.reply(2)["result"]
        assert r["results"][0]["name"] == "notes \u2028 r\u00e9sum\u00e9.txt"
        c.send(b"this is not json\n")
        assert c.line()["error"]["code"] == protocol.PARSE_ERROR
        c.send({"jsonrpc": "2.0", "id": 3, "method": "no_such_thing"})
        assert c.reply(3)["error"]["code"] == protocol.METHOD_NOT_FOUND
        c.send({"jsonrpc": "2.0", "id": 4, "method": "open", "params": {"id": 7}})
        assert c.reply(4)["result"] == {"ok": True, "error": ""}
        assert ("open", 7) in api.calls
    finally:
        c.close()


@win_only
def test_pipe_events(served):
    rpc, name, api = served
    c = Client(name)
    try:
        c.send({"jsonrpc": "2.0", "id": 1, "method": "subscribe", "params": {"events": ["status", "show"]}})
        assert c.reply(1)["result"]["events"] == ["show", "status"]
        msg = c.line()
        while msg.get("method") != "status":
            msg = c.line()
        assert msg["params"]["files"] == 12
        assert rpc.show("bar") == 1
        msg = c.line()
        while msg.get("method") != "show":
            msg = c.line()
        assert msg["params"] == {"what": "bar", "text": None}
    finally:
        c.close()


@win_only
def test_pipe_several_clients_and_reconnect(served):
    rpc, name, api = served
    clients = [Client(name) for _ in range(3)]
    try:
        for i, c in enumerate(clients):
            c.send({"jsonrpc": "2.0", "id": i, "method": "status"})
        for i, c in enumerate(clients):
            assert c.reply(i)["result"]["phase"] == "names"
    finally:
        for c in clients:
            c.close()
    c = Client(name)                    # after they all left, a new one still gets in
    try:
        c.send({"jsonrpc": "2.0", "id": 9, "method": "hello"})
        assert c.reply(9)["result"]["version"]
    finally:
        c.close()


@win_only
def test_pipe_too_big_message_drops_only_that_client(served):
    rpc, name, api = served
    c = Client(name)
    try:
        c.send(b"x" * (protocol.MAX_MESSAGE + 10))
        time.sleep(0.3)                 # read only after the server dropped us: the error must still be there
        assert c.line()["error"]["message"] == "Message too big"
        with pytest.raises((EOFError, OSError)):
            c.line()
    finally:
        try:
            c.close()
        except OSError:
            pass
    c = Client(name)
    try:
        c.send({"jsonrpc": "2.0", "id": 1, "method": "hello"})
        assert c.reply(1)["result"]["protocol"] == 1
    finally:
        c.close()


@win_only
def test_pipe_closing_counts_as_the_window_closing(served):
    """Pipe liveness: a UI that showed its main window and then dies is taken as ui_hidden."""
    rpc, name, api = served
    a, b = Client(name), Client(name)
    try:
        for c in (a, b):
            c.send({"jsonrpc": "2.0", "id": 1, "method": "ui_shown", "params": {}})
            c.reply(1)
        a.close()
        time.sleep(0.3)
        assert ("hide",) not in api.calls            # b still shows its main window
    finally:
        b.close()
    deadline = time.time() + 3
    while ("hide",) not in api.calls and time.time() < deadline:
        time.sleep(0.02)
    assert api.calls.count(("hide",)) == 1


@win_only
def test_pipe_quit_reaches_a_client_that_reads_late(served):
    """Quit's quitting event and its reply are written before the engine closes the pipe, and closing keeps
    what the client hasn't read yet."""
    rpc, name, api = served
    stopping = threading.Event()

    def quit_():
        rpc.events.quitting()
        protocol.after_reply(stopping.set)                 # engine.py: stop.set, then the main loop stops rpc
        return {"ok": True}
    api.quit = quit_
    threading.Thread(target=lambda: (stopping.wait(5), rpc.stop()), daemon=True).start()
    c = Client(name)
    try:
        c.send({"jsonrpc": "2.0", "id": 1, "method": "subscribe", "params": {"events": ["quitting"]}})
        c.reply(1)
        c.send({"jsonrpc": "2.0", "id": 2, "method": "quit", "params": {"confirm": "QUIT"}})
        assert stopping.wait(3)
        time.sleep(0.5)                                    # the engine has closed its end by now
        assert c.line() == {"jsonrpc": "2.0", "method": "quitting", "params": {}}
        assert c.line()["result"] == {"ok": True, "error": ""}
    finally:
        try:
            c.close()
        except OSError:
            pass


@win_only
def test_pipe_ui_shown_then_gone_never_leaves_the_window_shown(served):
    """ui_shown queued, then the pipe closes: the window must end up hidden every time."""
    rpc, name, api = served
    shown = []
    api.ui_shown = lambda: (shown.append(True), {"ok": True})[1]
    api.hide = lambda: (shown.append(False), {"ok": True})[1]
    for _ in range(25):
        c = Client(name)
        c.send({"jsonrpc": "2.0", "id": 1, "method": "ui_shown", "params": {}})
        c.close()
    deadline = time.time() + 5
    while (rpc.server.clients() or (shown and shown[-1])) and time.time() < deadline:
        time.sleep(0.02)
    time.sleep(0.3)
    assert not shown or shown[-1] is False
    assert shown.count(True) == shown.count(False)


@win_only
def test_pipe_slow_calls_dont_hold_up_the_others(served):
    """A folder dialog or a permission prompt waits for the user; search, status and quit still answer."""
    rpc, name, api = served
    gate = threading.Event()
    api.pick_folder = lambda: (gate.wait(10), {"path": ""})[1]
    a, b = Client(name), Client(name)
    try:
        for i in range(6):
            a.send({"jsonrpc": "2.0", "id": i, "method": "pick_folder", "params": {}})
        time.sleep(0.2)
        t0 = time.time()
        b.send({"jsonrpc": "2.0", "id": 99, "method": "status", "params": {}})
        assert b.reply(99)["result"]["files"] == 12
        assert time.time() - t0 < 2
    finally:
        gate.set()
        a.close()
        b.close()


@win_only
def test_pipe_name_already_taken_is_refused(served):
    from nobadfind.rpc.server import Server
    rpc, name, api = served
    other = Server(name=name)
    assert other.start() is False


@win_only
def test_pipe_security():
    from nobadfind.rpc import server as srv
    sid = srv.user_sid()
    assert sid.startswith("S-1-5-")
    assert srv.pipe_name(sid) == "\\\\.\\pipe\\NOBADFind-" + sid
    assert srv.sddl_for(sid) == f"D:P(D;;GA;;;NU)(A;;GA;;;{sid})"
    with pytest.raises(ValueError):
        srv.sddl_for("S-1-1-0)(A;;GA;;;WD")


@win_only
def test_pipe_stop_ends_the_threads(served):
    rpc, name, api = served
    c = Client(name)
    c.send({"jsonrpc": "2.0", "id": 1, "method": "hello"})
    c.reply(1)
    rpc.stop()
    assert not rpc.server.thread.is_alive()
    with pytest.raises((EOFError, OSError)):
        c.line()
    c.close()


def test_engine_flag_parses():
    from nobadfind.app import parse_args
    assert parse_args(["--engine"]).engine is True
    assert parse_args([]).engine is False


# ---------- security review 2026-11-22 (M1): the engine checks the client's process too ----------
def test_client_verdict_refuses_low_integrity_and_appcontainer():
    from nobadfind.rpc.server import client_verdict
    assert client_verdict(0x2000, 0) is None and client_verdict(0x2100, 0) is None
    assert client_verdict(0x3000, 0) is None                       # an elevated UI may read; the engine never is
    assert "low integrity" in client_verdict(0x1000, 0)
    assert "low integrity" in client_verdict(0, 0)
    assert "AppContainer" in client_verdict(0x1000, 1)
    assert client_verdict(-1, 0) and client_verdict(0x2000, None)   # Windows can't say: refused


@win_only
def test_this_test_process_passes_the_real_client_check():
    import os
    from nobadfind.rpc.server import client_problem
    assert client_problem(os.getpid()) is None
    assert client_problem(0)


@win_only
def test_one_client_has_at_most_max_inflight_requests_waiting():
    """Security review 2026-11-22 (L2): past MAX_INFLIGHT the engine stops reading that client until answers go out;
    then everything is answered."""
    from nobadfind.rpc import server as srv
    name = srv.pipe_name() + "-test-" + uuid.uuid4().hex[:8]
    gate, started, lock = threading.Event(), [], threading.Lock()

    def block(params, conn):
        with lock:
            started.append(params.get("i"))
        gate.wait(10)
        return {"ok": True}
    s = srv.Server(methods={"block": block}, name=name)
    s.slow = {"block"}                                   # a thread each: how many started is what was accepted
    assert s.start()
    try:
        c = Client(name)
        n = srv.MAX_INFLIGHT + 8
        for i in range(n):
            c.send({"jsonrpc": "2.0", "id": i, "method": "block", "params": {"i": i}})
        time.sleep(0.5)
        with lock:
            assert len(started) == srv.MAX_INFLIGHT
        gate.set()
        got = {c.line()["id"] for _ in range(n)}
        assert got == set(range(n))
        c.close()
    finally:
        gate.set()
        s.stop()


@win_only
def test_a_refused_client_is_dropped_before_anything_is_read():
    from nobadfind.rpc.server import Server, pipe_name
    name = pipe_name() + "-test-" + uuid.uuid4().hex[:8]
    asked = []
    s = Server(methods={"hello": lambda p, c: {"protocol": 1}}, name=name,
               check_client=lambda pid: asked.append(pid) or "the client runs at low integrity")
    assert s.start()
    try:
        c = Client(name)
        try:
            c.send({"jsonrpc": "2.0", "id": 1, "method": "hello"})
        except OSError:
            pass                                                    # already gone
        with pytest.raises((EOFError, OSError)):
            c.line()
        c.close()
        assert asked and asked[0] > 0 and s.clients() == []
    finally:
        s.stop()


# ---------- the status lane (1.2.0 S2) ----------
# What each lane method may do besides reporting (pinned: a new effect must be named here, on purpose).
LANE_KNOWN_EFFECTS = {
    "status": "none (dict reads)",
    "status_full": "may retry saving the protected forgotten list; may start the background phase count",
    "scope_info": "may start a background count",
    "hardware": "first call may run the blocking hardware scan",
    "capability_state": "first call may run the blocking hardware scan",
    "storage_use": "reads file sizes under the data folder",
    "models": "first call may run the blocking hardware scan",
    "performance_state": "first call may run the blocking hardware scan",
    "turbo_state": "reads the turbo service state",
    "wsearch_state": "runs sc queries",
}


def test_state_reports_lane_names_match_contract_and_dart():
    """The lane is "state reports", not "pure functions": each name is a contract method, has its known effects
    written down above, is never a slow (user-waiting) method, and the Dart retry list is the same set."""
    import re
    contract = json.load(open(os.path.join(os.path.dirname(__file__), "..", "contract", "methods.schema.json"),
                              encoding="utf-8"))
    assert handlers.STATUS_LANE <= set(contract["methods"])
    assert handlers.STATUS_LANE == set(LANE_KNOWN_EFFECTS)
    assert "search" not in handlers.STATUS_LANE and not handlers.STATUS_LANE & handlers.SLOW
    dart = open(os.path.join(os.path.dirname(__file__), "..", "ui_flutter", "lib", "engine", "rpc.dart"),
                encoding="utf-8").read()
    block = dart[dart.index("const statusLane"):]
    block = block[:block.index("};")]
    assert set(re.findall(r"'([a-z_]+)'", block)) == handlers.STATUS_LANE


def test_state_reports_never_write_settings_download_or_change_the_index(tmp_path, monkeypatch):
    """Whatever a lane method does on a fresh engine, it must not save settings, download, or write the index."""
    from nobadfind import api as api_mod, embed, settings
    from nobadfind.store import Store
    s = Store(str(tmp_path / "i.db"), encrypt=False)
    st = settings.Settings(str(tmp_path / "s.json"))
    a = api_mod.Api(s, st, FakeIx(), None)
    boom = []

    def forbid(what):
        def f(*args, **kw):
            boom.append(what)
            raise AssertionError(f"a state report called {what}")
        return f
    monkeypatch.setattr(settings.Settings, "update", forbid("Settings.update"))
    monkeypatch.setattr(settings.Settings, "_save", forbid("Settings._save"))
    monkeypatch.setattr(embed, "_fetch_verified", forbid("embed._fetch_verified"))
    for name in dir(Store):
        if name.startswith(("set_", "upsert_", "remove_", "add_", "reset_", "delete_", "clear_", "drop_",
                            "put_", "write_")):
            monkeypatch.setattr(Store, name, forbid("Store." + name))
    api_methods = handlers.methods(a, None)
    failed = []
    for m in sorted(handlers.STATUS_LANE):
        try:
            api_methods[m]({}, None)
        except AssertionError:
            raise
        except Exception as e:         # a fake engine may lack parts; only the forbidden writes matter here
            failed.append(f"{m}: {type(e).__name__}")
        if getattr(a, "_refresher", None) is not None:
            a._refresher.join(10)
    assert not boom
    assert len(failed) <= 3, failed        # most of them really ran
    s.close()


class FakeIx:
    embedder = photo_text = pindex = None
    drive_list = []
    status = {"phase": "text", "files": 3, "texts": 0, "vectors": 0, "paused": "", "rate": 0, "errors": 0,
              "plan": {}, "last_scan": 0}

    def models_loaded(self):
        return []

    def roots(self, drives=None):
        return []

    def worker_names(self):
        return {}


@win_only
def test_search_answers_while_status_is_slow(served):
    rpc, name, api = served
    gate = threading.Event()
    api.status = lambda: (gate.wait(10), {"files": 1})[1]
    c = Client(name)
    try:
        for i in range(6):
            c.send({"jsonrpc": "2.0", "id": i, "method": "status_full", "params": {}})
        time.sleep(0.2)
        t0 = time.time()
        c.send({"jsonrpc": "2.0", "id": 99, "method": "search", "params": {"text": "x"}})
        assert "result" in c.reply(99)
        assert time.time() - t0 < 0.5
    finally:
        gate.set()
        c.close()


@win_only
def test_status_lane_is_bounded(served):
    """One client may have 2 running + 4 waiting status-lane calls; the next ones get a "busy" error at once and
    the ones accepted are all answered."""
    rpc, name, api = served
    gate = threading.Event()
    api.status = lambda: (gate.wait(10), {"files": 1})[1]
    c = Client(name)
    try:
        for i in range(9):
            c.send({"jsonrpc": "2.0", "id": i, "method": "status_full", "params": {}})
        busy = {}
        t0 = time.time()
        while len(busy) < 3:
            m = c.line()
            assert "error" in m
            busy[m["id"]] = m["error"]["message"]
        assert time.time() - t0 < 2
        assert set(busy) == {6, 7, 8} and all(v.startswith("busy") for v in busy.values())
        gate.set()
        assert {c.line()["id"] for _ in range(6)} == set(range(6))
    finally:
        gate.set()
        c.close()


@win_only
def test_the_cheap_status_beat_is_never_refused_or_delayed(served):
    """`status` (the liveness beat, dict reads only) is answered even while the lane's workers and its per-client
    budget are used up by slow reports."""
    rpc, name, api = served
    gate = threading.Event()
    api.status = lambda: (gate.wait(10), {"files": 1})[1]
    c = Client(name)
    try:
        for i in range(9):
            c.send({"jsonrpc": "2.0", "id": i, "method": "status_full", "params": {}})
        time.sleep(0.2)
        c.send({"jsonrpc": "2.0", "id": 99, "method": "status", "params": {}})
        t0 = time.time()
        while True:
            m = c.line()
            if m["id"] == 99:
                break
        assert "result" in m and time.time() - t0 < 0.5
    finally:
        gate.set()
        c.close()


@win_only
def test_search_can_rank_while_all_preview_workers_are_busy(served):
    rpc, name, api = served
    release_previews = threading.Event()
    previews_running = threading.Barrier(5)
    search_started = threading.Event()
    search = api.search

    def thumbnail(_id):
        previews_running.wait(10)
        release_previews.wait(10)
        return {"url": ""}

    def rank(*args, **kwargs):
        search_started.set()
        return search(*args, **kwargs)

    api.thumbnail = thumbnail
    api.search = rank
    c = Client(name)
    try:
        for rid in range(4):
            c.send({"jsonrpc": "2.0", "id": rid, "method": "thumbnail", "params": {"id": rid + 1}})
        previews_running.wait(10)
        c.send({"jsonrpc": "2.0", "id": 99, "method": "search", "params": {"text": "report", "channel": "bar"}})
        assert search_started.wait(5), "Ranking waited for a preview worker"
        bar = c.reply(99)["result"]
        c.send({"jsonrpc": "2.0", "id": 100, "method": "search", "params": {"text": "report", "channel": "main"}})
        assert c.reply(100)["result"]["results"] == bar["results"]
        assert bar["results"][0]["id"] == 7
    finally:
        release_previews.set()
        c.close()
