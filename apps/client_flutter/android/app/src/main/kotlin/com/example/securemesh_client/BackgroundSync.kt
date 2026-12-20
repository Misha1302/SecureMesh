package com.example.securemesh_client

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

// The channel accepts only a language flag. The foreground notice stays neutral.
class BackgroundSync(
    private val activity: Activity,
    private val onStopped: () -> Unit,
) {
    init {
        Companion.onStopped = onStopped
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "active" -> result.success(BackgroundSync.running)
                "start" -> {
                    Companion.onStopped = onStopped
                    BackgroundSync.starting = true
                    BackgroundSync.startingAt = SystemClock.elapsedRealtime()
                    val intent = Intent(activity, BackgroundSyncService::class.java)
                        .putExtra("russian", call.arguments == true)
                    if (Build.VERSION.SDK_INT >= 26) {
                        activity.startForegroundService(intent)
                    } else {
                        activity.startService(intent)
                    }
                    result.success(null)
                }
                "stop" -> {
                    activity.stopService(Intent(activity, BackgroundSyncService::class.java))
                    BackgroundSync.running = false
                    BackgroundSync.starting = false
                    BackgroundSync.startingAt = 0L
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            BackgroundSync.starting = false
            BackgroundSync.startingAt = 0L
            result.error("BACKGROUND_SYNC_UNAVAILABLE", null, null)
        }
    }

    companion object {
        const val channel = "background_sync"
        const val notificationId = 815
        @Volatile var running = false
        @Volatile var starting = false
        @Volatile var startingAt = 0L
        @Volatile var onStopped: (() -> Unit)? = null
        fun isStarting(): Boolean =
            starting && SystemClock.elapsedRealtime() - startingAt < 10_000L
    }
}

class BackgroundSyncService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = "background_activity"
            if (Build.VERSION.SDK_INT >= 26) {
                val created = NotificationChannel(
                    channel,
                    "SecureMesh",
                    NotificationManager.IMPORTANCE_LOW,
                )
                created.setShowBadge(false)
                manager.createNotificationChannel(created)
            }
            val launch = packageManager.getLaunchIntentForPackage(packageName)
                ?: error("No launch intent")
            val content = PendingIntent.getActivity(
                this,
                0,
                launch,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            @Suppress("DEPRECATION")
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(this, channel)
            } else {
                Notification.Builder(this)
            }
            val notification = builder
                .setSmallIcon(android.R.drawable.ic_dialog_email)
                .setContentTitle("SecureMesh")
                .setContentText(
                    if (intent?.getBooleanExtra("russian", false) == true) {
                        "Уведомления о сообщениях включены"
                    } else {
                        "Message notifications are on"
                    },
                )
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setOngoing(true)
                .setCategory(Notification.CATEGORY_SERVICE)
                .setContentIntent(content)
                .build()
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(
                    BackgroundSync.notificationId,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(BackgroundSync.notificationId, notification)
            }
            BackgroundSync.running = true
            BackgroundSync.starting = false
            BackgroundSync.startingAt = 0L
        } catch (_: Exception) {
            BackgroundSync.running = false
            BackgroundSync.starting = false
            BackgroundSync.startingAt = 0L
            BackgroundSync.onStopped?.invoke()
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        BackgroundSync.running = false
        BackgroundSync.starting = false
        BackgroundSync.startingAt = 0L
        BackgroundSync.onStopped?.invoke()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        val wasActive = BackgroundSync.running || BackgroundSync.starting
        BackgroundSync.running = false
        BackgroundSync.starting = false
        BackgroundSync.startingAt = 0L
        if (wasActive) BackgroundSync.onStopped?.invoke()
        super.onDestroy()
    }
}
