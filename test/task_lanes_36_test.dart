import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/task_lanes.dart';
import 'package:ghosten_player/pages_tv/living/watch_intent.dart';

void main() {
  test('hung PC does not hold NAS, and old grants cannot release new lanes', () async {
    final lanes = TaskLanes();
    final pc = Completer<void>(), fresh = Completer<void>();
    var published = 0;
    expect(lanes.begin('pc', () => pc.future, finished: () => published++), isTrue);
    expect(lanes.begin('pc', () => pc.future), isFalse);
    lanes.begin('nas', () async {}, finished: () => published++);
    await Future<void>.delayed(Duration.zero);
    expect(published, 1);
    lanes.reset();
    lanes.begin('pc', () => fresh.future);
    pc.complete();
    await Future<void>.delayed(Duration.zero);
    expect(published, 1);
    expect(lanes.begin('pc', () async {}), isFalse);
    fresh.complete();
    await Future<void>.delayed(Duration.zero);
    expect(lanes.begin('pc', () async => throw TimeoutException('offline')), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(lanes.begin('pc', () async {}), isTrue);
  });
  test('reserve is early only on recovered and historically weak routes', () {
    int depth(bool risk, bool low, int seconds) => prefetchDepth(
      const Duration(seconds: 120),
      const Duration(minutes: 40),
      Duration(seconds: seconds),
      low,
      unstable: risk,
    );
    expect(depth(true, false, 32), 1);
    expect(depth(false, false, 32), 0);
    expect(depth(true, true, 40), 0);
    expect(depth(true, false, 29), 0);
  });
}
