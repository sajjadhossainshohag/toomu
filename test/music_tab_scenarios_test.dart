import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:toomu/app/core/utils/host_os.dart';
import 'package:toomu/app/data/models/track.dart';
import 'package:toomu/app/data/providers/local_music_provider.dart';
import 'package:toomu/app/modules/music/controllers/music_controller.dart';
import 'package:toomu/app/modules/music/views/music_view.dart';
import 'package:toomu/app/services/audio_player_service.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/permission_service.dart';
import 'package:toomu/app/services/storage_service.dart';

import 'support/fake_just_audio.dart';
import 'support/temp_storage.dart';

/// The Music tab as people use it: songs sorted and searched, albums and folders, favourites, playing from an
/// album, deleting songs. The phone's music library is [_Library]; its player [FakeJustAudio].

/// The phone's music library: [songs] as MediaStore lists them; [delete] removes the files the person allows.
class _Library extends LocalMusicProvider {
  _Library(this.songsOnPhone);

  final List<Track> songsOnPhone;
  bool allow = true;

  @override
  Future<List<Track>> songs() async => [...songsOnPhone];

  @override
  Future<bool> delete(List<int> ids) async {
    if (!allow) return false;
    for (final t in songsOnPhone.where((t) => ids.contains(t.localSongId))) {
      File(t.path!).deleteSync();
    }
    songsOnPhone.removeWhere((t) => ids.contains(t.localSongId));
    return true;
  }
}

/// The download list: a deleted song's row goes too.
class _Downloads extends DownloadService {
  final forgotten = <String>[];

  @override
  Future<void> forgetFile(String path) async => forgotten.add(path);
}

class _Allowed extends PermissionService {
  @override
  Future<bool> requestAudio() async => true;
}

void main() {
  late Directory dir;
  late FakeJustAudio phone;
  var n = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));
  setUp(() => JustAudioPlatform.instance = phone = FakeJustAudio());

  var ids = 0;

  /// A song file on the phone, as MediaStore reports it.
  Track song(String title, {String folder = '/storage/emulated/0/Music', String? album, int? added, int secs = 200}) {
    final id = ++ids;
    final file = File('${dir.path}$folder/$title.mp3')..createSync(recursive: true);
    return Track.fromMediaStore({
      'id': id,
      'title': title,
      'path': file.path,
      'uri': Uri.file(file.path).toString(),
      'album': album,
      'duration': secs * 1000,
      'dateAdded': added ?? id,
    });
  }

  Future<(MusicController, _Library)> musicTab(List<Track> songs) async {
    Get.testMode = true;
    Get.put(StorageService(await tempBox('mt_main_${n++}', dir)));
    Get.put(StorageService(await tempBox('mt_queue_${n++}', dir)), tag: StorageService.queueBox);
    Get.put<PermissionService>(_Allowed());
    Get.put<DownloadService>(_Downloads());
    final audio = Get.put(AudioPlayerService());
    final library = _Library(songs);
    MusicController.newProvider = () => library;
    final c = Get.put(MusicController());
    await c.load();
    addTearDown(() async {
      if (audio.hasPlayer) await audio.player.dispose();
      Get.reset();
    });
    return (c, library);
  }

  Future<void> searchFor(WidgetTester? t, MusicController c, String q) async {
    c.query.value = q;
    await Future<void>.delayed(const Duration(milliseconds: 260));
  }

  // Widget tests first: a plain test's controller leaves its after-the-first-frame load waiting for a frame.
  testWidgets('Audio Bridge is in the Music tab on Android and Windows', (tester) async {
    addTearDown(() => HostOs.override = null);
    await tester.runAsync(() async {
      await musicTab([song('One')]);
      for (final os in ['android', 'windows', 'linux']) {
        HostOs.override = os;
        await tester.pumpWidget(GetMaterialApp(key: ValueKey(os), home: const Scaffold(body: MusicView())));
        expect(find.byTooltip('Audio Bridge'), os == 'linux' ? findsNothing : findsOneWidget);
      }
    });
  });

  group('favourites and deleting', () {
    testWidgets('a delete the phone refuses keeps the song in the list', (tester) async {
      await tester.runAsync(() async {
        final (c, library) = await musicTab([song('Keep me')]);
        library.allow = false;
        await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
        final deleting = c.delete([c.songs.single]);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete').last);
        await tester.pumpAndSettle();
        expect(await deleting, isFalse);
        expect(c.songs.single.title, 'Keep me');
      });
    });

    testWidgets('deleting the song that plays: it leaves the list, the player goes on, its favourite goes',
        (tester) async {
      await tester.runAsync(() async {
        final (c, library) = await musicTab([song('One'), song('Two'), song('Three')]);
        await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
        final one = c.songs.firstWhere((t) => t.title == 'One');
        c.toggleFavorite(one);
        await c.audio.playTracks(c.songs, index: 0);
        await _until(() => c.audio.current?.title == 'One', 'One plays');
        final deleting = c.delete([one]);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete').last);
        await tester.pumpAndSettle();
        expect(await deleting, isTrue);
        expect(c.songs.map((t) => t.title), isNot(contains('One')));
        expect(c.favorites, isEmpty);
        expect(library.songsOnPhone.length, 2);
        expect((DownloadService.to as _Downloads).forgotten, [one.path]);
        await _until(() => c.audio.current?.title == 'Three', 'the next song plays (by title: Three)');
      });
    });
  });

  group('songs', () {
    test('sorted by title whatever the capitals, by newest, by longest', () async {
      final (c, _) = await musicTab([
        song('kesariya', added: 3, secs: 260),
        song('Apna Bana Le', added: 1, secs: 240),
        song('Tum Hi Ho', added: 2, secs: 300),
      ]);
      expect(c.songs.map((t) => t.title), ['Apna Bana Le', 'kesariya', 'Tum Hi Ho']);
      c.sort.value = SongSort.recent;
      expect(c.songs.map((t) => t.title), ['kesariya', 'Tum Hi Ho', 'Apna Bana Le']);
      c.sort.value = SongSort.duration;
      expect(c.songs.map((t) => t.title), ['Tum Hi Ho', 'kesariya', 'Apna Bana Le']);
    });

    test('numbered songs and albums come in order (Track 2 before Track 10)', () async {
      final (c, _) = await musicTab([
        for (final n in [10, 2, 1]) song('Track $n', album: 'Volume $n'),
      ]);
      expect(c.songs.map((t) => t.title), ['Track 1', 'Track 2', 'Track 10']);
      expect(c.albums.map((a) => a.title), ['Volume 1', 'Volume 2', 'Volume 10']);
    });

    test('a search narrows every tab, and clearing it brings everything back', () async {
      final (c, _) = await musicTab([
        song('Tum Hi Ho', album: 'Aashiqui 2'),
        song('Sun Raha Hai', album: 'Aashiqui 2'),
        song('Kesariya', album: 'Brahmastra'),
      ]);
      c.toggleFavorite(c.songs.firstWhere((t) => t.title == 'Kesariya'));
      await searchFor(null, c, 'aashiqui');
      expect(c.songs.map((t) => t.title), ['Sun Raha Hai', 'Tum Hi Ho']);
      expect(c.albums.map((a) => a.title), ['Aashiqui 2']);
      expect(c.favorites, isEmpty);
      await searchFor(null, c, '');
      expect(c.songs.length, 3);
      expect(c.favorites.single.title, 'Kesariya');
    });

    test('tapping the third song of an album plays the album from that song', () async {
      final (c, _) = await musicTab([
        for (final t in ['A1', 'A2', 'A3', 'A4']) song(t, album: 'Album'),
        song('Other', album: 'Else'),
      ]);
      final album = c.albums.firstWhere((a) => a.title == 'Album');
      c.play(album.tracks, album.tracks[2]);
      await _until(() => c.audio.current?.title == 'A3', 'A3 plays');
      expect(c.audio.queue.map((t) => t.title), ['A1', 'A2', 'A3', 'A4']);
      expect(phone.player!.uris.length, 4);
    });
  });

  group('albums and folders', () {
    test('songs without an album tag are under "Unknown album", not "<unknown>"', () async {
      final (c, _) = await musicTab([
        song('Voice note', album: '<unknown>'),
        song('Ringtone', album: ''),
        song('Tagged', album: 'Real album'),
      ]);
      expect(c.albums.map((a) => a.title), ['Real album', 'Unknown album']);
      expect(c.albums.last.tracks.length, 2);
    });

    test('two folders with the same name in different places stay two folders', () async {
      final (c, _) = await musicTab([
        song('On the phone', folder: '/storage/emulated/0/Music'),
        song('On the SD card', folder: '/storage/1A2B-3C4D/Music'),
      ]);
      expect(c.folders.length, 2, reason: 'the phone\'s Music and the SD card\'s Music were joined into one');
      for (final f in c.folders) {
        expect(f.tracks.length, 1);
        expect(f.subtitle, contains(f.tracks.single.folder!));
      }
    });

    test('a folder shows its songs\' count and where it is', () async {
      final (c, _) = await musicTab([
        song('a', folder: '/storage/emulated/0/WhatsApp/Media/WhatsApp Audio'),
        song('b', folder: '/storage/emulated/0/WhatsApp/Media/WhatsApp Audio'),
      ]);
      final f = c.folders.single;
      expect(f.title, 'WhatsApp Audio');
      expect(f.subtitle, endsWith('• 2 songs'));
    });
  });

}

Future<void> _until(bool Function() ok, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 3));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting until $what');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
