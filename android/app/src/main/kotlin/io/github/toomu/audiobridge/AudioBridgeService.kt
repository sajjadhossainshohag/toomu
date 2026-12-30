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

        private var running: AudioBridgeService? = null

        fun start(context: Context) {
            // Refused (Android 12+) only when the app isn't in front, and it is: its button was just pressed.
            runCatching { ContextCompat.startForegroundService(context, Intent(context, AudioBridgeService::class.java)) }
        }

        fun stop(context: Context) {
            // Started a moment ago and not up yet: onStartCommand sees that it is over.
            if (running != null) context.stopService(Intent(context, AudioBridgeService::class.java))
        }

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
        // Always, also when it is over already: Android closes an app whose started service never shows itself.
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(ID, notification())
        }
        if (AudioBridge.phase == AudioBridge.Phase.OFF) {
            stopSelf()
            return START_NOT_STICKY
        }
        running = this
        hold()
        return START_NOT_STICKY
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
                    AudioBridge.Phase.PLAYING -> "Playing the sound of $pc"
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
            .addAction(
                Notification.Action.Builder(
                    Icon.createWithResource(this, R.drawable.ic_stat_toomu),
                    "Disconnect",
                    PendingIntent.getService(this, 2, Intent(this, AudioBridgeService::class.java).setAction(ACTION_DISCONNECT), flags),
                ).build(),
            )
            .build()
    }
}
