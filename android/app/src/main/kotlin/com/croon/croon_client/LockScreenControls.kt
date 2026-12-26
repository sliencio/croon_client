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
import android.view.View
import android.widget.RemoteViews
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
    private var lastState: Int? = null
    private var controller: MediaController? = null
    private val buttons = intArrayOf(R.id.lock_first, R.id.lock_second, R.id.lock_third)
    private var lastResult = "waiting"
    fun diagnostic() = if (registered) "\nlockNotification=$lastResult" else ""

    private val verify = Runnable {
        lastResult = runCatching {
            if (manager.activeNotifications.any { it.id == ID }) "posted" else "missing"
        }.getOrDefault("unknown")
    }
    private val refresh = Runnable {
        scheduled = false
        runCatching { update() }.onFailure {
            lastResult = "error"
            Log.w("Croon", "Lock screen controls unavailable", it)
            clear()
        }
    }
    private val callback = object : MediaController.Callback() {
        override fun onMetadataChanged(metadata: MediaMetadata?) = schedule()
        override fun onPlaybackStateChanged(state: PlaybackState?) {
            // 播放进度更新不应反复推迟通知，也不需要每秒重发。
            if (state?.state != lastState) schedule()
        }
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

    private var scheduled = false

    private fun schedule() {
        if (scheduled) return
        scheduled = true
        // 等 audio_service 更新播放/暂停按钮，合并同一时刻的元数据变化。
        handler.postDelayed(refresh, 250)
    }

    private fun clear() {
        scheduled = false
        lastState = null
        handler.removeCallbacks(refresh)
        handler.removeCallbacks(verify)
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
        }?.notification ?: run {
            lastResult = "noMediaNotification"
            return clear()
        }
        val token = source.extras.getParcelable<MediaSession.Token>(Notification.EXTRA_MEDIA_SESSION)
            ?: return clear()
        if (controller?.sessionToken != token) {
            clear()
            controller = MediaController(app, token).also { it.registerCallback(callback, handler) }
        }
        val state = controller?.playbackState?.state
        if (state == null || state == PlaybackState.STATE_NONE || state == PlaybackState.STATE_STOPPED ||
            state == PlaybackState.STATE_ERROR) return clear()
        lastState = state
        val description = controller?.metadata?.description
        val title = description?.title ?: source.extras.getCharSequence(Notification.EXTRA_TITLE)
        val artist = description?.subtitle ?: source.extras.getCharSequence(Notification.EXTRA_TEXT)
        val notification = Notification.Builder(app, channel)
            .setSmallIcon(source.smallIcon)
            .setVisibility(source.visibility)
            .setContentIntent(source.contentIntent)
            .setContentTitle(title)
            .setContentText(artist)
            .setShowWhen(false)
            .setOnlyAlertOnce(true)
            .setTimeoutAfter(60 * 60 * 1000L)
        // 折叠通知通常隐藏系统操作区，直接在内容区绑定原通知的播放按钮。
        val actions = source.actions.orEmpty().take(buttons.size)
        if (actions.isNotEmpty() && actions.all { it.getIcon() != null && it.actionIntent != null }) {
            val bar = RemoteViews(app.packageName, R.layout.lock_screen_controls)
            bar.setTextViewText(R.id.lock_title, title)
            bar.setTextViewText(R.id.lock_artist, artist)
            bar.setViewVisibility(R.id.lock_artist, if (artist.isNullOrBlank()) View.GONE else View.VISIBLE)
            buttons.forEachIndexed { index, viewId ->
                val action = actions.getOrNull(index)
                if (action == null) {
                    bar.setViewVisibility(viewId, View.GONE)
                } else {
                    bar.setImageViewIcon(viewId, action.getIcon())
                    bar.setContentDescription(viewId, action.title)
                    bar.setOnClickPendingIntent(viewId, action.actionIntent)
                }
            }
            notification.setStyle(Notification.DecoratedCustomViewStyle())
                .setCustomContentView(bar)
                .setCustomBigContentView(bar)
        } else {
            actions.forEach { notification.addAction(it) }
        }
        manager.notify(ID, notification.build())
        lastResult = "sent"
        handler.removeCallbacks(verify)
        handler.postDelayed(verify, 500)
    }
}
