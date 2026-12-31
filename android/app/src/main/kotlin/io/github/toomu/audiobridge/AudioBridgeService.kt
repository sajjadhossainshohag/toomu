package io.github.toomu.audiobridge

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.content.ContextCompat
import io.github.toomu.MainActivity
import io.github.toomu.R

/** Keeps Audio Bridge playing with Toomu in the background or the screen off, with a notification to end it. */
internal class AudioBridgeService : Service() {
    companion object {
        private const val CHANNEL = "toomu_audio_bridge"
        private const val ID = 7340
        private const val ACTION_DISCONNECT = "io.github.toomu.audiobridge.DISCONNECT"
        private const val ACTION_MUTE = "io.github.toomu.audiobridge.MUTE"

        private var running: AudioBridgeService? = null

        fun start(context: Context) {
            // Refused (Android 12+) only when the app isn't in front, and it is: its button was just pressed.
            runCatching { ContextCompat.startForegroundService(context, Intent(context, AudioBridgeService::class.java)) }
        }

        fun stop(context: Context) {
            // Started a moment ago and not up yet: onStartCommand sees that it is over.
            if (running != null) context.stopService(Intent(context, AudioBridgeService::class.java))
        }

        /** Shows itself again, as the microphone was turned on or off. False when Android doesn't allow it. */
        fun show(): Boolean = running?.let { service -> runCatching { service.show() }.isSuccess } ?: false

        fun refresh() {
            running?.let { it.getSystemService(NotificationManager::class.java)!!.notify(ID, it.notification()) }
        }
    }

    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_DISCONNECT) {
            AudioBridge.stop(null)
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_MUTE) AudioBridge.talk(false)
        // Always, also when it is over already: Android closes an app whose started service never shows itself.
        show()
        if (AudioBridge.phase == AudioBridge.Phase.OFF) {
            stopSelf()
            return START_NOT_STICKY
        }
        running = this
        hold()
        return START_NOT_STICKY
    }

    private fun show() {
        var types = if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK else 0
        if (Build.VERSION.SDK_INT >= 30 && AudioBridge.talking) types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        if (Build.VERSION.SDK_INT >= 29) startForeground(ID, notification(), types) else startForeground(ID, notification())
    }

    /** With the screen off, Android otherwise puts the processor and the Wi-Fi to sleep between packets. */
    @Suppress("DEPRECATION")
    private fun hold() {
        if (wake != null) return
        wake = getSystemService(PowerManager::class.java)!!
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "toomu:audiobridge").apply { acquire() }
        val mode = if (Build.VERSION.SDK_INT >= 34) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else WifiManager.WIFI_MODE_FULL_HIGH_PERF
        wifi = applicationContext.getSystemService(WifiManager::class.java)
            ?.createWifiLock(mode, "toomu:audiobridge")?.apply { runCatching { acquire() } }
    }

    override fun onTaskRemoved(rootIntent: Intent?) = AudioBridge.stop(null)

    override fun onDestroy() {
        running = null
        runCatching { wake?.release() }
        runCatching { wifi?.release() }
        super.onDestroy()
    }

    private fun notification(): Notification {
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java)!!.createNotificationChannel(
                NotificationChannel(CHANNEL, "Audio Bridge", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) },
            )
        }
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else Notification.Builder(this)
        val pc = AudioBridge.pc.ifBlank { "your PC" }
        return builder
            .setSmallIcon(R.drawable.ic_stat_toomu)
            .setColor(0xFF7C4DFF.toInt())
            .setContentTitle("Audio Bridge")
            .setContentText(
                when (AudioBridge.phase) {
                    AudioBridge.Phase.PLAYING -> if (AudioBridge.talking) "$pc hears your microphone" else "Playing the sound of $pc"
                    AudioBridge.Phase.RECONNECTING -> "Reconnecting to $pc…"
                    AudioBridge.Phase.WAITING -> "Waiting for the PC to allow it…"
                    else -> "Connecting to the PC…"
                },
            )
            .setOngoing(true)
            .setShowWhen(false)
            .setContentIntent(
                PendingIntent.getActivity(
                    this, 1, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), flags,
                ),
            )
            .apply { if (AudioBridge.talking) addAction(action("Mute microphone", 3, ACTION_MUTE)) }
            .addAction(action("Disconnect", 2, ACTION_DISCONNECT))
            .build()
    }

    private fun action(label: String, code: Int, action: String) = Notification.Action.Builder(
        Icon.createWithResource(this, R.drawable.ic_stat_toomu),
        label,
        PendingIntent.getService(
            this, code, Intent(this, AudioBridgeService::class.java).setAction(action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        ),
    ).build()
}
