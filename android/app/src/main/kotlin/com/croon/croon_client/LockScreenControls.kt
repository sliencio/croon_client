package com.croon.croon_client

import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.RequiresApi

// 部分系统会把 MediaStyle 通知移到控制中心。仅在用户开启后，
// 锁屏时用同一播放通道和现有按钮发一条普通通知，不创建第二个媒体会话。
@RequiresApi(Build.VERSION_CODES.O)
object LockScreenControls : BroadcastReceiver() {
    private const val ID = 73109
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var app: Context
    private lateinit var channel: String
    private val manager get() = app.getSystemService(NotificationManager::class.java)
    private var registered = false
    private var controller: MediaController? = null
    private val refresh = Runnable {
        runCatching { update() }.onFailure {
            Log.w("Croon", "Lock screen controls unavailable", it)
            clear()
        }
    }
    private val callback = object : MediaController.Callback() {
        override fun onMetadataChanged(metadata: MediaMetadata?) = schedule()
        override fun onPlaybackStateChanged(state: PlaybackState?) = schedule()
        override fun onSessionDestroyed() = clear()
    }

    fun initialize(context: Context, playbackChannel: String) {
        app = context.applicationContext
        channel = playbackChannel
        if (!registered) {
            manager.cancel(ID)
            if (enabled()) register()
        }
    }

    private fun prefs() = app.getSharedPreferences("playback", Context.MODE_PRIVATE)
    fun enabled() = prefs().getBoolean("lockScreenControls", false)

    fun setEnabled(enabled: Boolean) {
        if (enabled && !registered) register()
        if (!enabled && registered) {
            app.unregisterReceiver(this)
            registered = false
            clear()
        }
        prefs().edit().putBoolean("lockScreenControls", enabled).apply()
    }

    private fun register() {
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            app.registerReceiver(this, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            app.registerReceiver(this, filter)
        }
        registered = true
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_USER_PRESENT) clear() else schedule()
    }

    private fun schedule() {
        handler.removeCallbacks(refresh)
        // 等 audio_service 更新播放/暂停按钮，合并同一时刻的元数据变化。
        handler.postDelayed(refresh, 250)
    }

    private fun clear() {
        handler.removeCallbacks(refresh)
        controller?.unregisterCallback(callback)
        controller = null
        manager.cancel(ID)
    }

    @Suppress("DEPRECATION")
    private fun update() {
        if (!registered || !app.getSystemService(KeyguardManager::class.java).isKeyguardLocked) {
            return clear()
        }
        val source = manager.activeNotifications.firstOrNull {
            it.id != ID && it.notification.channelId == channel &&
                it.notification.extras.containsKey(Notification.EXTRA_MEDIA_SESSION)
        }?.notification ?: return clear()
        val token = source.extras.getParcelable<MediaSession.Token>(Notification.EXTRA_MEDIA_SESSION)
            ?: return clear()
        if (controller?.sessionToken != token) {
            clear()
            controller = MediaController(app, token).also { it.registerCallback(callback, handler) }
        }
        val state = controller?.playbackState?.state
        if (state == null || state == PlaybackState.STATE_NONE || state == PlaybackState.STATE_STOPPED ||
            state == PlaybackState.STATE_ERROR) return clear()
        val description = controller?.metadata?.description
        val notification = Notification.Builder(app, channel)
            .setSmallIcon(source.smallIcon)
            .setVisibility(source.visibility)
            .setContentIntent(source.contentIntent)
            .setContentTitle(description?.title ?: source.extras.getCharSequence(Notification.EXTRA_TITLE))
            .setContentText(description?.subtitle ?: source.extras.getCharSequence(Notification.EXTRA_TEXT))
            .setShowWhen(false)
            .setOnlyAlertOnce(true)
            .setTimeoutAfter(60 * 60 * 1000L)
        source.actions?.take(3)?.forEach { notification.addAction(it) }
        manager.notify(ID, notification.build())
    }
}
