import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:toomu/app/data/models/track.dart';
import 'package:toomu/app/services/audio_player_service.dart';
import 'package:toomu/app/services/storage_service.dart';

import 'support/fake_just_audio.dart';
import 'support/temp_storage.dart';

/// The music player as people use it: an album played, Next and Previous, shuffle and repeat, the queue
/// changed while a song plays, files deleted, the sleep timer, closing it. The phone's player is
/// [FakeJustAudio], which goes on from song to song as ExoPlayer does.

Future<void> until(bool Function() ok, String what, {Duration timeout = const Duration(seconds: 3)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting until $what');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late Directory dir;
  late FakeJustAudio phone;
  var n = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  setUp(() => JustAudioPlatform.instance = phone = FakeJustAudio());

  FakeAudioPlayer native() => phone.player!;

  Future<AudioPlayerService> music({String? box}) async {
    final name = box ?? 'mp_${n++}';
    if (!Get.isRegistered<StorageService>()) Get.put(StorageService(await tempBox('${name}_main', dir)));
    Get.put(StorageService(await tempBox('${name}_queue', dir)), tag: StorageService.queueBox);
    Get.put(StorageService(await tempBox('${name}_place', dir)), tag: StorageService.queuePlaceBox);
    final m = Get.put(AudioPlayerService());
    addTearDown(() async {
      await m.player.dispose();
      Get.reset();
    });
    return m;
  }

  List<Track> album(List<String> titles) => [
        for (final t in titles) Track(id: 'local:$t', title: t, uri: 'file:///music/$t.mp3', path: '/music/$t.mp3'),
      ];

  final songs = album(['Tum Hi Ho', 'Kesariya', 'Chaleya', 'Apna Bana Le', 'Heeriye']);

  /// The title the mini bar and the full player show.
  String? showing(AudioPlayerService m) => m.current?.title;

  /// What the phone really plays, by title.
  String? heard() {
    final link = native().nowPlaying;
    return link == null ? null : Uri.decodeComponent(link.split('/').last).replaceAll('.mp3', '');
  }

  Future<void> agree(AudioPlayerService m, String title) async {
    await until(() => heard() == title && showing(m) == title, 'the phone plays and the screen shows $title '
        '(phone: ${heard()}, screen: ${showing(m)})');
  }

  group('playing', () {
    test('tapping the third song of an album plays it, and Next and Previous move along the album', () async {
      final m = await music();
      await m.playTracks(songs, index: 2);
      await agree(m, 'Chaleya');
      await until(() => m.playing.value, 'it plays');
      await m.next();
      await agree(m, 'Apna Bana Le');
      await m.previous();
      await agree(m, 'Chaleya');
    });

    test('Previous a minute into a song starts the song again', () async {
      final m = await music();
      await m.playTracks(songs, index: 1);
      await agree(m, 'Kesariya');
      native().playedTo(const Duration(minutes: 1));
      await until(() => m.player.position >= const Duration(minutes: 1), 'a minute in');
      await m.previous();
      await until(() => m.player.position < const Duration(seconds: 1), 'back at the start');
      await agree(m, 'Kesariya');
    });

    test('a song that ends goes on to the next; the last one ends the album', () async {
      final m = await music();
      await m.playTracks(songs, index: 3);
      await agree(m, 'Apna Bana Le');
      native().finishSong();
      await agree(m, 'Heeriye');
      native().finishSong();
      await until(() => m.processing.value == ProcessingState.completed, 'the album is over');
      expect(showing(m), 'Heeriye', reason: 'the mini bar keeps the last song');
    });

    test('with Repeat one on, a song that ends plays again', () async {
      final m = await music();
      await m.playTracks(songs, index: 0);
      await m.cycleLoopMode(); // all
      await m.cycleLoopMode(); // one
      expect(m.player.loopMode, LoopMode.one);
      await agree(m, 'Tum Hi Ho');
      native().finishSong();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await agree(m, 'Tum Hi Ho');
    });

    test('with Repeat one on, Next still goes to the next song and Previous to the one before', () async {
      final m = await music();
      await m.playTracks(songs, index: 1);
      await m.cycleLoopMode();
      await m.cycleLoopMode();
      await until(() => m.loopMode.value == LoopMode.one, 'repeat one');
      await agree(m, 'Kesariya');
      await m.next();
      await agree(m, 'Chaleya');
      await m.previous();
      await agree(m, 'Kesariya');
      expect(m.loopMode.value, LoopMode.one, reason: 'the next song repeats too');
    });

    test('with Repeat all on, the last song goes back to the first', () async {
      final m = await music();
      await m.playTracks(songs, index: 4);
      await m.cycleLoopMode();
      await agree(m, 'Heeriye');
      native().finishSong();
      await agree(m, 'Tum Hi Ho');
      await m.previous();
      await agree(m, 'Heeriye');
    });
  });

  group('shuffle', () {
    test('turning shuffle on keeps the song playing, and Next then plays every other song once', () async {
      final m = await music();
      await m.playTracks(songs, index: 2);
      await agree(m, 'Chaleya');
      await m.toggleShuffle();
      await until(() => m.shuffle.value, 'shuffle on');
      await agree(m, 'Chaleya');
      final played = {'Chaleya'};
      for (var i = 0; i < 4; i++) {
        final before = heard();
        await m.next();
        await until(() => heard() != before, 'Next moves on');
        played.add(heard()!);
      }
      expect(played, songs.map((s) => s.title).toSet());
    });

    test('with shuffle on, "Play next" plays that song next', () async {
      for (var round = 0; round < 8; round++) {
        final m = await music();
        await m.playTracks(songs, index: 0);
        await m.toggleShuffle();
        await until(() => m.shuffle.value, 'shuffle on');
        final current = heard();
        final picked = album(['Pasoori'])[0];
        await m.playNext(picked);
        await until(() => m.queue.length == 6, 'the song is in the queue');
        await m.next();
        await until(() => heard() != current, 'Next moves on');
        expect(heard(), 'Pasoori', reason: 'round $round: "Play next" song played later');
        await m.player.dispose();
        Get.reset();
        JustAudioPlatform.instance = phone = FakeJustAudio();
      }
    });

    test('with shuffle on, a song added to the queue plays before the songs already played come back', () async {
      // Where it lands was random: a round where it lands before the playing song never plays it in this pass.
      for (var round = 0; round < 20; round++) {
        final m = await music();
        await m.playTracks(songs, index: 0);
        await m.toggleShuffle();
        await until(() => m.shuffle.value, 'shuffle on');
        await m.addToQueue(album(['Pasoori'])[0]);
        await until(() => m.queue.length == 6, 'the song is in the queue');
        final heardSongs = <String>[heard()!];
        for (var i = 0; i < 5; i++) {
          final before = heard();
          await m.next();
          await until(() => heard() != before, 'Next moves on');
          heardSongs.add(heard()!);
        }
        expect(heardSongs.toSet().length, 6, reason: 'round $round: every song once: $heardSongs');
        expect(heardSongs.last, 'Pasoori', reason: 'round $round: the added song comes after the album');
        await m.player.dispose();
        Get.reset();
        JustAudioPlatform.instance = phone = FakeJustAudio();
      }
    });

    test('with shuffle on, dragging a song in the queue does not change what plays next', () async {
      final m = await music();
      await m.playTracks(songs, index: 0);
      await m.toggleShuffle();
      await until(() => m.shuffle.value, 'shuffle on');
      final upNext = m.player.effectiveIndices.map((i) => m.queue[i].title).toList();
      await m.move(4, 1);
      final after = m.player.effectiveIndices.map((i) => m.queue[i].title).toList();
      expect(after, upNext);
    });

    test('A–B repeat: playing past B goes back to A on the phone', () async {
      final m = await music();
      await m.playTracks(songs);
      native().playedTo(const Duration(seconds: 10));
      await until(() => m.player.position >= const Duration(seconds: 10), '10 s in');
      m.cycleAbRepeat();
      native().playedTo(const Duration(seconds: 40));
      await until(() => m.player.position >= const Duration(seconds: 40), '40 s in');
      m.cycleAbRepeat();
      await until(() => native().position < const Duration(seconds: 11), 'back at A');
      native().playedTo(const Duration(seconds: 41));
      await until(() => native().position < const Duration(seconds: 11), 'past B: back at A again');
    });
  });

  group('the queue while a song plays', () {
    test('removing the playing song from the queue plays the next one, and the screen shows it', () async {
      final m = await music();
      await m.playTracks(songs, index: 1);
      await agree(m, 'Kesariya');
      await m.removeAt(1);
      await agree(m, 'Chaleya');
      expect(m.queue.map((t) => t.title), isNot(contains('Kesariya')));
    });

    test('removing a song above the playing one keeps the same song on screen', () async {
      final m = await music();
      await m.playTracks(songs, index: 3);
      await agree(m, 'Apna Bana Le');
      await m.removeAt(0);
      await agree(m, 'Apna Bana Le');
      await m.next();
      await agree(m, 'Heeriye');
    });

    test('dragging the playing song down the queue keeps it playing, and Next follows the new order', () async {
      final m = await music();
      await m.playTracks(songs, index: 0);
      await agree(m, 'Tum Hi Ho');
      await m.move(0, 3);
      await agree(m, 'Tum Hi Ho');
      expect(m.queue.map((t) => t.title), ['Kesariya', 'Chaleya', 'Apna Bana Le', 'Tum Hi Ho', 'Heeriye']);
      await m.next();
      await agree(m, 'Heeriye');
    });

    test('"Play next" puts the song right after the playing one', () async {
      final m = await music();
      await m.playTracks(songs, index: 1);
      await agree(m, 'Kesariya');
      await m.playNext(album(['Pasoori'])[0]);
      await agree(m, 'Kesariya');
      await m.next();
      await agree(m, 'Pasoori');
    });

    test('"Add to queue" with nothing playing plays the song', () async {
      final m = await music();
      await m.addToQueue(songs[2]);
      await agree(m, 'Chaleya');
    });

    test('deleting the only song in the queue stops the player and the mini bar goes', () async {
      final m = await music();
      await m.playTracks([songs[0]]);
      await agree(m, 'Tum Hi Ho');
      await m.removeTrack(songs[0].id);
      expect(m.hasMedia, isFalse);
      await until(() => !m.playing.value, 'nothing plays');
    });

    test('deleting a song that is not playing leaves the playing one alone', () async {
      final m = await music();
      await m.playTracks(songs, index: 2);
      await agree(m, 'Chaleya');
      await m.removeTrack(songs[4].id);
      await agree(m, 'Chaleya');
      expect(m.queue.length, 4);
    });
  });

  group('sleep timer and closing', () {
    test('"End of song": Next does not stop the music, the song ending does (and the phone really stops)', () async {
      final m = await music();
      await m.playTracks(songs, index: 0);
      await until(() => m.playing.value, 'it plays');
      m.sleepAtEndOfTrack();
      await m.next();
      await agree(m, 'Kesariya');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(m.playing.value, isTrue, reason: 'Next is not the end of the song');
      expect(native().playing, isTrue);
      native().finishSong();
      await until(() => !native().playing, 'the phone stops playing when the song ends (screen says playing: '
          '${m.playing.value})');
      expect(m.playing.value, isFalse);
      expect(m.sleepMode.value, SleepMode.off);
    });

    test('closing the mini bar clears the queue, and the next album plays normally', () async {
      final m = await music();
      await m.playTracks(songs, index: 2);
      await agree(m, 'Chaleya');
      await m.close();
      expect(m.hasMedia, isFalse);
      expect(m.queue, isEmpty);
      await m.playTracks(album(['Pasoori', 'Kahani Suno']), index: 1);
      await agree(m, 'Kahani Suno');
    });

    test('A–B repeat: B set before A clears it instead of looping backwards', () async {
      final m = await music();
      await m.playTracks(songs);
      native().playedTo(const Duration(seconds: 40));
      await until(() => m.player.position >= const Duration(seconds: 40), '40 s in');
      m.cycleAbRepeat();
      expect(m.abStart.value, isNotNull);
      await m.seek(const Duration(seconds: 10));
      await until(() => m.player.position < const Duration(seconds: 20), 'back at 10 s');
      m.cycleAbRepeat();
      expect(m.abStart.value, isNull);
      expect(m.abEnd.value, isNull);
    });

    test('a song marked favourite is still a favourite after the app restarts', () async {
      final m = await music(box: 'fav');
      m.toggleFavorite(songs[1]);
      await m.player.dispose();
      final storage = StorageService.to;
      Get.reset();
      Get.put(storage);
      final again = await music(box: 'fav2');
      again.init();
      expect(again.isFavorite(songs[1]), isTrue);
      expect(again.isFavorite(songs[0]), isFalse);
    });
  });

  group('the queue kept for the next start', () {
    StorageService place() => Get.find(tag: StorageService.queuePlaceBox);

    Future<(AudioPlayerService, StorageService)> phoneWith(String box) async {
      final m = await music(box: box);
      return (m, StorageService.queue);
    }

    test('a pause writes where the song is, not the whole queue again', () async {
      final (m, store) = await phoneWith('kept_a');
      await m.playTracks(songs, index: 1);
      await agree(m, 'Kesariya');
      await until(() => m.playing.value, 'it plays');
      await m.pause();
      await until(() => store.read<Map>('audio_queue') != null, 'the queue is saved');
      final saved = store.read<Map>('audio_queue');

      m.player.play();
      await until(() => m.playing.value, 'it plays on');
      native().playedTo(const Duration(seconds: 50));
      await until(() => m.player.position >= const Duration(seconds: 50), '50 s in');
      await m.pause();
      await until(() => '${place().read<Map>('audio_queue_place')?['positionMs']}'.startsWith('50'), 'the place is saved');
      expect(store.read<Map>('audio_queue'), same(saved), reason: 'thousands of songs were written on every pause');
    });

    test('the next start goes on with the song and the second it was left at', () async {
      final folder = Directory('${dir.path}/kept')..createSync();
      final files = [
        for (final t in ['One', 'Two', 'Three'])
          Track(id: t, title: t, uri: 'file://${folder.path}/$t.mp3', path: (File('${folder.path}/$t.mp3')..writeAsStringSync('x')).path),
      ];
      final (m, store) = await phoneWith('kept_b');
      await m.playTracks(files, index: 0);
      await agree(m, 'One');
      await until(() => m.playing.value, 'it plays');
      await m.pause();
      await until(() => store.read<Map>('audio_queue') != null, 'the queue is saved');
      await m.next();
      await agree(m, 'Two');
      m.player.play();
      await until(() => m.playing.value, 'it plays');
      native().playedTo(const Duration(seconds: 30));
      await until(() => m.player.position >= const Duration(seconds: 30), '30 s in');
      await m.pause();
      await until(() => place().read<Map>('audio_queue_place')?['index'] == 1, 'the place is saved');

      final again = await AudioPlayerService.savedQueue(store, place());
      expect(again!.tracks.map((t) => t.title), ['One', 'Two', 'Three']);
      expect(again.index, 1);
      expect(again.position, greaterThanOrEqualTo(const Duration(seconds: 30)));

      // A place left from another queue says nothing about this one.
      await place().write('audio_queue_place', {'of': -1, 'index': 2, 'positionMs': 99000});
      expect((await AudioPlayerService.savedQueue(store, place()))!.index, 0);
      // As saved by the version before: the place is in the queue itself.
      await store.write('audio_queue', {'tracks': [for (final t in files) t.toJson()], 'index': 2, 'positionMs': 7000});
      final old = await AudioPlayerService.savedQueue(store, place());
      expect((old!.index, old.position), (2, const Duration(seconds: 7)));
    });

    test('another queue, or the same with a song added, is written whole; closing forgets it', () async {
      final (m, store) = await phoneWith('kept_c');
      await m.playTracks(songs, index: 0);
      await agree(m, 'Tum Hi Ho');
      await until(() => m.playing.value, 'it plays');
      await m.pause();
      List<dynamic>? kept() => store.read<Map>('audio_queue')?['tracks'] as List?;
      await until(() => kept()?.length == 5, 'the queue is saved');
      await m.addToQueue(album(['Sixth']).single);
      m.player.play();
      await until(() => m.playing.value, 'it plays');
      await m.pause();
      await until(() => kept()?.length == 6, 'the added song is saved too');
      await m.close();
      await until(() => kept() == null && place().read<Map>('audio_queue_place') == null, 'nothing is kept');
    });

    test('its boxes are opened when first needed, once', () async {
      addTearDown(Get.reset);
      final a = await StorageService.openQueue();
      await a.tracks.write('k', 'songs');
      await a.place.write('k', 'place');
      final b = await StorageService.openQueue();
      expect(b.tracks, same(a.tracks));
      expect((b.tracks.read<String>('k'), b.place.read<String>('k')), ('songs', 'place'), reason: 'two boxes');
      await flushBox(GetStorage(StorageService.queueBox));
      await flushBox(GetStorage(StorageService.queuePlaceBox));
    });
  });
}
