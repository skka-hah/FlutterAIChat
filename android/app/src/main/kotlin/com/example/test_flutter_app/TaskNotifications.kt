package com.example.ai_chat

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/** Mobile task alerts contain only a generic status and an opaque resume token. */
class TaskNotifications(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "ai_chat/task_notifications")
    private val manager = activity.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val tickets = activity.getSharedPreferences("chat_task_tickets", Context.MODE_PRIVATE)
    private var pending: Int? = null
    private var permission: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "authorize" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED) {
                        if (permission != null) {
                            result.success(false)
                        } else {
                            permission = result
                            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST)
                        }
                    } else {
                        result.success(enabled())
                    }
                }
                "takeOpen" -> {
                    result.success(pending)
                    pending = null
                }
                "show" -> {
                    val id = call.argument<Number>("groupId")?.toInt()
                    if (id != null && id > 0 && enabled() && !activity.hasWindowFocus()) {
                        show(id, call.argument<String>("kind"))
                    }
                    result.success(null)
                }
                "clear" -> {
                    for (key in tickets.all.keys) key.toIntOrNull()?.let { manager.cancel(CHANNEL, it) }
                    tickets.edit().clear().apply()
                    pending = null
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun enabled(): Boolean {
        if (Build.VERSION.SDK_INT >= 26 && manager.getNotificationChannel(CHANNEL)?.importance ==
            NotificationManager.IMPORTANCE_NONE) return false
        return Build.VERSION.SDK_INT < 24 || manager.areNotificationsEnabled()
    }

    fun permissionResult(granted: Boolean) {
        permission?.success(granted && enabled())
        permission = null
    }

    fun capture(intent: Intent) {
        if (intent.action != activity.packageName + ".TASK_NOTIFICATION") return
        val id = intent.getIntExtra("groupId", -1)
        val token = intent.getStringExtra("ticket") ?: return
        if (id <= 0 || tickets.getString(id.toString(), null) != token) return
        tickets.edit().remove(id.toString()).apply()
        pending = id
        channel.invokeMethod("open", null)
    }

    private fun show(group: Int, kind: String?) {
        val body = when (kind) {
            "confirmation" -> "有一项操作等待确认"
            "question" -> "有一项任务需要你补充信息"
            "completed" -> "有一项任务已完成"
            else -> return
        }
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "后台任务提醒", NotificationManager.IMPORTANCE_DEFAULT)
            )
            Notification.Builder(activity, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(activity)
        }
        val token = UUID.randomUUID().toString()
        tickets.edit().putString(group.toString(), token).apply()
        val open = Intent(activity, MainActivity::class.java)
            .setAction(activity.packageName + ".TASK_NOTIFICATION")
            .putExtra("groupId", group).putExtra("ticket", token)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val immutable = if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0
        val tap = PendingIntent.getActivity(activity, group, open, PendingIntent.FLAG_UPDATE_CURRENT or immutable)
        val alert = builder.setSmallIcon(R.drawable.ic_task_notification)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentTitle("任务提醒").setContentText(body)
            .setContentIntent(tap).setAutoCancel(true).build()
        if (Build.VERSION.SDK_INT < 33 || activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED) manager.notify(CHANNEL, group, alert)
    }

    fun dispose() {
        permissionResult(false)
        channel.setMethodCallHandler(null)
    }

    companion object {
        const val REQUEST = 47521
        private const val CHANNEL = "chat_tasks"
    }
}
