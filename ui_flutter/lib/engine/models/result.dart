/// One search result and one search answer, as the engine sends them (`search` in nobadfind/search.py).
///
/// Everything here comes from the index: file names, folders and snippets are untrusted text. They are only ever
/// shown as plain text (Text / TextSpan), never parsed as markup.
library;

import 'json.dart' show jMap;
import 'safe_text.dart';

export 'format.dart' show humanSize;

String _str(Object? v) => v is String ? v : '';

/// A name, folder or other text from the index, as it is drawn: direction controls made visible (safe_text.dart).
String _shown(Object? v) => visibleControls(_str(v));
int? _int(Object? v) => v is int ? v : (v is double && v.isFinite ? v.toInt() : null);
List<String> _strs(Object? v) => v is List
    ? [
        for (final x in v)
          if (x is String) x,
      ]
    : const [];

class FileResult {
  const FileResult({
    required this.id,
    required this.name,
    this.path = '',
    this.dir = '',
    this.kind = 'other',
    this.size,
    this.mtime,
    this.ago = '',
    this.snippet = '',
    this.why = const [],
    this.weak = false,
    this.ext = '',
    this.disguised = false,
    this.browser,
    String? rawName,
    String? rawDir,
  }) : rawName = rawName ?? name,
       rawDir = rawDir ?? dir;

  final int id;

  /// The name as it is drawn: direction controls and invisible characters made visible ([visibleControls]).
  final String name;

  /// The name and folder exactly as they are on disk (direction controls and all): what Copy name and a copied
  /// folder give, so pasting finds the file (fix round 1, I4). Never drawn: [name] / [dir] are.
  final String rawName;
  final String rawDir;

  /// The extension Windows opens it by ('.exe'), from the name as it is on disk; '' when it has none.
  final String ext;

  /// The name on disk had direction controls or invisible characters (now shown as `[U+202E]`): the UI says what
  /// it really ends in.
  final bool disguised;

  /// The full path (contract `Result.path`), for Copy path; '' from an engine that doesn't send it.
  final String path;
  final String dir;
  final String kind;
  final int? size;
  final double? mtime;
  final String ago;

  /// Words around the match; \x02 … \x03 mark the matched words.
  final String snippet;
  final List<String> why;
  final bool weak;

  /// 1.2.0: one of the browsers' items (kind `browser`, a negative id), or null for a file.
  final BrowserItem? browser;
  bool get isBrowser => browser != null;

  static const thumbKinds = {'image', 'video', 'pdf'};
  bool get hasThumb => thumbKinds.contains(kind);
  bool get hasTextPreview => !isBrowser &&
      const {'pdf', 'document', 'spreadsheet', 'slides', 'text', 'code', 'email', 'ebook'}.contains(kind);

  /// Null when the row has no usable id (it can't be opened, so it isn't shown).
  static FileResult? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! int) return null;
    final mt = json['mtime'];
    return FileResult(
      id: id,
      name: _shown(json['name']),
      ext: realExtension(_str(json['name'])),
      disguised: hasHiddenControls(_str(json['name'])),
      rawName: _str(json['name']),
      rawDir: _str(json['dir']).isNotEmpty ? _str(json['dir']) : _str(json['folder']),
      path: _str(json['path']), // the real path, for Copy path and Add folder; never drawn
      dir: _str(json['dir']).isNotEmpty ? _shown(json['dir']) : _shown(json['folder']),
      kind: _str(json['kind']).isEmpty ? 'other' : _str(json['kind']),
      size: _int(json['size']),
      mtime: mt is num && mt.isFinite ? mt.toDouble() : null,
      ago: _str(json['ago']),
      snippet: _shown(json['snippet']),
      why: [for (final w in _strs(json['why'])) visibleControls(w)],
      weak: json['weak'] == true,
      browser: _str(json['kind']) == 'browser' ? BrowserItem.fromJson(json['browser']) : null,
    );
  }
}

/// 1.2.0 (browser spec §4): what a browser result is, as the engine read it (contract `Result.browser`). Untrusted
/// text, drawn as plain text. Never a password: a login is its site and user name.
class BrowserItem {
  const BrowserItem({
    required this.browser,
    this.profile = '',
    required this.kind,
    this.title = '',
    this.url = '',
    this.host = '',
    this.at,
    this.visits = 0,
    this.folder = '',
  });
  final String browser;
  final String profile;

  /// history | bookmark | login | download.
  final String kind;

  /// The page title; a login's user name; a download's file name.
  final String title;

  /// The address; a download's file path. Never opened by the window: the engine opens the result by its id.
  final String url;
  final String host;
  final double? at;
  final int visits;
  final String folder;

  static const kinds = {'history', 'bookmark', 'login', 'download'};

  /// What Open does with it, for the button.
  String get openLabel => switch (kind) {
    'login' => 'Password manager',
    'download' => 'Open file',
    _ => 'Open page',
  };

  /// Only a download has a folder to show.
  bool get hasFolder => kind == 'download';

  static BrowserItem fromJson(Object? json) {
    final m = json is Map ? json : const {};
    final k = _str(m['kind']);
    final at = m['at'];
    return BrowserItem(
      browser: _shown(m['browser']),
      profile: _shown(m['profile']),
      kind: kinds.contains(k) ? k : 'history',
      title: _shown(m['title']),
      url: _str(m['url']),
      host: _shown(m['host']),
      at: at is num && at.isFinite ? at.toDouble() : null,
      visits: _int(m['visits']) ?? 0,
      folder: _shown(m['folder']),
    );
  }
}

/// One part of how the question was understood (contract `Part`, 0.8.5): a removable chip.
class QueryPart {
  const QueryPart({required this.kind, required this.label, this.without = ''});

  /// folder | drive | kind | time | size | sort | meaning | words.
  final String kind;

  /// The chip's text, plain (it may be the user's own words or a folder name from the index).
  final String label;

  /// The question with this part taken out: removing the chip searches this.
  final String without;

  bool get isMeaning => kind == 'meaning' || kind == 'words';

  static QueryPart? fromJson(Object? json) {
    if (json is! Map) return null;
    final label = _shown(json['label']);
    if (label.isEmpty) return null;
    return QueryPart(kind: _str(json['kind']), label: label, without: _str(json['without']));
  }
}

/// The best guess (contract `BestGuess`): the one result the engine is sure of; always `results[0]`.
class BestGuess {
  const BestGuess(this.id, this.reason);
  final int id;
  final String reason;

  static BestGuess? fromJson(Object? json) {
    if (json is! Map || json['id'] is! int) return null;
    return BestGuess(json['id'] as int, _str(json['reason']));
  }
}

/// One autocomplete suggestion (contract `Suggestion`, `suggest`).
class Suggestion {
  const Suggestion({required this.text, required this.kind, required this.label, this.detail = '', this.id});

  /// The whole question to search when it's picked.
  final String text;

  /// history | filter | file | folder.
  final String kind;
  final String label;
  final String detail;
  final int? id;

  bool get isHistory => kind == 'history';

  static Suggestion? fromJson(Object? json) {
    if (json is! Map) return null;
    final text = _str(json['text']);
    final kind = _str(json['kind']);
    if (text.isEmpty || !const {'history', 'filter', 'file', 'folder'}.contains(kind)) return null;
    final id = json['id'];
    return Suggestion(
      text: text,
      kind: kind,
      label: _str(json['label']).isEmpty ? visibleControls(text) : _shown(json['label']),
      detail: _shown(json['detail']),
      id: id is int ? id : null,
    );
  }
}

/// `suggest`'s answer: the list and the inline (ghost) completion of what's typed.
class Suggestions {
  const Suggestions({this.items = const [], this.complete = ''});
  final List<Suggestion> items;

  /// Starts with exactly the typed text, or ''.
  final String complete;

  static const none = Suggestions();

  static Suggestions fromJson(Object? json) {
    if (json is! Map) return none;
    final rows = json['items'];
    return Suggestions(
      items: rows is List ? [for (final r in rows) ?Suggestion.fromJson(r)] : const [],
      complete: _str(json['complete']),
    );
  }
}

class SearchAnswer {
  const SearchAnswer({
    this.results = const [],
    this.ms = 0,
    this.understood = const [],
    this.terms = const [],
    this.notes = const [],
    this.more = false,
    this.error = '',
    this.cancelled = false,
    this.parts = const [],
    this.best,
    this.needs = const [],
    this.actions = const [],
  });

  /// 0.9.1: Windows settings, tools and apps the question fits ("open bluetooth", "chrome"), best first.
  final List<SearchAction> actions;

  /// 0.9.0: what this search would need that isn't ready (a model to download or switch on, photos still
  /// being looked at). Empty from older engines and when everything is ready.
  final List<SearchNeed> needs;

  /// How the question was understood, as removable chips (0.8.5; an older engine: empty, see [understood]).
  final List<QueryPart> parts;

  /// The best guess, or null when the engine isn't sure. When set it is `results[0]`.
  final BestGuess? best;

  /// [best] when it really is the first row shown.
  bool get hasGuess => best != null && results.isNotEmpty && results.first.id == best!.id;

  SearchAnswer copyWith({List<FileResult>? results, bool? more}) => SearchAnswer(
    results: results ?? this.results,
    ms: ms,
    understood: understood,
    terms: terms,
    notes: notes,
    more: more ?? this.more,
    error: error,
    cancelled: cancelled,
    parts: parts,
    best: best,
    needs: needs,
    actions: actions,
  );

  /// A newer search on the same channel replaced this one: ignore the answer (no message, no empty state).
  final bool cancelled;

  final List<FileResult> results;
  final int ms;
  final List<String> understood;

  /// The words to highlight in names and snippets (contract `terms`).
  final List<String> terms;
  final List<String> notes;
  final bool more;
  final String error;

  static const empty = SearchAnswer();

  static SearchAnswer fromJson(Object? json) {
    if (json is! Map) return const SearchAnswer(error: 'The engine sent something unexpected.');
    final rows = json['results'];
    return SearchAnswer(
      results: rows is List ? [for (final r in rows) ?FileResult.fromJson(r)] : const [],
      ms: _int(json['ms']) ?? 0,
      understood: _strs(json['understood']),
      terms: _strs(json['terms']),
      notes: _strs(json['notes']),
      more: json['more'] == true,
      error: _str(json['error']),
      cancelled: json['cancelled'] == true,
      parts: json['parts'] is List ? [for (final p in json['parts'] as List) ?QueryPart.fromJson(p)] : const [],
      best: BestGuess.fromJson(json['best']),
      needs: json['needs'] is List ? [for (final n in json['needs'] as List) ?SearchNeed.fromJson(n)] : const [],
      actions: json['actions'] is List
          ? [for (final a in json['actions'] as List) ?SearchAction.fromJson(a)]
          : const [],
    );
  }
}

/// Something to open instead of a file (0.9.1): [kind] setting | tool | app; run it with run_action([id]).
class SearchAction {
  const SearchAction({required this.id, required this.kind, required this.title, this.subtitle = ''});
  final String id;
  final String kind;
  final String title;
  final String subtitle;

  static SearchAction? fromJson(Object? v) {
    if (v is! Map) return null;
    final id = _str(v['id']), title = _str(v['title']);
    if (id.isEmpty || title.isEmpty) return null;
    final k = _str(v['kind']);
    // Start menu app names come from other programs: drawn like file names
    return SearchAction(
      id: id,
      kind: k.isEmpty ? 'app' : k,
      title: visibleControls(title),
      subtitle: _shown(v['subtitle']),
    );
  }
}

/// "open bluetooth", "turn off wifi", "display settings": the question asks to open something (Enter opens the
/// first action instead of the first file). A typo of one letter counts ("opn windws update"), as the engine's
/// launcher.correct does: 3+ letters, the same first letter.
bool wantsLaunch(String text) {
  final w = text.toLowerCase().trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
  if (w.isEmpty) return false;
  const verbs = {'open', 'launch', 'start', 'run', 'turn', 'switch', 'enable', 'disable'};
  bool near(String x, Iterable<String> words) => words.contains(x) || words.any((v) => _oneEdit(x, v));
  return near(w.first, verbs) || near(w.last, const {'settings', 'setting'});
}

/// x is one edit from v (a letter added, dropped, changed, or two neighbours swapped), 3+ letters, same first letter.
bool _oneEdit(String x, String v) {
  if (x.length < 3 || x[0] != v[0] || (x.length - v.length).abs() > 1) return false;
  if (x.length == v.length) {
    final diff = [for (var i = 0; i < x.length; i++) if (x[i] != v[i]) i];
    return diff.length == 1 ||
        (diff.length == 2 && diff[1] == diff[0] + 1 && x[diff[0]] == v[diff[1]] && x[diff[1]] == v[diff[0]]);
  }
  final (a, b) = x.length < v.length ? (x, v) : (v, x); // b is one letter longer
  var i = 0;
  while (i < a.length && a[i] == b[i]) {
    i++;
  }
  return a.substring(i) == b.substring(i + 1);
}

/// One `needs` entry: [model] photo | meaning, [state] missing | off | analyzing ([done] of [total]),
/// [id] the model, [text] the sentence to show.
class SearchNeed {
  const SearchNeed({
    required this.model,
    required this.state,
    this.id = '',
    this.sizeMb = 0,
    this.done = 0,
    this.total = 0,
    required this.text,
  });
  final String model;
  final String state;
  final String id;
  final int sizeMb;
  final int done;
  final int total;
  final String text;

  static SearchNeed? fromJson(Object? v) {
    if (v is! Map) return null;
    final model = _str(v['model']), state = _str(v['state']), text = _str(v['text']);
    if (model.isEmpty || state.isEmpty || text.isEmpty) return null;
    return SearchNeed(
      model: model,
      state: state,
      id: _str(v['id']),
      sizeMb: _int(v['size_mb']) ?? 0,
      done: _int(v['done']) ?? 0,
      total: _int(v['total']) ?? 0,
      text: text,
    );
  }
}

const kindTags = {
  'pdf': 'PDF',
  'document': 'DOC',
  'spreadsheet': 'XLS',
  'slides': 'PPT',
  'text': 'TXT',
  'code': '</>',
  'email': 'MAIL',
  'image': 'IMG',
  'video': 'VID',
  'audio': 'AUD',
  'archive': 'ZIP',
  'app': 'APP',
  'ebook': 'BOOK',
  'folder': 'DIR',
  'browser': 'WEB',
  'other': 'FILE',
};

String kindTag(String kind) => kindTags[kind] ?? 'FILE';

/// What the details say about a [FileResult.disguised] name: it hides characters, and what it really is.
String disguisedNote(FileResult r) {
  final ends = r.ext.isEmpty ? 'It has no extension' : 'It really ends in ${r.ext}';
  final program = r.kind == 'app' || const {'.exe', '.com', '.bat', '.cmd', '.scr', '.msi', '.ps1', '.vbs', '.js', '.lnk'}
      .contains(r.ext);
  return 'This name hides characters that change how it reads (shown as [U+…]). $ends'
      '${program ? ': opening it runs a program.' : '.'}';
}

/// The filter bar (kind, date, size, folder, order), combined by the engine with whatever the words say.
/// Values are the 0.7.0 page's option values; '' means "any".
class SearchFilters {
  const SearchFilters({
    this.kind = '',
    this.modified = '',
    this.size = '',
    this.folder = '',
    this.sort = '',
    this.browser = '',
    this.visited = '',
  });
  final String kind;
  final String modified;
  final String size;
  final String folder;
  final String sort;

  /// 1.2.0, with [kind] `browser`: one kind of browser item ('' = all).
  final String browser;

  /// 1.2.0, with [browser] `history` only: today | yesterday | week | month | `YYYY-MM-DD..YYYY-MM-DD`.
  final String visited;

  /// The Browser filter (only browser items) and Settings & apps (only the launcher's actions, no files).
  bool get isBrowser => kind == 'browser';
  bool get isLauncher => kind == 'launcher';

  static const none = SearchFilters();

  /// A filter that narrows the results (the order alone doesn't).
  bool get narrows => kind.isNotEmpty || modified.isNotEmpty || size.isNotEmpty || folder.isNotEmpty;
  bool get isEmpty => !narrows && sort.isEmpty;

  SearchFilters copyWith({
    String? kind,
    String? modified,
    String? size,
    String? folder,
    String? sort,
    String? browser,
    String? visited,
  }) => SearchFilters(
    kind: kind ?? this.kind,
    modified: modified ?? this.modified,
    size: size ?? this.size,
    folder: folder ?? this.folder,
    sort: sort ?? this.sort,
    browser: browser ?? this.browser,
    visited: visited ?? this.visited,
  );

  /// Another kind from the Kind menu: the Browser filter and Settings & apps drop the file-only filters (date,
  /// size, folder); the browser's own choices only stay with the Browser filter.
  SearchFilters withKind(String k) {
    final special = k == 'browser' || k == 'launcher';
    return SearchFilters(
      kind: k,
      modified: special ? '' : modified,
      size: special ? '' : size,
      folder: special ? '' : folder,
      sort: k == 'launcher' ? '' : sort,
      browser: k == 'browser' ? browser : '',
      visited: k == 'browser' ? visited : '',
    );
  }

  factory SearchFilters.fromJson(Object? value) {
    final m = jMap(value);
    return SearchFilters(
      kind: _str(m['kind']), modified: _str(m['modified']), size: _str(m['size']),
      folder: _str(m['folder']), sort: _str(m['sort']), browser: _str(m['browser']), visited: _str(m['visited']),
    );
  }

  /// The `filters` object of the `search` call (the same keys as 0.7.0's page sent; 1.2.0's browser keys only
  /// with the Browser filter, so an older engine never sees them otherwise).
  Map<String, Object?> toJson() => {
    'kind': kind, 'modified': modified, 'size': size,
    'folder': folder.length > 2000 ? '' : folder, // the engine refuses longer (contract: at most 2000)
    'sort': sort,
    if (kind == 'browser' && browser.isNotEmpty) 'browser': browser,
    if (kind == 'browser' && browser == 'history' && visited.isNotEmpty) 'visited': visited,
  };

  @override
  bool operator ==(Object other) =>
      other is SearchFilters &&
      other.kind == kind &&
      other.modified == modified &&
      other.size == size &&
      other.folder == folder &&
      other.sort == sort &&
      other.browser == browser &&
      other.visited == visited;

  @override
  int get hashCode => Object.hash(kind, modified, size, folder, sort, browser, visited);
}

/// The filter bar's choices, with the 0.7.0 labels.
abstract final class FilterChoices {
  static const kind = [
    ('', 'Any kind'),
    ('pdf', 'PDFs'),
    ('document', 'Documents'),
    ('spreadsheet', 'Spreadsheets'),
    ('slides', 'Slides'),
    ('text', 'Text and notes'),
    ('code', 'Code'),
    ('email', 'E-mail'),
    ('image', 'Images'),
    ('video', 'Videos'),
    ('audio', 'Audio'),
    ('archive', 'Archives'),
    ('ebook', 'E-books'),
    ('app', 'Programs'),
    ('folder', 'Folders'),
  ];
  /// 0.9.5: key files, password stores, wallets, by name only; offered while Settings > What to index has
  /// "Keys and passwords" on (the engine's `secret` filter, search.secret_sql).
  static const secret = ('secret', 'Keys & passwords (names only)');

  /// 1.2.0 (browser spec §4): only Windows settings pages, Control Panel items, tools and apps; no files.
  static const launcher = ('launcher', 'Settings & apps');

  /// 1.2.0: only the browsers' items, offered while Settings > Privacy reads browser data.
  static const browser = ('browser', 'Browser');
  static const browserKinds = [
    ('', 'Everything'),
    ('history', 'History'),
    ('bookmark', 'Bookmarks'),
    ('login', 'Saved logins'),
    ('download', 'Downloads'),
  ];

  /// When a History page was visited; [pick] opens the date dialog (the filter then holds the picked days).
  static const pick = 'pick';
  static const visited = [
    ('', 'Any time'),
    ('today', 'Today'),
    ('yesterday', 'Yesterday'),
    ('week', 'Last 7 days'),
    ('month', 'Last 30 days'),
    (pick, 'Pick dates…'),
  ];
  static const modified = [
    ('', 'Any time'),
    ('today', 'Today'),
    ('week', 'Last 7 days'),
    ('month', 'Last 30 days'),
    ('year', 'Last 12 months'),
  ];
  static const size = [('', 'Any size'), ('small', 'Under 1 MB'), ('medium', '1 to 100 MB'), ('large', 'Over 100 MB')];
  static const sort = [
    ('', 'Best match'),
    ('newest', 'Newest first'),
    ('oldest', 'Oldest first'),
    ('largest', 'Largest first'),
    ('name', 'By name'),
  ];
}

final _trailingSlashes = RegExp(r'[\\/]+$');
final _slash = RegExp(r'[\\/]');

/// The folder's own name, for the filter button ("Taxes" for a path ending in \Taxes\).
String baseName(String p) {
  final parts = p.replaceAll(_trailingSlashes, '').split(_slash);
  return parts.isEmpty || parts.last.isEmpty ? p : parts.last;
}
