package dev.medxfer.app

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
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.os.SystemClock

// Dedicated foreground service for background audio playback (#461), separate from MedxferService:
// type mediaPlayback, system MediaSession + media notification, audio focus, and noisy pause.
class AudioService : Service() {
    private var session: MediaSession? = null
    private var audioManager: AudioManager? = null
    private var focusRequest: AudioFocusRequest? = null
    private var hasFocus = false
    private var transientPause = false
    private var ducked = false
    private var noisyRegistered = false

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY && latest?.playing == true) dispatch("pause")
        }
    }

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS -> { hasFocus = false; transientPause = false; ducked = false; dispatch("pause") }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> { if (latest?.playing == true) transientPause = true; dispatch("pause") }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> if (latest?.playing == true) { ducked = true; dispatch("duck") }
            AudioManager.AUDIOFOCUS_GAIN -> {
                hasFocus = true
                if (ducked) { ducked = false; dispatch("unduck") }
                if (transientPause) { transientPause = false; dispatch("play") }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        audioManager = getSystemService(AudioManager::class.java)
        session = MediaSession(this, "medxfer-audio").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = dispatch("play")
                override fun onPause() = dispatch("pause")
                override fun onSkipToNext() = dispatch("next")
                override fun onSkipToPrevious() = dispatch("previous")
                override fun onSeekTo(pos: Long) = dispatch("seek", pos)
                override fun onStop() = stopOrDispatch()
            })
            isActive = true
        }
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(noisyReceiver, filter, RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(noisyReceiver, filter)
        }
        noisyRegistered = true
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PREV -> { dispatch("previous"); return START_NOT_STICKY }
            ACTION_TOGGLE -> { dispatch(if (latest?.playing == true) "pause" else "play"); return START_NOT_STICKY }
            ACTION_NEXT -> { dispatch("next"); return START_NOT_STICKY }
            ACTION_STOP -> { stopOrDispatch(); return START_NOT_STICKY }
        }
        val state = latest
        if (state == null) {
            // Avoid FGS timeout if stopped before onStartCommand ran.
            startForeground(NOTIFICATION_ID, buildNotification(Snapshot("medXfer", "", false, 0, 0, false, false), null), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            stopSelf()
            return START_NOT_STICKY
        }
        applyState(state, startForegroundNow = !running)
        running = true
        return START_NOT_STICKY
    }

    private fun stopOrDispatch() {
        if (commandListener != null) dispatch("stop") else { latest = null; cachedArt = null; stopSelf() }
    }

    private fun applyState(state: Snapshot, startForegroundNow: Boolean) {
        if (state.playing) { transientPause = false; requestFocus() }
        updateSession(state, cachedArt)
        val notification = buildNotification(state, cachedArt)
        if (startForegroundNow) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification)
        }
    }

    private fun requestFocus() {
        if (hasFocus) return
        val am = audioManager ?: return
        val req = focusRequest ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setWillPauseWhenDucked(false)
            .setOnAudioFocusChangeListener(focusListener)
            .build()
            .also { focusRequest = it }
        hasFocus = am.requestAudioFocus(req) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun updateSession(state: Snapshot, art: Bitmap?) {
        val s = session ?: return
        val meta = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, state.title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, state.artist.ifEmpty { "medXfer" })
        if (state.durationMs > 0) meta.putLong(MediaMetadata.METADATA_KEY_DURATION, state.durationMs)
        if (art != null) meta.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, art)
        s.setMetadata(meta.build())

        var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP
        if (state.durationMs > 0) actions = actions or PlaybackState.ACTION_SEEK_TO
        if (state.hasPrevious) actions = actions or PlaybackState.ACTION_SKIP_TO_PREVIOUS
        if (state.hasNext) actions = actions or PlaybackState.ACTION_SKIP_TO_NEXT
        s.setPlaybackState(
            PlaybackState.Builder()
                .setActions(actions)
                .setState(if (state.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, state.positionMs.coerceAtLeast(0L), if (state.playing) 1.0f else 0.0f, SystemClock.elapsedRealtime())
                .build(),
        )
    }

    private fun buildNotification(state: Snapshot, art: Bitmap?): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(CHANNEL) == null) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "medXfer Audio", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) })
        }
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val style = Notification.MediaStyle()
        session?.sessionToken?.let { style.setMediaSession(it) }
        val b = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_headset)
            .setContentTitle(state.title)
            .setContentText(state.artist.ifEmpty { "medXfer" })
            .setContentIntent(open)
            .setOngoing(state.playing)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setDeleteIntent(serviceAction(ACTION_STOP, 4))
        if (art != null) b.setLargeIcon(art)
        if (Build.VERSION.SDK_INT >= 31) b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)

        val compact = mutableListOf<Int>()
        var idx = 0
        if (state.hasPrevious) {
            b.addAction(Notification.Action.Builder(Icon.createWithResource(this, android.R.drawable.ic_media_previous), "Previous", serviceAction(ACTION_PREV, 1)).build())
            compact.add(idx++)
        }
        b.addAction(Notification.Action.Builder(Icon.createWithResource(this, if (state.playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play), if (state.playing) "Pause" else "Play", serviceAction(ACTION_TOGGLE, 2)).build())
        compact.add(idx++)
        if (state.hasNext) {
            b.addAction(Notification.Action.Builder(Icon.createWithResource(this, android.R.drawable.ic_media_next), "Next", serviceAction(ACTION_NEXT, 3)).build())
            compact.add(idx++)
        }
        b.addAction(Notification.Action.Builder(Icon.createWithResource(this, android.R.drawable.ic_menu_close_clear_cancel), "Stop", serviceAction(ACTION_STOP, 4)).build())
        style.setShowActionsInCompactView(*compact.toIntArray())
        return b.setStyle(style).build()
    }

    private fun serviceAction(action: String, code: Int): PendingIntent = PendingIntent.getService(
        this, code, Intent(this, AudioService::class.java).setAction(action), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    override fun onDestroy() {
        running = false
        if (instance === this) instance = null
        if (noisyRegistered) { runCatching { unregisterReceiver(noisyReceiver) }; noisyRegistered = false }
        focusRequest?.let { audioManager?.abandonAudioFocusRequest(it) }
        hasFocus = false; transientPause = false; ducked = false
        session?.let { it.isActive = false; it.release() }
        session = null
        super.onDestroy()
    }

    data class Snapshot(val title: String, val artist: String, val playing: Boolean, val positionMs: Long, val durationMs: Long, val hasPrevious: Boolean, val hasNext: Boolean)

    companion object {
        private const val CHANNEL = "medxfer_audio"
        private const val NOTIFICATION_ID = 0x6d79
        private const val ACTION_PREV = "dev.medxfer.app.audio.PREV"
        private const val ACTION_TOGGLE = "dev.medxfer.app.audio.TOGGLE"
        private const val ACTION_NEXT = "dev.medxfer.app.audio.NEXT"
        private const val ACTION_STOP = "dev.medxfer.app.audio.STOP"

        @Volatile private var instance: AudioService? = null
        @Volatile private var running = false
        @Volatile private var latest: Snapshot? = null
        @Volatile private var cachedArt: Bitmap? = null
        @Volatile private var commandListener: ((String, Long?) -> Unit)? = null

        fun setCommandListener(listener: ((String, Long?) -> Unit)?) { commandListener = listener }

        private fun dispatch(action: String, positionMs: Long? = null) { commandListener?.invoke(action, positionMs) }

        fun update(context: Context, snapshot: Snapshot, artworkChanged: Boolean, artwork: ByteArray?) {
            latest = snapshot
            if (artworkChanged) {
                cachedArt = artwork?.takeIf { it.isNotEmpty() }?.let { raw -> runCatching { BitmapFactory.decodeByteArray(raw, 0, raw.size) }.getOrNull() }
            }
            val svc = instance
            if (running && svc != null) { svc.applyState(snapshot, startForegroundNow = false); return }
            context.startForegroundService(Intent(context, AudioService::class.java))
        }

        fun stop(context: Context) {
            latest = null; cachedArt = null; running = false
            context.stopService(Intent(context, AudioService::class.java))
        }
    }
}
