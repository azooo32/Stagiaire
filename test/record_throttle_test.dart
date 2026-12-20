import 'package:flutter_app/features/slide_workspace/domain/utils/record_throttle.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('events closer than the gap are skipped', () {
    expect(tooSoonToRecord(1000, 990, 30), isTrue);
    expect(tooSoonToRecord(1000, 1000, 30), isTrue);
    expect(tooSoonToRecord(1030, 1000, 30), isFalse);
    expect(tooSoonToRecord(5000, 1000, 30), isFalse);
  });

  test('a second recording writes its laser from its first second', () {
    var last = -1000;
    // Laser moves every 10 ms from [from] to [to]; returns what is written.
    List<int> record(int from, int to) {
      final written = <int>[];
      for (var now = from; now < to; now += 10) {
        if (tooSoonToRecord(now, last, 30)) continue;
        last = now;
        written.add(now);
      }
      return written;
    }

    expect(record(40000, 45000), hasLength(167));
    // The clock is back at 0 while the last event was at 45 seconds.
    final second = record(5000, 10000);
    expect(second.first, 5000);
    expect(second, hasLength(167));
  });
}
