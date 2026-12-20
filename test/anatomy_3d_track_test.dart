import 'dart:ui' show Rect;

import 'package:flutter_app/features/anatomy_3d/domain/anatomy_3d_models.dart';
import 'package:flutter_app/features/anatomy_3d/presentation/anatomy_3d_session.dart';
import 'package:flutter_test/flutter_test.dart';

const _box = Pdf3DWidget(
  id: 'w1',
  pdfId: 'p1',
  stationId: 's1',
  pageNumber: 1,
  rect: Rect.fromLTWH(0, 0, 100, 100),
  modelId: 'm1',
  config: {},
  title: {'en': 'Box'},
);

void main() {
  test('a failed save keeps the 3D track of the lecture', () {
    final s = Anatomy3DSession(pdfId: 'p1', dark: false)
      ..active = _box
      ..mode = Anatomy3DMode.inline;
    var now = 0;
    s.startTrack(() => now);
    now = 1000;
    s.resetView();

    final first = s.trackSnapshot()!;
    expect(first.map((e) => e['k']), ['open', 'cmd']);

    // The save failed: saving again gives the same track.
    expect(s.trackSnapshot(), first);

    // Or the lecturer continues: new 3D actions are added to it.
    now = 2000;
    s.resetView();
    expect(s.trackSnapshot()!.map((e) => e['t']), [0, 1000, 2000]);
    // What was sent to the server is a copy.
    expect(first.length, 2);

    s.stopTrack();
    expect(s.isRecordingTrack, isFalse);
    expect(s.trackSnapshot(), isNull);
  });
}
