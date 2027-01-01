package com.skka.ai_chat

import android.Manifest
import android.content.ContentUris
import android.content.pm.PackageManager
import android.provider.CalendarContract
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors
import kotlin.math.abs

/** Read-only query bridge for Android system calendar instances. */
class CalendarReader(private val activity: MainActivity) {
    private data class PendingQuery(
        val beginTimeMillis: Long,
        val endTimeMillis: Long,
        val limit: Int,
        val query: String?,
        val result: MethodChannel.Result,
    )

    private val worker = Executors.newSingleThreadExecutor()
    private val pending = mutableListOf<PendingQuery>()
    private var disposed = false

    fun listCalendarEvents(arguments: Map<*, *>?, result: MethodChannel.Result) {
        if (disposed) {
            result.success(mapOf("status" to "failed", "message" to "detached"))
            return
        }
        val beginTimeMillis = (arguments?.get("beginTimeMillis") as? Number)?.toLong()
        val endTimeMillis = (arguments?.get("endTimeMillis") as? Number)?.toLong()
        if (beginTimeMillis == null || endTimeMillis == null || endTimeMillis <= beginTimeMillis) {
            result.success(mapOf("status" to "failed", "message" to "invalid_time_range"))
            return
        }
        val limit = ((arguments["limit"] as? Number)?.toInt() ?: DEFAULT_LIMIT)
            .coerceIn(1, MAX_LIMIT)
        val query = (arguments["query"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val request = PendingQuery(
            beginTimeMillis = beginTimeMillis,
            endTimeMillis = endTimeMillis,
            limit = limit,
            query = query,
            result = result,
        )

        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.READ_CALENDAR) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            runQuery(request)
            return
        }

        if (arguments["allowPermissionPrompt"] == false) {
            result.success(
                mapOf(
                    "status" to "permission_denied",
                    "message" to "read_calendar_permission_denied",
                )
            )
            return
        }

        val shouldRequest = pending.isEmpty()
        pending.add(request)
        if (shouldRequest) {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.READ_CALENDAR),
                REQUEST,
            )
        }
    }

    fun permissionResult(granted: Boolean) {
        if (pending.isEmpty()) return
        val queued = pending.toList()
        pending.clear()
        if (!granted || disposed) {
            val payload = mapOf(
                "status" to "permission_denied",
                "message" to "read_calendar_permission_denied",
            )
            queued.forEach { it.result.success(payload) }
            return
        }
        queued.forEach(::runQuery)
    }

    fun dispose() {
        disposed = true
        if (pending.isNotEmpty()) {
            val queued = pending.toList()
            pending.clear()
            val payload = mapOf("status" to "failed", "message" to "detached")
            queued.forEach { it.result.success(payload) }
        }
        worker.shutdown()
    }

    private fun runQuery(request: PendingQuery) {
        val resolver = activity.applicationContext.contentResolver
        worker.execute {
            val response = try {
                queryInstances(resolver, request)
            } catch (_: SecurityException) {
                mapOf(
                    "status" to "permission_denied",
                    "message" to "read_calendar_permission_denied",
                )
            } catch (error: Exception) {
                Log.w(TAG, "listCalendarEvents failed", error)
                mapOf(
                    "status" to "failed",
                    "message" to (error.message ?: "calendar_query_failed"),
                )
            }
            activity.runOnUiThread {
                if (!disposed) {
                    request.result.success(response)
                }
            }
        }
    }

    private fun queryInstances(
        resolver: android.content.ContentResolver,
        request: PendingQuery,
    ): Map<String, Any> {
        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().apply {
            ContentUris.appendId(this, request.beginTimeMillis)
            ContentUris.appendId(this, request.endTimeMillis)
        }.build()

        val selection =
            "(${CalendarContract.Instances.STATUS} IS NULL OR " +
                "${CalendarContract.Instances.STATUS} != ${CalendarContract.Events.STATUS_CANCELED})"
        val sortOrder =
            "${CalendarContract.Instances.BEGIN} ASC, ${CalendarContract.Instances.END} ASC"
        val queryLower = request.query?.lowercase(Locale.ROOT)
        val events = mutableListOf<Map<String, Any>>()
        var truncated = false

        resolver.query(uri, PROJECTION, selection, null, sortOrder)?.use { cursor ->
            val idIndex = cursor.getColumnIndex(CalendarContract.Instances.EVENT_ID)
            val titleIndex = cursor.getColumnIndex(CalendarContract.Instances.TITLE)
            val beginIndex = cursor.getColumnIndex(CalendarContract.Instances.BEGIN)
            val endIndex = cursor.getColumnIndex(CalendarContract.Instances.END)
            val allDayIndex = cursor.getColumnIndex(CalendarContract.Instances.ALL_DAY)
            val locationIndex = cursor.getColumnIndex(CalendarContract.Instances.EVENT_LOCATION)
            val calendarNameIndex =
                cursor.getColumnIndex(CalendarContract.Instances.CALENDAR_DISPLAY_NAME)

            while (cursor.moveToNext()) {
                val begin = if (beginIndex >= 0 && !cursor.isNull(beginIndex)) {
                    cursor.getLong(beginIndex)
                } else {
                    continue
                }
                val end = if (endIndex >= 0 && !cursor.isNull(endIndex)) {
                    cursor.getLong(endIndex)
                } else {
                    begin
                }
                val eventId = if (idIndex >= 0 && !cursor.isNull(idIndex)) {
                    cursor.getLong(idIndex).toString()
                } else {
                    ""
                }
                val title = (if (titleIndex >= 0) cursor.getString(titleIndex) else null)
                    ?.trim()
                    .orEmpty()
                val allDay = allDayIndex >= 0 &&
                    !cursor.isNull(allDayIndex) &&
                    cursor.getInt(allDayIndex) != 0
                val location = (if (locationIndex >= 0) cursor.getString(locationIndex) else null)
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() }
                val calendarName =
                    (if (calendarNameIndex >= 0) cursor.getString(calendarNameIndex) else null)
                        ?.trim()
                        ?.takeIf { it.isNotEmpty() }

                if (queryLower != null) {
                    val titleMatch = title.lowercase(Locale.ROOT).contains(queryLower)
                    val locationMatch = location?.lowercase(Locale.ROOT)?.contains(queryLower) == true
                    if (!titleMatch && !locationMatch) {
                        continue
                    }
                }

                if (events.size >= request.limit) {
                    truncated = true
                    break
                }

                val item = mutableMapOf<String, Any>(
                    "id" to if (eventId.isNotEmpty()) "${eventId}_$begin" else "$begin",
                    "title" to title,
                    "startAt" to formatIsoMillis(begin, allDay),
                    "endAt" to formatIsoMillis(end, allDay),
                    "allDay" to allDay,
                )
                if (location != null) item["location"] = location
                if (calendarName != null) item["calendarName"] = calendarName
                events.add(item)
            }
        }

        return mapOf(
            "status" to "ok",
            "events" to events,
            "truncated" to truncated,
        )
    }

    companion object {
        const val REQUEST = 47522
        private const val DEFAULT_LIMIT = 20
        private const val MAX_LIMIT = 50
        private const val TAG = "AIChatCalendarReader"
        private val PROJECTION = arrayOf(
            CalendarContract.Instances.EVENT_ID,
            CalendarContract.Instances.TITLE,
            CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.END,
            CalendarContract.Instances.ALL_DAY,
            CalendarContract.Instances.EVENT_LOCATION,
            CalendarContract.Instances.CALENDAR_DISPLAY_NAME,
        )
    }
}

private fun formatIsoMillis(millis: Long, allDay: Boolean): String {
    val zone = if (allDay) TimeZone.getTimeZone("UTC") else TimeZone.getDefault()
    val calendar = Calendar.getInstance(zone).apply { timeInMillis = millis }
    val base = String.format(
        Locale.US,
        "%04d-%02d-%02dT%02d:%02d:%02d",
        calendar.get(Calendar.YEAR),
        calendar.get(Calendar.MONTH) + 1,
        calendar.get(Calendar.DAY_OF_MONTH),
        calendar.get(Calendar.HOUR_OF_DAY),
        calendar.get(Calendar.MINUTE),
        calendar.get(Calendar.SECOND),
    )
    if (allDay) return "${base}Z"
    val offsetMinutes = zone.getOffset(millis) / 60000
    val sign = if (offsetMinutes >= 0) "+" else "-"
    val absMinutes = abs(offsetMinutes)
    val hours = absMinutes / 60
    val minutes = absMinutes % 60
    return String.format(Locale.US, "%s%s%02d:%02d", base, sign, hours, minutes)
}
