"""Search: name matches + text matches + meaning matches, merged by reciprocal rank fusion.

Each result says why it matched, in plain words, and only claims what was actually measured.
Snippets mark matches with \\x02 ... \\x03; the UI escapes the text first and only then turns those into <mark>.
"""
import datetime as dt
import os
import re
import time
from dataclasses import replace

from .const import (BROWSER_SECRET_FILES, NAMES_ONLY_PATHS, SECRET_EXT, SECRET_FILES, SECRET_FILES_IN, SECRET_NAMES,
                    SECRET_PATHS)
from . import browsersearch as bsearch
from .query import parse
from .store import KEPT_ORD, OperationalError, fts_quote
from .understand import best_guess, folder_finder, parts, place_bases

RRF_K = 60
W_NAME, W_TEXT, W_MEANING = 1.3, 1.0, 0.8
# Meaning matches (cosine similarity, all-MiniLM-L6-v2). Measured on a test set: right answers score 0.32-0.65,
# unrelated text mostly stays under 0.22. A match must clear the floor AND be near the best one for this question
# (names and titles are short, so their scores run lower than full sentences).
MIN_MEANING = 0.24
MEANING_SPREAD = 0.13
# A name is only a few words ("car", "garden"), so its score says less: a name match must be close to the best
# match for this question, or strong on its own.
NAME_SPREAD = 0.08
NAME_STRONG = 0.32
VARIANTS = set()        # ranking variants switched on by tools/eval_text.py to measure them one at a time
# Words people use for the same personal files (both ways). Only for the keyword side: the meaning model knows these.
_SYN_GROUPS = [("flat", "apartment"), ("invoice", "bill", "receipt"), ("cv", "resume", "résumé"),
               ("rent", "lease", "tenancy"), ("salary", "payslip", "wage", "pay"), ("doctor", "gp", "physician"),
               ("car", "vehicle", "auto"), ("insurance", "policy", "cover"), ("holiday", "vacation", "trip"),
               ("flight", "plane", "airline"), ("phone", "mobile", "cell"), ("tax", "hmrc", "irs"),
               ("electricity", "power", "energy"), ("internet", "broadband", "wifi"), ("bank", "account"),
               ("medicine", "prescription", "medication"), ("job", "work", "employment"), ("school", "class"),
               ("recipe", "cook", "cooking"), ("photo", "picture", "image"), ("notes", "minutes")]
SYNONYMS = {}
for _g in _SYN_GROUPS:
    for _w in _g:
        SYNONYMS.setdefault(_w, set()).update(x for x in _g if x != _w)


def floors(model_id):
    """(min score, spread, name spread, name strong) for a text model: every model scores on its own scale
    (multilingual-e5 puts unrelated text near 0.75), so the catalog carries each one's measured floors."""
    from .models import get
    m = get(model_id) or {}
    return (m.get("min_score", MIN_MEANING), m.get("spread", MEANING_SPREAD), m.get("name_spread", NAME_SPREAD),
            m.get("name_strong", NAME_STRONG))


UNC = "\\\\"                    # \\server\share paths (folders added by hand)


def like_prefix(root):
    """A LIKE pattern (ESCAPE '\\') for everything inside root."""
    if root == UNC:
        return "\\\\\\\\%"
    return root.rstrip("\\/").replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "\\\\%"


def place_roots(place, drives):
    """Drive roots a place means. drives: [{'root': 'E:\\', 'type': 'removable', 'label': ...}, ...]."""
    if not place:
        return None
    if place.startswith("label:"):
        name = place[6:]
        return [d["root"] for d in drives if (d.get("label") or "").strip().lower() == name]
    if len(place) == 2 and place[1] == ":":
        return [place + "\\"]
    roots = [d["root"] for d in drives if d.get("type") == place]
    if place == "network":
        roots.append(UNC)
    return roots


def secret_sql(alias="f"):
    """0.9.5, the "Keys & passwords" filter: the files scope.Rules calls secrets (key files, password stores, wallets,
    .ssh and the like, Windows Credentials, browser login and cookie files), as one SQL condition. Only their names
    are in the index (Rules.names_only): this lists names and never reads anything."""
    def like(*parts):                                # "!" escapes, so the path's backslashes stay literal
        safe = [x.replace("!", "!!").replace("_", "!_").replace("%", "!%") for x in parts]
        return "%\\" + "\\".join(safe) + "\\%"
    ors, args = [], []
    exts = sorted(SECRET_EXT)
    ors.append(f"{alias}.ext IN ({','.join('?' * len(exts))})")
    args += exts
    names = sorted(SECRET_FILES)
    ors.append(f"lower({alias}.name) IN ({','.join('?' * len(names))})")
    args += names
    for run in [(n,) for n in sorted(SECRET_NAMES)] + list(SECRET_PATHS):
        ors.append(f"{alias}.path LIKE ? ESCAPE '!'")
        args.append(like(*run))
    for run in SECRET_FILES_IN:                      # settings.xml in .m2, hosts.yml in gh, ...
        ors.append(f"(lower({alias}.name) = ? AND {alias}.path LIKE ? ESCAPE '!')")
        args += [run[-1], like(*run[:-1])]
    browser = sorted(BROWSER_SECRET_FILES)
    inside = " OR ".join(f"{alias}.path LIKE ? ESCAPE '!'" for _ in NAMES_ONLY_PATHS)
    ors.append(f"(lower({alias}.name) IN ({','.join('?' * len(browser))}) AND ({inside}))")
    args += browser + [like(*run) for run in NAMES_ONLY_PATHS]
    return "(" + " OR ".join(ors) + f") AND {alias}.kind != 'folder'", args


def _filters(q, alias="f"):
    sql, args = [], []
    roots = place_roots(q.place, q.drives)
    if roots is not None:
        roots = [r for r in roots if r.upper() not in getattr(q, "empty_roots", ())]
        if not roots:
            sql.append("0")                         # a drive this PC has never seen: nothing can match
        else:
            sql.append("(" + " OR ".join(f"{alias}.path LIKE ? ESCAPE '\\'" for _ in roots) + ")")
            args += [like_prefix(r) for r in roots]
    if q.kinds:
        sql.append(f"{alias}.kind IN ({','.join('?' * len(q.kinds))})")
        args += sorted(q.kinds)
    if getattr(q, "secrets", False):
        w, a = secret_sql(alias)
        sql.append(w)
        args += a
    if q.folder:
        from .winapi import known_folder
        path = known_folder(q.folder)
        if path:
            sql.append(f"{alias}.path LIKE ? ESCAPE '\\'")
            args.append(like_prefix(path))
        else:
            sql.append("0")
    if q.path:                                      # a typed path, "here", or the Folder filter
        sql.append(f"{alias}.path LIKE ? ESCAPE '\\'")
        args.append(like_prefix(q.path))
    elif q.dirs:                                    # "in projects": the indexed folders of that name
        sql.append("(" + " OR ".join(f"{alias}.path LIKE ? ESCAPE '\\'" for _ in q.dirs) + ")")
        args += [like_prefix(d) for d in q.dirs]
    if q.min_size is not None:
        sql.append(f"{alias}.size >= ?")
        args.append(q.min_size)
    if q.max_size is not None:
        sql.append(f"{alias}.size <= ?")
        args.append(q.max_size)
    exts = q.all_exts()
    if exts:
        sql.append(f"{alias}.ext IN ({','.join('?' * len(exts))})")
        args += sorted(exts)
    if q.t0 is not None:
        sql.append(f"(({alias}.mtime BETWEEN ? AND ?) OR ({alias}.ctime BETWEEN ? AND ?))")
        args += [q.t0, q.t1, q.t0, q.t1]
    return (" AND " + " AND ".join(sql)) if sql else "", args


WALK_LIMIT = 150         # name matches a common-word walk collects (the fusion ranks the best 60 anyway)
FTS_PROBE = 20000        # name matches counted to choose between joining them all and walking names shortest first


def _like(t):
    return "%" + t.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"


def _name_hits(store, q, limit):
    """Files whose name matches, shortest name first (then the newest). A rare word: every FTS match is joined and
    ordered (exact). A common one (FTS_PROBE matches or more on a whole-PC index): the names are walked shortest
    first through an index and the walk stops once `limit` match, so a million matches are never all sorted.
    Filters are part of both, so "report pdf" finds the one report.pdf among thousands of report*.dll."""
    # a plural word matches its singular in a name ("letters" -> letter from hmrc.txt): names match any part, so
    # the singular also still finds the plural
    long_terms = [_singular(t) for t in q.terms] + q.phrases
    long_terms = [t for t in long_terms if len(t) >= 3]
    short = [t for t in q.terms if len(t) < 3]
    if not long_terms and not short:
        return []
    where, args = _filters(q)
    ready = store.name_index_ready()
    use_words = bool(short) and ready and all(_wordy(t) for t in short)
    parts, pargs, probes = [], [], []
    if long_terms:
        m = " ".join("name:" + fts_quote(t) for t in long_terms)
        parts.append("f.id IN (SELECT rowid FROM names WHERE names MATCH ?)")
        pargs.append(m)
        probes.append(("names", m))
    if use_words:
        # one or two letters: words of the name that start with them, from the prefix index (not every row)
        m = " ".join(fts_quote(t) + "*" for t in short)
        parts.append("f.id IN (SELECT rowid FROM names_w WHERE names_w MATCH ?)")
        pargs.append(m)
        probes.append(("names_w", m))
    elif short:
        for t in short:
            parts.append("f.name LIKE ? ESCAPE '\\'")
            pargs.append(_like(t))
    common = ready and probes and all(
        (store.one(f"SELECT count(*) FROM (SELECT rowid FROM {t} WHERE {t} MATCH ? LIMIT ?)", (m, FTS_PROBE)) or 0)
        >= FTS_PROBE for t, m in probes)
    if common:
        # walk files shortest name first and stop at `limit` (each name tested; the filters too)
        likes = [_like(t) for t in long_terms + ([] if use_words else short)]
        predicates = ["f.name LIKE ? ESCAPE '\\'" for _ in likes]
        if use_words:
            # Build the matching ID set once, then use it in the length-ordered walk.
            # A correlated MATCH repeated the prefix query for every candidate file.
            predicates.append(parts[-1])
            likes.append(pargs[-1])
        cond = " AND ".join(predicates)
        rows = store.q(f"SELECT f.id FROM files f INDEXED BY files_namelen WHERE {cond}{where} "
                       "ORDER BY length(f.name), f.mtime DESC LIMIT ?", (*likes, *args, min(limit, WALK_LIMIT)))
        return [r[0] for r in rows]
    # shorter names and recently changed files first among equal matches
    rows = store.q(f"SELECT f.id FROM files f WHERE {' AND '.join(parts)}{where} "
                   "ORDER BY length(f.name), f.mtime DESC LIMIT ?", (*pargs, *args, limit))
    return [r[0] for r in rows]


def _close_names(store, q):
    """Bounded, indexed fallback for a misspelled word in a filename. Keep explicit filters."""
    from .launcher import _osa
    if q.phrases or not 1 <= len(q.terms) <= 4:
        return []
    stem, ext = os.path.splitext(" ".join(q.terms).casefold())
    terms = re.findall(r"[^\W_]+", stem)
    if not terms or any(not w.isalpha() or len(w) > 40 for w in terms):
        return []
    term = max(terms, key=len)
    if len(term) < 4:
        return []
    where, args = _filters(q)
    probes = [("names", "name:" + fts_quote(piece)) for piece in
              dict.fromkeys((term[:3], term[-3:], term[len(term) // 2 - 1:len(term) // 2 + 2]))]
    if store.name_index_ready():
        probes.append(("names_w", fts_quote(term[:2]) + "*"))
    found = {}
    for table, match in probes:
        # Cap each posting list before joining. A common fragment cannot trigger a whole-index scan.
        rows = store.q(f"SELECT f.id, f.name FROM (SELECT rowid FROM {table} WHERE {table} MATCH ? "
                       f"LIMIT 96) hits JOIN files f ON f.id=hits.rowid WHERE 1=1{where}", (match, *args))
        for fid, name in rows:
            if fid in found:
                continue
            basename, suffix = os.path.splitext(name.casefold())
            found[fid] = None
            if ext and suffix != ext:
                continue
            words = re.findall(r"[^\W_]+", basename)
            distance = 0
            for typed in terms:
                if typed in words:
                    continue
                cap = 0 if len(typed) < 4 else 1 if len(typed) < 8 else 2
                edits = min((_osa(typed, w, cap) for w in words), default=cap + 1)
                if edits > cap:
                    break
                distance += edits
            else:
                found[fid] = (distance, len(name), fid)
    return [row[2] for row in sorted(row for row in found.values() if row is not None)[:8]]


W_EXACT = 3.0            # an exact name outranks any one list's best (3/61 against 1.8/61 at most)


def _exact_name_hits(store, text, q=None):
    """Files within the given scope whose whole name or stem matches, separators aside."""
    from .understand import _norm_name, _stem
    key = _norm_name(text)
    toks = [t for t in key.split(" ") if len(t) >= 3]
    if len(key) < 3 or len(key) > 120 or not toks:
        return []
    where, args = _filters(q) if q is not None else ("", [])
    m = " ".join("name:" + fts_quote(t) for t in toks)
    rows = store.q("SELECT f.id, f.name FROM names JOIN files f ON f.id = names.rowid "
                   f"WHERE names MATCH ?{where} LIMIT 2000", (m, *args))
    return [fid for fid, name in rows if _norm_name(name) == key or _norm_name(_stem(name)) == key][:5]


def _early_names(store, ids, text, drives, now):
    """At most five literal local name/stem matches from the first 24 eligible name hits."""
    from .understand import _norm_name, _stem
    term = text.strip()
    if not 3 <= len(term) <= 120 or not any(c.isalpha() for c in term):
        return []
    key = _norm_name(term)
    if not key:
        return []
    head = ids[:24]
    marks = ",".join("?" for _ in head)
    by_id = {r[0]: r for r in store.q(
        f"SELECT id,path,name,dir,kind,size,mtime FROM files WHERE id IN ({marks})", head)}
    offline = {d["root"][:3].upper() for d in drives if d.get("present") is False}
    rows = []
    for fid in head:
        r = by_id.get(fid)
        if not r or r[1][:3].upper() in offline:
            continue
        if key not in (_norm_name(r[2]), _norm_name(_stem(r[2]))):
            continue
        rows.append({"id": fid, "path": r[1], "name": r[2], "dir": r[3], "kind": r[4], "size": r[5],
                     "mtime": r[6], "ago": _ago(r[6], now) if r[6] else "", "why": ["name matches"],
                     "snippet": "", "weak": False})
        if len(rows) == 5:
            break
    return rows


def _singular(t):
    """letters -> letter, invoices -> invoice (only plain English plurals of 5+ letters; glass, news stay)."""
    if len(t) >= 5 and t.isascii() and t.isalpha() and t.endswith("s") and not t.endswith(("ss", "us", "is")):
        return t[:-1]
    return t


def _wordy(term):
    """A short term the word index can find: letters or digits ("c#", "++" and "-" go the LIKE way)."""
    return any(ch.isalnum() for ch in term) and all(ch.isalnum() or ch in "._-" for ch in term)


# ---------- exact text: keys, tokens, ids, hashes (0.9.1) ----------
# "sk-proj-a83kd92", "AKIAIOSFODNN7", "3f9c2e1b", "INV-2025-00417": the word index finds whole tokens, but not
# a piece of a longer one. For a question that looks like a token, the stored text of files is scanned for it
# (your own folders first), within TOKEN_BUDGET_S; the answer says when it covered only part of the index.
TOKEN_BUDGET_S = 3.0
TOKEN_SNIP = 48


def looks_like_token(text):
    """One word of 6+ characters that mixes letters and digits, or 10+ characters with - _ . : / = + in it."""
    t = (text or "").strip()
    if not t or any(ch.isspace() for ch in t) or len(t) > 200:
        return False
    from .kinds import KINDS
    if "." in t and t[t.rindex("."):].lower() in set().union(*KINDS.values()):
        return False                                 # a file name ("report_v2.docx"): the name search has it
    letters, digits = any(ch.isalpha() for ch in t), any(ch.isdigit() for ch in t)
    if len(t) >= 6 and letters and digits:
        return True
    return len(t) >= 10 and any(ch in "-_.:/=+" for ch in t) and (letters or digits)


def _token_hits(store, token, q, limit, clock=None, cancelled=None):
    """(file ids, snippets, complete): chunks whose text contains token exactly (case-sensitive first, then not),
    your folders first. complete is False when the budget ran out before the whole index was looked at."""
    import time as _t
    clock = clock or _t.monotonic
    deadline = clock() + TOKEN_BUDGET_S
    where, args = _filters(q)
    out, snips, seen = [], {}, set()
    db = getattr(store, "db", None)
    stopped = {"cut": False}

    def guard():
        if cancelled is not None and cancelled():
            return 1
        if clock() > deadline:
            stopped["cut"] = True
            return 1
        return 0
    if db is not None:
        db.set_progress_handler(guard, 20000)
    try:
        firsts = [r.rstrip("\\") + "\\" for r in getattr(store, "_roots_first", lambda: [])()]
        ranges = [(" AND f.path >= ? AND f.path < ?", (lo, lo + "\uffff")) for lo in firsts] + [("", ())]
        for extra, rargs in ranges:
            if len(out) >= limit or stopped["cut"]:
                break
            if clock() > deadline:
                stopped["cut"] = True
                break
            try:
                rows = store.q(
                    "SELECT c.file_id, c.body FROM chunks c JOIN files f ON f.id = c.file_id "
                    f"WHERE instr(c.body, ?) > 0{extra}{where} LIMIT ?", (token, *rargs, *args, limit * 3))
            except OperationalError as e:
                if "interrupt" not in str(e).lower():
                    raise
                break
            for fid, body in rows:
                if fid in seen:
                    continue
                seen.add(fid)
                i = body.find(token)
                a, b = max(0, i - TOKEN_SNIP), min(len(body), i + len(token) + TOKEN_SNIP)
                snips[fid] = (("…" if a else "") + body[a:i] + "\x02" + token + "\x03" + body[i + len(token):b]
                              + ("…" if b < len(body) else ""))
                out.append(fid)
                if len(out) >= limit:
                    break
    finally:
        if db is not None:                           # back to search()'s own handler (newer search -> stop)
            if cancelled is not None:
                db.set_progress_handler(lambda: 1 if cancelled() else 0, 5000)
            else:
                db.set_progress_handler(None, 0)
    if cancelled is not None and cancelled():
        raise Cancelled()
    return out, snips, not stopped["cut"]


def _text_hits(store, q, limit):
    """(file ids best first, {file id: snippet}, {file ids whose best chunk is the user's kept description})."""
    words = [t for t in q.terms if len(t) >= 2] + q.phrases
    if q.personal_photo:
        words = [q.personal_photo, *words]
    if not words:
        return [], {}, set()
    match = " AND ".join(fts_quote(w) for w in words)
    if "fts_or" in VARIANTS or "synonyms" in VARIANTS:
        alts = [[w] + (sorted(SYNONYMS.get(w, ())) if "synonyms" in VARIANTS else []) for w in words]
        groups = ["(" + " OR ".join(fts_quote(a) for a in alt) + ")" for alt in alts]
        match = (" OR " if "fts_or" in VARIANTS else " AND ").join(groups)
    where, args = _filters(q)
    if q.personal_photo:
        where += " AND c.ord = ?"
        args.append(KEPT_ORD)
    # SQLite returns bare columns from the row providing the single MIN aggregate.
    # Keep the best chunk per file, then generate snippets only for the winning files.
    rows = store.q(
        "WITH hits AS (SELECT c.file_id, min(text.rank) AS score, c.id, c.ord "
        "FROM text JOIN chunks c ON c.id = text.rowid JOIN files f ON f.id = c.file_id "
        f"WHERE text MATCH ?{where} GROUP BY c.file_id ORDER BY score, c.file_id LIMIT ?) "
        "SELECT hits.file_id, hits.score, snippet(text, 0, char(2), char(3), '…', 14), hits.ord "
        "FROM hits CROSS JOIN text WHERE text.rowid = hits.id AND text MATCH ? ORDER BY hits.score, hits.file_id",
        (match, *args, limit, match))
    order, snips, kept = [], {}, set()
    for fid, _score, snip, ord_ in rows:
        snips[fid] = snip
        order.append(fid)
        if ord_ == KEPT_ORD:
            kept.add(fid)
    return order, snips, kept


def _meaning_hits(store, q, embedder, vindex, limit):
    if not embedder or not vindex or not q.text.strip():
        return [], {}
    model, asked = getattr(vindex, "model", None), getattr(embedder, "model_id", None)
    if model and asked and model != asked:
        return [], {}                        # vectors and question from different models: never compared
    from .embed import is_name
    qv = embedder.encode([q.text])[0]
    hits = vindex.search(qv, k=limit * 4)
    if not hits:
        return [], {}
    min_score, spread, name_spread, name_strong = floors(model or asked or "")
    best_score = hits[0][1]
    floor = max(min_score, best_score - spread)
    name_floor = min(name_strong, max(min_score, best_score - name_spread))
    if "nofloor" in VARIANTS:
        floor = name_floor = min_score
    hits = [(key, s) for key, s in hits if s >= (name_floor if is_name(key) else floor)]
    chunk_ids = [k for k, _s in hits if not is_name(k)]
    file_ids = [-k for k, _s in hits if is_name(k)]
    where, args = _filters(q)
    by_chunk, by_name = {}, set()
    if chunk_ids:
        marks = ",".join("?" * len(chunk_ids))
        rows = store.q(f"SELECT c.id, c.file_id, substr(c.body, 1, 240), c.ord FROM chunks c "
                       f"JOIN files f ON f.id = c.file_id WHERE c.id IN ({marks}){where}", (*chunk_ids, *args))
        by_chunk = {r[0]: (r[1], r[2], "kept" if r[3] == KEPT_ORD else "text") for r in rows}
    if file_ids:
        marks = ",".join("?" * len(file_ids))
        no_folders = "" if "folder_meaning" in VARIANTS or "folder" in q.kinds else " AND f.kind != 'folder'"
        by_name = {r[0] for r in store.q(f"SELECT f.id FROM files f WHERE f.id IN ({marks}){where}{no_folders}",
                                         (*file_ids, *args))}
    best, order = {}, []                     # file id -> (score, snippet, "text" | "kept" | "name")
    for key, s in hits:
        if is_name(key):
            fid, body, how = -key, "", "name"
            if fid not in by_name:
                continue
        elif key in by_chunk:
            fid, body, how = by_chunk[key]           # "kept": the user's kept description of a photo
        else:
            continue                         # a vector for text that has since changed or gone
        if fid not in best:
            best[fid] = (s, body, how)
            order.append(fid)
    return order[:limit], best


# Photo matches (SigLIP cosine similarity: a much smaller scale than the text model's). Tuned on 55 real photos in
# 19 topics: precision 0.82, recall 0.84 (was 0.73 / 0.87). A photo must clear the floor, be within the spread of
# the best match and score at least PHOTO_RATIO of it.
KEPT_MATCH = "your kept description matches"    # a description you kept of a photo (vdesc), not its OCR or look
PHOTO_MIN = 0.04
PHOTO_SPREAD = 0.04
PHOTO_RATIO = 0.6
PHOTO_SURE = 0.85
W_PHOTO = 1.0
W_PHOTO_ASKED = 1.8
PHOTO_FILTER_MAX = 200_000         # photos ranked one by one in a filtered photo search


def photo_v2():
    """Photo ranking v2 (measured 2026-11-21, docs/measurements.md "photo ranking v2"): no score floors on photos,
    SigLIP reads the whole description, loose OCR meaning on photos doesn't count. On by default (maintainer,
    2026-11-22). Rollback to the earlier ranking, kept unchanged: NOBAD_FIND_PHOTO_V2=0, or the "photo_v1"
    variant in the eval tools ("photo_v2" forces it on)."""
    if "photo_v2" in VARIANTS:
        return True
    if "photo_v1" in VARIANTS:
        return False
    return os.environ.get("NOBAD_FIND_PHOTO_V2", "1") != "0"


PHOTO_TEXT_MEANING = 0.38      # = "related" in _closeness


def photo_admission():
    """Photo admission policy D (Experiment A, docs/measurements.md, chosen on the fresh set's training split by a
    rule written first): on a keyword-style search, a photo found only by its look must be near the best photo.
    On by default. Rollback to the earlier behaviour (every photo the look channel finds): NOBAD_FIND_PHOTO_ADMIT=off,
    or the "admit_all" variant in the eval tools ("admit_query" forces it on)."""
    if "admit_query" in VARIANTS:
        return True
    if "admit_all" in VARIANTS:
        return False
    return os.environ.get("NOBAD_FIND_PHOTO_ADMIT", "on").lower() != "off"


def _keywordish(q):
    """A document-style keyword search ("lease", "invoice march"): one content word and no picture words, as
    opposed to a visual description ("a red car", "photos of my dog")."""
    return len(q.terms) + len(q.phrases) <= 1 and "image" not in q.kinds


def _admit_photos(q, photos, pbest, other):
    """Policy D. On a keyword-style search, photos near the best one (the PHOTO_SURE rule) stay; weaker ones only
    with `other` evidence (found by a name, text or meaning channel too). A typed word rarely describes a picture,
    so a weak look-alike there is mostly a wrong photo (keyword searches: grade-0 photos in the top 10 6.7 -> 0.7 on
    training). Visual descriptions keep every photo: floors on them cost nDCG@10 0.714 -> 0.506."""
    if not _keywordish(q):
        return photos
    sure = PHOTO_SURE * max(pbest.values()) if pbest else 1.0
    return [f for f in photos if pbest.get(f, 0) >= sure or f in other]


def _drop_loose_photo_text(store, meaning, best):
    """v2: a photo's OCR text counts as a meaning match only when it is at least "related". Measured on 308 judged
    photos: 38 of 44 "loosely related" OCR matches in the top 10 were wrong (garbled advert text in a stadium photo
    "loosely" matches gardens, boats and calm lakes). Exact words inside the text still count (_text_hits)."""
    loose = [fid for fid in meaning
             if fid in best and best[fid][2] == "text" and best[fid][0] < PHOTO_TEXT_MEANING]
    if not loose:
        return meaning
    images = set()
    for i in range(0, len(loose), 900):
        part = loose[i:i + 900]
        images |= {r[0] for r in store.q(f"SELECT id FROM files WHERE kind = 'image' AND id IN "
                                         f"({','.join('?' * len(part))})", part)}
    for fid in images:
        best.pop(fid, None)
    return [fid for fid in meaning if fid not in images]


def _one_photo_list(a, b):
    """The searched photo set's list and the rebuilt set's (indexer._load_photo) as one photo channel: each photo at
    its best rank in either, ties to the searched set. Ranks only: the two identities' scores are never compared,
    and a photo both sets found counts once, as much as it would in one set at that rank."""
    best = {}
    for ch, ids in enumerate((a, b)):
        for r, fid in enumerate(ids):
            if fid not in best or (r, ch) < best[fid]:
                best[fid] = (r, ch)
    return sorted(best, key=best.get)


def _photo_question(q):
    """What the photo model is asked. v1: the meaning words ("a screenshot of a phone" -> "phone"). v2: the clean
    visual description query.parse made (q.visual): the typed description when it is a plain one, never filter
    words or Hinglish, "" for a collection request ("show me all photos": listed, not ranked)."""
    if "photo_raw" in VARIANTS or photo_v2():
        return q.visual
    return q.meaning or q.text


def _photo_hits(store, q, photo_text, pindex, limit, table="pvecs"):
    """table: where pindex's vectors are stored (pvecs_next: the identity being rebuilt beside pvecs)."""
    # v2: the visual description decides, not the leftover words. "a screenshot of program code" reads every word
    # as a kind (code, image), leaving no terms; v1 then skipped photos and listed all images newest first
    asked = _photo_question(q) if photo_v2() else q.text
    if not photo_text or pindex is None or not pindex.n or not asked.strip():
        return [], {}
    model, asked = getattr(pindex, "model", None), getattr(photo_text, "model_id", None)
    if model and asked and model != asked:
        return [], {}                                 # photo vectors and question from different models
    if q.kinds and "image" not in q.kinds:
        return [], {}                                 # "pdf ..." isn't asking about photos
    # the description in the user's own order ("2 boys", "dog on the beach"), not the bag of keywords
    ask = getattr(photo_text, "encode_question", None) or photo_text.encode
    qvec = ask(_photo_question(q))
    where, args = _filters(q)
    among = getattr(pindex, "search_among", None)
    exact_all = pindex.n < getattr(pindex, "FAST_FROM", 0)
    if where and exact_all:
        # 0.9.5: every photo ranked in memory (~1 ms for 10,000), then the filter checked by id in score order
        # until enough fit; the old way joined the photos with the files table on every keystroke (0.4-1.5 s)
        hits, ranked = [], pindex.search(qvec, k=pindex.n)
        for i in range(0, len(ranked), 500):
            part = ranked[i:i + 500]
            marks = ",".join("?" * len(part))
            ok = {r[0] for r in store.q(f"SELECT f.id FROM files f WHERE f.id IN ({marks}){where}",
                                        (*(fid for fid, _s in part), *args))}
            hits += [h for h in part if h[0] in ok]
            if len(hits) >= limit * 3:
                break
        hits = hits[:limit * 3]
    elif where and among is not None:
        # filtered ("in downloads", "from march"): rank only the photos that fit, so the PC's best few hundred
        # elsewhere can't push every one of them out before the filter is even looked at
        # 0.9.5: CROSS JOIN keeps the photos (thousands) as the outer loop; SQLite otherwise walked all the files
        # (a million on a whole-PC index) for the folder filter: 1-3 s per keystroke in the bar
        fit = [r[0] for r in store.q(f"SELECT f.id FROM {table} p CROSS JOIN files f ON f.id = p.file_id "
                                     f"WHERE length(p.v) > 0{where} LIMIT {PHOTO_FILTER_MAX}", tuple(args))]
        hits = among(qvec, fit, k=limit * 3)
    else:
        hits = pindex.search(qvec, k=limit * 3)
    if not hits:
        return [], {}
    floor = max(PHOTO_MIN, hits[0][1] - PHOTO_SPREAD, hits[0][1] * PHOTO_RATIO)
    if "photo_nofloor" in VARIANTS or photo_v2():
        # SigLIP similarities run on a small scale (right photos measured at 0.02-0.08): a fixed or relative floor
        # dropped true matches ("a cup of coffee" at 0.03). v2 keeps them in SigLIP's order; photos far below the
        # best one are still shown as less sure ("weak"), after the sure results
        floor = -1.0
    hits = [(fid, s) for fid, s in hits if s >= floor]
    if not hits:
        return [], {}
    marks = ",".join("?" * len(hits))
    ok = {r[0] for r in store.q(f"SELECT f.id FROM files f WHERE f.id IN ({marks}){where}",
                                (*[h[0] for h in hits], *args))}
    order, best = [], {}
    for fid, s in hits:
        if fid in ok and fid not in best:
            best[fid] = s
            order.append(fid)
    return order[:limit], best


def _closeness(score):
    """Plain words for a similarity score (it isn't a percentage of anything, so none is shown)."""
    return "close" if score >= 0.5 else "related" if score >= 0.38 else "loosely related"


def _ago(ts, now):
    d = now - ts
    if d < 0:
        return "in the future"
    for n, unit in ((86400 * 365, "year"), (86400 * 30, "month"), (86400 * 7, "week"), (86400, "day"),
                    (3600, "hour"), (60, "minute")):
        if d >= n:
            k = int(d // n)
            return f"{k} {unit}{'s' if k != 1 else ''} ago"
    return "just now"


FILTER_KINDS = {"pdf", "document", "spreadsheet", "slides", "text", "code", "email", "image", "video", "audio",
                "archive", "ebook", "app", "folder"}
FILTER_DAYS = {"today": 1, "week": 7, "month": 30, "year": 365}
FILTER_SIZES = {"small": (None, 1 << 20, "under 1 MB"), "medium": (1 << 20, 100 << 20, "1 to 100 MB"),
                "large": (100 << 20, None, "over 100 MB")}
SORTS = {"", "newest", "oldest", "largest", "name"}
LIST_LIMIT = 500                # "list all ..." shows up to this many files
SORT_POOL = 100                 # "newest budget": the best 100 matches, newest first
SORT_SQL = {"": "f.mtime DESC", "newest": "f.mtime DESC", "oldest": "f.mtime ASC", "largest": "f.size DESC",
            "name": "f.name COLLATE NOCASE ASC"}


def apply_filters(q, filters, now):
    """The filter bar's choices on top of what the question says. Every value is checked; unknown ones are
    ignored (the page is untrusted like everything else)."""
    if not isinstance(filters, dict):
        return
    filters = {k: v for k, v in filters.items() if isinstance(k, str) and isinstance(v, str)}
    kind = filters.get("kind")
    if kind in FILTER_KINDS:
        q.kinds = {kind}
    elif kind == "secret":
        q.secrets = True                            # 0.9.5: Keys & passwords (names only, see secret_sql)
    days = FILTER_DAYS.get(filters.get("modified"))
    if days and q.t0 is None:
        q.t0, q.t1 = now - days * 86400, now + 60
        q.when = {1: "today", 7: "last 7 days", 30: "last 30 days", 365: "last 12 months"}[days]
    size = FILTER_SIZES.get(filters.get("size"))
    if size:
        q.min_size, q.max_size, q.size_label = size
    folder = filters.get("folder")
    if isinstance(folder, str) and 2 < len(folder) < 1024 and "\x00" not in folder and os.path.isabs(folder):
        q.path = os.path.normpath(folder)
    if filters.get("sort") in SORTS and filters.get("sort"):
        q.sort = filters["sort"]


def folder_checker(store, drives=(), roots=()):
    """is_dir for typed paths, without ever reaching out over the network.

    A network path (\\\\server\\share) is only accepted when it's a folder already in the index or in the
    folders to search: looking it up on disk would make Windows contact that server, and a server you don't
    know could collect your sign-in hash that way. Paths on this PC's own drives are checked on disk."""
    local = {d["root"].upper() for d in drives if d.get("type") in ("fixed", "removable", "cd", "ram")}
    known_roots = {os.path.normcase(r.rstrip("\\/")) for r in roots}

    def is_dir(p):
        p = p.replace("/", "\\")
        if p.startswith("\\\\"):
            if os.path.normcase(p.rstrip("\\")) in known_roots:
                return True
            return bool(store.one("SELECT 1 FROM files WHERE path = ? AND kind = 'folder'", (p.rstrip("\\"),)))
        if p[:3].upper() in local or (not drives and len(p) >= 3 and p[1] == ":"):
            return os.path.isdir(p)
        return bool(store.one("SELECT 1 FROM files WHERE path = ? AND kind = 'folder'", (p.rstrip("\\"),)))
    return is_dir


def _keep_named(store, q):
    """A Hinglish linking word left out ("ko", "par") is kept after all when it is all the question had, or when a
    file name has it as a word (the name index answers that in a lookup)."""
    if not q.dropped:
        return
    if not q.terms and not q.phrases and not q.has_filters():
        q.terms = list(q.dropped)
        return
    if store.name_index_ready():
        for w in q.dropped:
            if store.one("SELECT 1 FROM names_w WHERE names_w MATCH ? LIMIT 1", (fts_quote(w),)):
                q.terms.append(w)


class Cancelled(Exception):
    """A newer keystroke from the same client: this search's answer would be thrown away."""


def _asks(q):
    """What the question wants beyond names and words: what is in a photo (a description with a picture kind),
    or what a file is about (a description at all). Api.search turns it into `needs`."""
    if q.personal_photo:
        return {"photo": False, "meaning": False}
    words = (q.meaning or "").split()
    described = bool(words)
    # a description, not a file name: "lease.pdf" or "budget" alone are looked up, not described
    sentence = len(words) >= 2 and not any("." in w or "\\" in w or "/" in w for w in words)
    # a browser-only question (1.2.0) needs no model: browser items are matched by their words only
    out = {"photo": described and "image" in (q.kinds or ()), "meaning": sentence and not q.browser}
    if out["photo"]:
        roots = []
        if q.folder:
            from .winapi import known_folder
            roots.append(known_folder(q.folder))
        if q.path:
            roots.append(q.path)
        out["roots"] = [r for r in roots if r]
        out["where"] = _filters(q)                # the photos that fit, for "x of y done" in that folder
    return out


def search(store, text, embedder=None, vindex=None, limit=60, now=None, drives=None, here="", filters=None,
           is_dir=None, roots=(), photo_text=None, pindex=None, cancelled=None, romanized=False, asks=None,
           photo_next=None, browser=False, on_preview=None):
    """drives: every drive the index knows, [{'root', 'type', 'label', 'present'}] (indexer.known_drives).
    here: the File Explorer folder NOBAD Find was opened from ("" if none). filters: the filter bar.
    photo_next: (question encoder, VectorIndex) of the photo identity being rebuilt beside pindex (pvecs_next), or
    None. It answers in its own channel; its scores are never compared with pindex's.
    browser: the browser kinds this search may show (1.2.0, browsersearch.allowed_kinds: True for all, a tuple, or
    False while the setting browser_data is off: then nothing about browsers runs and the question's browser words
    stay plain words).

    A time in the question ("electricity bill march") is first a filter on when the file changed. When nothing
    changed then, it is read as words instead (the bill *for* March), and a note says so."""
    t_start = time.perf_counter()
    args = dict(embedder=embedder, vindex=vindex, limit=limit, now=now, drives=drives, here=here, filters=filters,
                is_dir=is_dir, roots=roots, photo_text=photo_text, pindex=pindex, romanized=romanized,
                photo_next=photo_next, browser=browser, cancelled=cancelled, token_memo={})
    db = None
    if cancelled is not None:
        db = store.db                                   # this thread's connection: SQLite stops when told to
        db.set_progress_handler(lambda: 1 if cancelled() else 0, 5000)
    try:
        if cancelled is not None and cancelled():
            raise Cancelled()
        r = _search(store, text, on_preview=on_preview, **args)
        if not r["results"] and r.get("_time_from_text") and "hard_time" not in VARIANTS:
            when = r["_time_from_text"]
            r = _search(store, text, times=False, **args)
            if r["results"]:
                r["notes"] = [f"Nothing changed {when}, so these match the words instead."] + r["notes"]
        if not r["results"] and r.get("_soft") and "hard_kind" not in VARIANTS:
            # "job application letter": no Word document says it, but a text file may (query.SOFT_KINDS)
            words = r["_soft"]
            r2 = _search(store, text, soft=False, **args)
            if r2["results"]:
                r = r2
                r["notes"] = [f"No file of that kind matched, so “{words}” is read as a word."] + r["notes"]
    except (Cancelled,) + OperationalError as e:
        if not isinstance(e, Cancelled) and "interrupt" not in str(e).lower():
            raise
        return {"results": [], "understood": [], "terms": [], "notes": [], "more": False, "cancelled": True,
                "parts": [], "best": None,
                "ms": round((time.perf_counter() - t_start) * 1000)}
    finally:
        if db is not None:
            db.set_progress_handler(None, 0)
    r.pop("_time_from_text", None)
    r.pop("_soft", None)
    got = r.pop("_asks", None)
    if asks is not None and got:
        asks.update(got)
    r["ms"] = round((time.perf_counter() - t_start) * 1000)
    return r


def _search(store, text, embedder=None, vindex=None, limit=60, now=None, drives=None, here="", filters=None,
            is_dir=None, roots=(), photo_text=None, pindex=None, times=True, romanized=False, soft=True,
            photo_next=None, browser=False, cancelled=None, token_memo=None, on_preview=None):
    t_start = time.perf_counter()
    allowed = bsearch.allowed_kinds(browser)
    drives = drives or []
    now = now or time.time()
    is_dir = is_dir or folder_checker(store, drives, roots)
    token = text.strip() if looks_like_token(text) else ""
    # In a single identifier such as INV-2025-00417, the year belongs to the ID.
    identifier = token and any(ch.isalpha() for ch in token) and any(ch.isdigit() for ch in token)
    infer_time = times and not identifier
    # "in projects": folders of the index by name, near the top of your folders, the roots or a drive
    finder = folder_finder(store, place_bases(roots, drives))
    q = parse(text, now=dt.datetime.fromtimestamp(now), labels=[d.get("label") or "" for d in drives], is_dir=is_dir,
              times=infer_time, romanized=romanized, find_folder=finder, soft_kinds=soft, browser_words=bool(allowed))
    _keep_named(store, q)
    time_from_text = q.when if q.t0 is not None and not (q.browser_source or q.personal_photo) else ""
    q.drives = drives
    if len(q.place) == 2 and q.place[1] == ":":
        # "on d drive" with nothing from D: in the index: answer at once instead of scanning for it (a drive letter
        # is the start of every path on it, so the path index answers in one lookup)
        root = q.place + "\\"
        if not store.one("SELECT 1 FROM files WHERE path >= ? AND path < ? LIMIT 1", (root, q.place + "]")) and \
                not store.one("SELECT 1 FROM files WHERE path >= ? AND path < ? LIMIT 1",
                              (root.lower(), q.place.lower() + "]")):
            q.empty_roots = {root.upper()}
    if q.here and not q.path:
        if here:
            q.path = os.path.normpath(here)
        else:
            q.notes.append("“Here” is the folder you're looking at in File Explorer when you press the hotkey. "
                           "Open NOBAD Find that way to search a folder.")
    apply_filters(q, filters, now)
    bsearch.apply_filters(q, filters, now)
    files = not q.browser                       # a browser-only question (the Browser filter, "history ..."): no files
    match_files = files and not q.personal_photo
    lists = []
    w_name, w_text, w_meaning = W_NAME, W_TEXT, W_MEANING
    if "rrf_equal" in VARIANTS:
        w_name = w_text = w_meaning = 1.0
    if "meaning_up" in VARIANTS:
        w_meaning = 1.6
    names = _name_hits(store, q, 300) if match_files else []
    lists.append((w_name, names))
    # The shortcut may paint exact filenames while expensive channels keep searching. Use only
    # already-filtered candidates, and never change the canonical answer or repeat this on fallback.
    if on_preview is not None and names and not q.sort and not (cancelled and cancelled()):
        early = _early_names(store, names, text, drives, now)
        if early and not (cancelled and cancelled()):
            on_preview({"results": early, "terms": q.terms + q.phrases})
    texts, snippets, kept = _text_hits(store, q, 300) if files else ([], {}, set())
    exact = []
    if match_files and token:
        where, params = _filters(q)
        key = (token, where, tuple(params))  # a fallback may change which files are eligible
        if token_memo is not None and key in token_memo:
            exact, tsnips, complete = token_memo[key]
        else:
            exact, tsnips, complete = _token_hits(store, token, q, 100, cancelled=cancelled)
            if token_memo is not None:
                token_memo[key] = (exact, tsnips, complete)
        for fid, sn in tsnips.items():
            snippets.setdefault(fid, sn)
        token_ids = set(exact)
        texts = exact + [f for f in texts if f not in token_ids]
        if not complete:
            q.notes.append(f"Looked for “{token}” inside files for {TOKEN_BUDGET_S:g} s; part of the index wasn't "
                           "looked at yet. Add a folder to narrow it.")
    exact_tokens = set(exact)                   # found by the exact token inside any text (not only the kept one)
    lists.append((w_text, texts))
    meaning, best = _meaning_hits(store, q, embedder, vindex, 150) if match_files else ([], {})
    if photo_v2() and meaning and photo_text is not None and pindex is not None and getattr(pindex, "n", 0):
        # only when the photo channel can find those photos itself (without a photo model, OCR is all there is)
        meaning = _drop_loose_photo_text(store, meaning, best)
    lists.append((w_meaning, meaning))
    # photo channels never apply to browser items: they only ever list files, and a browser-only question asks none
    photos, pbest = _photo_hits(store, q, photo_text, pindex, 100) if match_files else ([], {})
    if photos and photo_admission():
        photos = _admit_photos(q, photos, pbest, set(names) | set(texts) | set(meaning))
    # asking for photos ("beach photos", the Images filter): what's in the picture counts most
    w_photo = W_PHOTO_ASKED if "image" in q.kinds else W_PHOTO
    # a photo identity rebuilt beside the searched one (indexer._load_photo): its partial set is searched with its
    # own model, scores, "sure" rule and admission, then joined with the searched set's list by rank only
    nphotos, nbest = [], {}
    if photo_next is not None and match_files:
        nphotos, nbest = _photo_hits(store, q, photo_next[0], photo_next[1], 100, table="pvecs_next")
        if nphotos and photo_admission():
            nphotos = _admit_photos(q, nphotos, nbest, set(names) | set(texts) | set(meaning))
    lists.append((w_photo, _one_photo_list(photos, nphotos) if nphotos else photos))
    if "photo_only" in VARIANTS and photos:         # measurement: the photo channel alone where it has answers
        lists = [(1.0, photos)]
    # a file named exactly what was typed wins, even when part of it read as a filter ("invoices 2023" is a name,
    # not invoices from 2023)
    exact = []
    if match_files and (q.has_filters() or q.dropped):
        exact_query = q
        if time_from_text:
            exact_query = replace(q, t0=None, t1=None)
            apply_filters(exact_query, filters, now)  # keep an explicit Modified filter
        exact = _exact_name_hits(store, text, exact_query)
    if exact:
        lists.append((W_EXACT, exact))
        names = exact + [n for n in names if n not in exact]
    close = []
    if match_files and not names and not texts and not token and not (time_from_text or q.soft):
        close = _close_names(store, q)
        if close:
            lists.append((w_meaning, close))
    # 1.2.0: browser items through the same name and text channels (browsersearch.py), with the same weights
    bnames, btexts = bsearch.hits(store, q, allowed) if allowed else ([], [])
    if bnames or btexts:
        lists += [(w_name, bnames), (w_text, btexts)]

    score = {}
    for w, ids in lists:
        for rank, fid in enumerate(ids):
            score[fid] = score.get(fid, 0.0) + w / (RRF_K + rank + 1)

    listing = False
    if not score and not q.personal_photo and not q.terms and not q.phrases and q.has_filters():
        # only filters ("list all pdf here"): every matching file, in the chosen order
        listing, limit = True, LIST_LIMIT
        if files:
            where, args = _filters(q)
            ids = [r[0] for r in store.q(f"SELECT f.id FROM files f WHERE 1=1{where} ORDER BY {SORT_SQL[q.sort]} "
                                         "LIMIT ?", (*args, limit + 1))]
        else:                                           # Browser > History, last 7 days
            ids = bsearch.listing(store, q, allowed, limit + 1) if allowed else []
        score = {fid: 1.0 / (i + 1) for i, fid in enumerate(ids)}

    ranked = sorted(score, key=lambda fid: (fid < 0, -score[fid]))
    meaning_on = bool(meaning or photos or nphotos or (embedder and vindex and q.text.strip()) or
                      (photo_text and pindex is not None and getattr(pindex, "n", 0) and q.meaning))
    chips = parts(q, meaning_on=meaning_on)
    if not ranked:
        return {"results": [], "understood": q.understood(), "terms": q.terms + q.phrases, "notes": q.notes,
                "parts": chips, "best": None,
                "ms": round((time.perf_counter() - t_start) * 1000), "_time_from_text": time_from_text,
                "_soft": " ".join(q.soft), "_asks": _asks(q)}
    # with an order asked for, the best matches are put in that order (weak matches don't jump ahead)
    pool = ranked[:max(limit + 1, SORT_POOL)] if (q.sort and not listing) else ranked[:limit + 1]
    info = {}
    for i in range(0, len(pool), 900):                  # SQLite takes at most 999 parameters at once
        part = pool[i:i + 900]
        info.update({r[0]: r for r in store.q(f"SELECT id, path, name, dir, kind, size, mtime, ctime FROM files "
                                              f"WHERE id IN ({','.join('?' * len(part))})", part)})
    brows = bsearch.rows(store, pool) if allowed else {}    # browser results (negative ids)
    info.update({k: bsearch.info(r) for k, r in brows.items()})
    if q.sort and not listing:                          # matches first, then the order asked for
        key = {"newest": lambda f: -(info[f][6] or 0), "oldest": lambda f: info[f][6] or 0,
               "largest": lambda f: -(info[f][5] or 0), "name": lambda f: info[f][2].lower()}[q.sort]
        pool = sorted((f for f in pool if f in info), key=lambda f: (f < 0, key(f)))
    more = len(pool) > limit
    top = pool[:limit]
    name_set, text_set = set(names) | set(bnames), set(texts) | set(btexts)
    # a photo is "sure" when it's close to the best photo for this question (measured: right photos score within
    # ~10% of the best one, look-alikes 20% or more below it)
    photo_sure = max(PHOTO_MIN + 0.005, PHOTO_SURE * max(pbest.values())) if pbest else 1.0
    # sure / maybe per photo, each identity by its own best photo
    sure = {f for f, s in pbest.items() if s >= photo_sure}
    if nbest:
        nsure = max(PHOTO_MIN + 0.005, PHOTO_SURE * max(nbest.values()))
        sure |= {f for f, s in nbest.items() if s >= nsure}
    pseen = set(pbest) | set(nbest)
    offline = {d["root"].upper(): (d.get("label") or d["root"].rstrip("\\")) for d in drives
               if d.get("present") is False}
    out = []
    for fid in top:
        r = info.get(fid)
        if not r:
            continue
        if fid in brows:
            row = brows[fid]
            ago = _ago(row[7], now) if row[7] else ""
            out.append(bsearch.result(row, bsearch.why(row, fid in name_set, fid in text_set, q.t0 is not None, ago),
                                      ago))
            continue
        why = ["similar spelling"] if fid in close else []
        if fid in name_set:
            why.append("name matches")
        # the user's kept description (talk about a photo) is said apart from the photo's own text and its look
        said_kept = False
        if fid in text_set:
            if fid in kept and fid not in exact_tokens:
                why.append(KEPT_MATCH)
                said_kept = True
            else:
                why.append("text inside matches")
        if fid in best:
            s, _body, how = best[fid]
            if how == "kept":
                if not said_kept:
                    why.append(KEPT_MATCH)
            else:
                why.append(f"{'name' if how == 'name' else 'text'} has a {_closeness(s)} meaning")
        if fid in pseen:
            why.append("the picture shows something like it" if fid in sure else "the picture may show it")
        if q.t0 is not None:
            why.append(f"changed {_ago(r[6], now)}" if r[6] else "date matches")
        if q.place:
            why.append(q.place_label())
        drive = offline.get(r[1][:3].upper())
        if drive:
            why.append(f"on {drive}, not connected now")
        snippet = snippets.get(fid) or (best[fid][1] if fid in best else "")
        # only a weak hint (a picture that "may show it", a loosely related meaning): shown, but as less sure
        strong = (fid in name_set or fid in text_set or fid in sure
                  or (fid in best and best[fid][0] >= 0.38) or listing)
        out.append({"id": fid, "path": r[1], "name": r[2], "dir": r[3], "kind": r[4], "size": r[5], "mtime": r[6],
                    "ago": _ago(r[6], now) if r[6] else "", "why": why, "snippet": snippet, "weak": not strong})
    if not q.sort and not listing and "noweak" not in VARIANTS:     # sure results first, the less sure after
        out.sort(key=lambda x: (x["id"] < 0, x["weak"]))
    # the best guess (understand.best_guess): one result the engine is sure of, shown first; None when unsure
    # photo scores of one identity only (the searched one; the rebuilt one when the searched one found none)
    local = [row for row in out if row["id"] > 0]
    if files and (bnames or btexts):
        q.notes.append("Browser matches come from your saved browser data. Use the Browser filter to see them separately.")
    guess = best_guess(q, local or out, score, pbest or nbest, listing=listing) if "noguess" not in VARIANTS else None
    best = None
    if guess:
        gid, reason = guess
        i = next(i for i, x in enumerate(out) if x["id"] == gid)
        out.insert(0, out.pop(i))
        best = {"id": gid, "reason": reason}
    return {"results": out, "understood": q.understood(), "terms": q.terms + q.phrases, "notes": q.notes,
            "parts": chips, "best": best, "more": more, "ms": round((time.perf_counter() - t_start) * 1000), "_time_from_text": time_from_text,
            "_soft": " ".join(q.soft), "_asks": _asks(q)}
