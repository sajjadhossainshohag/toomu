import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/throttle.dart';
import 'package:toomu/app/widgets/obx_select.dart';

void main() {
  // testWidgets: its fake clock runs the throttle's timers.
  testWidgets('a position reported every frame reaches the seek bar at most 10 times a second', (tester) async {
    final shown = <int>[];
    final t = Throttle<int>(shown.add, interval: const Duration(milliseconds: 100));
    // One second of 120 Hz reports.
    for (var i = 0; i < 120; i++) {
      t.add(i);
      await tester.pump(const Duration(microseconds: 8333));
    }
    await tester.pump(const Duration(milliseconds: 200));
    expect(shown.length, inInclusiveRange(9, 11));
    expect(shown.first, 0, reason: 'the first report shows at once');
  });

  testWidgets('a paused video shows where it stopped: the last report always gets through', (tester) async {
    final shown = <int>[];
    final t = Throttle<int>(shown.add, interval: const Duration(milliseconds: 100));
    t
      ..add(1)
      ..add(2)
      ..add(3); // paused here
    expect(shown, [1]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(shown, [1, 3]);
    await tester.pump(const Duration(seconds: 1));
    expect(shown, [1, 3], reason: 'nothing new, nothing sent again');
  });

  testWidgets('a seek drops the report held from before it, so the bar does not jump back', (tester) async {
    final shown = <int>[];
    final t = Throttle<int>(shown.add, interval: const Duration(milliseconds: 100));
    t
      ..add(10)
      ..add(11)
      ..cancel();
    await tester.pump(const Duration(milliseconds: 200));
    expect(shown, [10]);
    t.add(50);
    expect(shown, [10, 50], reason: 'after a seek the next report shows at once');
    t.cancel();
  });

  testWidgets('ObxSelect builds again only when what it selects changes', (tester) async {
    final position = Duration.zero.obs;
    var builds = 0;
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: ObxSelect<int>(
        select: () => position.value.inSeconds,
        builder: (_, s) {
          builds++;
          return Text('$s');
        },
      ),
    ));
    expect(builds, 1);
    for (var ms = 100; ms < 1000; ms += 100) {
      position.value = Duration(milliseconds: ms);
      await tester.pump();
    }
    expect(builds, 1, reason: 'same second: the time text is not built again');
    position.value = const Duration(milliseconds: 1000);
    await tester.pump();
    expect(builds, 2);
    expect(find.text('1'), findsOneWidget);
  });
}
