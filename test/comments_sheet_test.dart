// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:toomu/app/modules/video_player/controllers/watch_details_controller.dart';
import 'package:toomu/app/modules/video_player/views/watch_details.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

Comment _comment(String author, String text, {int likes = 0, int replies = 0}) =>
    Comment(author, ChannelId('UC${'c' * 22}'), text, likes, '3 weeks ago (edited)', replies, false, null);

class _Source implements WatchSource {
  @override
  Future<CommentsPage?> comments(Video video) async => CommentsPage(
    [_comment('@spider', 'Love the ending', likes: 2900, replies: 4), _comment('@late', 'First')],
    1234,
    null,
    [
      (title: 'Top', selected: true, load: () async => null),
      (title: 'Newest', selected: false, load: () async => CommentsPage([_comment('@new', 'Just now')], 1234)),
    ],
  );

  @override
  Future<List<Comment>> replies(Comment comment) async => [_comment('@author', 'Thanks!')];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  testWidgets("the comments sheet looks like YouTube's: count, ✕, Top / Newest, rows with likes, dislike, reply",
      (tester) async {
    final c = WatchDetailsController('aaaaaaaaaaa', _Source());
    final page = await _Source().comments(_videoStub);
    c.comments.assignAll(page!.comments);
    c.commentCount.value = page.total;
    c.commentSorts.assignAll([for (final s in page.sorts) s.title]); // as the controller's load does
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
    showCommentsSheet(c);
    await tester.pumpAndSettle();

    expect(find.text('Comments'), findsNothing, reason: 'one span: "Comments  1.2K"');
    expect(find.textContaining('Comments'), findsOneWidget);
    expect(find.textContaining('1.2K'), findsOneWidget);
    expect(find.text('Top'), findsOneWidget);
    expect(find.text('Newest'), findsOneWidget);
    expect(find.text('@spider • 3 weeks ago (edited)'), findsOneWidget);
    expect(find.text('2.9K'), findsOneWidget);
    expect(find.byIcon(Icons.thumb_down_alt_outlined), findsNWidgets(2));
    expect(find.text('4 replies'), findsOneWidget);

    await tester.tap(find.text('4 replies'));
    await tester.pumpAndSettle();
    expect(find.text('Thanks!'), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1.2K'), findsNothing, reason: '✕ closes it');
    Get.reset();
  });
}

final _videoStub = _FakeVideo();

class _FakeVideo implements Video {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
