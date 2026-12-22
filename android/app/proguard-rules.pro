# youtubedl-android unpacks Python/FFmpeg with commons-compress, whose
# ExtraFieldUtils creates every ZIP extra-field class by reflection. Without
# this, R8 strips their constructors and the first unpack on a fresh install
# fails (ExceptionInInitializerError, then NoClassDefFoundError).
-keepclassmembers class org.apache.commons.compress.archivers.zip.** { public <init>(); }

# YtDlpBridge reads the running processes and points the library at the compiled yt-dlp, both by field name.
-keepclassmembers class com.yausername.youtubedl_android.YoutubeDL {
    private static java.io.File ytdlpPath;
    private static java.util.Map idProcessMap;
}
