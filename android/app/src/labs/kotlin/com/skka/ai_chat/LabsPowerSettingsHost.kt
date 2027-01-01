package com.skka.ai_chat

import android.annotation.SuppressLint
import android.app.AlarmManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal const val LABS_POWER_SETTINGS_CHANNEL = "ai_chat/labs_power_settings"
private const val LABS_POWER_PREFS = "labs_power_settings"
private const val KEY_USE_ALARM_CLOCK = "use_alarm_clock"

/** Labs-only battery optimization, exact alarm, and OEM autostart controls. */
internal class LabsPowerSettingsHost(private val context: () -> Context) :
    MethodChannel.MethodCallHandler {

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = context()
        when (call.method) {
            "getStatus" -> result.success(buildStatus(ctx.applicationContext))
            "setUseAlarmClock" -> {
                val enabled = (call.arguments as? Map<*, *>)?.get("enabled") == true
                ctx.applicationContext
                    .getSharedPreferences(LABS_POWER_PREFS, Context.MODE_PRIVATE)
                    .edit()
                    .putBoolean(KEY_USE_ALARM_CLOCK, enabled)
                    .apply()
                result.success(buildStatus(ctx.applicationContext))
            }
            "requestIgnoreBatteryOptimizations" -> {
                result.success(requestBatteryWhitelist(ctx))
            }
            "openAutostartSettings" -> {
                result.success(openAutostartOrAppSettings(ctx))
            }
            else -> result.notImplemented()
        }
    }

    private fun buildStatus(app: Context): Map<String, Any?> {
        val pm = app.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val ignoring = pm?.isIgnoringBatteryOptimizations(app.packageName) == true
        val am = app.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
        val canExact = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            am?.canScheduleExactAlarms() == true
        return mapOf(
            "supported" to true,
            "ignoringBatteryOptimizations" to ignoring,
            "canScheduleExactAlarms" to canExact,
            "useAlarmClock" to isUseAlarmClockEnabled(app),
            "oemLabel" to Build.MANUFACTURER?.takeIf { it.isNotBlank() },
        )
    }

    @SuppressLint("BatteryLife")
    private fun requestBatteryWhitelist(context: Context): Boolean {
        val app = context.applicationContext
        val pm = app.getSystemService(Context.POWER_SERVICE) as? PowerManager
        if (pm?.isIgnoringBatteryOptimizations(app.packageName) == true) {
            return openAppDetails(context)
        }
        val direct = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
            data = Uri.parse("package:${app.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (tryStartActivity(context, direct)) return true
        val settings = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return tryStartActivity(context, settings) || openAppDetails(context)
    }

    private fun openAutostartOrAppSettings(context: Context): Boolean {
        val candidates = listOf(
            ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
            ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
            ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
            ComponentName("com.oplus.safecenter", "com.oplus.safecenter.permission.startup.StartupAppListActivity"),
            ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"),
            ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"),
            ComponentName("com.samsung.android.lool", "com.samsung.android.sm.battery.ui.BatteryActivity"),
        )
        for (component in candidates) {
            val intent = Intent().apply {
                this.component = component
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (tryStartActivity(context, intent)) return true
        }
        return openAppDetails(context)
    }

    private fun openAppDetails(context: Context): Boolean {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return tryStartActivity(context, intent)
    }

    private fun tryStartActivity(context: Context, intent: Intent): Boolean = try {
        context.startActivity(intent)
        true
    } catch (_: RuntimeException) {
        false
    }

    companion object {
        fun isUseAlarmClockEnabled(app: Context): Boolean =
            app.getSharedPreferences(LABS_POWER_PREFS, Context.MODE_PRIVATE)
                .getBoolean(KEY_USE_ALARM_CLOCK, false)
    }
}
