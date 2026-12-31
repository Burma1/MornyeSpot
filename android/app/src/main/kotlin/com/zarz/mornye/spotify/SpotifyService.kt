package com.zarz.mornye.spotify

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import com.zarz.mornye.MainActivity
import com.zarz.mornye.R

/** Keeps the process alive while Spotify plays and shows its controls. */
class SpotifyService : Service() {
    private lateinit var session: MediaSession
    private var wakeLock: PowerManager.WakeLock? = null

    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = SpotifyHost.pause()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "Spotify", NotificationManager.IMPORTANCE_LOW),
            )
        }
        session = MediaSession(this, "MornyeSpotify")
        session.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = SpotifyHost.command("resume()")
            override fun onPause() = SpotifyHost.pause()
            override fun onSkipToNext() = SpotifyHost.command("next()")
            override fun onSkipToPrevious() = SpotifyHost.command("previous()")
            override fun onSeekTo(pos: Long) = SpotifyHost.command("seek($pos)")
        })
        session.isActive = true
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "mornye:spotify")
            .apply { setReferenceCounted(false) }
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(noisy, filter)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            "resume" -> SpotifyHost.command("resume()")
            "pause" -> SpotifyHost.pause()
            "next" -> SpotifyHost.command("next()")
            "previous" -> SpotifyHost.command("previous()")
        }
        show()
        if (intent?.action == "close") {
            SpotifyHost.pause()
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun action(icon: Int, title: String, name: String): Notification.Action {
        val intent = Intent(this, SpotifyService::class.java).setAction(name)
        val pending = PendingIntent.getService(this, name.hashCode(), intent, PendingIntent.FLAG_IMMUTABLE)
        @Suppress("DEPRECATION")
        return Notification.Action.Builder(icon, title, pending).build()
    }

    private fun show() {
        val track = SpotifyHost.track
        val playing = track?.playing == true
        session.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, track?.title ?: "Spotify")
                .putString(MediaMetadata.METADATA_KEY_ARTIST, track?.artist ?: "")
                .putLong(MediaMetadata.METADATA_KEY_DURATION, track?.durationMs ?: 0L)
                .build(),
        )
        session.setPlaybackState(
            PlaybackState.Builder()
                .setActions(
                    PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                        PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SEEK_TO or
                        PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS,
                )
                .setState(
                    if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                    track?.positionMs ?: 0L,
                    if (playing) 1f else 0f,
                )
                .build(),
        )
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setSmallIcon(R.drawable.ic_notification_mornye)
            .setContentTitle(track?.title ?: "Spotify")
            .setContentText(track?.artist ?: "")
            .setContentIntent(open)
            .setOngoing(playing)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(action(android.R.drawable.ic_media_previous, "Назад", "previous"))
            .addAction(
                if (playing) {
                    action(android.R.drawable.ic_media_pause, "Пауза", "pause")
                } else {
                    action(android.R.drawable.ic_media_play, "Играть", "resume")
                },
            )
            .addAction(action(android.R.drawable.ic_media_next, "Дальше", "next"))
            .addAction(action(android.R.drawable.ic_menu_close_clear_cancel, "Закрыть", "close"))
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(session.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2),
            )
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(ID, notification)
        }
        if (playing) wakeLock?.acquire(60 * 60 * 1000L) else wakeLock?.release()
    }

    override fun onDestroy() {
        running = false
        unregisterReceiver(noisy)
        wakeLock?.release()
        session.release()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "spotify_playback"
        private const val ID = 7411
        private var running = false

        /** Called with every new player state; starts the service on the first playing one. */
        fun update(context: Context) {
            val playing = SpotifyHost.track?.playing == true
            if (!running && !playing) return
            val intent = Intent(context, SpotifyService::class.java)
            try {
                if (!running && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                running = true
            } catch (e: IllegalStateException) {
                Log.w("MornyeSpotify", "service not started", e)
            }
        }
    }
}
