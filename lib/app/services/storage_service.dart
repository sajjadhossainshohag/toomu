import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';

/// Key-value persistence. Wrapped so it can be replaced (Hive, Isar…) later.
class StorageService extends GetxService {
  StorageService([GetStorage? box]) : _box = box ?? GetStorage();

  static StorageService get to => Get.find();
  static StorageService get logs => Get.find(tag: logsBox);
  static StorageService get downloads => Get.find(tag: downloadsBox);
  static StorageService get positions => Get.find(tag: positionsBox);
  static StorageService get positionNow =>
      Get.isRegistered<StorageService>(tag: positionNowBox) ? Get.find(tag: positionNowBox) : positions;
  static StorageService get dataMeter => Get.find(tag: dataMeterBox);
  static StorageService get queue => Get.find(tag: queueBox);
  static StorageService get browser => Get.find(tag: browserBox);

  static const logsBox = 'logs';
  static const downloadsBox = 'downloads';
  static const positionsBox = 'positions';

  /// The video playing now ([VideoResumeRepository.tick]): saved every few seconds, so a file of one entry.
  static const positionNowBox = 'position_now';
  static const dataMeterBox = 'data_meter';

  /// The music player's queue (thousands of songs after "Play all") and, apart from it, the song and second it was
  /// left at. Both opened after the first frame ([openQueue]).
  static const queueBox = 'queue';
  static const queuePlaceBox = 'queue_place';
  static const browserBox = 'browser';

  /// Browser history: opened when the browser first needs it, not at start-up.
  static const historyBox = 'browser_history';

  static Future<void> init() => Future.wait([
        GetStorage.init(),
        // GetStorage rewrites a box's whole file on every write: data written
        // often gets a file of its own instead of rewriting everything else.
        // downloadsBox, queueBox: opened after the first frame (AppServices._openDownloads, openQueue).
        for (final box in [logsBox, positionsBox, positionNowBox, dataMeterBox, browserBox]) GetStorage.init(box),
      ]);

  /// The music queue's boxes, opened on first use.
  static Future<({StorageService tracks, StorageService place})> openQueue() async {
    Future<StorageService> open(String box) async {
      if (!Get.isRegistered<StorageService>(tag: box)) {
        await GetStorage.init(box);
        if (!Get.isRegistered<StorageService>(tag: box)) {
          Get.put(StorageService(GetStorage(box)), tag: box, permanent: true);
        }
      }
      // <StorageService> spelled out: an async function's return context (FutureOr) would be looked up otherwise.
      return Get.find<StorageService>(tag: box);
    }

    return (tracks: await open(queueBox), place: await open(queuePlaceBox));
  }

  final GetStorage _box;

  T? read<T>(String key) => _box.read<T>(key);

  Future<void> write(String key, dynamic value) => _box.write(key, value);

  Future<void> remove(String key) => _box.remove(key);

  StorageService split(GetStorage target, String key) {
    final moved = StorageService(target);
    final old = read<dynamic>(key);
    if (old == null) return moved;
    // GetStorage's write future completes before the file is written, so the
    // old copy goes only on a later launch, once the new box has it on disk.
    if (moved.read<dynamic>(key) == null) {
      moved.write(key, old);
    } else {
      remove(key);
    }
    return moved;
  }
}
