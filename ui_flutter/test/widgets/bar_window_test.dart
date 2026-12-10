import 'dart:async';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nobad_find/app/app.dart';
import 'package:nobad_find/engine/events.dart';
import 'package:nobad_find/engine/models/result.dart';
import 'package:nobad_find/features/bar/bar_window.dart' show BarPreview;
import 'package:nobad_find/platform/window.dart';

import 'package:nobad_find/widgets/common.dart' show ResultThumb;
import 'package:nobad_find/widgets/pressable.dart';

import '../support/fake_engine.dart';

Future<FakeWindow> pumpBar(WidgetTester tester, FakeEngine engine, {int rows = 8}) async {
  tester.view.physicalSize = Size(BarSize.width.toDouble(), BarSize.height(rows).toDouble());
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final w = FakeWindow();
  await tester.pumpWidget(NobadFindApp(engine: engine, mode: AppMode.bar, window: w));
  await tester.pump();
  return w;
}

Future<void> type(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.pump(const Duration(milliseconds: 120));
  await tester.pump();
}

class _ExcerptEngine extends FakeEngine {
  _ExcerptEngine({required super.files});
  final excerpts = <int, Completer<String>>{};

  @override
  Future<String> textPreview(int id) => excerpts.putIfAbsent(id, Completer<String>.new).future;
}

Finder resultRow(String name) => find.descendant(of: find.byType(ListView), matching: find.text(name));

void main() {
  test('bar geometry: a 52 px box, 38 px rows, placed like bar.py', () {
    expect(BarSize.height(0), 52);
    expect(BarSize.height(3), 52 + 1 + 3 * 38);
    expect(BarSize.height(20), BarSize.height(8));
    expect(BarSize.place(0, 0, 1920, 1040, 640, 64), (640, 314));
    expect(BarSize.place(-1920, 0, 0, 1080, 640, 64), (-1280, 328));
  });

  testWidgets('at most 8 rows tall; the rest scroll (0.8.5: no cut to 8 results)', (tester) async {
    final engine = FakeEngine(files: manyFiles(30));
    final w = await pumpBar(tester, engine);
    await type(tester, 'report');
    expect(find.textContaining('report '), findsWidgets);
    expect(find.textContaining('30 results', findRichText: true), findsOneWidget);
    expect(w.fits.last, 8);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);

    await type(tester, '');
    expect(w.fits.last, 0);
  });

  testWidgets('a new answer scrolls back to its first result', (tester) async {
    await pumpBar(tester, FakeEngine(files: manyFiles(30)));
    await type(tester, 'report');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    final list = tester.widget<ListView>(find.byType(ListView));
    expect(list.controller!.offset, greaterThan(0));

    await type(tester, 'report pdf');
    expect(list.controller!.offset, 0);
  });

  testWidgets('shortcut filters search even with an empty query and transfer to the main window', (tester) async {
    final engine = FakeEngine();
    final w = await pumpBar(tester, engine);
    final show = engine.events.firstWhere((e) => e is ShowEvent && e.what == 'main');
    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();
    expect(w.fits.last, 1);
    await tester.tap(find.text('Any kind'));
    await tester.pumpAndSettle();
    expect(w.fits.last, BarSize.maxRows);
    await tester.tap(find.text('PDFs'));
    await tester.pumpAndSettle();
    expect(engine.searches.last, '');
    expect(engine.searchFilters.last.kind, 'pdf');
    expect(engine.channels.last, 'bar');
    expect(find.byType(BarPreview), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    final request = await show as ShowEvent;
    expect(request.text, '');
    expect(request.filters?.kind, 'pdf');
  });

  testWidgets('a slow shortcut search shows the shared ring and Enter reuses it', (tester) async {
    final engine = FakeEngine()..searchDelay = const Duration(milliseconds: 450);
    await pumpBar(tester, engine);
    await tester.enterText(find.byType(TextField), 'tax');
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pump(const Duration(milliseconds: 160));
    expect(find.byKey(const ValueKey('searching-ring')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(engine.searches.where((q) => q == 'tax'), hasLength(1));
    expect(engine.opened, hasLength(1));
    expect(find.byKey(const ValueKey('searching-ring')), findsNothing);
  });

  testWidgets('slow Enter is cancelled by Escape', (tester) async {
    final engine = FakeEngine()..searchDelay = const Duration(milliseconds: 250);
    await pumpBar(tester, engine);
    await tester.enterText(find.byType(TextField), 'tax');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.opened, isEmpty);
  });

  testWidgets('repeated Enter during a lookup opens once', (tester) async {
    final engine = FakeEngine()..searchDelay = const Duration(milliseconds: 250);
    await pumpBar(tester, engine);
    await tester.enterText(find.byType(TextField), 'tax');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 200));
    expect(engine.opened, hasLength(1));
  });

  testWidgets('crowded search context scrolls away while the field stays pinned', (tester) async {
    final engine = FakeEngine(files: manyFiles(30))
      ..searchNeeds = const [SearchNeed(model: 'photo', state: 'off', text: 'Photo search is off')]
      ..searchActions = [
        for (var i = 0; i < 4; i++) SearchAction(id: 'set:$i', kind: 'setting', title: 'Action $i', subtitle: ''),
      ];
    await pumpBar(tester, engine);
    await type(tester, 'report pdf');
    final list = find.byType(ListView);
    final field = find.byType(TextField);
    final fieldTop = tester.getTopLeft(field);
    expect(tester.getSize(list).height, greaterThan(BarSize.row * 6));
    expect(find.text('Action 0').hitTestable(), findsOneWidget);
    await tester.drag(list, const Offset(0, -270));
    await tester.pumpAndSettle();
    expect(find.text('Action 0').hitTestable(), findsNothing);
    expect(tester.getTopLeft(field), fieldTop);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no match is one row', (tester) async {
    final engine = FakeEngine();
    final w = await pumpBar(tester, engine, rows: 1);
    await type(tester, 'zebra');
    expect(find.text('zebra'), findsOneWidget); // inside "No match for zebra", as plain text
    expect(find.textContaining('No match for'), findsOneWidget);
    expect(w.fits.last, 1);
  });

  testWidgets('Enter opens and hides; Esc hides', (tester) async {
    final engine = FakeEngine();
    final w = await pumpBar(tester, engine);
    await type(tester, 'tax');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 200));
    expect(engine.opened, [2]);
    expect(w.calls, ['hide']);

    await type(tester, 'tax');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 200));
    expect(w.calls, ['hide', 'hide']);
    expect(engine.opened, [2]);
  });

  testWidgets('0.9.3: Windows settings and apps show in the bar, and a click opens one', (tester) async {
    final engine = FakeEngine()
      ..searchActions = const [
        SearchAction(id: 'set:bluetooth', kind: 'setting', title: 'Bluetooth & devices', subtitle: 'Windows Settings'),
      ];
    final w = await pumpBar(tester, engine);
    await type(tester, 'open bluetooth');
    expect(find.text('Bluetooth & devices'), findsOneWidget);
    await tester.tap(find.text('Bluetooth & devices'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(engine.actionsRun, ['set:bluetooth']);
    expect(w.calls, contains('hide'));
  });

  testWidgets('Alt+Enter hands the words to the main window and hides', (tester) async {
    final engine = FakeEngine();
    final w = await pumpBar(tester, engine);
    await type(tester, 'tax pdf');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump(const Duration(milliseconds: 200));
    expect(engine.calls, contains('to_main'));
    expect(w.calls, ['hide']);
    expect(engine.opened, isEmpty);
  });

  testWidgets('a file that is gone keeps the bar up', (tester) async {
    final engine = FakeEngine()..openOk = false;
    final w = await pumpBar(tester, engine);
    await type(tester, 'tax');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(w.calls, isEmpty);
    expect(find.text("That file isn't there any more."), findsOneWidget);
  });

  testWidgets('the bar hotkey shows it, empty and focused', (tester) async {
    final engine = FakeEngine();
    final w = await pumpBar(tester, engine);
    await type(tester, 'tax');
    engine.emit(const ShowEvent('bar'));
    await tester.pump();
    expect(w.calls, ['showBar']);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');
    engine.emit(const ShowEvent('main'));
    await tester.pump();
    expect(w.calls, ['showBar']);
  });

  testWidgets('0.9.5: a preview of the selected result beside the list, following the selection', (tester) async {
    final engine = FakeEngine(files: manyFiles(3));
    await pumpBar(tester, engine, rows: 5);
    await type(tester, 'report');
    final preview = find.byType(BarPreview);
    expect(preview, findsOneWidget);
    final first = tester.widget<BarPreview>(preview).result.id;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(tester.widget<BarPreview>(preview).result.id, isNot(first));
  });

  testWidgets('one click previews, double-click opens, and a stale excerpt does not replace the new one', (tester) async {
    final engine = _ExcerptEngine(files: const [
      FileResult(id: 71, name: 'report alpha.txt', kind: 'text'),
      FileResult(id: 72, name: 'report beta.docx', kind: 'document'),
    ]);
    await pumpBar(tester, engine, rows: BarSize.previewRows);
    await type(tester, 'report');
    await tester.pump(const Duration(milliseconds: 125));
    final initial = tester.widget<BarPreview>(find.byType(BarPreview)).result.id;
    final target = initial == 71 ? 'report beta.docx' : 'report alpha.txt';
    final targetId = initial == 71 ? 72 : 71;
    await tester.tap(resultRow(target));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 125));
    expect(engine.opened, isEmpty);
    expect(tester.widget<BarPreview>(find.byType(BarPreview)).result.id, targetId);
    engine.excerpts[targetId]!.complete('The selected file’s text');
    engine.excerpts[initial]!.complete('Do not show the previous file’s text');
    await tester.pump();
    expect(find.text('The selected file’s text'), findsOneWidget);
    expect(find.text('Do not show the previous file’s text'), findsNothing);

    await tester.tap(resultRow(target));
    await tester.pumpAndSettle();
    expect(engine.opened, [targetId]);
  });

  testWidgets('image preview uses the pane width and fits the whole photo', (tester) async {
    final engine = FakeEngine(files: const [
      FileResult(id: 42, name: 'coast.png', kind: 'image'),
    ]);
    await pumpBar(tester, engine, rows: BarSize.previewRows);
    await type(tester, 'coast');
    await tester.pump(const Duration(milliseconds: 70));
    final thumb = tester.widget<ResultThumb>(find.byType(ResultThumb));
    expect(thumb.fit, BoxFit.contain);
    expect(thumb.large, isTrue);
    expect(thumb.size, greaterThan(BarSize.preview - 32));
    expect(thumb.height, greaterThan(100));
    expect(engine.thumbsAsked, [42]);
  });

  testWidgets('compact PDF preview requests a thumbnail even with a matching snippet', (tester) async {
    final engine = FakeEngine(files: const [
      FileResult(id: 41, name: 'report.pdf', kind: 'pdf', snippet: 'Quarterly report'),
    ]);
    await pumpBar(tester, engine, rows: BarSize.previewRows);
    await type(tester, 'report');
    await tester.pump(const Duration(milliseconds: 70));
    expect(engine.thumbsAsked, contains(41));
    expect(find.byType(BarPreview), findsOneWidget);
  });

  testWidgets('long folders keep their end', (tester) async {
    final engine = FakeEngine(files: manyFiles(1));
    await pumpBar(tester, engine, rows: 1);
    await type(tester, 'report');
    final shown = find.descendant(
      of: find.byType(ListView),
      matching: find.textContaining('Archive'),
    ); // not the preview
    expect(shown, findsOneWidget);
    expect(tester.widget<Text>(shown).data, startsWith('…'));
  });

  testWidgets('right-click on a row: Open with and Copy path; the window grows for the menu', (tester) async {
    final engine = FakeEngine();
    final w = await pumpBar(tester, engine);
    await type(tester, 'tax');
    await tester.tap(find.text('tax notes.txt'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(w.fits.last, BarSize.maxRows);
    expect(find.text('Copy path'), findsOneWidget);
    await tester.tap(find.text('Open with…'));
    await tester.pumpAndSettle();
    expect(engine.openedWith, [2]);
  });

  testWidgets('the n mark opens the app menu: pause, quit', (tester) async {
    final engine = FakeEngine();
    await pumpBar(tester, engine);
    await tester.tap(find.byWidgetPredicate((w) => w is Pressable && w.semanticLabel == 'NOBAD Find menu'));
    await tester.pumpAndSettle();
    expect(find.text('Open NOBAD Find'), findsOneWidget);
    await tester.tap(find.text('Pause for 1 hour'));
    await tester.pumpAndSettle();
    expect(engine.calls, contains('pause_for'));
  });
}
