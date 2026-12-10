/// The words typed, the filters, the answer, the selected row; and what can be done with a row (open, show in
/// folder, copy its path, forget it), always by result id.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../engine/engine_api.dart';
import '../engine/events.dart';
import '../engine/models/result.dart';

import 'recent_searches.dart';
import 'toast_controller.dart';

Future<void> _clipboard(String text) => Clipboard.setData(ClipboardData(text: text));

class FindController extends ChangeNotifier {
  FindController(
    this.engine, {
    this.limit,
    this.channel = 'main',
    this.debounce = const Duration(milliseconds: 40),
    this.toasts,
    Future<void> Function(String)? copy,
    this.recent,
  }) : _copy = copy ?? _clipboard {
    _sub = engine.events.listen((e) {
      if (e is SearchPreviewEvent && !_disposed && channel == 'bar' && _busy && e.id == _seq &&
          !_previewing && e.answer.results.isNotEmpty) {
        final hadNone = results.isEmpty;
        final limitRows = limit;
        final rows = e.answer.results;
        _answer = limitRows != null && rows.length > limitRows
            ? e.answer.copyWith(results: rows.sublist(0, limitRows))
            : e.answer;
        _previewing = true;
        _hasAnswer = false;
        _selected = 0;
        _picked = false;
        serial++;
        if (hadNone) revealSerial++;
        notifyListeners();
      }
      if (e is HereEvent && e.path != _here) {
        _here = e.path;
        if (!_disposed) notifyListeners();
      }
    });
  }

  late final StreamSubscription<EngineEvent> _sub;

  final EngineApi engine;
  final String channel;

  /// Recent searches: the engine's search history, shown under the empty box (no copy kept by the UI).
  final RecentSearches? recent;

  void _remember() {
    if (_askedFor.trim().isEmpty) return;
    remember(_askedFor);
  }

  /// A question was used (a result opened, Enter, a suggestion picked): the engine's search history, for
  /// autocomplete and the recent searches (kept only while the search_history setting is on; the engine checks,
  /// and only what it kept shows as recent).
  void remember(String words) {
    if (words.trim().isEmpty) return;
    unawaited(
      engine.historyAdd(words).then((saved) {
        if (saved && !_disposed) recent?.kept(words);
      }, onError: (Object _) {}),
    );
  }

  /// Time since the last keystroke (the screen records keystroke → paint after the frame).
  Duration get sinceKeystroke => _sinceKeystroke.elapsed;

  /// At most this many rows (the quick find bar shows 8); null = all the engine sends.
  final int? limit;
  final Duration debounce;
  final ToastController? toasts;
  final Future<void> Function(String) _copy;

  String _text = '';
  SearchFilters _filters = SearchFilters.none;
  SearchAnswer _answer = SearchAnswer.empty;
  int _selected = 0;
  String _notice = '';
  bool _busy = false;
  int _seq = 0;
  Timer? _timer;
  Future<void>? _inFlight;
  SearchFilters _answeredFilters = SearchFilters.none;
  bool _hasAnswer = false;
  bool _previewing = false;
  bool _picked = false;
  bool get previewing => _previewing;
  bool get selectionPicked => _picked;
  bool _disposed = false;
  String _here = '';

  String get text => _text;
  SearchFilters get filters => _filters;
  SearchAnswer get answer => _answer;
  List<FileResult> get results => _answer.results;
  int get selected => _selected;
  FileResult? get current => results.isEmpty ? null : results[_selected.clamp(0, results.length - 1)];
  bool get busy => _busy;

  /// A search is on its way (from the moment it is asked until its answer, a newer one or a cleared box). A
  /// notifier of its own so the search box's ring repaints without rebuilding the results.
  final ValueNotifier<bool> searching = ValueNotifier(false);

  /// Words, or a filter that narrows: results are shown instead of Home (0.7.0's rule).
  bool get showingResults => _text.trim().isNotEmpty || _filters.narrows;

  /// The File Explorer folder the hotkey was pressed in ('' if none).
  String get here => _here;

  /// A short line under the box: an engine error or "the engine isn't running".
  String get notice => _notice;

  /// Bumped for every new answer (the result list animates each new answer in).
  int serial = 0;

  /// The words as they were when the shown answer was asked for.
  String _askedFor = '';
  String get askedFor => _askedFor;
  bool get hasAnswer => _hasAnswer;
  bool get answerCurrent => _hasAnswer && _askedFor == _text && _answeredFilters == _filters;

  /// Milliseconds from asking the engine to having the answer (pipe + search), for the shown answer.
  int _lastMs = 0;
  int get lastMs => _lastMs;

  /// Bumped only when results appear where there were none: the cascade plays then, not on every keystroke
  /// (results that are on screen change in place, so typing never flashes).
  int revealSerial = 0;

  final _sinceKeystroke = Stopwatch();

  /// Milliseconds from the last keystroke to the answer being ready to paint (the screen adds the frame).
  int? lastKeystrokeMs;

  void setText(String t) {
    if (t == _text) return;
    if (t.trim().isEmpty && _text.trim().isNotEmpty) unawaited(recent?.refresh()); // the empty box shows them
    _text = t;
    _sinceKeystroke
      ..reset()
      ..start();
    _schedule();
  }

  void setFilters(SearchFilters f) {
    if (f == _filters) return;
    _filters = f;
    _schedule(now: true);
  }

  void clearFilters() => setFilters(SearchFilters.none);

  Future<void> loadHere() async {
    try {
      _here = await engine.hereFolder();
    } on Object {
      _here = '';
    }
    if (!_disposed) notifyListeners();
  }

  /// Only inside the "here" folder.
  void useHere() {
    if (_here.isNotEmpty) setFilters(_filters.copyWith(folder: _here));
  }

  void _schedule({bool now = false}) {
    _timer?.cancel();
    _seq++;
    _inFlight = null;
    _picked = false;
    if (_previewing) {
      _previewing = false;
      _hasAnswer = false;
      _answer = SearchAnswer.empty;
      _selected = 0;
      if (showingResults && !now) notifyListeners();
    }
    if (!showingResults) {
      _hasAnswer = false;
      _answer = SearchAnswer.empty;
      _askedFor = '';
      _selected = 0;
      _notice = '';
      _busy = false;
      searching.value = false;
      notifyListeners();
      return;
    }
    if (now) {
      notifyListeners();
      unawaited(run());
    } else {
      _timer = Timer(debounce, run);
    }
  }

  Future<void> run() {
    _timer?.cancel();
    if (!showingResults) return Future<void>.value();
    final existing = _inFlight;
    if (existing != null) return existing;
    final my = ++_seq;
    return _inFlight = _search(my).whenComplete(() {
      if (_seq == my) _inFlight = null;
    });
  }

  Future<void> _search(int my) async {
    final words = _text;
    final filters = _filters;
    _busy = true;
    searching.value = true;
    // "busy" only changes the screen while there are no results yet (the skeleton): with results on screen a
    // keystroke rebuilds them once, when the answer comes, not twice
    if (_answer.results.isEmpty) notifyListeners();
    final clock = Stopwatch()..start();
    SearchAnswer a;
    String notice = '';
    try {
      a = await engine.search(words, filters: filters, channel: channel, previewId: channel == 'bar' ? my : null);
    } on EngineOffline {
      a = SearchAnswer.empty;
      notice = "NOBAD Find's engine isn't running. Start it and the search comes back.";
    } on RpcException catch (e) {
      a = SearchAnswer.empty;
      notice = e.message;
    }
    if (_disposed || my != _seq) return; // a newer search is on its way
    final pickedId = _previewing && _picked ? current?.id : null;
    if (a.cancelled) {
      if (_previewing) {
        _answer = SearchAnswer.empty;
        _selected = 0;
        _picked = false;
        _previewing = false;
      }
      // the engine dropped it for a newer one on this channel: keep what is on screen, say nothing
      _busy = false;
      searching.value = false;
      notifyListeners();
      return;
    }
    final hadNone = _answer.results.isEmpty;
    final lim = limit;
    var rows = a.results;
    if (words.trim().isEmpty) rows = rows.where((r) => !r.weak).toList();
    _answer = lim != null && rows.length > lim
        ? a.copyWith(results: rows.sublist(0, lim), more: true)
        : (identical(rows, a.results) ? a : a.copyWith(results: rows));
    _askedFor = words;
    _answeredFilters = filters;
    _hasAnswer = true;
    serial++;
    if (hadNone && rows.isNotEmpty) revealSerial++;
    if (_sinceKeystroke.isRunning) lastKeystrokeMs = _sinceKeystroke.elapsedMilliseconds;
    _lastMs = clock.elapsedMilliseconds;
    final kept = pickedId == null ? -1 : results.indexWhere((r) => r.id == pickedId);
    _selected = kept < 0 ? 0 : kept;
    _picked = kept >= 0;
    _previewing = false;
    _notice = notice.isNotEmpty ? notice : a.error;
    _busy = false;
    searching.value = false;
    notifyListeners();
  }

  /// 0.9.5: the answer for exactly what is typed now. Enter right after typing ("open bluetooth" + Enter) used to
  /// act on the answer to an earlier keystroke, or on none, while the newest search was still on its way.
  Future<void> settle() async {
    if (answerCurrent && !_busy && !(_timer?.isActive ?? false)) return;
    _timer?.cancel();
    await run();
  }

  void move(int delta) {
    if (results.isEmpty) return;
    _picked = true;
    _selected = (_selected + delta) % results.length;
    if (_selected < 0) _selected += results.length;
    notifyListeners();
  }

  void select(int i) {
    if (i < 0 || i >= results.length) return;
    _picked = true;
    if (i == _selected) return;
    _selected = i;
    notifyListeners();
  }

  /// Open the selected file with its default program (the engine does it, by id). True if it opened.
  /// 0.9.1: open a Windows Settings page, tool or app the search offered. The question is remembered like a
  /// search that opened a file.
  Future<bool> runAction(SearchAction a) async {
    ActionResult r;
    try {
      r = await engine.runAction(a.id);
    } on Object {
      r = const ActionResult(false, "NOBAD Find's engine isn't running.");
    }
    if (!r.ok) {
      _say(r.error.isNotEmpty ? r.error : "Couldn't open ${a.title}.");
      return false;
    }
    remember(_text);
    return true;
  }

  /// The first action, when the question asks to open something ("open bluetooth"): Enter runs it.
  SearchAction? get launchAction => answer.actions.isNotEmpty && wantsLaunch(_text) ? answer.actions.first : null;

  Future<bool> openSelected() => _act((id) => engine.open(id), "That file isn't there any more.");

  /// Show the selected file in File Explorer.
  Future<bool> revealSelected() => _act((id) => engine.reveal(id), "Couldn't show it in its folder.");

  /// Windows' "Open with" for the selected file (Ctrl+Shift+Enter).
  Future<bool> openWithSelected() {
    if (current?.isBrowser ?? false) return _refuse('Open with is for files. This one opens in its browser.');
    return _act((id) => engine.openWith(id), "Couldn't show Open with.");
  }

  /// 1.2.0: what a browser result can't do, said instead of asking the engine.
  Future<bool> _refuse(String why) async {
    _say(why);
    return false;
  }

  /// The selected file's name on the clipboard.
  Future<bool> copyNameSelected() async {
    final r = current;
    if (r == null) return false;
    await _copy(r.rawName); // the real name, not the one drawn with [U+202E] marks
    _say('Name copied.');
    return true;
  }

  Future<bool> _act(Future<ActionResult> Function(int id) how, String failed) async {
    final intended = current?.id;
    if (_previewing) {
      final seq = _seq;
      _picked = true;
      await settle();
      if (_disposed || seq != _seq || !answerCurrent || current?.id != intended) return false;
    }
    _remember();
    final r = current;
    if (r == null) return false;
    var res = const ActionResult(false);
    try {
      res = await how(r.id);
    } on EngineOffline {
      res = const ActionResult(false, "NOBAD Find's engine isn't running.");
    } on RpcException catch (e) {
      res = ActionResult(false, e.message);
    }
    if (!res.ok) _say(res.error.isNotEmpty ? res.error : failed);
    return res.ok;
  }

  /// Ctrl+C: the selected file's full path on the clipboard.
  Future<bool> copySelected() async {
    final r = current;
    if (r == null) return false;
    var path = r.path;
    if (path.isEmpty) {
      try {
        path = await engine.pathOf(r.id);
      } on Object {
        path = '';
      }
    }
    if (path.isEmpty) {
      _say("That file isn't there any more.");
      return false;
    }
    await _copy(path);
    _remember();
    _say('Path copied.');
    return true;
  }

  /// Shift+Delete: after [confirm] says yes, remove the selected file from the index and keep it out.
  Future<bool> forgetSelected(Future<bool> Function(String question) confirm) async {
    if (_previewing) return false;
    final r = current;
    if (r == null) return false;
    if (r.isBrowser) return _refuse('Browser items leave the index with "Clear browser data" in Settings > Privacy.');
    if (!await confirm('Forget "${r.name}" and keep it out of the index from now on?')) return false;
    var res = const ActionResult(false);
    try {
      res = await engine.forget(r.id);
    } on Object {
      res = const ActionResult(false);
    }
    if (!res.ok) {
      // the engine says why (the Never index list is full, it couldn't be saved): the file is still in the index
      _say(res.error.isNotEmpty ? res.error : 'Couldn\'t forget "${r.name}". It is still in the index.');
      return false;
    }
    // ok with an error is a note (1.1.0): forgotten for now, the protected list couldn't be saved yet
    _say(res.error.isNotEmpty ? res.error : 'Forgotten. Undo it in Settings → What to index → Never index.');
    if (!_disposed) await run();
    return true;
  }

  /// A short message where this controller shows them (a toast, or the bar's notice line).
  void say(String s) => _say(s);

  void _say(String s) {
    if (toasts != null) {
      toasts!.show(s);
    } else {
      _notice = s;
      if (!_disposed) notifyListeners();
    }
  }

  void clear() => setText('');

  /// Esc: clears the words, else the filters; false when there was nothing left to clear (then the window hides).
  bool clearOne() {
    if (_text.isNotEmpty) {
      setText('');
      return true;
    }
    if (!_filters.isEmpty) {
      clearFilters();
      return true;
    }
    return false;
  }

  (String, SearchFilters?)? _handOver;

  /// Words for the search box from outside it (the bar's Alt+Enter), kept until the search screen takes them,
  /// even when another page is open.
  void handOver(String text, {SearchFilters? filters}) {
    _handOver = (text, filters);
    if (!_disposed) notifyListeners();
  }

  (String, SearchFilters?)? takeHandOver() {
    final t = _handOver;
    _handOver = null;
    return t;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _sub.cancel();
    searching.dispose();
    super.dispose();
  }
}
