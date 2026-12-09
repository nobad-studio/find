"""Whole-PC scale (about a million entries): short questions use an index, candidates are capped, and a newer
keystroke cancels the search still running for the same client (tools/bench_search.py measures it)."""
import threading
import time

from nobadfind import search
from nobadfind.store import Store


def _store(tmp_path, names):
    s = Store(str(tmp_path / "i.db"), encrypt=False)
    s.upsert_files([(f"C:/d/{n}", n, "C:/d", "." + n.rsplit(".", 1)[-1], "text", 10, 1.0, 1.0, 1) for n in names])
    return s


def test_short_questions_find_names_by_the_start_of_a_word(tmp_path):
    s = _store(tmp_path, ["tax_2024.pdf", "budget report.xlsx", "Taxi receipt.txt", "status.txt", "x.txt"])
    s.upgrade_name_index()
    names = lambda q: {r["name"] for r in search.search(s, q)["results"]}     # noqa: E731
    assert names("ta") == {"tax_2024.pdf", "Taxi receipt.txt"}               # not "sTAtus": the start of a word
    assert names("re") == {"budget report.xlsx", "Taxi receipt.txt"}
    assert "x.txt" in names("x")


def test_the_name_index_follows_renames_and_deletes(tmp_path):
    s = _store(tmp_path, ["alpha.txt"])
    s.upgrade_name_index()
    s.upsert_files([("C:/d/zeta.txt", "zeta.txt", "C:/d", ".txt", "text", 10, 1.0, 1.0, 1)])
    assert {r["name"] for r in search.search(s, "ze")["results"]} == {"zeta.txt"}
    s.remove_paths(["C:/d/zeta.txt"])
    assert search.search(s, "ze")["results"] == []
    assert s.meta("name_index") == "4" and s.upgrade_name_index() is False      # once


def test_common_words_walk_the_shortest_names_first(tmp_path, monkeypatch):
    """A word in thousands of names: the walk in name-length order finds the best ones without joining them all."""
    names = [f"report {i:04d} final.txt" for i in range(300)] + ["report.txt", "my report.txt"]
    s = _store(tmp_path, names)
    s.upgrade_name_index()
    monkeypatch.setattr(search, "FTS_PROBE", 50)                 # 302 matches count as common here
    plan = " ".join(str(r) for r in s.q("EXPLAIN QUERY PLAN SELECT f.id FROM files f INDEXED BY files_namelen "
                                        "WHERE f.name LIKE '%report%' ORDER BY length(f.name), f.mtime DESC LIMIT 5"))
    assert "files_namelen" in plan and "TEMP B-TREE" not in plan.upper()
    got = [r["name"] for r in search.search(s, "report", limit=3)["results"]]
    assert got == ["report.txt", "my report.txt", "report 0000 final.txt"] or got[:2] == ["report.txt", "my report.txt"]
    assert [r["name"] for r in search.search(s, "re", limit=2)["results"]] == ["report.txt", "my report.txt"]


def test_a_newer_search_cancels_the_older_one(tmp_path):
    s = _store(tmp_path, [f"file {i}.txt" for i in range(2000)])
    gate = threading.Event()
    calls = {"n": 0}

    def cancelled():
        calls["n"] += 1
        gate.set()
        return True                                       # a newer keystroke came in
    r = search.search(s, "file", cancelled=cancelled)
    assert r["results"] == [] and r.get("cancelled") is True and calls["n"] >= 1


def test_api_search_cancels_per_client(tmp_path):
    from test_api_status import make
    a, s = make(tmp_path)
    seen = []
    real = search.search

    def slow(*args, **kw):
        seen.append(kw.get("cancelled"))
        if len(seen) == 1:
            time.sleep(0.2)
        return real(*args, **{k: v for k, v in kw.items()})
    import nobadfind.api as api_mod
    api_mod_search = api_mod.search
    api_mod.search = slow
    try:
        t = threading.Thread(target=lambda: a.search("a", client="ui-1"))
        t.start()
        time.sleep(0.05)
        a.search("ab", client="ui-1")
        t.join(3)
        assert seen[0]() is True and seen[1]() is False   # the first is stale now, the second isn't
        a.search("x", client="ui-2")
        assert seen[1]() is False                          # another client doesn't cancel it
    finally:
        api_mod.search = api_mod_search
        s.close()


def test_listing_a_kind_newest_first_uses_an_index(tmp_path):
    s = _store(tmp_path, ["a.txt"])
    s.upgrade_name_index()
    plan = " ".join(str(r) for r in s.q("EXPLAIN QUERY PLAN SELECT f.id FROM files f WHERE f.kind IN (?) "
                                        "ORDER BY f.mtime DESC LIMIT 10", ("image",)))
    assert "files_kind_mtime" in plan and "TEMP B-TREE" not in plan.upper()


def test_content_candidate_cap_applies_after_filtering(tmp_path):
    s = _store(tmp_path, ["notes.txt", "guide.pdf"])
    s.db.execute("UPDATE files SET kind = 'pdf' WHERE name = 'guide.pdf'")
    s.db.commit()
    ids = dict(s.q("SELECT name, id FROM files"))
    s.set_text(ids["notes.txt"], 1.0, ["orchid"] * 1501)
    s.set_text(ids["guide.pdf"], 1.0, ["orchid " + "background " * 100])
    got = search.search(s, "orchid", filters={"kind": "pdf"})["results"]
    assert [row["name"] for row in got] == ["guide.pdf"]
    s.close()


def test_exact_name_respects_modified_filter(tmp_path):
    s = _store(tmp_path, ["orchid.pdf"])
    got = search.search(s, "orchid", now=2_000_000, filters={"modified": "today"})["results"]
    assert got == []
    s.close()


def _encrypted(tmp_path):
    s = Store(str(tmp_path / "e.db"), str(tmp_path / "e.key"))
    assert s.encrypted
    return s


def test_the_best_match_survives_the_cap(tmp_path):
    """Review H1: 2,500 reportN.dll indexed first, then the one report.pdf; the cap must not keep only the oldest."""
    s = _encrypted(tmp_path)
    s.upsert_files([(f"C:/Windows/sys/report{i}.dll", f"report{i}.dll", "C:/Windows/sys", ".dll", "app", 10, 1.0, 1.0, 1)
                    for i in range(2500)])
    s.upsert_files([("C:/Users/me/Documents/report.pdf", "report.pdf", "C:/Users/me/Documents", ".pdf", "pdf", 10,
                     2.0, 2.0, 1)])
    s.upgrade_name_index()
    assert search.search(s, "report")["results"][0]["name"] == "report.pdf"
    assert [r["name"] for r in search.search(s, "report pdf")["results"]] == ["report.pdf"]
    assert search.search(s, "re")["results"][0]["name"] == "report.pdf"
    s.close()


def test_short_terms_with_symbols_use_the_name_itself(tmp_path):
    """Review L2: "c#" or "++" aren't words the word index has: they go the LIKE way."""
    s = _store(tmp_path, ["c# notes.txt", "c notes.txt", "a++ guide.txt"])
    s.upgrade_name_index()
    assert [r["name"] for r in search.search(s, "c#")["results"]] == ["c# notes.txt"]
    assert [r["name"] for r in search.search(s, "++")["results"]] == ["a++ guide.txt"]


def test_a_real_interrupt_on_the_encrypted_index_is_a_cancel_not_a_failure(tmp_path):
    """Review M3: SQLCipher's OperationalError isn't sqlite3's; an interrupted query must still read as cancelled."""
    s = _encrypted(tmp_path)
    s.upsert_files([(f"C:/d/file {i}.txt", f"file {i}.txt", "C:/d", ".txt", "text", 10, 1.0, 1.0, 1)
                    for i in range(3000)])
    calls = {"n": 0}

    def cancelled():                                       # not yet at the start; then a newer keystroke came
        calls["n"] += 1
        return calls["n"] > 1
    r = search.search(s, "fi", cancelled=cancelled)          # the LIKE way (no word index yet): many VM steps
    assert r.get("cancelled") is True and r["results"] == [] and calls["n"] > 1
    s.close()


def test_cancelling_is_per_channel(tmp_path):
    """Review M4: the Home screen's list and the main search box on one connection don't cancel each other."""
    from test_api_status import make
    a, s = make(tmp_path)
    seen = []
    import nobadfind.api as api_mod
    real = api_mod.search
    api_mod.search = lambda *args, **kw: seen.append(kw.get("cancelled")) or real(*args, **kw)
    try:
        a.search("a", client="c1", channel="main")
        a.search("", {"sort": "newest"}, client="c1", channel="home")
        assert seen[0]() is False                          # the home list didn't cancel the main search
        a.search("ab", client="c1", channel="main")
        assert seen[0]() is True
    finally:
        api_mod.search = real
        s.close()


def test_the_pipe_says_a_search_was_cancelled():
    from nobadfind.rpc.handlers.search import _search_result
    assert _search_result({"results": [], "cancelled": True})["cancelled"] is True
    assert "cancelled" not in _search_result({"results": []})


def test_the_pipe_checks_the_channel():
    import json
    from nobadfind.rpc import protocol
    from nobadfind.rpc.handlers.search import methods
    seen = []

    class Api:
        def search(self, text, filters=None, client=None, channel="main"):
            seen.append(channel)
            return {"results": []}

    class Conn:
        pass
    m = methods(Api())
    ok = protocol.handle_line(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "search",
                                          "params": {"text": "x", "channel": "home"}}), m, Conn())
    bad = protocol.handle_line(json.dumps({"jsonrpc": "2.0", "id": 2, "method": "search",
                                           "params": {"text": "x", "channel": "../../x"}}), m, Conn())
    assert "result" in ok and seen == ["home"] and bad["error"]["code"] == -32602

def test_distinct_files_survive_repeated_matching_chunks(tmp_path):
    s = _store(tmp_path, ["a.txt", "b.txt"])
    ids = dict(s.q("SELECT name, id FROM files"))
    s.set_text(ids["a.txt"], 1.0, ["orchid"] * 1501)
    s.set_text(ids["b.txt"], 1.0, ["orchid " + "background " * 100])
    results = search.search(s, "orchid")["results"]
    assert [r["name"] for r in results] == ["a.txt", "b.txt"]
    assert all("orchid" in r["snippet"] for r in results)
    s.close()


def test_common_short_names_use_word_prefixes(tmp_path, monkeypatch):
    s = _store(tmp_path, ["status.txt", "tax.txt", "taxi.txt", "école.txt", "écoles.txt"])
    s.upgrade_name_index()
    for word, expected in [("ta", {"tax.txt", "taxi.txt"}), ("ec", {"école.txt", "écoles.txt"})]:
        for threshold in (2, 20000):
            monkeypatch.setattr(search, "FTS_PROBE", threshold)
            assert {r["name"] for r in search.search(s, word)["results"]} == expected
    s.close()


def test_compact_name_index_preserves_results_and_updates(tmp_path):
    folder = str(tmp_path / "Reports")
    names = ("annual tax report.txt", "tax summary.txt", "travel budget.txt")
    paths = [folder + "\\" + name for name in names]
    s = Store(str(tmp_path / "i.db"), encrypt=False)
    s.upsert_files([(path, name, folder, ".txt", "text", 10, 1.0, 1.0, 1)
                    for path, name in zip(paths, names)])
    with s.db:
        s.db.execute("DROP TABLE names")
        s.db.execute("CREATE VIRTUAL TABLE names USING fts5(name, dir, content='files', "
                     "content_rowid='id', tokenize='trigram')")
        s.db.execute("INSERT INTO names(names) VALUES('rebuild')")

    def results():
        return [search.search(s, q, filters=scope)["results"] for q, scope in [
            ("tax", {}), ("annual tax report.txt", {}), ('"tax report"', {}),
            ("budget", {"folder": folder}), ("budget", {"folder": str(tmp_path / "Other")}),
        ]]

    before = results()
    assert before[0] and before[1] and before[3] and not before[4]
    assert s.compact_name_index()
    assert not s.compact_name_index()
    assert results() == before
    s.remove_paths([paths[0]])
    s.upsert_files([(paths[1], "annual tax review.txt", folder, ".txt", "text", 10, 2.0, 1.0, 1)])
    assert [r["name"] for r in search.search(s, "annual")["results"]] == ["annual tax review.txt"]
    s.close()


def test_close_spelling_respects_file_filters_and_prefers_literal(tmp_path):
    s = _store(tmp_path, ["quarterly report.txt", "quartz.txt"])
    s.upgrade_name_index()
    rows = search.search(s, "quatrerly")["results"]
    assert [(r["name"], r["why"]) for r in rows] == [("quarterly report.txt", ["similar spelling"])]
    assert search.search(s, "quatrerly report.txt")["results"][0]["why"] == ["similar spelling"]
    assert not search.search(s, "quatrerly report.pdf")["results"]
    assert not search.search(s, "quatrerly", filters={"kind": "image"})["results"]
    assert search.search(s, "quarterly")["results"][0]["why"] == ["name matches"]


def test_shortcut_exact_preview_precedes_content_and_keeps_final_results(tmp_path, monkeypatch):
    s = _store(tmp_path, ["Budget report.xlsx", "Budget report old.xlsx", "notes.txt"])
    baseline = search.search(s, "budget report")
    phases = []
    original = search._text_hits

    def text_hits(*args, **kwargs):
        phases.append("content")
        return original(*args, **kwargs)

    monkeypatch.setattr(search, "_text_hits", text_hits)

    def preview(answer):
        phases.append("preview")
        assert [r["name"] for r in answer["results"]] == ["Budget report.xlsx"]

    final = search.search(s, "budget report", on_preview=preview)
    assert phases == ["preview", "content"]
    assert {k: v for k, v in final.items() if k != "ms"} == {k: v for k, v in baseline.items() if k != "ms"}


def test_shortcut_preview_is_withheld_for_offline_or_nonexact_names(tmp_path):
    s = _store(tmp_path, ["Budget report.xlsx", "Budget report old.xlsx"])
    previews = []
    search.search(s, "budget", on_preview=previews.append)
    search.search(s, "budget report", drives=[{"root": "C:/", "present": False}], on_preview=previews.append)
    assert previews == []


def test_shortcut_preview_is_a_correlated_private_rpc_notification():
    from nobadfind.rpc.handlers.search import methods

    class Conn:
        def __init__(self):
            self.messages = []

        def send(self, msg):
            self.messages.append(msg)

    class Api:
        def search(self, text, filters, *, client, channel, on_preview):
            assert channel == "bar"
            on_preview({"results": [{"id": 1}]})
            return {"results": [{"id": 2}, {"id": 1}]}

    conn = Conn()
    result = methods(Api())["search"]({"text": "budget", "channel": "bar", "preview_id": 42}, conn)
    assert [r["id"] for r in result["results"]] == [2, 1]
    [event] = conn.messages
    assert event["method"] == "search_preview"
    assert event["params"]["preview_id"] == 42
    assert event["params"]["answer"]["results"] == [{"id": 1}]
