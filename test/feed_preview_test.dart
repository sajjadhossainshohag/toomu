import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/feed_preview_rules.dart';
import 'package:toomu/app/core/utils/host_os.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/services/video_session_service.dart';
import 'package:toomu/app/modules/youtube/controllers/feed_preview_controller.dart';
import 'package:toomu/app/modules/youtube/views/widgets/feed_preview_view.dart';

class _Player implements PreviewPlayer {
  final played = <String>[];
  var stops = 0;
  final _showing = StreamController<bool>.broadcast();

  @override
  Future<void> play(String url) async {
    played.add(url);
    _showing.add(true);
  }

  @override
  Future<void> stop() async {
    stops++;
    _showing.add(false);
  }

  @override
  Stream<bool> get showing => _showing.stream;

  @override
  Widget view() => const ColoredBox(key: ValueKey('preview picture'), color: Colors.red);
}

void main() {
  late _Player player;
  late bool wifi;

  Future<FeedPreviewController> open(WidgetTester tester) async {
    player = _Player();
    wifi = true;
    final c = Get.put(FeedPreviewController(player: player, link: (id) async => 'https://v/$id', allowed: () => wifi));
    addTearDown(Get.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              for (final id in ['first', 'second', 'third'])
                SizedBox(
                  height: 300,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[const ColoredBox(color: Colors.grey), FeedPreviewView(videoId: id)],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return c;
  }

  const view = Rect.fromLTWH(0, 0, 800, 600);

  testWidgets('when scrolling stops, the top video fully in view plays over its picture', (tester) async {
    final c = await open(tester);
    c.scrollStopped(view);
    await tester.pump(const Duration(milliseconds: 300));
    expect(player.played, isEmpty, reason: 'a short pause between flings plays nothing');
    await tester.pump(FeedPreviewRules.settle);
    await tester.pump();
    expect(player.played, ['https://v/first']);
    expect(find.byKey(const ValueKey('preview picture')), findsOneWidget, reason: 'over the first card only');
    expect(
      tester.getRect(find.byKey(const ValueKey('preview picture'))).top,
      0,
    );

    c.scrollStarted();
    await tester.pump();
    expect(player.stops, 1, reason: 'scrolling stops it at once');
    expect(find.byKey(const ValueKey('preview picture')), findsNothing, reason: 'the thumbnail shows again');
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a card cut off at the top is skipped for the next one', (tester) async {
    final c = await open(tester);
    c.scrollStopped(const Rect.fromLTWH(0, 150, 800, 600)); // the first card half hidden under the top edge
    await tester.pump(FeedPreviewRules.settle);
    await tester.pump();
    expect(player.played, ['https://v/second']);
  });

  testWidgets('not on Wi-Fi: nothing plays', (tester) async {
    final c = await open(tester);
    wifi = false;
    c.scrollStopped(view);
    await tester.pump(FeedPreviewRules.settle * 2);
    expect(player.played, isEmpty);
  });

  testWidgets('leaving the feed (another tab, a video opened) stops the preview', (tester) async {
    final c = await open(tester);
    c.scrollStopped(view);
    await tester.pump(FeedPreviewRules.settle);
    await tester.pump();
    expect(c.playingId, 'first');
    c.visible = false;
    await tester.pump();
    expect(c.playingId, isNull);
    expect(player.stops, 1);
  });

  testWidgets('after a watched video is closed, the feed plays previews again (its list outlives the player)', (
    tester,
  ) async {
    HostOs.override = 'windows'; // no Wi-Fi check on a PC
    addTearDown(() => HostOs.override = null);
    player = _Player();
    final session = Get.put(VideoSessionService());
    session.items.add(const VideoItem(uri: 'https://v/a.mp4', title: 'Watched before'));
    session.debugActive = true; // the player screen is open
    final c = Get.put(FeedPreviewController(player: player, link: (id) async => 'https://v/$id'));
    addTearDown(Get.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SizedBox(height: 300, child: FeedPreviewView(videoId: 'first'))),
      ),
    );
    c.scrollStopped(view);
    await tester.pump(FeedPreviewRules.settle);
    await tester.pump();
    expect(player.played, isEmpty, reason: 'a video is open');

    session.debugActive = false; // closed (as stop() ends it): the list of items stays, the session is over
    expect(session.items, isNotEmpty);
    await tester.pump();
    c.scrollStopped(view);
    await tester.pump(FeedPreviewRules.settle);
    await tester.pump();
    expect(player.played, ['https://v/first']);
  });
}
