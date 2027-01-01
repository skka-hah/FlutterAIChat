package com.skka.ai_chat

import android.content.Context
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.await
import androidx.work.workDataOf
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.util.concurrent.TimeUnit

internal const val PERSONAL_TASKS_CHANNEL = "com.skka.ai_chat/personal_tasks"
internal const val PERSONAL_TASK_WATCHDOG_WORK_NAME = "personal-task:watchdog"
internal const val PERSONAL_TASK_MODE_KEY = "mode"
internal const val PERSONAL_TASK_MODE_RECONCILE = "reconcile"
private const val WATCHDOG_INTERVAL_HOURS = 2L

/** References a persisted plan revision without storing its task data in WorkManager. */
internal data class PersonalTaskIdentity(val id: Long, val revision: Long) {
    val workName: String get() = "personal-task:$id:$revision"

    companion object {
        const val ID = "id"
        const val REVISION = "revision"

        fun parse(id: Any?, revision: Any?): PersonalTaskIdentity? {
            val taskId = id.codecInteger() ?: return null
            val planRevision = revision.codecInteger() ?: return null
            if (taskId <= 0 || planRevision < 0) return null
            return PersonalTaskIdentity(taskId, planRevision)
        }
    }
}

internal fun Any?.codecInteger(): Long? = when (this) {
    is Int -> toLong()
    is Long -> this
    else -> null
}

/** Writes or cancels a unique one-time job and acknowledges WorkManager's result. */
internal class PersonalTaskScheduling(
    private val context: () -> Context,
    private val registerWorkerHost: () -> PersonalTaskWork?,
) : MethodChannel.MethodCallHandler {
    private var replies: CoroutineScope? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "supported" -> return result.success(true)
            "registerWorkerHost" -> return result.success(registerWorkerHost()?.arguments)
            "schedule", "cancel", "ensureWatchdog", "cancelWatchdog" -> Unit
            else -> return result.notImplemented()
        }
        val app = context().applicationContext
        val operation = try {
            val manager = WorkManager.getInstance(app)
            when (call.method) {
                "ensureWatchdog" -> {
                    val watchdog = PeriodicWorkRequestBuilder<PersonalTaskWorker>(
                        WATCHDOG_INTERVAL_HOURS,
                        TimeUnit.HOURS,
                    )
                        .setInputData(workDataOf(PERSONAL_TASK_MODE_KEY to PERSONAL_TASK_MODE_RECONCILE))
                        .setConstraints(
                            Constraints.Builder()
                                .setRequiredNetworkType(NetworkType.CONNECTED)
                                .build()
                        )
                        .build()
                    manager.enqueueUniquePeriodicWork(
                        PERSONAL_TASK_WATCHDOG_WORK_NAME,
                        ExistingPeriodicWorkPolicy.KEEP,
                        watchdog,
                    )
                }
                "cancelWatchdog" -> manager.cancelUniqueWork(PERSONAL_TASK_WATCHDOG_WORK_NAME)
                else -> {
                    val arguments = call.arguments as? Map<*, *>
                    val identity = PersonalTaskIdentity.parse(
                        arguments?.get(PersonalTaskIdentity.ID),
                        arguments?.get(PersonalTaskIdentity.REVISION),
                    )
                    val earliest = arguments?.get("earliestMs").codecInteger()
                    if (identity == null ||
                        (call.method == "schedule" && (earliest == null || earliest < 0))
                    ) {
                        result.error("invalid_personal_task", null, null)
                        return
                    }
                    if (call.method == "schedule") {
                        val work = OneTimeWorkRequestBuilder<PersonalTaskWorker>()
                            .setInputData(workDataOf(
                                PersonalTaskIdentity.ID to identity.id,
                                PersonalTaskIdentity.REVISION to identity.revision,
                            ))
                            .setConstraints(
                                Constraints.Builder()
                                    .setRequiredNetworkType(NetworkType.CONNECTED)
                                    .build()
                            )
                            .setInitialDelay(
                                (checkNotNull(earliest) - System.currentTimeMillis())
                                    .coerceAtLeast(0),
                                TimeUnit.MILLISECONDS,
                            )
                            .build()
                        manager.enqueueUniqueWork(identity.workName, ExistingWorkPolicy.KEEP, work)
                    } else {
                        manager.cancelUniqueWork(identity.workName)
                    }
                }
            }
        } catch (_: IllegalStateException) {
            result.error("personal_task_scheduler_unavailable", null, null)
            return
        } catch (_: IllegalArgumentException) {
            result.error("invalid_personal_task", null, null)
            return
        }

        val scope = replies ?: CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate).also {
            replies = it
        }
        scope.launch {
            try {
                operation.await()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                result.error("personal_task_schedule_failed", null, null)
                return@launch
            }
            result.success(null)
        }
    }

    fun detach() {
        replies?.cancel()
        replies = null
    }
}
