/// The app's engine: [EngineApi] over the pipe, and nothing else.
///
/// Every call goes to the running engine through [EngineClient]. With no engine connected a call fails with
/// [EngineOffline]; a method an older engine doesn't list in `hello.methods` fails with -32601 and a sentence.
/// The screens show that honestly (offline banners, disabled actions); nothing is ever made up here.
/// [FakeEngine] is only for tests, goldens and the explicit `NOBAD_FIND_FAKE_ENGINE=1` demo (main.dart).
///
/// One fallback that is not made up: Copy path without `path_of` uses the path the engine sent with the result.
library;

import 'package:flutter/foundation.dart';

import 'engine_api.dart';
import 'events.dart';
import 'models/models_info.dart';
import 'models/scope_info.dart';
import 'models/result.dart';
import 'models/settings.dart';
import 'models/status.dart';
import 'models/update.dart';
import 'rpc.dart';

class PipeEngine implements EngineApi {
  PipeEngine(this._pipe, {this.beforeDialog});

  final EngineClient _pipe;

  /// Called with the engine's pid before a call that shows an engine dialog (AllowSetForegroundWindow).
  final void Function(int pid)? beforeDialog;
  final _known = <int, FileResult>{};

  @override
  ValueListenable<Link> get link => _pipe.link;
  @override
  Stream<EngineEvent> get events => _pipe.events;
  @override
  EngineStatus? get lastStatus => _pipe.lastStatus;

  // ---- search and results ----
  @override
  Future<SearchAnswer> search(
    String text, {
    SearchFilters filters = SearchFilters.none,
    String channel = 'main',
    int? previewId,
  }) async {
    final a = await _pipe.search(text, filters: filters, channel: channel, previewId: previewId);
    if (_known.length > 2000) _known.clear();
    for (final r in a.results) {
      _known[r.id] = r;
    }
    return a;
  }

  @override
  Future<ActionResult> open(int id) {
    _letEngineToFront(); // 0.9.5: what it opens may come to the front (Windows' foreground rule)
    return _pipe.open(id);
  }

  @override
  Future<ActionResult> reveal(int id) {
    _letEngineToFront();
    return _pipe.reveal(id);
  }

  @override
  Future<Uint8List?> thumbnail(int id, {bool large = false}) => _pipe.thumbnail(id, large: large);
  @override
  Future<String> textPreview(int id) => _pipe.textPreview(id);

  @override
  Future<String> pathOf(int id) async {
    if (_pipe.link.value != Link.connected) throw const EngineOffline();
    if (_pipe.serves('path_of')) return _pipe.pathOf(id);
    return _known[id]?.path ?? '';
  }

  @override
  Future<ActionResult> forget(int id) => _pipe.forget(id);
  @override
  Future<String> hereFolder() => _pipe.hereFolder();
  @override
  Future<void> toMain(String text, {SearchFilters? filters}) => _pipe.toMain(text, filters: filters);

  // ---- 0.8.5 smart search (an engine without it: no suggestions, nothing kept) ----
  @override
  Future<Suggestions> suggest(String text, {String channel = 'main'}) async {
    if (_pipe.link.value != Link.connected || !_pipe.serves('suggest')) return Suggestions.none;
    return _pipe.suggest(text, channel: channel);
  }

  @override
  Future<bool> historyAdd(String text) async =>
      _pipe.link.value == Link.connected && _pipe.serves('history_add') && await _pipe.historyAdd(text);
  @override
  Future<ActionResult> historyForget(String text) => _pipe.historyForget(text);
  @override
  Future<ActionResult> historyClear() => _pipe.historyClear();

  // ---- status ----
  @override
  Future<EngineStatus> status() => _pipe.status();
  @override
  Future<EngineStatus> statusFull() => _pipe.statusFull();
  @override
  Future<void> watchDetails(bool on) => _pipe.watchDetails(on);
  @override
  Future<ActionResult> pauseFor(Duration d) => _pipe.pauseFor(d);
  @override
  Future<ActionResult> resume() => _pipe.resume();
  @override
  Future<List<LearnedApp>> learnedApps() => _pipe.learnedApps();
  @override
  Future<ActionResult> resetLearned([String? exe]) => _pipe.resetLearned(exe);
  @override
  Future<Hardware?> hardware() => _pipe.hardware();
  @override
  Future<PerformanceState> performanceState() => _pipe.performanceState();
  @override
  Future<ResetResult> resetSafeDefaults() => _pipe.resetSafeDefaults();
  @override
  Future<BrowserDataState> browserDataState() async =>
      _pipe.serves('browser_data_state') ? _pipe.browserDataState() : BrowserDataState.none;
  @override
  Future<ActionResult> browserClear() => _pipe.browserClear();

  // ---- settings and the index ----
  @override
  Future<Settings> getSettings() => _pipe.getSettings();
  @override
  Future<SettingsChange> setSettings(Map<String, Object?> changes, {String? consent}) =>
      _pipe.setSettings(changes, consent: consent);
  @override
  Future<HotkeyState> hotkeyState() => _pipe.hotkeyState();
  @override
  Future<HotkeyProbe> hotkeyProbe(String which, String spec) => _pipe.hotkeyProbe(which, spec);

  @override
  Future<FolderPick> pickFolder() {
    if (_pipe.enginePid != 0) beforeDialog?.call(_pipe.enginePid);
    return _pipe.pickFolder();
  }

  @override
  Future<ActionResult> rescan() => _pipe.rescan();
  @override
  Future<ActionResult> wipe(String confirm) => _pipe.wipe(confirm);
  @override
  Future<ActionResult> downloadModel(String model) => _pipe.downloadModel(model);

  // ---- Windows Search ----
  @override
  Future<WsearchState> wsearchState() => _pipe.wsearchState();

  @override
  Future<ActionResult> useInsteadOfWindowsSearch(bool on) {
    if (_pipe.enginePid != 0) beforeDialog?.call(_pipe.enginePid);
    return _pipe.useInsteadOfWindowsSearch(on);
  }

  // ---- the window ----
  @override
  Future<void> uiShown(String window) => _pipe.uiShown(window);
  @override
  Future<void> uiHidden(String window) => _pipe.uiHidden(window);
  @override
  Future<ActionResult> quit() => _pipe.quit();

  @override
  Future<ModelsInfo> models() => _pipe.models();
  @override
  Future<CapabilityState> capabilityState() => _pipe.capabilityState();
  @override
  Future<StorageUse?> storageUse() async => _pipe.serves('storage_use') ? _pipe.storageUse() : null;
  @override
  Future<ModelUse> modelUse(String feature, String id, {bool confirm = false}) =>
      _pipe.modelUse(feature, id, confirm: confirm);
  @override
  Future<ResetSuggested> resetSuggested({bool confirm = false}) => _pipe.resetSuggested(confirm: confirm);
  @override
  Future<ActionResult> modelDownload(String id) => _pipe.modelDownload(id);
  @override
  Future<ActionResult> modelRemove(String id) => _pipe.modelRemove(id);
  @override
  Future<ActionResult> modelFolder(String id) => _pipe.modelFolder(id);
  @override
  Future<ActionResult> runAction(String id) {
    _letEngineToFront(); // a Settings page or app opened from the bar used to open behind other windows
    return _pipe.runAction(id);
  }

  void _letEngineToFront() {
    if (_pipe.enginePid != 0) beforeDialog?.call(_pipe.enginePid);
  }

  @override
  Future<UpdateState> updateState() => _pipe.updateState();
  @override
  Future<ActionResult> updateCheck() => _pipe.updateCheck();
  @override
  Future<ActionResult> updateInstall() => _pipe.updateInstall();
  @override
  Future<AutoConfig> autoConfigure() => _pipe.autoConfigure();
  @override
  Future<SetupOffer> setupOffer() => _pipe.setupOffer();
  @override
  Future<SetupAccept> setupAccept(List<String> models) => _pipe.setupAccept(models);
  @override
  Future<ActionResult> setupLater({bool remind = true}) => _pipe.setupLater(remind: remind);
  @override
  Future<ActionResult> modelLanguage(String focus) => _pipe.modelLanguage(focus);
  @override
  Future<ScopeInfo> scopeInfo() => _pipe.scopeInfo();
  @override
  Future<TurboState> turboState() => _pipe.turboState();
  @override
  Future<TurboSet> turboSet(bool on) {
    if (on && _pipe.enginePid != 0) beforeDialog?.call(_pipe.enginePid); // Windows' permission prompt
    return _pipe.turboSet(on);
  }

  @override
  Future<TurboSet> turboHelper(String action) {
    if (_pipe.enginePid != 0) beforeDialog?.call(_pipe.enginePid); // Windows' permission prompt
    return _pipe.turboHelper(action);
  }

  @override
  Future<ActionResult> openWith(int id) {
    if (_pipe.enginePid != 0) beforeDialog?.call(_pipe.enginePid);
    return _pipe.openWith(id);
  }

  @override
  Future<VisionState> visionState() => _pipe.visionState();
  @override
  Future<VisionAnswer> visionDescribe(int fileId) => _pipe.visionDescribe(fileId);
  @override
  Future<VisionAnswer> visionAsk(int fileId, String question, {bool deeper = false, bool more = false}) =>
      _pipe.visionAsk(fileId, question, deeper: deeper, more: more);
  @override
  Future<VisionAnswer> visionCompare(int a, int b, {String? question}) => _pipe.visionCompare(a, b, question: question);
  @override
  Future<VisionAnswer> visionCancel() => _pipe.visionCancel();
  @override
  Future<VisionAnswer> visionKeep(int fileId, String text) => _pipe.visionKeep(fileId, text);

  @override
  Future<NotificationList> notificationsList() async =>
      _pipe.serves('notifications_list') ? _pipe.notificationsList() : NotificationList.empty;

  @override
  Future<int> notificationsRead({List<int> ids = const [], bool all = false}) async =>
      _pipe.serves('notifications_read') ? _pipe.notificationsRead(ids: ids, all: all) : 0;

  @override
  Future<ActionResult> notificationsClear() async =>
      _pipe.serves('notifications_clear') ? _pipe.notificationsClear() : const ActionResult(true);

  @override
  void dispose() => _pipe.dispose();
}
