// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/theme/app_theme.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/modules/tv_link/tv_remote.dart';
import 'package:toomu/app/modules/tv_link/tv_server.dart';
import 'package:toomu/app/modules/tv_link/views/tv_link_sheet.dart';
import 'package:toomu/app/services/tv_link_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

void main() {
  late TvLinkService tv;

  setUp(() {
    Get.put(VideoSessionService()).items.add(VideoItem.file('/x/Movie.mp4'));
    tv = Get.put(TvLinkService());
  });
  tearDown(Get.reset);

  Future<void> show(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: const Scaffold(body: Align(alignment: Alignment.bottomCenter, child: TvLinkSheet())),
    ));
    await tester.pump();
  }

  void waiting() {
    tv.phase.value = TvLinkPhase.waiting;
    tv.addresses.assignAll(['192.168.1.20', '10.0.0.5']);
    tv.port.value = 47810;
  }

  testWidgets("a video picked later that can't go to the TV says why on the phone", (tester) async {
    waiting();
    tv.error.value = "Videos in the private folder don't play on a TV.";
    await show(tester, const Size(393, 851));
    expect(find.textContaining('private folder'), findsOneWidget);

    tv.phase.value = TvLinkPhase.connected;
    tv.remote = TvRemote(TvLinkServer());
    await tester.pump();
    expect(find.textContaining('private folder'), findsOneWidget, reason: 'on the remote too');
    await tester.pumpWidget(const SizedBox()); // stops the sheet's clock
  });

  // A small phone, the same phone turned, a short landscape phone and the Windows window at its smallest.
  for (final size in const [Size(320, 568), Size(568, 320), Size(640, 360), Size(360, 600)]) {
    testWidgets('the address and the remote fit at ${size.width.toInt()}×${size.height.toInt()}', (tester) async {
      waiting();
      tv.note.value = 'MKV files open in few TV browsers. MP4 (H.264) plays almost everywhere.';
      tv.detail.value = 'YouTube 360p: the one version TV browsers can play. Download it for HD on the TV.';
      await show(tester, size);
      expect(tester.takeException(), isNull, reason: 'waiting for the TV');

      tv.phase.value = TvLinkPhase.connected;
      tv.remote = TvRemote(TvLinkServer());
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'the remote');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
