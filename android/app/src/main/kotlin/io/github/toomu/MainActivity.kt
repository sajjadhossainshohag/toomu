package io.github.toomu

import android.app.PictureInPictureParams
import android.app.RecoverableSecurityException
import android.app.RemoteAction
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.util.Rational
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.IntentFilter
import android.hardware.display.DisplayManager
import android.os.PowerManager
import android.view.Display
import android.content.ContentUris
import android.content.Intent
import android.net.Uri
import android.os.SystemClock
import android.provider.Settings
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Size
import android.view.OrientationEventListener
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.WindowManager
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.embedding.android.FlutterTextureView
import io.flutter.embedding.android.FlutterView
import com.ryanheise.audioservice.AudioServiceFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.github.toomu.audiobridge.AudioBridgeChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

// audio_service's activity keeps the Flutter engine alive for background playback; its Fragment variant
// because local_auth's fingerprint prompt (private folder) needs a FragmentActivity.
class MainActivity : AudioServiceFragmentActivity() {

    // audio_service keeps the Flutter engine (and queued downloads) running
    // after the activity is destroyed, so these live as long as the process.
    companion object {
        private val io = Executors.newFixedThreadPool(3)
        private var ytDlp: YtDlpBridge? = null
        private var ytDlpEngine: FlutterEngine? = null

        // The data saver's network callback feeds the Dart side's one subscription to its events, which lives as
        // long as the engine: a bridge made again for a new activity would never be listened to.
        private var dataSaver: DataSaverBridge? = null
        private var dataSaverEngine: FlutterEngine? = null
    }

    private val main = Handler(Looper.getMainLooper())

    // ------------------------------------------------------------ player orientation

    private var followingPhone = false

    /** Auto-rotate switched while the player follows the phone. */
    private val autoRotateSetting = object : ContentObserver(main) {
        override fun onChange(selfChange: Boolean) {
            if (followingPhone) applyFollow()
        }
    }

    private fun autoRotateOn() =
        Settings.System.getInt(contentResolver, Settings.System.ACCELEROMETER_ROTATION, 0) == 1

    private fun applyFollow(): Boolean {
        val auto = autoRotateOn()
        val lock = lockedLandscape
        requestedOrientation = if (lock != null) PlayerOrientation.locked(lock) else PlayerOrientation.forAutoRotate(auto)
        return auto
    }

    /** The rotate button's choice, held until the phone is turned the same way (null: none). */
    private var lockedLandscape: Boolean? = null

    private val phoneTurns by lazy {
        object : OrientationEventListener(this) {
            override fun onOrientationChanged(degrees: Int) {
                val lock = lockedLandscape ?: return disable()
                if (!PlayerOrientation.releasesLock(lock, degrees, autoRotateOn())) return
                lockedLandscape = null
                disable()
                if (followingPhone) applyFollow()
            }
        }
    }

    /** The rotate button: turns the screen now, follows the phone again once it is held that way. */
    private fun rotateTo(landscape: Boolean) {
        lockedLandscape = landscape
        if (!followingPhone) followPhone(true) else applyFollow()
        if (phoneTurns.canDetectOrientation()) phoneTurns.enable()
        checkFlutterFillsWindow(0)
    }

    private fun releaseLock() {
        lockedLandscape = null
        phoneTurns.disable()
    }

    /** Returns whether auto-rotate is on (null when stopping). */
    private fun followPhone(on: Boolean): Boolean? {
        if (on == followingPhone) return if (on) applyFollow() else null
        followingPhone = on
        window.attributes = window.attributes.also {
            it.rotationAnimation = PlayerOrientation.rotationAnimation(Build.VERSION.SDK_INT, playerOpen = on)
        }
        val uri = Settings.System.getUriFor(Settings.System.ACCELEROMETER_ROTATION)
        return if (on) {
            contentResolver.registerContentObserver(uri, false, autoRotateSetting)
            applyFollow()
        } else {
            contentResolver.unregisterContentObserver(autoRotateSetting)
            releaseLock()
            null
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Full-screen landscape video: Android 9-14's default mode keeps the window out of the camera
        // cutout, a black band down one side (Realme and other punch-hole phones). Short edges lets
        // Flutter draw there; the player's controls already stay inside SafeArea. Android 15+ does this
        // itself for apps targeting it.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.also {
                it.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        applyDisplayRate()
    }

    // ------------------------------------------------------------ display refresh rate

    private var diagnosticsChannel: MethodChannel? = null
    private var sentRate = 0f

    /**
     * The frame rate of the video playing full screen (the player sends it while it plays, null otherwise): the
     * screen then runs at a rate that suits it instead of the fastest ([DisplayRate.pick]).
     */
    private var videoFps: Float? = null

    /** The last "[Display] …" line (Dart reads the first one; later changes are sent to its log). */
    private var displayLine: String? = null

    private fun currentDisplay(): android.view.Display? = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display else @Suppress("DEPRECATION") windowManager.defaultDisplay
    }.getOrNull()

    private fun Display.Mode.toRate() = DisplayRate.Mode(modeId, physicalWidth, physicalHeight, refreshRate)

    /** The fastest mode at the screen's resolution (see [DisplayRate]); the system's choice on battery saver. */
    private fun applyDisplayRate() {
        val d = currentDisplay() ?: return
        val modes = d.supportedModes.map { it.toRate() }
        val current = d.mode.toRate()
        val powerSave = (getSystemService(POWER_SERVICE) as PowerManager).isPowerSaveMode
        val inPip = isInPictureInPictureMode
        val picked = DisplayRate.pick(modes, current, powerSave, inPip, videoFps)
        val id = picked?.id ?: 0
        if (window.attributes.preferredDisplayModeId != id) {
            window.attributes = window.attributes.also { it.preferredDisplayModeId = id }
        }
        if (inPip) return // the log line stays the full-screen one
        val line = DisplayRate.line(modes, current, picked, powerSave, videoFps)
        if (line != displayLine) {
            if (displayLine != null) videoChannel?.invokeMethod("log", line)
            displayLine = line
        }
    }

    /** A resolution switched in the phone's settings, or another screen (foldables): asked again. */
    private val displayChanges = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {}
        override fun onDisplayRemoved(displayId: Int) {}
        override fun onDisplayChanged(displayId: Int) {
            val d = currentDisplay() ?: return
            if (displayId != d.displayId) return
            applyDisplayRate()
            // The frame budget of "[Perf]" follows the rate the screen runs at now.
            val hz = d.refreshRate
            if (hz != sentRate) {
                sentRate = hz
                diagnosticsChannel?.invokeMethod("displayRate", hz.toDouble())
            }
        }
    }

    private val powerSaveChanges = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) = applyDisplayRate()
    }

    override fun onResume() {
        super.onResume()
        applyDisplayRate()
        (getSystemService(DISPLAY_SERVICE) as DisplayManager).registerDisplayListener(displayChanges, main)
        // Android 14+ throws on a receiver without an export flag unless every action is a protected
        // broadcast; not exported still gets the system's broadcasts, so it is said either way.
        val powerSave = IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(powerSaveChanges, powerSave, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(powerSaveChanges, powerSave)
        }
    }

    override fun onPause() {
        (getSystemService(DISPLAY_SERVICE) as DisplayManager).unregisterDisplayListener(displayChanges)
        runCatching { unregisterReceiver(powerSaveChanges) }
        super.onPause()
    }

    private var intents: MethodChannel? = null

    // ---------------------------------------------------- picture-in-picture

    private var videoChannel: MethodChannel? = null

    /** Enter PiP when the user leaves the app (set while a video plays). */
    private var pipAutoEnter = false
    private var pipAspect = Rational(16, 9)
    private var pipPlaying = true

    private fun pipSupported() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
        packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun updatePipParams(call: io.flutter.plugin.common.MethodCall) {
        val w = call.argument<Int>("width") ?: 16
        val h = call.argument<Int>("height") ?: 9
        // Android only accepts ratios between 1:2.39 and 2.39:1.
        val ratio = (w.toFloat() / h.coerceAtLeast(1)).coerceIn(0.42f, 2.39f)
        pipAspect = Rational((ratio * 1000).toInt(), 1000)
        pipPlaying = call.argument<Boolean>("playing") ?: true
        pipAutoEnter = call.argument<Boolean>("autoEnter") ?: false
        if (pipSupported()) {
            try {
                setPictureInPictureParams(buildPipParams())
            } catch (_: Exception) {}
        }
    }

    private fun buildPipParams(): PictureInPictureParams {
        fun action(icon: Int, title: String, act: String, code: Int) = RemoteAction(
            Icon.createWithResource(this, icon), title, title, VideoMediaBridge.pending(this, act, code)
        )
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(pipAspect)
            .setActions(listOf(
                action(android.R.drawable.ic_media_rew, "Back 10 s", VideoMediaBridge.ACTION_REWIND, 21),
                if (pipPlaying) action(android.R.drawable.ic_media_pause, "Pause", VideoMediaBridge.ACTION_PLAY_PAUSE, 22)
                else action(android.R.drawable.ic_media_play, "Play", VideoMediaBridge.ACTION_PLAY_PAUSE, 22),
                action(android.R.drawable.ic_media_ff, "Forward 10 s", VideoMediaBridge.ACTION_FORWARD, 23),
            ))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(pipAutoEnter) // Android 12+: smooth enter on Home
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun enterPip(): Boolean {
        if (!pipSupported()) return false
        return try {
            enterPictureInPictureMode(buildPipParams())
        } catch (_: Exception) {
            false
        }
    }

    /** Android 8–11: no auto-enter flag, so enter PiP when the user leaves. */
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (pipAutoEnter && Build.VERSION.SDK_INT in Build.VERSION_CODES.O until Build.VERSION_CODES.S) enterPip()
    }

    /**
     * Flutter's late old-size frame after a turn (see [relayout]) is undone in the same frame, before it is
     * drawn: the delayed check alone left the old layout on screen for ~300 ms, then a black flash while
     * the surface resized (seen frame by frame on the emulator).
     */
    private var flutterView: View? = null
    private var flutterSize = 0L

    private val atOnce = ViewTreeObserver.OnPreDrawListener {
        val content = findViewById<View>(android.R.id.content)
        val flutter = flutterView?.takeIf { it.isAttachedToWindow } ?: content?.let { flutterViewIn(it) }?.also { flutterView = it }
        if (flutter != null && flutter.width > 0) {
            var resend = false
            // FlutterView resized: send the size again now, in case Flutter dropped it.
            val size = (flutter.width.toLong() shl 32) or flutter.height.toLong()
            if (size != flutterSize) {
                flutterSize = size
                resend = true
            }
            for (s in renderSurfacesIn(flutter)) {
                val params = s.layoutParams ?: continue
                if (!StaleLayout.paramsPinned(params.width, params.height)) continue
                params.width = ViewGroup.LayoutParams.MATCH_PARENT
                params.height = ViewGroup.LayoutParams.MATCH_PARENT
                s.layoutParams = params
                resend = true
            }
            if (resend) flutter.requestApplyInsets()
        }
        true
    }

    override fun onPostCreate(savedInstanceState: Bundle?) {
        super.onPostCreate(savedInstanceState)
        window.decorView.viewTreeObserver.addOnPreDrawListener(atOnce)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        checkFlutterFillsWindow(0)
    }

    /** The window's real size (0x0 before Android 11, where only the orientation is checked). */
    private fun windowBounds(): Pair<Int, Int> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return 0 to 0
        val b = windowManager.currentWindowMetrics.bounds
        return b.width() to b.height()
    }

    private val checkDelays = longArrayOf(300, 300, 400, 600, 1000)
    private var checkRun = 0

    /**
     * After a turn, some phones left Flutter's view at its old size (see [StaleLayout]); lays it
     * out again, checking a few times as the window settles. A newer turn replaces older checks.
     */
    private fun checkFlutterFillsWindow(attempt: Int, run: Int = ++checkRun) {
        val content = findViewById<View>(android.R.id.content) ?: return
        content.postDelayed({
            if (run != checkRun) return@postDelayed
            // PiP / split screen: the view is meant to differ from the phone's window; no checks, no retries.
            if (!StaleLayout.shouldCheck(isInPictureInPictureMode, isInMultiWindowMode)) return@postDelayed
            val flutter = flutterViewIn(content) ?: return@postDelayed
            val (ww, wh) = windowBounds()
            val landscape = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
            val viewStale = StaleLayout.needsLayout(flutter.width, flutter.height, ww, wh, landscape)
            // Flutter's Android layer can drop the new size after a turn (see relayout): it is sent again once per
            // turn, whatever the sizes look like. The same size again changes nothing.
            if (attempt == 0) flutter.requestApplyInsets()
            val surfaces = renderSurfacesIn(flutter).filter {
                StaleLayout.surfaceNeedsLayout(it.width, it.height, flutter.width, flutter.height)
            }
            if (viewStale || surfaces.isNotEmpty()) {
                videoChannel?.invokeMethod(
                    "log",
                    "[Screen] Flutter view ${flutter.width}x${flutter.height}" +
                        surfaces.joinToString("") {
                            ", surface ${it.width}x${it.height} (params ${it.layoutParams?.width}x${it.layoutParams?.height}, " +
                                "measured ${it.measuredWidth}x${it.measuredHeight}, layout asked ${it.isLayoutRequested})"
                        } +
                        ", window ${ww}x$wh, ${if (landscape) "landscape" else "portrait"} after turning: laid out again (try ${attempt + 1})",
                )
                relayout(flutter, surfaces, viewStale, attempt)
            }
            if (attempt + 1 < checkDelays.size) checkFlutterFillsWindow(attempt + 1, run)
        }, checkDelays[attempt])
    }

    /**
     * Flutter (3.41, still so in 3.50) after a turn: a frame still drawn at the old size reports that size (FlutterView's
     * FlutterUiResizeListener.resizeEngineView), which pins the surface's layout params to it and makes
     * FlutterView skip sending the next real size to Dart ("Resize was in response to the engine resizing the
     * view"). So the surface is set back to fill the view and the size is sent again (insets applied =
     * FlutterView sends its metrics); a layout pass alone never helped. Seen on the emulator; the Realme
     * half-screen picture looks the same.
     */
    private fun relayout(flutter: View, surfaces: List<View>, viewStale: Boolean, attempt: Int) {
        for (s in surfaces) {
            val params = s.layoutParams
            if (params != null && StaleLayout.paramsPinned(params.width, params.height)) {
                params.width = ViewGroup.LayoutParams.MATCH_PARENT
                params.height = ViewGroup.LayoutParams.MATCH_PARENT
                s.layoutParams = params
            }
            s.forceLayout()
        }
        var v: View? = flutter
        while (v != null) {
            v.forceLayout()
            v = v.parent as? View
        }
        window.decorView.requestLayout()
        flutter.requestApplyInsets()
        // The view itself still the old size after a layout pass: have the window manager lay the window out again.
        if (viewStale && attempt >= 1) window.attributes = window.attributes
    }

    /** What Flutter draws into; FlutterView's other children (platform views) have their own sizes. */
    private fun renderSurfacesIn(flutter: View): List<View> {
        val group = flutter as? ViewGroup ?: return emptyList()
        return (0 until group.childCount).map { group.getChildAt(it) }
            .filter { it is FlutterSurfaceView || it is FlutterTextureView }
    }

    private fun flutterViewIn(v: View): View? {
        if (v is FlutterView) return v
        if (v is ViewGroup) {
            for (i in 0 until v.childCount) flutterViewIn(v.getChildAt(i))?.let { return it }
        }
        return null
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        if (isInPictureInPictureMode) checkRun++ // drops after-turning checks already waiting
        applyDisplayRate() // PiP hands the rate back to the system; full screen asks for the fastest again
        videoChannel?.invokeMethod("pipChanged", isInPictureInPictureMode)
    }

    /**
     * The screen came back on with the PiP window showing. Flutter hears nothing of it (a PiP activity is
     * started again but never resumed), so the player is told: its picture, turned off while nobody saw it,
     * comes back.
     */
    override fun onStart() {
        super.onStart()
        if (isInPictureInPictureMode) videoChannel?.invokeMethod("pipShown", null)
    }

    /** A share/bubble intent waiting for Dart to ask for it (cold start). */
    private var pendingIntent: Map<String, Any?>? = null

    /** Turns a launching intent into {type, text} for Dart, or null. */
    private fun payloadOf(intent: Intent?): Map<String, Any?>? = when (intent?.action) {
        Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT)?.let { mapOf("type" to "share", "text" to it) }
        Intent.ACTION_VIEW -> intent.dataString?.let { data ->
            // "Open with Toomu" from a file manager → play the video.
            if (intent.type?.startsWith("video/") == true || data.startsWith("content://") || data.startsWith("file://")) {
                mapOf("type" to "video", "uri" to data, "name" to displayNameOf(intent.data))
            } else {
                mapOf("type" to "share", "text" to data)
            }
        }
        DownloadProgressService.ACTION_OPEN_DOWNLOADS -> mapOf("type" to "openDownloads")
        BubbleService.ACTION_BUBBLE_TAP -> mapOf(
            "type" to "bubble",
            "title" to intent.getStringExtra("title"),
            "artist" to intent.getStringExtra("artist"),
            "durationMs" to intent.getLongExtra("durationMs", 0L),
            "mediaId" to intent.getStringExtra("mediaId"),
        )
        else -> null
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val payload = payloadOf(intent) ?: return
        val channel = intents
        if (channel != null) channel.invokeMethod("intent", payload) else pendingIntent = payload
    }

    private var audioBridge: AudioBridgeChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        audioBridge?.dispose()
        audioBridge = AudioBridgeChannel(applicationContext, messenger)
        if (ytDlpEngine !== flutterEngine) {
            ytDlp?.dispose()
            ytDlp = YtDlpBridge(applicationContext, messenger)
            ytDlpEngine = flutterEngine
        }
        // Incognito browser tabs' own WebView profile.
        IncognitoBridge(flutterEngine)
        // Data saver: metered network (and its changes), hardware video decoders.
        if (dataSaverEngine !== flutterEngine) {
            dataSaver?.dispose()
            dataSaver = DataSaverBridge(applicationContext, messenger)
            dataSaverEngine = flutterEngine
        }

        // Links shared to Toomu ("Download with Toomu") and bubble taps.
        pendingIntent = payloadOf(intent)
        intents = MethodChannel(messenger, "toomu/intents").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "initial" -> {
                        result.success(pendingIntent)
                        pendingIntent = null
                    }
                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(messenger, "toomu/clipboard").setMethodCallHandler { call, result ->
            val path = call.argument<String>("path")
            if (call.method != "copyImage" || path == null) return@setMethodCallHandler result.notImplemented()
            try {
                val shown = ImageClipboard.copy(
                    this,
                    java.io.File(path),
                    call.argument<String>("mimeType") ?: "image/*",
                    call.argument<String>("label") ?: "Image",
                )
                result.success(shown)
            } catch (e: Exception) {
                result.error("COPY", e.message, null)
            }
        }

        MethodChannel(messenger, "toomu/update").setMethodCallHandler { call, result ->
            val path = call.argument<String>("path")
            if (call.method != "install" || path == null) return@setMethodCallHandler result.notImplemented()
            io.execute {
                try {
                    UpdateReceiver.install(applicationContext, path)
                    main.post { result.success(null) }
                } catch (e: Exception) {
                    main.post { result.error("UPDATE", e.toString(), null) }
                }
            }
        }

        // Download progress notification (+ keeps downloads alive in background).
        MethodChannel(messenger, "toomu/download_notify").also { ch ->
            DownloadProgressService.listener = { action -> ch.invokeMethod("action", action) }
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "update" -> {
                        @Suppress("UNCHECKED_CAST")
                        val items = (call.argument<List<Map<String, Any?>>>("items") ?: emptyList()).map {
                            DownloadProgressService.Item(
                                id = it["id"] as? String ?: "",
                                title = it["title"] as? String ?: "",
                                thumb = it["thumb"] as? String,
                                progress = (it["progress"] as? Number)?.toInt() ?: -1,
                                status = it["status"] as? String ?: "",
                                kind = it["kind"] as? String ?: "",
                            )
                        }
                        DownloadProgressService.snapshot = DownloadProgressService.Snapshot(
                            title = call.argument<String>("title") ?: "Downloading",
                            text = call.argument<String>("text") ?: "",
                            progress = call.argument<Int>("progress") ?: -1,
                            items = items,
                        )
                        if (DownloadProgressService.running) {
                            DownloadProgressService.render(this)
                        } else {
                            val i = Intent(this, DownloadProgressService::class.java)
                            try {
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(i) else startService(i)
                            } catch (_: Exception) {
                                // Not allowed from the background right now; next tick retries.
                            }
                        }
                        result.success(null)
                    }
                    "stop" -> {
                        DownloadProgressService.snapshot = null
                        DownloadProgressService.clearCards(this)
                        // A service that hasn't reached startForeground yet must not be
                        // stopped (Android crashes the app); it stops itself instead.
                        if (DownloadProgressService.running) {
                            stopService(Intent(this, DownloadProgressService::class.java))
                        }
                        result.success(null)
                    }
                    "finished" -> {
                        DownloadProgressService.postFinished(
                            this,
                            call.argument<String>("id") ?: "0",
                            call.argument<String>("title") ?: "",
                            call.argument<String>("thumb"),
                            call.argument<String>("kind"),
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // Video player: picture-in-picture + background play.
        videoChannel = MethodChannel(messenger, "toomu/video").also { ch ->
            VideoMediaBridge.listener = { action -> ch.invokeMethod("action", action) }
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "pipSupported" -> result.success(pipSupported())
                    // The player follows the phone (on) or stops before it locks the screen itself (off).
                    "followPhone" -> result.success(followPhone(call.argument<Boolean>("on") == true))
                    // The rotate button on Android: held until the phone is turned that way.
                    "rotateTo" -> {
                        rotateTo(call.argument<Boolean>("landscape") == true)
                        result.success(null)
                    }
                    "clock" -> result.success(
                        mapOf(
                            "elapsed" to SystemClock.elapsedRealtime(),
                            "boot" to runCatching { Settings.Global.getInt(contentResolver, Settings.Global.BOOT_COUNT) }.getOrNull(),
                        ),
                    )
                    "secure" -> {
                        // Keeps the private folder out of the Recents thumbnail and screenshots.
                        if (call.argument<Boolean>("on") == true) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        result.success(null)
                    }
                    "enterPip" -> {
                        updatePipParams(call)
                        result.success(enterPip())
                    }
                    "updatePip" -> {
                        updatePipParams(call)
                        result.success(null)
                    }
                    // The video playing full screen and its frame rate, or null when that ends (see [videoFps]).
                    "videoFrameRate" -> {
                        videoFps = call.argument<Number>("fps")?.toFloat()?.takeIf { it > 0f }
                        applyDisplayRate()
                        result.success(null)
                    }
                    "startBackground", "updateBackground" -> {
                        val old = VideoBackgroundService.state
                        VideoBackgroundService.state = VideoBackgroundService.State(
                            title = call.argument<String>("title") ?: old.title,
                            subtitle = call.argument<String>("subtitle") ?: old.subtitle,
                            playing = call.argument<Boolean>("playing") ?: old.playing,
                            positionMs = call.argument<Number>("position")?.toLong() ?: old.positionMs,
                            durationMs = call.argument<Number>("duration")?.toLong() ?: old.durationMs,
                            speed = call.argument<Number>("speed")?.toFloat() ?: old.speed,
                            hasNext = call.argument<Boolean>("hasNext") ?: old.hasNext,
                            // "art" is only sent when the video changes (null = none).
                            art = if (call.hasArgument("art")) decodeArt(call.argument<ByteArray>("art")) else old.art,
                        )
                        if (VideoBackgroundService.running) {
                            VideoBackgroundService.refresh()
                            result.success(true)
                        } else {
                            val i = Intent(this, VideoBackgroundService::class.java)
                            try {
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(i) else startService(i)
                                result.success(true)
                            } catch (e: Exception) {
                                result.success(false) // e.g. not allowed from background
                            }
                        }
                    }
                    "stopBackground" -> {
                        stopService(Intent(this, VideoBackgroundService::class.java))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // Floating download bubble over YouTube.
        MethodChannel(messenger, "toomu/bubble").setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(mapOf(
                    "overlay" to BubbleService.canDrawOverlays(this),
                    "usage" to BubbleService.hasUsageAccess(this),
                    "running" to BubbleHost.showing,
                    "notifications" to MediaNotificationListener.hasAccess(this),
                ))
                "openNotificationSettings" -> {
                    val component = ComponentName(this, MediaNotificationListener::class.java)
                    val direct = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                            .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME, component.flattenToString())
                    } else null
                    try {
                        startActivity(direct ?: Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    } catch (e: Exception) {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    }
                    result.success(null)
                }
                "openOverlaySettings" -> {
                    startActivity(Intent(
                        Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                        Uri.parse("package:$packageName"),
                    ))
                    result.success(null)
                }
                "openUsageSettings" -> {
                    startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
                    result.success(null)
                }
                "start" -> {
                    BubbleHost.setWanted(this, true)
                    result.success(null)
                }
                "stop" -> {
                    BubbleHost.setWanted(this, false)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        diagnosticsChannel = MethodChannel(messenger, "toomu/diagnostics")
        diagnosticsChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                // Why earlier runs ended (Android 11+): native crashes and the system's kills never reach the
                // app's own log.
                "exitsSince" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                        result.success(emptyList<Map<String, Any?>>())
                    } else {
                        val since = call.argument<Number>("since")?.toLong() ?: 0L
                        val am = getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager
                        val reports = java.io.File(filesDir, "crash_reports")
                        // Off the main thread: a native crash's tombstone is read from a file.
                        io.execute {
                            val exits = runCatching {
                                am.getHistoricalProcessExitReasons(packageName, 0, 5)
                                    .filter { it.timestamp > since }
                                    .map {
                                        val trace = nativeTrace(it)
                                        // Sent like any crash: where a native crash happened is otherwise lost.
                                        if (trace != null) {
                                            runCatching {
                                                CrashFile.writeReport(
                                                    reports,
                                                    "Native crash: ${trace.text()}",
                                                    trace.stack(),
                                                    it.timestamp,
                                                )
                                            }
                                        }
                                        mapOf(
                                            "time" to it.timestamp,
                                            "reason" to it.reason,
                                            "status" to it.status,
                                            "description" to it.description,
                                            "importance" to it.importance,
                                            "rssKb" to it.rss,
                                            "process" to it.processName,
                                            // One crash can come as two records of the same process (HONOR, Android 17).
                                            "pid" to it.pid,
                                            "trace" to trace?.text(),
                                        )
                                    }
                            }.getOrDefault(emptyList())
                            main.post { result.success(exits) }
                        }
                    }
                }
                // The "[Display] 120 Hz" line and the rate the screen runs at now (the frame budget of "[Perf]").
                "display" -> {
                    applyDisplayRate()
                    result.success(mapOf("line" to displayLine, "hz" to currentDisplay()?.refreshRate?.toDouble()))
                }
                // Closes what only Java's garbage collector closes: Flutter 3.41's video texture left each frame's
                // SyncFence (a sync_file descriptor) to it (flutter/flutter#188161, fixed in Flutter 3.44.7), and a
                // movie then ran the app out of files ("status=-24"). Called by the video session when the count
                // climbs; kept as a safety net.
                "collectGarbage" -> {
                    io.execute {
                        runCatching {
                            Runtime.getRuntime().gc()
                            System.runFinalization()
                        }
                        main.post { result.success(null) }
                    }
                }
                // The battery right now, for the video health line's drain: CURRENT_NOW as the phone reports it
                // (µA on most, mA on some, either sign; Long.MIN_VALUE / 0 when unsupported), CHARGE_COUNTER in µAh,
                // the level in %, and whether it is plugged in (then the drain means nothing).
                "battery" -> {
                    val bm = getSystemService(BATTERY_SERVICE) as android.os.BatteryManager
                    val sticky = registerReceiver(null, android.content.IntentFilter(android.content.Intent.ACTION_BATTERY_CHANGED))
                    val plugged = sticky?.getIntExtra(android.os.BatteryManager.EXTRA_PLUGGED, 0) ?: 0
                    result.success(
                        mapOf(
                            "currentNow" to bm.getLongProperty(android.os.BatteryManager.BATTERY_PROPERTY_CURRENT_NOW),
                            "chargeCounter" to bm.getLongProperty(android.os.BatteryManager.BATTERY_PROPERTY_CHARGE_COUNTER),
                            "level" to bm.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY),
                            "plugged" to plugged,
                        ),
                    )
                }
                // What the app's memory is made of, in KB, for the video health line. Android adds up every mapping
                // (tens of ms), so not on the main thread.
                "memory" -> io.execute {
                    val stats = runCatching {
                        android.os.Debug.MemoryInfo().also { android.os.Debug.getMemoryInfo(it) }.memoryStats
                    }.getOrNull()
                    main.post { result.success(stats) }
                }
                "thermal" -> {
                    val pm = getSystemService(POWER_SERVICE) as android.os.PowerManager
                    result.success(if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) pm.currentThermalStatus else -1)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, "toomu/media_scanner").setMethodCallHandler { call, result ->
            when (call.method) {
                "scanFile" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("ARG", "path is required", null)
                    } else {
                        MediaScannerConnection.scanFile(applicationContext, arrayOf(path), null, null)
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Device music library. Every branch replies exactly once, always on
        // the main thread, so it cannot hit "Reply already submitted" crashes.
        MethodChannel(messenger, "toomu/media_library").setMethodCallHandler { call, result ->
            when (call.method) {
                "songs" -> runAsync(result) { querySongs() }
                "delete" -> {
                    val ids = call.argument<List<Number>>("ids")?.map { it.toLong() }
                    if (ids.isNullOrEmpty()) result.error("ARG", "ids are required", null)
                    else deleteMedia(
                        ids,
                        if (call.argument<String>("kind") == "video") MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                        else MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                        result,
                    )
                }
                "deletePaths" -> {
                    val paths = call.argument<List<String>>("paths")
                    if (paths.isNullOrEmpty()) result.error("ARG", "paths are required", null)
                    else io.execute {
                        val uris = runCatching { mediaUrisOf(paths) }.getOrDefault(emptyList())
                        main.post {
                            if (uris.isEmpty()) result.success(false)
                            else deleteUris(uris, result)
                        }
                    }
                }
                "videos" -> runAsync(result) { queryVideos() }
                "videoThumb" -> {
                    val id = (call.argument<Number>("id"))?.toLong()
                    val size = call.argument<Int>("size") ?: 320
                    if (id == null) result.error("ARG", "id is required", null)
                    else runAsync(result) { loadVideoThumb(id, size) }
                }
                "artwork" -> {
                    val id = (call.argument<Number>("id"))?.toLong()
                    val size = call.argument<Int>("size") ?: 200
                    if (id == null) result.error("ARG", "id is required", null)
                    else runAsync(result) { loadArtwork(id, size) }
                }
                else -> result.notImplemented()
            }
        }
    }

    // ------------------------------------------------------------- delete

    private val deleteRequestCode = 4711
    private var pendingDelete: MethodChannel.Result? = null
    private val deleteQueue = ArrayDeque<Uri>()
    /** Android 12+: where a native crash happened, from its tombstone. */
    private fun nativeTrace(exit: android.app.ApplicationExitInfo): Tombstone.Summary? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        // A crash's tombstone may hang on its "stopped by a signal" (SIGABRT/SIGSEGV) record instead.
        if (exit.reason != android.app.ApplicationExitInfo.REASON_CRASH_NATIVE &&
            exit.reason != android.app.ApplicationExitInfo.REASON_SIGNALED) return null
        return runCatching { exit.traceInputStream?.use { Tombstone.summarize(it.readBytes()) } }.getOrNull()
    }

    private var askedUri: Uri? = null
    private val deleteBlocked = mutableListOf<Uri>() // kept across Android 10's one-file-at-a-time dialogs

    private fun deleteMedia(ids: List<Long>, collection: Uri, result: MethodChannel.Result) =
        deleteUris(ids.map { ContentUris.withAppendedId(collection, it) }, result)

    /**
     * MediaStore items of files by path: downloads kept from an earlier install belong to that install,
     * so Toomu can only delete them through MediaStore (with the user's OK).
     */
    private fun mediaUrisOf(paths: List<String>): List<Uri> {
        val files = MediaStore.Files.getContentUri("external")
        val found = mutableListOf<Uri>()
        for (chunk in paths.chunked(50)) {
            val where = "${MediaStore.Files.FileColumns.DATA} IN (${chunk.joinToString(",") { "?" }})"
            contentResolver.query(
                files,
                arrayOf(MediaStore.Files.FileColumns._ID, MediaStore.Files.FileColumns.MEDIA_TYPE),
                where,
                chunk.toTypedArray(),
                null,
            )?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    // Only media: the system's delete request takes no other kind (and other apps' non-media
                    // files aren't visible to Toomu anyway).
                    val collection = when (c.getInt(1)) {
                        MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                        MediaStore.Files.FileColumns.MEDIA_TYPE_AUDIO -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                        else -> null
                    } ?: continue
                    found += ContentUris.withAppendedId(collection, id)
                }
            }
        }
        return found
    }

    private fun deleteUris(uris: List<Uri>, result: MethodChannel.Result) {
        if (pendingDelete != null) {
            result.error("BUSY", "Another delete is waiting for confirmation", null)
            return
        }
        pendingDelete = result
        deleteQueue.clear()
        deleteBlocked.clear()
        deleteQueue.addAll(uris)
        continueDelete()
    }

    private fun continueDelete() {
        val result = pendingDelete ?: return
        // Toomu's own files go directly; other apps' files need the user's OK in a system dialog (Android 10+).
        while (deleteQueue.isNotEmpty()) {
            val uri = deleteQueue.removeFirst()
            try {
                contentResolver.delete(uri, null, null)
            } catch (e: SecurityException) {
                if (Build.VERSION.SDK_INT == Build.VERSION_CODES.Q && e is RecoverableSecurityException) {
                    // Android 10 asks one file at a time: the rest carry on in onActivityResult.
                    askedUri = uri
                    @Suppress("DEPRECATION")
                    startIntentSenderForResult(e.userAction.actionIntent.intentSender, deleteRequestCode, null, 0, 0, 0)
                    return
                }
                deleteBlocked += uri
            }
        }
        if (deleteBlocked.isEmpty()) {
            pendingDelete = null
            result.success(true)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // Android 11+: one system dialog for all of them; it deletes on "Allow".
            val request = MediaStore.createDeleteRequest(contentResolver, deleteBlocked.toList())
            @Suppress("DEPRECATION")
            startIntentSenderForResult(request.intentSender, deleteRequestCode, null, 0, 0, 0)
        } else {
            pendingDelete = null
            deleteBlocked.clear()
            result.error("PERMISSION", "Not allowed to delete this file", null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != deleteRequestCode) return
        val result = pendingDelete ?: return
        val asked = askedUri
        askedUri = null
        if (resultCode != RESULT_OK) {
            pendingDelete = null
            deleteQueue.clear()
            deleteBlocked.clear()
            result.success(false)
        } else if (asked != null) {
            runCatching { contentResolver.delete(asked, null, null) }
            continueDelete()
        } else {
            pendingDelete = null
            deleteBlocked.clear()
            result.success(true)
        }
    }

    private fun runAsync(result: MethodChannel.Result, block: () -> Any?) {
        io.execute {
            try {
                val value = block()
                main.post { result.success(value) }
            } catch (e: SecurityException) {
                main.post { result.error("PERMISSION", e.message, null) }
            } catch (e: Exception) {
                main.post { result.error("ERROR", e.message, null) }
            }
        }
    }

    /** Device videos (MediaStore), newest first. */
    private fun queryVideos(): List<Map<String, Any?>> {
        val uri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        val projection = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.TITLE,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.DATA,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.WIDTH,
            MediaStore.Video.Media.HEIGHT,
            MediaStore.Video.Media.DATE_ADDED,
            MediaStore.Video.Media.BUCKET_DISPLAY_NAME,
        ).let { base ->
            // Phone-camera videos are often stored 1920×1080 with "rotate
            // 90°": the real shape needs the orientation too (Android 10+).
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) base + MediaStore.Video.Media.ORIENTATION else base
        }
        val videos = ArrayList<Map<String, Any?>>()
        contentResolver.query(uri, projection, null, null, "${MediaStore.Video.Media.DATE_ADDED} DESC")?.use { c ->
            fun col(name: String) = c.getColumnIndexOrThrow(name)
            val id = col(MediaStore.Video.Media._ID)
            val name = col(MediaStore.Video.Media.DISPLAY_NAME)
            val title = col(MediaStore.Video.Media.TITLE)
            val duration = col(MediaStore.Video.Media.DURATION)
            val data = col(MediaStore.Video.Media.DATA)
            val size = col(MediaStore.Video.Media.SIZE)
            val width = col(MediaStore.Video.Media.WIDTH)
            val height = col(MediaStore.Video.Media.HEIGHT)
            val added = col(MediaStore.Video.Media.DATE_ADDED)
            val bucket = col(MediaStore.Video.Media.BUCKET_DISPLAY_NAME)
            val orientation = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                c.getColumnIndex(MediaStore.Video.Media.ORIENTATION)
            } else {
                -1
            }
            while (c.moveToNext()) {
                val videoId = c.getLong(id)
                // Shown sideways (rotated 90°/270°): width and height swap.
                val turned = orientation >= 0 && (c.getInt(orientation) == 90 || c.getInt(orientation) == 270)
                videos.add(
                    mapOf(
                        "id" to videoId,
                        "name" to c.getString(name),
                        "title" to c.getString(title),
                        "duration" to c.getLong(duration),
                        "path" to c.getString(data),
                        "size" to c.getLong(size),
                        "width" to c.getInt(if (turned) height else width),
                        "height" to c.getInt(if (turned) width else height),
                        "dateAdded" to c.getLong(added),
                        "folder" to c.getString(bucket),
                        "uri" to ContentUris.withAppendedId(uri, videoId).toString(),
                    )
                )
            }
        }
        return videos
    }

    /** JPEG frame of a video for its list thumbnail. */
    private fun loadVideoThumb(id: Long, size: Int): ByteArray? {
        val uri = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id)
        val bitmap: Bitmap? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                contentResolver.loadThumbnail(uri, Size(size, size * 9 / 16), null)
            } catch (_: Exception) {
                null
            }
        } else {
            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(applicationContext, uri)
                retriever.getFrameAtTime(2_000_000)
            } catch (_: Exception) {
                null
            } finally {
                try { retriever.release() } catch (_: Exception) {}
            }
        }
        bitmap ?: return null
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 80, out)
        return out.toByteArray()
    }

    /** File name of a content:// URI opened from another app. */
    private fun displayNameOf(uri: Uri?): String? {
        uri ?: return null
        if (uri.scheme == "file") return uri.lastPathSegment
        return try {
            contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
        } catch (_: Exception) {
            null
        }
    }

    private fun querySongs(): List<Map<String, Any?>> {
        val uri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.ALBUM_ID,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.DATA,
            MediaStore.Audio.Media.DATE_ADDED,
            MediaStore.Audio.Media.SIZE,
        )
        val selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0 AND ${MediaStore.Audio.Media.DURATION} > 10000"
        val songs = ArrayList<Map<String, Any?>>()
        contentResolver.query(uri, projection, selection, null, "${MediaStore.Audio.Media.TITLE} COLLATE NOCASE ASC")
            ?.use { c ->
                val id = c.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
                val title = c.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
                val artist = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
                val album = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
                val albumId = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
                val duration = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
                val data = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)
                val added = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_ADDED)
                val size = c.getColumnIndexOrThrow(MediaStore.Audio.Media.SIZE)
                while (c.moveToNext()) {
                    val songId = c.getLong(id)
                    songs.add(
                        mapOf(
                            "id" to songId,
                            "title" to (c.getString(title) ?: "Unknown"),
                            "artist" to c.getString(artist),
                            "album" to c.getString(album),
                            "albumId" to c.getLong(albumId),
                            "duration" to c.getLong(duration),
                            "path" to c.getString(data),
                            "dateAdded" to c.getLong(added),
                            "size" to c.getLong(size),
                            "uri" to ContentUris.withAppendedId(uri, songId).toString(),
                        )
                    )
                }
            }
        return songs
    }

    /** JPEG bytes of the song's cover, or null if it has none. */
    private fun loadArtwork(id: Long, size: Int): ByteArray? {
        val uri = ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id)
        val bitmap: Bitmap? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                contentResolver.loadThumbnail(uri, Size(size, size), null)
            } catch (_: Exception) {
                null
            }
        } else {
            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(applicationContext, uri)
                retriever.embeddedPicture?.let { bytes ->
                    val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
                    var sample = 1
                    while (opts.outWidth / (sample * 2) >= size) sample *= 2
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size,
                        BitmapFactory.Options().apply { inSampleSize = sample })
                }
            } catch (_: Exception) {
                null
            } finally {
                try { retriever.release() } catch (_: Exception) {}
            }
        }
        bitmap ?: return null
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 85, out)
        return out.toByteArray()
    }

    override fun onDestroy() {
        audioBridge?.dispose()
        audioBridge = null
        window.decorView.viewTreeObserver.let { if (it.isAlive) it.removeOnPreDrawListener(atOnce) }
        VideoMediaBridge.listener = null
        if (followingPhone) contentResolver.unregisterContentObserver(autoRotateSetting)
        releaseLock()
        stopService(Intent(this, VideoBackgroundService::class.java))
        super.onDestroy()
    }
}
