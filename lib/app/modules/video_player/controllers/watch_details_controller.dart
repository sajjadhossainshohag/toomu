import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../../../core/utils/error_text.dart';
import '../../../core/utils/chapters.dart';
import '../../../data/providers/youtube_provider.dart';
import 'video_playback_controller.dart';

/// What the watch page shows under the player: details, channel, comments and Up next. Each part loads on its
/// own; one failing leaves the others.
class WatchDetailsController extends GetxController {
  WatchDetailsController(this.videoId, this._source);

  final String videoId;
  final WatchSource _source;

  final video = Rxn<Video>();
  final channel = Rxn<Channel>();
  final related = <Video>[].obs;
  final comments = <Comment>[].obs;
  final commentCount = 0.obs;
  final commentsOff = false.obs;
  final loading = true.obs;
  final error = RxnString();

  @override
  void onInit() {
    super.onInit();
    unawaited(load());
  }

  Future<void> load() async {
    loading.value = true;
    error.value = null;
    final Video v;
    try {
      v = await _source.video(videoId);
    } catch (e) {
      debugPrint('[Watch] details of $videoId failed: $e');
      if (!isClosed) {
        // Not ErrorText's words for it: they are about downloading, and the video may well be playing.
        error.value = e is VideoUnplayableException ? "YouTube didn't give this video's details." : ErrorText.of(e);
        loading.value = false;
      }
      return;
    }
    if (isClosed) return;
    video.value = v;
    loading.value = false;
    if (Get.isRegistered<VideoPlaybackController>()) {
      Get.find<VideoPlaybackController>()
          .offerChapters(videoId, Chapters.fromDescription(v.description, duration: v.duration));
    }
    await Future.wait([
      _part('channel', () async => channel.value = await _source.channel(v.channelId)),
      _part('related', () async => related.assignAll(await _source.related(v))),
      _part('chapters', () async {
        final list = await _source.chapters(v);
        if (!isClosed && Get.isRegistered<VideoPlaybackController>()) {
          Get.find<VideoPlaybackController>().offerChapters(videoId, list, fromYouTube: true);
        }
      }),
      _part('comments', () async {
        final c = await _source.comments(v);
        if (c == null) {
          commentsOff.value = true;
        } else {
          comments.assignAll(c.comments);
          commentCount.value = c.total;
          _moreComments = c.next;
          _sorts = c.sorts;
          commentSorts.assignAll([for (final s in c.sorts) s.title]);
          commentSort.value = c.sorts.indexWhere((s) => s.selected).clamp(0, 1 << 20);
        }
      }),
    ]);
  }

  /// YouTube's orders for the comments ("Top", "Newest") and the one shown.
  final commentSorts = <String>[].obs;
  final commentSort = 0.obs;
  final sortingComments = false.obs;
  List<CommentOrder> _sorts = const [];

  /// Shows the comments in another order: its first page replaces the list (replies opened before close).
  Future<void> sortComments(int index) async {
    if (index == commentSort.value || index >= _sorts.length || sortingComments.value) return;
    final before = commentSort.value;
    commentSort.value = index;
    sortingComments.value = true;
    final ok = await _part('comments by ${_sorts[index].title}', () async {
      final page = await _sorts[index].load();
      if (isClosed || page == null) return;
      comments.assignAll(page.comments);
      _moreComments = page.next;
      replies.clear();
    });
    if (!ok && !isClosed) commentSort.value = before;
    sortingComments.value = false;
  }

  Future<CommentsPage?> Function()? _moreComments;
  final loadingMoreComments = false.obs;
  bool get hasMoreComments => _moreComments != null;

  Future<void> loadMoreComments() async {
    final next = _moreComments;
    if (next == null || loadingMoreComments.value) return;
    loadingMoreComments.value = true;
    await _part('more comments', () async {
      final page = await next();
      if (isClosed) return;
      if (page != null) comments.addAll(page.comments);
      _moreComments = page?.next;
    });
    loadingMoreComments.value = false;
  }

  final replies = <Comment, List<Comment>>{}.obs;
  final loadingReplies = <Comment>{}.obs;

  Future<void> loadReplies(Comment comment) async {
    if (replies.containsKey(comment) || loadingReplies.contains(comment)) return;
    loadingReplies.add(comment);
    await _part('replies', () async {
      final list = await _source.replies(comment);
      if (!isClosed) replies[comment] = list;
    });
    loadingReplies.remove(comment);
  }

  /// Videos the description links to, by id, as its cards show them (title, channel, age).
  final linked = <String, Video>{}.obs;
  final _linkedAsked = <String>{};

  /// Looks up the description's linked videos once each, a few at a time (YouTube rate-limits bursts).
  Future<void> loadLinked(Iterable<String> ids) async {
    final todo = [for (final id in ids) if (_linkedAsked.add(id)) id];
    for (var i = 0; i < todo.length; i += 4) {
      await Future.wait([
        for (final id in todo.skip(i).take(4))
          _part('linked video $id', () async {
            final v = await _source.video(id);
            if (!isClosed) linked[id] = v;
          }),
      ]);
      if (isClosed) return;
    }
  }

  /// A linked video to play: the card's, else looked up now (null when that fails).
  Future<Video?> linkedVideo(String id) async {
    final known = linked[id];
    if (known != null) return known;
    try {
      final v = await _source.video(id);
      if (!isClosed) linked[id] = v;
      return v;
    } catch (e) {
      debugPrint('[Watch] linked video $id failed: $e');
      return null;
    }
  }

  /// False when it failed.
  Future<bool> _part(String name, Future<void> Function() load) async {
    try {
      if (!isClosed) await load();
      return true;
    } catch (e) {
      debugPrint('[Watch] $name of $videoId failed: $e');
      return false;
    }
  }
}
