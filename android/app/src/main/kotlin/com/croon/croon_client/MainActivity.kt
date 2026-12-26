package com.croon.croon_client

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.media.session.MediaController
import android.media.session.MediaSession
import android.provider.Settings
import android.os.Build
import android.os.Bundle
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : AudioServiceActivity() {
    // 通道创建后锁屏可见性和重要级别不能再改，升级时换新 id 重建并删除旧通道。
    private val playbackChannelId = "com.croon.croon_client.playback.v3"
    private val legacyPlaybackChannelIds = listOf(
        "com.croon.croon_client.playback",
        "com.croon.croon_client.playback.v2",
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        // 在播放器初始化前注册通道，保留用户已设置的通知级别和锁屏隐私。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            if (manager.getNotificationChannel(playbackChannelId) == null) {
                val channel = NotificationChannel(
                    playbackChannelId, "沐声 · 播放", NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    setSound(null, null)
                    enableVibration(false)
                    setShowBadge(false)
                    // 鸿蒙 4 / 华为锁屏播控卡片只显示允许锁屏可见的媒体通知。
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                manager.createNotificationChannel(channel)
            }
            legacyPlaybackChannelIds.forEach(manager::deleteNotificationChannel)
            LockScreenControls.initialize(this, playbackChannelId)
        }
        super.onCreate(savedInstanceState)
    }

    // 只读取本应用自己的播放通知，不需要通知监听权限，也不收集歌名。
    private fun playbackStatus(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return ""
        val manager = getSystemService(NotificationManager::class.java)
        val channel = manager.getNotificationChannel(playbackChannelId)
        val notification = manager.activeNotifications.firstOrNull {
            it.notification.channelId == playbackChannelId &&
                it.notification.extras.containsKey(Notification.EXTRA_MEDIA_SESSION)
        }?.notification
        @Suppress("DEPRECATION")
        val token = notification?.extras?.getParcelable<MediaSession.Token>(Notification.EXTRA_MEDIA_SESSION)
        val controller = token?.let { MediaController(this, it) }
        return listOf(
            "${Build.MANUFACTURER} ${Build.MODEL} · API ${Build.VERSION.SDK_INT}",
            "notifications=${manager.areNotificationsEnabled()} importance=${channel?.importance}",
            "lockscreen=${channel?.lockscreenVisibility} visibility=${notification?.visibility}",
            "posted=${notification != null} session=${token != null}",
            "state=${controller?.playbackState?.state} metadata=${controller?.metadata != null}",
            "actions=${notification?.actions?.size ?: 0} queue=${controller?.queue?.size}"
        ).joinToString("\n") + LockScreenControls.diagnostic()
    }

    private fun openPlaybackSettings(): Boolean {
        val pages = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            val appNotifications = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            }
            val channelSettings = Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                putExtra(Settings.EXTRA_CHANNEL_ID, playbackChannelId)
            }
            // 华为 / 荣耀的「锁屏通知」开关在应用通知页，优先打开那里。
            val huawei = Build.MANUFACTURER.contains("huawei", ignoreCase = true) ||
                Build.MANUFACTURER.contains("honor", ignoreCase = true)
            val channel = manager.getNotificationChannel(playbackChannelId)
            if (manager.areNotificationsEnabled() && channel != null &&
                (channel.importance == NotificationManager.IMPORTANCE_NONE ||
                    channel.lockscreenVisibility == Notification.VISIBILITY_SECRET)) {
                pages.add(channelSettings)
                pages.add(appNotifications)
            } else if (huawei) {
                pages.add(appNotifications)
                if (manager.areNotificationsEnabled() && manager.getNotificationChannel(playbackChannelId) != null) {
                    pages.add(channelSettings)
                }
            } else {
                if (manager.areNotificationsEnabled() && manager.getNotificationChannel(playbackChannelId) != null) {
                    pages.add(channelSettings)
                }
                pages.add(appNotifications)
            }
        }
        pages.add(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
        // 部分系统没有独立的通道设置页，依次回退到应用通知和应用详情。
        return pages.any { page -> runCatching { startActivity(page) }.isSuccess }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "croon/playback")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "lockScreenCompatibility" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val enabled = call.arguments as? Boolean
                            if (enabled != null) LockScreenControls.setEnabled(enabled)
                            result.success(LockScreenControls.enabled())
                        } else {
                            result.success(null)
                        }
                    }
                    "playbackStatus" -> result.success(runCatching { playbackStatus() }.getOrDefault(""))
                    "openNotificationSettings" -> result.success(openPlaybackSettings())
                    else -> result.notImplemented()
                }
            }
        // 应用内更新：Flutter 下载 APK 后通过这里拉起系统安装器。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "croon/updater")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("bad_args", "missing path", null)
                            return@setMethodCallHandler
                        }
                        try {
                            installApk(File(path))
                            result.success(null)
                        } catch (error: Exception) {
                            result.error("install_failed", error.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun installApk(file: File) {
        val uri: Uri = FileProvider.getUriForFile(
            this,
            "$packageName.fileprovider",
            file,
        )
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
    }
}
