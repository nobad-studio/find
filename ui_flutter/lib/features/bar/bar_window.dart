/// The quick find bar (`--bar`): frameless, on top, 840 px wide, a third of the way down the monitor with the
/// mouse; at most 8 rows tall, scrolling through every result the engine sends (the less sure ones too, under
/// "Less sure"); Enter opens, Ctrl+Enter shows in folder, Alt+Enter hands the words to the main window,
/// Esc hides. The engine's bar hotkey shows it.
///
/// 0.8.5 smart search, as in the main window: the understood parts as removable chips (the bar's filters), up to 3
/// suggestions above the results (↑ from the first result goes up into them, Enter takes one), the dim inline
/// completion (Tab or → takes it), the best guess marked on the first row (Enter opens it), and when there are more
/// results than fit, a last line "N results · Alt+Enter opens them in NOBAD Find".
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/colors.dart';
import '../../widgets/controls.dart';
import '../search/browser_filters.dart' show pickDays;
import '../search/filter_bar.dart';
import '../search/searching_ring.dart';
import '../../app/theme/tokens.dart';
import '../../app/theme/typography.dart';
import '../../engine/engine_api.dart';
import '../../engine/events.dart';
import '../../engine/models/result.dart';
import '../../platform/demo.dart';
import '../../platform/window.dart';
import '../../state/search_controller.dart';
import '../../widgets/icons.dart';
import '../../widgets/common.dart';
import '../../widgets/pressable.dart';
import '../search/need_hint.dart';
import '../search/result_actions.dart';
import '../search/result_tile.dart' show WhyChip;
import '../search/smart_search.dart';
import '../../state/suggest_controller.dart';
import '../../widgets/glass.dart';
import '../../widgets/menu_glass.dart';
import '../../widgets/motion.dart';
import '../../widgets/smooth_scroll.dart';

class BarWindow extends StatefulWidget {
  const BarWindow({
    super.key,
    required this.engine,
    this.window = const NoWindow(),
    this.demo,
  });
  final EngineApi engine;
  final Demo? demo;
  final WindowControl window;

  @override
  State<BarWindow> createState() => _BarWindowState();
}

class _BarWindowState extends State<BarWindow> {
  // every result the engine sends (no cut to the window's rows): the list scrolls
  late final FindController find = FindController(
    widget.engine,
    channel: 'bar',
  );
  final scroll = SmoothScrollController(); // wheel notches glide
  (int, int)? _followed;
  final box = GhostTextController();
  late final SuggestController sug = SuggestController(
    widget.engine,
    channel: 'bar',
  );
  final focus = FocusNode(debugLabel: 'bar box');

  /// Suggestion rows shown above the results (the bar's window only has room for 8 rows in all).
  static const maxSuggestions = 3;
  bool _quiet = false;
  late final StreamSubscription<EngineEvent> _shows;
  int _rows = -1;
  bool _filtersOpen = false;
  bool _filterMenu = false;
  bool _filterDialog = false;
  int get filterRows => _filtersOpen ? 1 : 0;

  @override
  void initState() {
    super.initState();
    box.addListener(() {
      final changed = box.text != find.text;
      if (changed) _activation++;
      find.setText(box.text);
      if (changed && !_quiet) sug.typed(box.text);
      box.ghost = sug.ghostFor(box.text);
    });
    sug.addListener(() {
      box.ghost = sug.ghostFor(box.text);
      _fit();
    });
    List<FileResult>? lastResults;
    SearchFilters lastFilters = find.filters;
    find.addListener(() {
      if (lastFilters != find.filters) {
        lastFilters = find.filters;
        _activation++;
        sug.close();
      }
      final results = find.results;
      if (!identical(lastResults, results)) {
        lastResults = results;
        sug.exclude = {for (final r in results.take(BarSize.maxRows)) r.id};
      }
    });
    find.addListener(_fit);
    find.addListener(_follow);
    _shows = widget.engine.events.listen((e) {
      if (e is ShowEvent && e.what == 'bar') show();
      if (e is QuittingEvent) widget.window.close();
    });
    widget.demo?.run(widget.engine, box, find, 'bar', after: hide);
    // design work with the fake engine: NOBAD_FIND_FAKE_SHOW_BAR=1 shows the bar at start (no hotkey there)
    if (Platform.environment['NOBAD_FIND_FAKE_SHOW_BAR'] == '1') {
      WidgetsBinding.instance.addPostFrameCallback((_) => show());
    }
    _life; // start listening
  }

  /// The understood parts' line (the bar's filters), while there's an answer that has them.
  int get chipRows =>
      find.answerCurrent && find.answer.parts.isNotEmpty ? 1 : 0;

  /// Suggestion rows on show now (always leaving a row for the results).
  int get suggestionRows =>
      sug.isOpen && sug.askedFor == find.text && find.text.trim().isNotEmpty
      ? sug.items.length
            .clamp(0, maxSuggestions)
            .clamp(0, BarSize.maxRows - 2 - filterRows - chipRows - hintRows)
      : 0;

  /// Windows settings, tools and apps for the question (0.9.3: in the bar too, like the window), at most four.
  List<SearchAction> get actionItems =>
      find.askedFor.isNotEmpty && find.text.trim().isNotEmpty
      ? find.answer.actions.take(4).toList()
      : const [];

  // Reserve room for the selected file and its overflow footer. Extra actions live in the menu.
  int get actionRows {
    final reserved = find.results.isEmpty ? 0 : 2;
    final room =
        BarSize.maxRows -
        filterRows -
        chipRows -
        hintRows -
        suggestionRows -
        reserved;
    return room.clamp(0, actionItems.length);
  }

  Future<void> _runBarAction(SearchAction action) async {
    final activation = _activation;
    if (await find.runAction(action) && mounted && activation == _activation)
      hide();
  }

  /// 0.9.5, as in the window: what this search needs (a model to download or switch on, photos still being
  /// looked at) takes two rows; otherwise the answer's first note (part of the index not looked at yet...) one.
  bool get _asked => find.answerCurrent;
  SearchNeed? get need =>
      _asked && find.answer.needs.isNotEmpty ? find.answer.needs.first : null;
  String get note => _asked && need == null && find.answer.notes.isNotEmpty
      ? find.answer.notes.first
      : '';
  int get hintRows => need != null ? 2 : (note.isNotEmpty ? 1 : 0);

  // The answer's rows are immutable. Cache the position of the optional separator
  // instead of building an array of every row whenever the selection moves.
  List<FileResult>? _layoutResults;
  int _weakSeparator = -1;
  int _browserRow = -1;

  int get weakSeparator {
    final results = find.results;
    if (!identical(_layoutResults, results)) {
      _layoutResults = results;
      final firstWeak = results.indexWhere((r) => r.weak);
      _weakSeparator = firstWeak > 0 ? firstWeak : -1;
      _browserRow = results.indexWhere((r) => r.isBrowser);
    }
    return _weakSeparator;
  }

  int get resultRows =>
      find.results.length +
      (weakSeparator < 0 ? 0 : 1) +
      (_browserRow < 0 ? 0 : 1);

  /// More lines than the window has room for: the list scrolls and the last line says how many there are.
  bool get overflows =>
      filterRows +
          chipRows +
          hintRows +
          suggestionRows +
          actionRows +
          resultRows >
      BarSize.maxRows;

  /// Rows the window needs: chips, suggestions and results (and the count line), or one for "No match for …".
  int get rowsNeeded {
    final headers =
        filterRows + chipRows + hintRows + suggestionRows + actionRows;
    if (!find.showingResults) return filterRows;
    if (find.results.isEmpty) {
      return (headers + (_asked && actionItems.isEmpty ? 1 : 0)).clamp(
        0,
        BarSize.maxRows,
      );
    }
    final rows = overflows ? BarSize.maxRows : headers + resultRows;
    return rows.clamp(BarSize.previewRows + filterRows, BarSize.maxRows);
  }

  /// ↑/↓ moved the selection: scroll the list so the selected row is in view (every row is BarSize.row tall).
  void _follow() {
    final target = (find.serial, find.selected);
    if (target == _followed) return;
    _followed = target;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          target != _followed ||
          !scroll.hasClients ||
          find.results.isEmpty)
        return;
      final separator = weakSeparator;
      final at = separator >= 0 && find.selected >= separator
          ? find.selected + 1
          : find.selected;
      final row = BarSize.row.toDouble();
      final p = scroll.position;
      final top =
          at * row -
          (separator >= 0 && at == separator + 1
              ? row
              : 0); // keep "Less sure" above its first row
      if (top < p.pixels) {
        p.jumpTo(top.clamp(0, p.maxScrollExtent));
      } else if ((at + 1) * row > p.pixels + p.viewportDimension) {
        p.jumpTo(
          ((at + 1) * row - p.viewportDimension).clamp(0, p.maxScrollExtent),
        );
      }
    });
  }

  /// A chip's x: search the question without that part.
  void _words(String t) {
    _quiet = true;
    box.value = TextEditingValue(
      text: t,
      selection: TextSelection.collapsed(offset: t.length),
    );
    _quiet = false;
    sug.close();
    focus.requestFocus();
  }

  void _down() {
    if (sug.down(noResults: find.results.isEmpty, visible: suggestionRows))
      return;
    find.move(1);
  }

  void _up() {
    if (sug.up(
      atTop: find.results.isEmpty || find.selected == 0,
      visible: suggestionRows,
    ))
      return;
    find.move(-1);
  }

  int _activation = 0;
  int? _pendingEnter;

  Future<void> _enter() async {
    final x = sug.highlighted < suggestionRows ? sug.current : null;
    if (x == null) {
      sug.close();
      final activation = _activation;
      if (!_visible || _pendingEnter == activation) return;
      _pendingEnter = activation;
      try {
        await find.settle();
        if (!mounted ||
            !_visible ||
            activation != _activation ||
            !find.answerCurrent)
          return;
        final action = find.launchAction;
        final ok = action == null
            ? await find.openSelected()
            : await find.runAction(action);
        if (ok && mounted && activation == _activation) hide();
      } finally {
        if (_pendingEnter == activation) _pendingEnter = null;
      }
      return;
    }
    _quiet = true;
    box.value = TextEditingValue(
      text: x.text,
      selection: TextSelection.collapsed(offset: x.text.length),
    );
    _quiet = false;
    sug.close();
    find.remember(x.text);
  }

  void _escape() {
    _activation++;
    if (sug.close()) return;
    if (_filtersOpen) return _toggleFilters();
    hide();
  }

  /// Tab, or → with the caret at the end: the inline completion.
  KeyEventResult _ghostKeys(FocusNode node, KeyEvent e) {
    if (e is KeyDownEvent &&
        (e.logicalKey == LogicalKeyboardKey.tab ||
            e.logicalKey == LogicalKeyboardKey.arrowRight &&
                box.atEnd &&
                box.ghost.isNotEmpty) &&
        box.acceptGhost()) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _fit() {
    final n = _menu.isOpen || _filterMenu || _filterDialog
        ? BarSize.maxRows
        : rowsNeeded;
    if (n != _rows) {
      _rows = n;
      widget.window.fitBar(n);
    }
  }

  void _toggleFilters() {
    _activation++;
    setState(() => _filtersOpen = !_filtersOpen);
    if (!_filtersOpen) _filterMenu = false;
    _fit();
    focus.requestFocus();
  }

  void _filterMenuChanged(bool open) {
    _filterMenu = open;
    _fit();
  }

  Future<T?> _withFilterDialog<T>(Future<T?> Function() showDialog) async {
    final activation = _activation;
    _filterDialog = true;
    _fit();
    try {
      final value = await showDialog();
      return mounted && _visible && activation == _activation ? value : null;
    } finally {
      _filterDialog = false;
      if (mounted && _visible) {
        _fit();
        focus.requestFocus();
      }
    }
  }

  /// The bar's content opens with a quick fade and settle, and fades before the window hides.
  bool _open = true;
  Timer? _hiding;

  /// On screen, and since when (the focus shuffles for a moment while the window comes up).
  bool _visible = true;
  bool _settling = false;
  Timer? _settle;
  late final AppLifecycleListener _life = AppLifecycleListener(
    onInactive: () {
      if (_visible && !_settling && !_filterDialog) hide();
    },
  );

  // ---- menus: the n mark's app menu, and a result's actions ----
  final _menu = MenuController();
  final _menuAnchor = GlobalKey();
  List<Widget> _menuItems = const [];

  void _openMenu(List<Widget> items, Offset global) {
    final box = _menuAnchor.currentContext?.findRenderObject() as RenderBox?;
    setState(() => _menuItems = items);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (box != null && mounted)
        _menu.open(position: MenuGlass.at(box.globalToLocal(global)));
    });
  }

  Future<void> _rowAction(ResultAction a) async {
    final ok = switch (a) {
      ResultAction.open => await find.openSelected(),
      ResultAction.openWith => await find.openWithSelected(),
      ResultAction.reveal => await find.revealSelected(),
      ResultAction.copyPath => await find.copySelected(),
      ResultAction.copyName => await find.copyNameSelected(),
      ResultAction.forget => await _forget(),
      ResultAction.details => false,
    };
    if (ok &&
        (a == ResultAction.open ||
            a == ResultAction.openWith ||
            a == ResultAction.reveal))
      hide();
    if (mounted) setState(() {});
  }

  /// Forget from the bar (no room for a dialog): Shift+Delete, then Shift+Delete again within 4 s, as the note says.
  DateTime? _forgetAsked;
  int _forgetId = -1;

  Future<bool> _forget() async {
    final r = find.current;
    if (r == null) return false;
    final now = DateTime.now();
    final again =
        _forgetId == r.id &&
        _forgetAsked != null &&
        now.difference(_forgetAsked!) < const Duration(seconds: 4);
    if (!again) {
      _forgetAsked = now;
      _forgetId = r.id;
      find.say(
        'Shift+Delete again forgets "${r.name}" and keeps it out of the index',
      );
      return false;
    }
    _forgetAsked = null;
    return find.forgetSelected((_) async => true);
  }

  /// Ctrl+C: the selected result's path, unless text is selected in the box (then the box copies it).
  void _copy() {
    final sel = box.selection;
    if (sel.isValid && !sel.isCollapsed) {
      unawaited(
        Clipboard.setData(ClipboardData(text: sel.textInside(box.text))),
      );
      return;
    }
    unawaited(_rowAction(ResultAction.copyPath));
  }

  MenuItemButton _item(
    String label,
    VoidCallback onPressed, {
    SingleActivator? shortcut,
  }) => MenuItemButton(
    onPressed: onPressed,
    shortcut: shortcut,
    child: Text(label, style: NbType.text(13, NbColors.of(context).text)),
  );

  List<Widget> _rowMenu() => [
    for (final a in [
      ResultAction.open,
      ResultAction.openWith,
      ResultAction.reveal,
      ResultAction.copyPath,
      ResultAction.copyName,
      ResultAction.forget,
    ])
      if (a.appliesTo(find.current))
        _item(
          a.labelFor(find.current),
          () => _rowAction(a),
          shortcut: a.shortcut,
        ),
  ];

  List<Widget> _appMenu() {
    final paused = widget.engine.lastStatus?.isPaused ?? false;
    return [
      for (final action in actionItems.skip(actionRows))
        _item(action.title, () => _runBarAction(action)),
      _item('Open NOBAD Find', () {
        unawaited(_toMain());
      }),
      _item('Settings', () => _openPage('settings')),
      _item('Index', () => _openPage('index')),
      _item(paused ? 'Resume' : 'Pause for 1 hour', () {
        final f = paused
            ? widget.engine.resume()
            : widget.engine.pauseFor(const Duration(hours: 1));
        unawaited(f.then((_) {}, onError: (Object _) {}));
      }),
      _item(
        'Quit NOBAD Find',
        () => unawaited(
          widget.engine.quit().then((_) {}, onError: (Object _) {}),
        ),
      ),
    ];
  }

  /// Settings or Index from the bar: starts the main window on that page (`--page`). If the main window already
  /// runs, Windows brings it forward on the page it shows (the engine has no "show this page" method yet).
  void _openPage(String page) {
    hide();
    openMainPage(page);
  }

  void show() {
    _activation++;
    _hiding?.cancel();
    _visible = true;
    _settling = true;
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 400), () => _settling = false);
    _filtersOpen = false;
    _filterMenu = false;
    _quiet = true;
    box.clear();
    find.clearFilters();
    _quiet = false;
    sug.close();
    setState(() => _open = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _open = true);
    });

    _rows = -1;
    widget.window.showBar();
    _fit();
    focus.requestFocus();
    unawaited(widget.engine.uiShown('bar').catchError((Object _) {}));
  }

  void hide() {
    _activation++;
    _visible = false;
    unawaited(widget.engine.uiHidden('bar').catchError((Object _) {}));
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return _gone();
    setState(() => _open = false);
    _hiding?.cancel();
    _hiding = Timer(const Duration(milliseconds: 110), _gone);
  }

  void _gone() {
    widget.window.hide();
    _filtersOpen = false;
    _filterMenu = false;
    _quiet = true;
    box.clear();
    find.clearFilters();
    _quiet = false;
    sug.close();
    if (mounted) setState(() => _open = true);
  }

  Future<void> _act({bool reveal = false}) async {
    final ok = reveal ? await find.revealSelected() : await find.openSelected();
    if (ok) {
      hide();
    } else {
      setState(() {});
    }
  }

  Future<void> _toMain() async {
    final words = box.text;
    try {
      await widget.engine.toMain(words, filters: find.filters);
    } on Object {
      return;
    }
    hide();
  }

  @override
  void dispose() {
    _shows.cancel();
    _hiding?.cancel();
    _menu.close();
    _life.dispose();
    _settle?.cancel();
    find.dispose();
    scroll.dispose();
    sug.dispose();
    box.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = NbColors.of(context);
    final d = NbMotion.of(context, const Duration(milliseconds: 140));
    scroll.glide = !reduceMotion(context);
    return AnimatedOpacity(
      opacity: _open ? 1 : 0,
      duration: d,
      child: AnimatedScale(
        scale: _open ? 1 : .985,
        duration: d,
        curve: NbMotion.curve,
        child: _frame(c),
      ),
    );
  }

  Widget _frame(NbColors c) {
    // a frosted pill: Windows' Acrylic behind the window does the blur; the glass adds the tint and the rim
    return Glass(
      level: GlassLevel.panel,
      radius: BarSize.field / 2,
      fill: c.glass ? c.canvas : c.surface, // 0.9.5: the main window's see-through tint, not the denser panel
      child: MenuAnchor(
        controller: _menu,
        menuChildren: MenuGlass.wrap(_menuItems),
        onOpen: () => widget.window.fitBar(
          BarSize.maxRows,
        ), // room for the menu inside the bar's window
        onClose: () {
          _rows = -1;
          _fit();
        },
        child: KeyedSubtree(
          key: _menuAnchor,
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(
                LogicalKeyboardKey.enter,
                control: true,
                shift: true,
              ): () =>
                  _rowAction(ResultAction.openWith),
              const SingleActivator(LogicalKeyboardKey.arrowDown): _down,
              const SingleActivator(LogicalKeyboardKey.arrowUp): _up,
              const SingleActivator(LogicalKeyboardKey.enter): _enter,
              const SingleActivator(LogicalKeyboardKey.numpadEnter): _enter,
              const SingleActivator(
                LogicalKeyboardKey.enter,
                control: true,
              ): () =>
                  _act(reveal: true),
              const SingleActivator(LogicalKeyboardKey.enter, alt: true):
                  _toMain,
              const SingleActivator(LogicalKeyboardKey.escape): _escape,
              const SingleActivator(LogicalKeyboardKey.keyF, alt: true):
                  _toggleFilters,
              const SingleActivator(
                LogicalKeyboardKey.delete,
                shift: true,
              ): () =>
                  _rowAction(ResultAction.forget),
              const SingleActivator(LogicalKeyboardKey.keyC, control: true):
                  _copy,
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: BarSize.field - 2,
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _ghostKeys,
                    child: _Field(
                      box: box,
                      focus: focus,
                      find: find,
                      filtersOpen: _filtersOpen,
                      onFilters: _toggleFilters,
                      onMark: (pos) => _openMenu(_appMenu(), pos),
                    ),
                  ),
                ),
                if (_filtersOpen)
                  SizedBox(
                    height: BarSize.row.toDouble(),
                    child: FilterBar(
                      controller: find,
                      horizontal: true,
                      onDone: focus.requestFocus,
                      onMenuChanged: _filterMenuChanged,
                      pickFolder: () async =>
                          await _withFilterDialog(widget.engine.pickFolder) ??
                          const FolderPick(''),
                      pickVisitedDays: (context) =>
                          _withFilterDialog(() => pickDays(context)),
                    ),
                  ),
                Expanded(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([find, sug]),
                    builder: (context, _) {
                      if (rowsNeeded <= filterRows)
                        return const SizedBox.shrink();
                      final ns = suggestionRows;
                      final suggestions = sug.items;
                      final best = find.answer.hasGuess
                          ? find.answer.best
                          : null;
                      final separator = weakSeparator;
                      final row = BarSize.row.toDouble();
                      final sel = find.results.isEmpty ? null : find.current;
                      return Container(
                        decoration: BoxDecoration(
                          border: Border(top: BorderSide(color: c.line)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (chipRows > 0)
                                    SizedBox(
                                      height: row,
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 7,
                                        ),
                                        child: Row(
                                          children: [
                                            for (final p in find.answer.parts)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  right: 6,
                                                ),
                                                child: PartChip(
                                                  p,
                                                  onRemove: () =>
                                                      _words(p.without),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  if (need != null)
                                    SizedBox(
                                      height: row * 2,
                                      child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          10,
                                          4,
                                          10,
                                          4,
                                        ),
                                        child: NeedHint(
                                          need!,
                                          onChanged: () =>
                                              unawaited(find.run()),
                                        ),
                                      ),
                                    )
                                  else if (note.isNotEmpty)
                                    _NoteLine(note),
                                  for (var i = 0; i < ns; i++)
                                    SuggestionRow(
                                      s: suggestions[i],
                                      typed: sug.askedFor,
                                      lit: i == sug.highlighted,
                                      dense: true,
                                      onTap: () {
                                        sug.hover(i);
                                        _enter();
                                      },
                                      onHover: () => sug.hover(i),
                                      onForget: suggestions[i].isHistory
                                          ? () => sug.forget(suggestions[i])
                                          : null,
                                    ),
                                  for (final a in actionItems.take(actionRows))
                                    _ActionLine(
                                      a,
                                      onTap: () => unawaited(_runBarAction(a)),
                                    ),
                                  if (_asked &&
                                      find.results.isEmpty &&
                                      actionItems.isEmpty)
                                    _NoMatch(
                                      find.notice.isNotEmpty
                                          ? find.notice
                                          : find.askedFor.trim(),
                                      isError: find.notice.isNotEmpty,
                                    )
                                  else if (find.results.isNotEmpty)
                                    Expanded(
                                      child: ListView.builder(
                                        controller: scroll,
                                        padding: EdgeInsets.zero,
                                        itemExtent: row,
                                        itemCount: resultRows,
                                        itemBuilder: (context, at) {
                                          if (at == separator)
                                            return const _GroupLine(
                                              'Less sure',
                                            );
                                          final i =
                                              separator >= 0 && at > separator
                                              ? at - 1
                                              : at;
                                          final rowWidget = _Row(
                                            result: find.results[i],
                                            guess: i == 0 && best != null
                                                ? best.reason
                                                : null,
                                            selected:
                                                i == find.selected &&
                                                sug.highlighted < 0,
                                            onSecondary: (pos) {
                                              find.select(i);
                                              _openMenu(_rowMenu(), pos);
                                            },
                                            onTap: (reveal) {
                                              find.select(i);
                                              _act(reveal: reveal);
                                            },
                                          );
                                          return rowWidget;
                                        },
                                      ),
                                    ),
                                  if (find.results.isNotEmpty && overflows)
                                    _MoreLine(
                                      count: find.results.length,
                                      more: find.answer.more,
                                    ),
                                ],
                              ),
                            ),
                            if (sel != null)
                              SizedBox(
                                width: BarSize.preview.toDouble(),
                                child: BarPreview(
                                  engine: widget.engine,
                                  result: sel,
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Field extends StatefulWidget {
  const _Field({
    required this.box,
    required this.focus,
    required this.find,
    required this.onMark,
    required this.filtersOpen,
    required this.onFilters,
  });
  final TextEditingController box;
  final FocusNode focus;
  final FindController find;
  final bool filtersOpen;
  final VoidCallback onFilters;
  final void Function(Offset globalPosition) onMark;

  @override
  State<_Field> createState() => _FieldState();
}

class _FieldState extends State<_Field> {
  @override
  void initState() {
    super.initState();
    widget.focus.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    widget.focus.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = NbColors.of(context);
    final focused = widget.focus.hasFocus;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
      child: Stack(
        children: [
          Positioned.fill(
            bottom: 13,
            child: AnimatedContainer(
              duration: NbMotion.of(context, NbMotion.fast),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                borderRadius: NbRadius.controlAll,
                color: c.panel,
                border: Border.all(
                  color: focused && !c.smoke ? c.orangeA(.6) : c.line2,
                ),
              ),
              child: Row(
                children: [
                  Builder(
                    builder: (ctx) => Pressable(
                      onTap: () {
                        final b = ctx.findRenderObject() as RenderBox?;
                        widget.onMark(
                          b == null
                              ? Offset.zero
                              : b.localToGlobal(Offset(0, b.size.height + 6)),
                        );
                      },
                      semanticLabel: 'NOBAD Find menu',
                      tooltip: 'NOBAD Find menu',
                      canRequestFocus: false,
                      ringRadius: NbRadius.controlAll,
                      builder: (context, p) => AnimatedScale(
                        scale: p.lit ? 1.06 : 1,
                        duration: NbMotion.of(context, NbMotion.fast),
                        child: const NbMark(size: 21),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SearchingRing(
                    searching: widget.find.searching,
                    color: c.smoke ? c.text : c.orange,
                    size: 17,
                    child: NbIcon(
                      NbGlyph.search,
                      size: 17,
                      color: c.smoke ? c.text : c.orange,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: RepaintBoundary(
                      child: TextField(
                        controller: widget.box,
                        focusNode: widget.focus,
                        autofocus: true,
                        cursorColor: c.orange,
                        textInputAction: TextInputAction.search,
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(maxTextLength),
                        ],
                        style: NbType.text(16, c.text),
                        decoration: InputDecoration(
                          isCollapsed: true,
                          border: InputBorder.none,
                          hintText: 'Find a file',
                          hintStyle: NbType.text(16, c.dim),
                        ),
                      ),
                    ),
                  ),
                  ListenableBuilder(
                    listenable: widget.box,
                    builder: (context, _) => widget.box.text.isEmpty
                        ? const SizedBox.shrink()
                        : Pressable(
                            tooltip: 'Clear search',
                            semanticLabel: 'Clear search',
                            onTap: () {
                              widget.box.clear();
                              widget.focus.requestFocus();
                            },
                            builder: (context, state) => Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              child: NbIcon(
                                NbGlyph.close,
                                size: 14,
                                color: state.lit ? c.text : c.muted,
                              ),
                            ),
                          ),
                  ),
                  ListenableBuilder(
                    listenable: widget.find,
                    builder: (context, _) => NbChipButton(
                      'Filters',
                      icon: NbGlyph.sliders,
                      on: widget.filtersOpen || !widget.find.filters.isEmpty,
                      tooltip: 'Filters (Alt+F)',
                      onTap: widget.onFilters,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            right: 12,
            bottom: 0,
            child: IgnorePointer(
              child: ListenableBuilder(
                listenable: widget.find,
                builder: (context, _) => widget.find.results.isEmpty
                    ? const SizedBox.shrink()
                    : widget.find.notice.isNotEmpty
                    ? Text(
                        widget.find.notice,
                        style: NbType.text(NbSize.micro, c.warn),
                      )
                    : Text(
                        'Enter opens · Ctrl+Enter shows in folder · Alt+Enter full window · Esc hides',
                        style: NbType.text(NbSize.micro - .5, c.dim),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Row extends StatefulWidget {
  const _Row({
    required this.result,
    required this.selected,
    required this.onTap,
    required this.onSecondary,
    this.guess,
  });
  final FileResult result;

  /// The best guess's reason when this row is it (a "Best guess" pill in place of the folder's start).
  final String? guess;
  final bool selected;
  final void Function(bool reveal) onTap;
  final void Function(Offset globalPosition) onSecondary;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  var _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = NbColors.of(context);
    final lit = widget.selected || _hover;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => widget.onTap(HardwareKeyboard.instance.isControlPressed),
        onSecondaryTapDown: (d) => widget.onSecondary(d.globalPosition),
        child: Semantics(
          selected: widget.selected,
          button: true,
          label: widget.result.name,
          child: SizedBox(
            height: BarSize.row.toDouble(),
            child: Stack(
              children: [
                Positioned.fill(
                  child: AnimatedOpacity(
                    opacity: lit ? (widget.selected ? 1 : .6) : 0,
                    duration: NbMotion.of(context, NbMotion.fast),
                    // the selected row: a soft pill of warm light inside the glass
                    child: Container(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: ShapeDecoration(
                        color: c.smoke
                            ? c.pick
                            : c.orangeA(c.isDark ? .16 : .12),
                        shape: RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.circular(
                            NbRadius.card * (c.smoke ? 1.45 : 1),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 9,
                  bottom: 9,
                  width: 3,
                  child: AnimatedScale(
                    scale: widget.selected && !c.smoke
                        ? 1
                        : 0, // Nocturne: the lift alone
                    duration: NbMotion.of(
                      context,
                      const Duration(milliseconds: 150),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: c.orange,
                        borderRadius: const BorderRadius.horizontal(
                          right: Radius.circular(6),
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 18, right: 20),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 40,
                        child: Text(
                          widget.result.isBrowser
                              ? 'WEB'
                              : kindTag(widget.result.kind),
                          style: NbType.data(
                            9.5,
                            c.smoke ? c.muted : c.orange,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 6,
                        child: Text(
                          widget.result.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          softWrap: false,
                          style: NbType.text(
                            13.5,
                            c.text,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (widget.guess != null) ...[
                        Tooltip(
                          message: widget.guess!,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: c.action,
                              borderRadius: NbRadius.pillAll,
                            ),
                            child: Text(
                              'Best guess',
                              style: NbType.text(
                                NbSize.micro - 1,
                                c.onAction,
                                weight: FontWeight.w700,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        flex: 4,
                        child: Tooltip(
                          message: widget.result.dir,
                          child: TailText(
                            widget.result.dir,
                            style: NbType.data(11, c.dim),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The bar's "Less sure" line, one row tall (the main window's LessSure, fitted to the bar).
class _GroupLine extends StatelessWidget {
  const _GroupLine(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = NbColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
      child: Row(
        children: [
          Text(
            'Less sure',
            style: NbType.text(NbSize.micro, c.dim, weight: FontWeight.w600),
          ),
          const SizedBox(width: 12),
          Expanded(child: Container(height: 1, color: c.line)),
        ],
      ),
    );
  }
}

/// More results than fit: how many, and the way to see them all.
class _MoreLine extends StatelessWidget {
  const _MoreLine({required this.count, required this.more});
  final int count;
  final bool more;

  @override
  Widget build(BuildContext context) {
    final c = NbColors.of(context);
    return Container(
      height: BarSize.row.toDouble(),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.line)),
      ),
      alignment: Alignment.centerLeft,
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$count${more ? '+' : ''} results',
              style: NbType.text(12, c.text, weight: FontWeight.w600),
            ),
            const TextSpan(
              text: ' · ↑↓ scroll · Alt+Enter opens them in NOBAD Find',
            ),
          ],
        ),
        style: NbType.text(12, c.dim),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class _NoMatch extends StatelessWidget {
  const _NoMatch(this.words, {this.isError = false});
  final String words;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final c = NbColors.of(context);
    return Container(
      height: BarSize.row.toDouble(),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: Alignment.centerLeft,
      child: isError
          ? Text(
              words,
              style: NbType.text(13, c.warn),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            )
          : Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: words.isEmpty
                        ? 'No results match these filters'
                        : 'No match for ',
                  ),
                  TextSpan(
                    text: words,
                    style: NbType.text(13, c.text, weight: FontWeight.w600),
                  ),
                ],
              ),
              style: NbType.text(13, c.muted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
    );
  }
}

/// A Windows Settings page, tool or app in the bar, one row tall: click (or Enter after "open ...") opens it.
class _ActionLine extends StatelessWidget {
  const _ActionLine(this.a, {required this.onTap});
  final SearchAction a;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = NbColors.of(context);
    final glyph = switch (a.kind) {
      'app' => NbGlyph.grid,
      'tool' => NbGlyph.gauge,
      _ => NbGlyph.settings,
    };
    return Pressable(
      onTap: onTap,
      semanticLabel: 'Open ${a.title}',
      builder: (context, p) => Container(
        height: BarSize.row.toDouble(),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        color: p.lit ? c.cardHover : null,
        child: Row(
          children: [
            NbIcon(glyph, size: 15, color: c.smoke ? c.text : c.orange),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                a.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: NbType.text(13.5, c.text, weight: FontWeight.w600),
              ),
            ),
            if (a.subtitle.isNotEmpty) ...[
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  a.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: NbType.text(12, c.dim),
                ),
              ),
            ] else
              const Spacer(),
            Text(
              'Open',
              style: NbType.text(
                12,
                c.smoke ? c.text : c.orange,
                weight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 0.9.5: the selected result beside the bar's list (like Spotlight): a picture for photos and videos, the name,
/// where it is, its size and age, and the words that matched inside it.
class BarPreview extends StatelessWidget {
  const BarPreview({super.key, required this.engine, required this.result});
  final EngineApi engine;
  final FileResult result;

  @override
  Widget build(BuildContext context) {
    final c = NbColors.of(context);
    final r = result;
    final facts = [
      kindTag(r.kind),
      if (r.size != null) humanSize(r.size),
      if (r.ago.isNotEmpty) r.ago,
    ].join(' · ');
    return Container(
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: c.line)),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Semantics(
        label: 'Preview of ${r.name}',
        child: LayoutBuilder(
          builder: (context, box) => ClipRect(
            child: SingleChildScrollView(
              primary: false,
              child: AnimatedSwitcher(
                duration: NbMotion.of(context, NbMotion.fast),
                child: Column(
                  key: ValueKey(r.id),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (r.hasThumb) ...[
                      Center(
                        child: ResultThumb(
                          engine: engine,
                          result: r,
                          size: box.maxHeight >= 230 ? 132 : 76,
                          loadDelay: const Duration(milliseconds: 65),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    Text(
                      r.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: NbType.text(13, c.text, weight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    if (r.snippet.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text.rich(
                        TextSpan(
                          children: snippetSpans(
                            r.snippet,
                            NbType.text(11.5, c.muted, height: 1.4),
                            c,
                          ),
                        ),
                        maxLines: 6,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    Text(
                      facts,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: NbType.data(10.5, c.orange),
                    ),
                    const SizedBox(height: 4),
                    TailText(r.dir, style: NbType.data(10.5, c.dim)),
                    if (r.why.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [for (final w in r.why.take(3)) WhyChip(w)],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The answer's first note ("Looked for ... for 2 s; part of the index wasn't looked at yet"), one row.
class _NoteLine extends StatelessWidget {
  const _NoteLine(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = NbColors.of(context);
    return Container(
      height: BarSize.row.toDouble(),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: Alignment.centerLeft,
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: NbType.text(12, c.muted),
      ),
    );
  }
}
