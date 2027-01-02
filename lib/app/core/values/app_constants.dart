abstract class AppConstants {
  static const appName = 'Toomu';

  // Notifications
  static const playbackChannelId = 'io.github.toomu.playback';
  static const playbackChannelName = 'Music playback';

  // Downloads
  static const defaultMaxConcurrentDownloads = 2;
  static const defaultConnectionsPerDownload = 8;
  static const downloadFolderName = 'Toomu';

  /// Static JSON file with remotely tunable settings (client order, sites,
  /// feed categories…), e.g. a raw GitHub URL. No server needed; null keeps
  /// the built-in defaults. See `remote_config.example.json`.
  static const String? remoteConfigUrl = null;

  static const githubRepo = 'sajjadhossainshohag/toomu';

  /// Crash relay and user count (`tool/crash-relay`, a Cloudflare Worker: /report stores crashes
  /// in D1, /ping counts users). No trailing slash. Empty: nothing is sent.
  static const relayUrl = 'https://toomu-crash-relay.sajjadhossainshohagbd.workers.dev';

  /// Sent as X-Toomu-Key. Not a secret (it ships in the app): it only keeps random traffic off the relay.
  static const crashReportKey = 'toomu-ec11073bba3ceb97e13b7ff5';

  // GitHub redirects /releases/latest/download/<file> to that file in the newest release.
  static String latestDownload({required bool windows}) =>
      'https://github.com/$githubRepo/releases/latest/download/${windows ? 'toomu-windows-setup.exe' : 'toomu-arm64-v8a.apk'}';

  /// Ad filters (Adblock Plus syntax), the main list AdBlock uses.
  /// Toomu's official YouTube channel (Settings → About).
  static const youtubeChannelUrl = 'https://www.youtube.com/@toomuapp';
  static const easylistUrl = 'https://easylist.to/easylist/easylist.txt';
  static const blocklistUrl = 'https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/gambling/hosts';

  // Storage keys
  static const kDownloadTasks = 'download_tasks';
  static const kThemeMode = 'theme_mode';
  static const kMaxConcurrent = 'max_concurrent_downloads';
  static const kConnections = 'connections_per_download';
  static const kFavorites = 'favorite_track_ids';
  static const kAudioQueue = 'audio_queue';
  static const kAudioQueuePlace = 'audio_queue_place';
  static const kEqualizerEnabled = 'eq_enabled';
  static const kEqualizerGains = 'eq_gains';
  static const kSearchHistory = 'yt_search_history';
  static const kWatchHistory = 'yt_watch_history';
  static const kWatchLater = 'yt_watch_later';
  static const kRemoteConfig = 'remote_config_cache';
  static const kFeedCache = 'home_feed_cache';

  /// Searches the last "For you" feed mixed; the next one picks others.
  static const kFeedTopics = 'home_feed_topics';

  /// The account's categories the last signed-in Home mixed in; the next one picks others.
  static const kHomeMixTopics = 'home_mix_topics';
  static const kBubbleEnabled = 'floating_button_enabled';
  static const kVideoBackgroundPlay = 'video_background_play';
  static const kVideoAutoPip = 'video_auto_pip';
  static const kVideoAutoplayNext = 'video_autoplay_next';
  /// Earlier switch (Settings → Video player → Hardware decoding); read once to carry its "off" over.
  static const kVideoHardwareDecoding = 'video_hardware_decoding';
  static const kDecoderCrashedOn = 'video_decoder_crashed_on';
  static const kDecoderSwitch = 'video_decoder_switch';
  static const kDecoderRetried = 'video_decoder_retried';
  static const kCaptureMedia = 'browser_capture_media';
  static const kClipboardLinks = 'clipboard_links';
  static const kUsagePingDay = 'usage_ping_day';
  static const kBlockRedirects = 'browser_block_redirects';
  static const kBlockAds = 'browser_block_ads';
  static const kAdsAllowedSites = 'browser_ads_allowed_sites';
  static const kUpdateCheckedAt = 'update_checked_at';
  static const kBubbleNowPlayingAsked = 'floating_button_now_playing_asked';
  static const kYtdlpUpdatedAt = 'ytdlp_updated_at';

  /// Quality last picked in the player for YouTube streams (720, 1080…).
  static const kStreamQuality = 'stream_quality';

  /// The video player's aspect (VideoFit.name) and pinch zoom (1..4), kept between videos.
  static const kVideoFit = 'video_fit';
  static const kVideoZoom = 'video_zoom';
  static const kDownloadQuality = 'download_quality';

  /// Data saver: Auto / Always / Off (DataSaverMode.name).
  static const kDataSaverMode = 'data_saver_mode';

  /// Data saver: the data meter (DataMeter.toJson).
  static const kDataMeter = 'data_meter';

  /// Data saver: {build, av1, vp9, avc} — the phone's hardware video decoders, asked once per system build.
  static const kHardwareDecoders = 'video_hardware_decoders';
}
