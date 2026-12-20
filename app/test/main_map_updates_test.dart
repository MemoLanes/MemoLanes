import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/body/map/main_map_updates.dart';
import 'package:memolanes/src/rust/api/api.dart' show MainMapUpdate;

void main() {
  testWidgets('layer switch replaces a pending data check immediately', (
    tester,
  ) async {
    final edits = StreamController<MainMapUpdate>(sync: true);
    var calls = 0;
    final updates = MainMapUpdates(edits.stream, () => calls++, active: true);
    await tester.pump(const Duration(milliseconds: 250));
    edits
      ..add(MainMapUpdate.dataChanged)
      ..add(MainMapUpdate.layersChanged);
    expect(calls, 2);
    await tester.pump(const Duration(milliseconds: 250));
    expect(calls, 2);
    updates.dispose();
    unawaited(edits.close());
  });

  testWidgets('foreground checks coalesce, pause and recover missed changes', (
    tester,
  ) async {
    final edits = StreamController<MainMapUpdate>(sync: true);
    var calls = 0;
    final updates = MainMapUpdates(edits.stream, () => calls++, active: true);
    const delay = Duration(milliseconds: 250);
    await tester.pump(delay);
    expect(calls, 1);

    edits
      ..add(MainMapUpdate.dataChanged)
      ..add(MainMapUpdate.dataChanged);
    await tester.pump(const Duration(milliseconds: 249));
    expect(calls, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(calls, 2);

    edits.add(MainMapUpdate.dataChanged);
    updates.pause();
    edits.add(MainMapUpdate.layersChanged);
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 2);
    updates.resume();
    updates.resume();
    await tester.pump(delay);
    expect(calls, 3);
    await tester.pump(const Duration(seconds: 30));
    expect(calls, 4);
    edits.add(MainMapUpdate.dataChanged);
    updates.dispose();
    expect(edits.hasListener, isFalse);
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 4);
    unawaited(edits.close());
  });
}
