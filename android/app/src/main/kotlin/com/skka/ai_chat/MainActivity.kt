package com.skka.ai_chat

import android.content.ActivityNotFoundException
import android.content.Intent
import android.provider.AlarmClock
import android.provider.CalendarContract
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var taskNotifications: TaskNotifications? = null
    private var applicationVision: ApplicationVision? = null
    private var applicationSnapshot: ApplicationSnapshot? = null
    private var mobileInput: MobileInput? = null
    private var conversationFileSave: ConversationFileSave? = null
    private var calendarReader: CalendarReader? = null
    private var locationBridge: LocationBridge? = null
    private var documentHostBridge: DocumentHostBridge? = null
    private var mediaHostBridge: MediaHostBridge? = null

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        if (requestCode == TaskNotifications.REQUEST) {
            taskNotifications?.permissionResult(
                grantResults.firstOrNull() == android.content.pm.PackageManager.PERMISSION_GRANTED
            )
            return
        }
        if (requestCode == CalendarReader.REQUEST) {
            calendarReader?.permissionResult(
                grantResults.firstOrNull() == android.content.pm.PackageManager.PERMISSION_GRANTED
            )
            return
        }
        if (requestCode == LocationBridge.REQUEST) {
            locationBridge?.onRequestPermissionsResult(permissions, grantResults)
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == ConversationFileSave.CREATE_DOCUMENT) {
            conversationFileSave?.selected(resultCode, data)
            return
        }
        if (requestCode == MobileInput.PICK) {
            mobileInput?.picked(resultCode, data)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private val productChannels = ProductChannels()
    private var inlineWebViewTouches: InlineWebViewTouches? = null

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        taskNotifications?.capture(intent)
        mobileInput?.capture(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        taskNotifications = TaskNotifications(this, flutterEngine.dartExecutor.binaryMessenger)
        taskNotifications?.capture(intent)
        applicationVision = ApplicationVision(flutterEngine.dartExecutor.binaryMessenger)
        applicationSnapshot = ApplicationSnapshot(this, flutterEngine)
        mobileInput = MobileInput(this, flutterEngine.dartExecutor.binaryMessenger)
        mobileInput?.capture(intent)
        conversationFileSave = ConversationFileSave(this, flutterEngine.dartExecutor.binaryMessenger)
        calendarReader = CalendarReader(this)
        locationBridge = LocationBridge(this)
        documentHostBridge = DocumentHostBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        mediaHostBridge = MediaHostBridge(flutterEngine.dartExecutor.binaryMessenger)
        inlineWebViewTouches = InlineWebViewTouches(flutterEngine)

        productChannels.attach(flutterEngine.dartExecutor.binaryMessenger) { applicationContext }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            HOST_TOOLS_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "listCalendarEvents" -> {
                    val arguments = call.arguments as? Map<*, *>
                    calendarReader?.listCalendarEvents(arguments, result)
                        ?: result.success(mapOf("status" to "failed", "message" to "detached"))
                    return@setMethodCallHandler
                }
                "getLocationPermissionState" -> {
                    locationBridge?.getLocationPermissionState(result)
                        ?: result.success(mapOf("status" to "unsupported"))
                    return@setMethodCallHandler
                }
                "getCurrentLocation" -> {
                    val arguments = call.arguments as? Map<*, *>
                    locationBridge?.getCurrentLocation(arguments, result)
                        ?: result.success(mapOf("status" to "failed", "message" to "detached"))
                    return@setMethodCallHandler
                }
                "cancelLocationRequest" -> {
                    val arguments = call.arguments as? Map<*, *>
                    locationBridge?.cancelLocationRequest(arguments, result)
                        ?: result.success(mapOf("cancelled" to false))
                    return@setMethodCallHandler
                }
                "launchHostIntent" -> {}
                else -> {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
            }

            val payload = call.arguments as? Map<*, *>
            val action = payload?.get("action") as? String
            val arguments = payload?.get("arguments") as? Map<*, *> ?: emptyMap<String, Any?>()
            Log.i(HOST_TOOLS_LOG_TAG, "launchHostIntent action=$action")

            val launchResult = when (action) {
                "create_reminder" -> launchReminderIntent(arguments)
                "create_calendar_event" -> launchCalendarEventIntent(arguments)
                "set_timer", "start_timer" -> launchTimerIntent(arguments)
                "save_image_to_gallery" -> {
                    conversationFileSave?.saveImage(arguments, result)
                        ?: result.error("detached", null, null)
                    return@setMethodCallHandler
                }
                else -> mapOf(
                    "status" to "failed",
                    "message" to "unsupported_action"
                )
            }

            result.success(launchResult)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        taskNotifications?.dispose()
        taskNotifications = null
        inlineWebViewTouches?.dispose()
        inlineWebViewTouches = null
        productChannels.detach()
        applicationVision?.dispose()
        applicationVision = null
        applicationSnapshot?.dispose()
        applicationSnapshot = null
        mobileInput?.dispose()
        mobileInput = null
        conversationFileSave?.dispose()
        conversationFileSave = null
        calendarReader?.dispose()
        calendarReader = null
        locationBridge?.dispose()
        locationBridge = null
        documentHostBridge?.dispose()
        documentHostBridge = null
        mediaHostBridge?.dispose()
        mediaHostBridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun launchReminderIntent(arguments: Map<*, *>): Map<String, String> {
        val title = arguments["title"] as? String
            ?: return mapOf("status" to "failed", "message" to "missing_title")
        val hour = (arguments["hour"] as? Number)?.toInt()
            ?: return mapOf("status" to "failed", "message" to "missing_hour")
        val minutes = (arguments["minutes"] as? Number)?.toInt()
            ?: return mapOf("status" to "failed", "message" to "missing_minutes")

        val intent = Intent(AlarmClock.ACTION_SET_ALARM).apply {
            putExtra(AlarmClock.EXTRA_MESSAGE, title)
            putExtra(AlarmClock.EXTRA_HOUR, hour)
            putExtra(AlarmClock.EXTRA_MINUTES, minutes)
            putExtra(AlarmClock.EXTRA_SKIP_UI, false)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        val alarmLaunchResult = launchIntent(intent)
        if (alarmLaunchResult["status"] == "launched") {
            return alarmLaunchResult
        }

        val dueAt = arguments["dueAt"] as? String
        val fallbackBeginTimeMillis = dueAt?.let(::parseIsoToMillis)
        if (fallbackBeginTimeMillis == null) {
            return alarmLaunchResult
        }

        val fallbackIntent = Intent(Intent.ACTION_INSERT).apply {
            data = CalendarContract.Events.CONTENT_URI
            putExtra(CalendarContract.Events.TITLE, title)
            putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, fallbackBeginTimeMillis)
            putExtra(
                CalendarContract.EXTRA_EVENT_END_TIME,
                fallbackBeginTimeMillis + REMINDER_FALLBACK_DURATION_MILLIS
            )
            (arguments["note"] as? String)?.let {
                putExtra(
                    CalendarContract.Events.DESCRIPTION,
                    "Reminder fallback\n$it"
                )
            }
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        val fallbackResult = launchIntent(fallbackIntent)
        if (fallbackResult["status"] == "launched") {
            return mapOf(
                "status" to "launched",
                "message" to "calendar_fallback_launched"
            )
        }

        return fallbackResult
    }

    private fun launchCalendarEventIntent(arguments: Map<*, *>): Map<String, String> {
        val title = arguments["title"] as? String
            ?: return mapOf("status" to "failed", "message" to "missing_title")
        val beginTimeMillis = (arguments["beginTimeMillis"] as? Number)?.toLong()
            ?: return mapOf("status" to "failed", "message" to "missing_begin_time")
        val endTimeMillis = (arguments["endTimeMillis"] as? Number)?.toLong()
            ?: return mapOf("status" to "failed", "message" to "missing_end_time")

        val intent = Intent(Intent.ACTION_INSERT).apply {
            data = CalendarContract.Events.CONTENT_URI
            putExtra(CalendarContract.Events.TITLE, title)
            putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, beginTimeMillis)
            putExtra(CalendarContract.EXTRA_EVENT_END_TIME, endTimeMillis)
            (arguments["location"] as? String)?.let {
                putExtra(CalendarContract.Events.EVENT_LOCATION, it)
            }
            (arguments["notes"] as? String)?.let {
                putExtra(CalendarContract.Events.DESCRIPTION, it)
            }
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        return launchIntent(intent)
    }

    private fun launchTimerIntent(arguments: Map<*, *>): Map<String, String> {
        val lengthSeconds = (arguments["lengthSeconds"] as? Number)?.toInt()
            ?: (arguments["durationSeconds"] as? Number)?.toInt()
            ?: return mapOf("status" to "failed", "message" to "missing_length_seconds")
        if (lengthSeconds !in 1..MAX_TIMER_SECONDS) {
            return mapOf("status" to "failed", "message" to "invalid_length_seconds")
        }
        val label = ((arguments["message"] as? String) ?: (arguments["label"] as? String))
            ?.replace(Regex("[\\r\\n\\t]+"), " ")
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?.take(MAX_TIMER_LABEL_LENGTH)

        val intent = Intent(AlarmClock.ACTION_SET_TIMER).apply {
            putExtra(AlarmClock.EXTRA_LENGTH, lengthSeconds)
            if (label != null) {
                putExtra(AlarmClock.EXTRA_MESSAGE, label)
            }
            putExtra(AlarmClock.EXTRA_SKIP_UI, false)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return launchIntent(intent)
    }

    private fun launchIntent(intent: Intent): Map<String, String> {
        return try {
            val resolved = intent.resolveActivity(packageManager)
            Log.i(
                HOST_TOOLS_LOG_TAG,
                "launchIntent action=${intent.action} resolved=${resolved?.flattenToShortString()}"
            )
            if (resolved == null) {
                return mapOf(
                    "status" to "unavailable",
                    "message" to "activity_not_resolved"
                )
            }
            startActivity(intent)
            Log.i(HOST_TOOLS_LOG_TAG, "launchIntent success action=${intent.action}")
            mapOf(
                "status" to "launched",
                "message" to "intent_launched"
            )
        } catch (error: ActivityNotFoundException) {
            Log.e(HOST_TOOLS_LOG_TAG, "launchIntent activity not found action=${intent.action}", error)
            mapOf(
                "status" to "unavailable",
                "message" to "activity_not_found"
            )
        } catch (error: Exception) {
            Log.e(HOST_TOOLS_LOG_TAG, "launchIntent failed action=${intent.action}", error)
            mapOf(
                "status" to "failed",
                "message" to (error.message ?: "intent_failed")
            )
        }
    }

    companion object {
        private const val HOST_TOOLS_CHANNEL = "ai_chat/host_tools"
        private const val HOST_TOOLS_LOG_TAG = "AIChatHostTools"
        private const val REMINDER_FALLBACK_DURATION_MILLIS = 30 * 60 * 1000L
        private const val MAX_TIMER_SECONDS = 86400
        private const val MAX_TIMER_LABEL_LENGTH = 120
    }
}

private fun parseIsoToMillis(rawValue: String): Long? {
    return try {
        java.time.OffsetDateTime.parse(rawValue).toInstant().toEpochMilli()
    } catch (_: Exception) {
        null
    }
}
