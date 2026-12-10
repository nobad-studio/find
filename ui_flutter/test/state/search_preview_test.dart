import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nobad_find/engine/events.dart';
import 'package:nobad_find/engine/models/result.dart';
import 'package:nobad_find/state/search_controller.dart';

import '../support/fake_engine.dart';

const first = FileResult(id: 1, name: 'Budget.xlsx');
const chosen = FileResult(id: 2, name: 'Budget.pdf');
const later = FileResult(id: 3, name: 'Budget notes.txt');

class _PreviewEngine extends FakeEngine {
  final pending = <int, Completer<SearchAnswer>>{};

  @override
  Future<SearchAnswer> search(
    String text, {
    SearchFilters filters = SearchFilters.none,
    String channel = 'main',
    int? previewId,
  }) {
    final c = Completer<SearchAnswer>();
    pending[previewId!] = c;
    return c.future;
  }
}

void main() {
  test('early filename rows paint while searching; a picked result survives reordering by id', () async {
    final engine = _PreviewEngine();
    final find = FindController(engine, channel: 'bar');
    addTearDown(find.dispose);
    find.setText('budget');
    final finalAnswer = find.run();
    final id = engine.pending.keys.single;
    engine.emit(
      SearchPreviewEvent(id, const SearchAnswer(results: [first, chosen])),
    );
    await pumpEventQueue();
    expect(find.results, [first, chosen]);
    expect(find.previewing, isTrue);
    expect(find.answerCurrent, isFalse);
    expect(find.searching.value, isTrue);
    find.select(1);
    engine.pending[id]!.complete(
      const SearchAnswer(results: [later, first, chosen]),
    );
    await finalAnswer;
    expect(find.results, [later, first, chosen]);
    expect(find.current, chosen);
    expect(find.selected, 2);
    expect(find.previewing, isFalse);
    expect(find.answerCurrent, isTrue);
  });

  test('old preview cannot replace a newer query and an untouched preview leaves final ranking alone', () async {
    final engine = _PreviewEngine();
    final find = FindController(engine, channel: 'bar');
    addTearDown(find.dispose);
    find.setText('budget');
    final old = find.run();
    final oldId = engine.pending.keys.single;
    find.setText('budget notes');
    final done = find.run();
    final id = engine.pending.keys.last;
    engine.emit(
      SearchPreviewEvent(oldId, const SearchAnswer(results: [first])),
    );
    await pumpEventQueue();
    expect(find.results, isEmpty);
    engine.emit(SearchPreviewEvent(id, const SearchAnswer(results: [chosen])));
    await pumpEventQueue();
    expect(find.current, chosen);
    engine.pending[oldId]!.complete(const SearchAnswer(results: [first]));
    engine.pending[id]!.complete(const SearchAnswer(results: [later, chosen]));
    await Future.wait([old, done]);
    expect(find.current, later);
  });
}
