package com.skka.ai_chat

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal const val PERSONAL_TASKS_CHANNEL = "com.skka.ai_chat/personal_tasks"
internal const val LABS_TASK_ACTION_EXECUTE = "com.skka.ai_chat.labs.ACTION_EXECUTE_PERSONAL_TASK"
internal const val LABS_TASK_ACTION_RECONCILE = "com.skka.ai_chat.labs.ACTION_RECONCILE_PERSONAL_TASKS"
internal const val LABS_TASK_EXTRA_ID = "id"
internal const val LABS_TASK_EXTRA_REVISION = "revision"
internal const val LABS_TASK_EXTRA_RETRIED = "retried"
internal const val LABS_TASK_MODE_KEY = "mode"
internal const val LABS_TASK_MODE_RECONCILE = "reconcile"
private const val WATCHDOG_REQUEST_CODE = 0x5A170001
private const val WATCHDOG_INTERVAL_MS = 2L * 60L * 60L * 1000L

/** References a persisted plan revision without storing task content in AlarmManager. */
internal data class LabsPersonalTaskIdentity(val id: Long, val revision: Long) {
    val requestCode: Int
        get() = ((id * 31L + revision) and 0x3FFFFFFFL).toInt().coerceAtLeast(1)

    companion object {
        const val ID = "id"
        const val REVISION = "revision"

        fun parse(id: Any?, revision: Any?): LabsPersonalTaskIdentity? {
            val taskId = id.labsCodecInteger() ?: return null
            val planRevision = revision.labsCodecInteger() ?: return null
            if (taskId <= 0 || planRevision < 0) return null
            return LabsPersonalTaskIdentity(taskId, planRevision)
        }
    }
}

internal fun Any?.labsCodecInteger(): Long? = when (this) {
    is Int -> toLong()
    is Long -> this
    else -> null
}

internal data class LabsPersonalTaskWork(
    val identity: LabsPersonalTaskIdentity,
    val retried: Boolean,
) {
    val arguments: Map<String, Any>
        get() = mapOf(
            LabsPersonalTaskIdentity.ID to identity.id,
            LabsPersonalTaskIdentity.REVISION to identity.revision,
            "retried" to retried,
        )
}

internal enum class LabsPersonalTaskWorkOutcome {
    SUCCESS, RETRY, FAILURE;

    companion object {
        fun parse(value: Any?): LabsPersonalTaskWorkOutcome? = when (value) {
            "success" -> SUCCESS
            "retry" -> RETRY
            "failure" -> FAILURE
            else -> null
        }
    }
}

/** Schedules exact Doze-penetrating alarms and a 2-hour exact watchdog in Labs only. */
internal class LabsPersonalTaskScheduling(
    private val context: () -> Context,
    private val registerWorkerHost: () -> LabsPersonalTaskWork?,
) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "supported" -> return result.success(true)
            "registerWorkerHost" -> return result.success(registerWorkerHost()?.arguments)
            "ensureWatchdog" -> {
                scheduleWatchdog(context().applicationContext)
                return result.success(null)
            }
            "cancelWatchdog" -> {
                cancelWatchdog(context().applicationContext)
                return result.success(null)
            }
            "schedule", "cancel" -> Unit
            else -> return result.notImplemented()
        }
        val arguments = call.arguments as? Map<*, *>
        val identity = LabsPersonalTaskIdentity.parse(
            arguments?.get(LabsPersonalTaskIdentity.ID),
            arguments?.get(LabsPersonalTaskIdentity.REVISION),
        )
        val earliest = arguments?.get("earliestMs").labsCodecInteger()
        if (identity == null ||
            (call.method == "schedule" && (earliest == null || earliest < 0))
        ) {
            result.error("invalid_personal_task", null, null)
            return
        }
        val app = context().applicationContext
        try {
            if (call.method == "schedule") {
                scheduleExactTask(app, identity, checkNotNull(earliest))
            } else {
                cancelExactTask(app, identity)
            }
            result.success(null)
        } catch (_: SecurityException) {
            result.error("personal_task_exact_alarm_denied", null, null)
        } catch (_: RuntimeException) {
            result.error("personal_task_schedule_failed", null, null)
        }
    }

    companion object {
        fun scheduleExactTask(
            app: Context,
            identity: LabsPersonalTaskIdentity,
            triggerAtMs: Long,
            retried: Boolean = false,
        ) {
            val manager = app.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pending = taskPendingIntent(
                app,
                identity,
                PendingIntent.FLAG_UPDATE_CURRENT,
                retried = retried,
            ) ?: return
            val clampedTrigger = triggerAtMs.coerceAtLeast(System.currentTimeMillis() + 250L)
            if (LabsPowerSettingsHost.isUseAlarmClockEnabled(app)) {
                val showIntent = app.packageManager.getLaunchIntentForPackage(app.packageName)?.let {
                    PendingIntent.getActivity(
                        app,
                        0,
                        it,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                    )
                }
                manager.setAlarmClock(AlarmManager.AlarmClockInfo(clampedTrigger, showIntent), pending)
                return
            }
            scheduleExactAllowWhileIdle(manager, clampedTrigger, pending)
        }

        fun cancelExactTask(app: Context, identity: LabsPersonalTaskIdentity) {
            val manager = app.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pending = taskPendingIntent(app, identity, PendingIntent.FLAG_NO_CREATE) ?: return
            manager.cancel(pending)
            pending.cancel()
        }

        fun scheduleWatchdog(app: Context) {
            val manager = app.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pending = watchdogPendingIntent(app, PendingIntent.FLAG_UPDATE_CURRENT) ?: return
            val triggerAtMs = System.currentTimeMillis() + WATCHDOG_INTERVAL_MS
            scheduleExactAllowWhileIdle(manager, triggerAtMs, pending)
        }

        fun cancelWatchdog(app: Context) {
            val manager = app.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pending = watchdogPendingIntent(app, PendingIntent.FLAG_NO_CREATE) ?: return
            manager.cancel(pending)
            pending.cancel()
        }

        private fun scheduleExactAllowWhileIdle(
            manager: AlarmManager,
            triggerAtMs: Long,
            pending: PendingIntent,
        ) {
            val canExact = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                manager.canScheduleExactAlarms()
            if (canExact) {
                manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pending)
            } else {
                manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pending)
            }
        }

        internal fun taskIntentUriString(identity: LabsPersonalTaskIdentity): String =
            "aichat://labs-task/${identity.id}/${identity.revision}"

        private fun taskPendingIntent(
            app: Context,
            identity: LabsPersonalTaskIdentity,
            extraFlags: Int,
            retried: Boolean = false,
        ): PendingIntent? {
            val intent = Intent(app, LabsPersonalTaskAlarmReceiver::class.java).apply {
                action = LABS_TASK_ACTION_EXECUTE
                data = Uri.parse(taskIntentUriString(identity))
                putExtra(LABS_TASK_EXTRA_ID, identity.id)
                putExtra(LABS_TASK_EXTRA_REVISION, identity.revision)
                putExtra(LABS_TASK_EXTRA_RETRIED, retried)
            }
            return PendingIntent.getBroadcast(
                app,
                identity.requestCode,
                intent,
                extraFlags or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        private fun watchdogPendingIntent(app: Context, extraFlags: Int): PendingIntent? {
            val intent = Intent(app, LabsPersonalTaskAlarmReceiver::class.java).apply {
                action = LABS_TASK_ACTION_RECONCILE
            }
            return PendingIntent.getBroadcast(
                app,
                WATCHDOG_REQUEST_CODE,
                intent,
                extraFlags or PendingIntent.FLAG_IMMUTABLE,
            )
        }
    }
}

/** Dispatches Labs alarm wakeups to the live UI engine when available. */
internal class LabsPersonalTaskUiHost(messenger: BinaryMessenger, context: () -> Context) {
    private data class Dispatch(
        val work: LabsPersonalTaskWork,
        val outcome: CompletableDeferred<LabsPersonalTaskWorkOutcome>,
    )

    private val channel = MethodChannel(messenger, PERSONAL_TASKS_CHANNEL)
    private val scheduling = LabsPersonalTaskScheduling(context) {
        LabsPersonalTaskWorkerHosts.register(this)
    }
    private var active: Dispatch? = null
    private val activeReconciles = LinkedHashSet<CompletableDeferred<LabsPersonalTaskWorkOutcome>>()

    init {
        channel.setMethodCallHandler(scheduling)
    }

    suspend fun execute(work: LabsPersonalTaskWork): LabsPersonalTaskWorkOutcome {
        val result = CompletableDeferred<LabsPersonalTaskWorkOutcome>()
        val dispatch = Dispatch(work, result)
        active = dispatch
        return try {
            channel.invokeMethod("executeScheduled", work.arguments, object : MethodChannel.Result {
                override fun success(value: Any?) {
                    result.complete(
                        LabsPersonalTaskWorkOutcome.parse(value)
                            ?: LabsPersonalTaskWorkOutcome.FAILURE,
                    )
                }

                override fun error(code: String, message: String?, details: Any?) {
                    result.complete(LabsPersonalTaskWorkOutcome.FAILURE)
                }

                override fun notImplemented() {
                    result.complete(LabsPersonalTaskWorkOutcome.FAILURE)
                }
            })
            result.await()
        } finally {
            if (active === dispatch) {
                active = null
                if (!result.isCompleted) channel.invokeMethod("cancelScheduled", work.arguments)
            }
        }
    }

    suspend fun reconcile(): LabsPersonalTaskWorkOutcome {
        val result = CompletableDeferred<LabsPersonalTaskWorkOutcome>()
        activeReconciles.add(result)
        return try {
            channel.invokeMethod("reconcileScheduled", null, object : MethodChannel.Result {
                override fun success(value: Any?) {
                    result.complete(
                        LabsPersonalTaskWorkOutcome.parse(value)
                            ?: LabsPersonalTaskWorkOutcome.SUCCESS,
                    )
                }

                override fun error(code: String, message: String?, details: Any?) {
                    result.complete(LabsPersonalTaskWorkOutcome.RETRY)
                }

                override fun notImplemented() {
                    result.complete(LabsPersonalTaskWorkOutcome.SUCCESS)
                }
            })
            result.await()
        } finally {
            activeReconciles.remove(result)
        }
    }

    fun coldWorkerReleased(work: LabsPersonalTaskWork) {
        channel.invokeMethod("coldWorkerReleased", work.arguments)
    }

    fun detach() {
        LabsPersonalTaskWorkerHosts.detach(this)
        val pending = active
        active = null
        if (pending != null && !pending.outcome.isCompleted) {
            channel.invokeMethod("cancelScheduled", pending.work.arguments)
            pending.outcome.complete(LabsPersonalTaskWorkOutcome.FAILURE)
        }
        val pendingReconciles = activeReconciles.toList()
        activeReconciles.clear()
        for (reconcileDeferred in pendingReconciles) {
            if (!reconcileDeferred.isCompleted) {
                reconcileDeferred.complete(LabsPersonalTaskWorkOutcome.FAILURE)
            }
        }
        channel.setMethodCallHandler(null)
    }
}

/** Main-looper registry coordinating warm and cold Labs task execution. */
internal object LabsPersonalTaskWorkerHosts {
    private val workerSlot = Mutex()
    private var host: LabsPersonalTaskUiHost? = null
    private var coldActive: LabsPersonalTaskWork? = null

    fun register(newHost: LabsPersonalTaskUiHost): LabsPersonalTaskWork? {
        host = newHost
        return coldActive
    }

    fun detach(oldHost: LabsPersonalTaskUiHost) {
        if (host === oldHost) host = null
    }

    suspend fun reconcile(
        cold: suspend () -> LabsPersonalTaskWorkOutcome,
    ): LabsPersonalTaskWorkOutcome = workerSlot.withLock {
        val current = host
        if (current != null) return@withLock current.reconcile()
        cold()
    }

    suspend fun execute(
        work: LabsPersonalTaskWork,
        cold: suspend () -> LabsPersonalTaskWorkOutcome,
    ): LabsPersonalTaskWorkOutcome = workerSlot.withLock {
        val current = host
        if (current != null) return@withLock current.execute(work)
        coldActive = work
        try {
            cold()
        } finally {
            coldActive = null
            host?.coldWorkerReleased(work)
        }
    }
}
