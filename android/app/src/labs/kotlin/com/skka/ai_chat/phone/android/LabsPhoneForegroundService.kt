package com.skka.ai_chat.phone.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.IBinder
import android.util.Log

/**
 * Labs-only foreground service keeping on-device cross-app agent runs alive while switched into
 * third-party applications, with an always-available "停止任务" notification action.
 */
class LabsPhoneForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP_TASK -> {
                LabsPhoneHost.stopActiveTask(
                    reason = "用户在通知栏停止了任务",
                    interrupted = true,
                )
                stopForegroundCompat()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_END_SERVICE -> {
                stopForegroundCompat()
                stopSelf()
                return START_NOT_STICKY
            }
            else -> {
                val headline = intent?.getStringExtra(EXTRA_HEADLINE)?.takeIf { it.isNotBlank() }
                    ?: "AI 手机操控运行中"
                val detail = intent?.getStringExtra(EXTRA_DETAIL)?.takeIf { it.isNotBlank() }
                    ?: "正在执行跨应用任务，可随时点击停止"
                startOrUpdateForeground(headline, detail)
                return START_NOT_STICKY
            }
        }
    }

    override fun onDestroy() {
        stopForegroundCompat()
        super.onDestroy()
    }

    private fun startOrUpdateForeground(headline: String, detail: String) {
        ensureNotificationChannel()
        val notification = buildNotification(headline, detail)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (error: RuntimeException) {
            Log.w(TAG, "Unable to enter foreground: ${error.javaClass.simpleName}")
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "手机操控运行状态",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "跨应用自动操作期间显示任务进度，并提供一键停止入口"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(headline: String, detail: String): Notification {
        val stopIntent = Intent(this, LabsPhoneForegroundService::class.java).apply {
            action = ACTION_STOP_TASK
        }
        val stopFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val stopPendingIntent = PendingIntent.getService(
            this,
            STOP_REQUEST_CODE,
            stopIntent,
            stopFlags,
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val stopAction = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Notification.Action.Builder(
                Icon.createWithResource(this, android.R.drawable.ic_menu_close_clear_cancel),
                "停止任务",
                stopPendingIntent,
            ).build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Action.Builder(
                android.R.drawable.ic_menu_close_clear_cancel,
                "停止任务",
                stopPendingIntent,
            ).build()
        }

        launchMainAppPendingIntent(this)?.let { builder.setContentIntent(it) }

        return builder
            .setContentTitle(headline)
            .setContentText(detail)
            .setSmallIcon(android.R.drawable.ic_menu_compass)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(stopAction)
            .build()
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: RuntimeException) {
        }
    }

    companion object {
        private const val TAG = "LabsPhoneFgService"
        const val CHANNEL_ID = "labs_phone_agent_channel"
        const val COMPLETION_CHANNEL_ID = "labs_phone_agent_completion_channel"
        private const val NOTIFICATION_ID = 42081
        private const val STOP_REQUEST_CODE = 42082
        private const val COMPLETION_NOTIFICATION_ID = 42083
        private const val LAUNCH_REQUEST_CODE = 42084

        private const val ACTION_START_OR_UPDATE = "com.skka.ai_chat.phone.START_OR_UPDATE"
        private const val ACTION_STOP_TASK = "com.skka.ai_chat.phone.STOP_TASK"
        private const val ACTION_END_SERVICE = "com.skka.ai_chat.phone.END_SERVICE"
        private const val EXTRA_HEADLINE = "headline"
        private const val EXTRA_DETAIL = "detail"

        fun launchMainAppPendingIntent(context: Context): PendingIntent? {
            val app = context.applicationContext
            val launchIntent = try {
                app.packageManager.getLaunchIntentForPackage(app.packageName)
            } catch (_: RuntimeException) {
                null
            } ?: return null
            launchIntent.addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP,
            )
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            return try {
                PendingIntent.getActivity(app, LAUNCH_REQUEST_CODE, launchIntent, flags)
            } catch (error: RuntimeException) {
                Log.w(TAG, "Unable to create launch PendingIntent: ${error.javaClass.simpleName}")
                null
            }
        }

        fun postCompletionNotification(
            context: Context,
            title: String,
            summary: String,
        ) {
            val app = context.applicationContext
            val manager = app.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    COMPLETION_CHANNEL_ID,
                    "手机操控完成提醒",
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply {
                    description = "任务完成或需要人工接管时提醒返回聊天查看详情"
                    setShowBadge(true)
                }
                try {
                    manager.createNotificationChannel(channel)
                } catch (_: RuntimeException) {
                }
            }

            val safeTitle = title.trim().ifEmpty { "手机操控已完成" }
            val safeSummary = summary.trim().ifEmpty { "点击返回聊天查看详情" }
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(app, COMPLETION_CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(app).setPriority(Notification.PRIORITY_HIGH)
            }
            launchMainAppPendingIntent(app)?.let { builder.setContentIntent(it) }
            val notification = builder
                .setContentTitle(safeTitle)
                .setContentText(safeSummary)
                .setStyle(Notification.BigTextStyle().bigText(safeSummary))
                .setSmallIcon(android.R.drawable.ic_menu_compass)
                .setAutoCancel(true)
                .build()

            try {
                manager.notify(COMPLETION_NOTIFICATION_ID, notification)
            } catch (error: SecurityException) {
                Log.w(TAG, "Missing notification permission for completion notice: ${error.javaClass.simpleName}")
            } catch (error: RuntimeException) {
                Log.w(TAG, "Failed to post completion notification: ${error.javaClass.simpleName}")
            }
        }

        fun cancelCompletionNotification(context: Context) {
            val app = context.applicationContext
            val manager = app.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            try {
                manager.cancel(COMPLETION_NOTIFICATION_ID)
            } catch (_: RuntimeException) {
            }
        }

        fun startOrUpdate(context: Context, headline: String, detail: String) {
            val app = context.applicationContext
            val intent = Intent(app, LabsPhoneForegroundService::class.java).apply {
                action = ACTION_START_OR_UPDATE
                putExtra(EXTRA_HEADLINE, headline)
                putExtra(EXTRA_DETAIL, detail)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    app.startForegroundService(intent)
                } else {
                    app.startService(intent)
                }
            } catch (error: RuntimeException) {
                Log.w(TAG, "Could not start/update foreground service: ${error.javaClass.simpleName}")
            }
        }

        fun stop(context: Context) {
            val app = context.applicationContext
            try {
                app.stopService(Intent(app, LabsPhoneForegroundService::class.java))
            } catch (_: RuntimeException) {
            }
        }
    }
}
