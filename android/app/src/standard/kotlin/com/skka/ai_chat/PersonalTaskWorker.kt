package com.skka.ai_chat

import android.content.Context
import android.util.Log
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

private const val WORKER_CHANNEL = "com.skka.ai_chat/personal_task_worker"
private const val ENTRYPOINT = "personalTaskWorkerMain"
private const val STARTUP_TIMEOUT_MS = 30_000L

/** Runs a scheduled plan through the headless Dart entrypoint without attaching an Activity. */
class PersonalTaskWorker(appContext: Context, parameters: WorkerParameters) :
    CoroutineWorker(appContext, parameters) {
    override suspend fun doWork(): Result = withContext(Dispatchers.Main.immediate) {
        if (inputData.getString(PERSONAL_TASK_MODE_KEY) == PERSONAL_TASK_MODE_RECONCILE) {
            val outcome = PersonalTaskWorkerHosts.reconcile {
                executeColdPayload(mapOf(PERSONAL_TASK_MODE_KEY to PERSONAL_TASK_MODE_RECONCILE))
            }
            return@withContext when (outcome) {
                PersonalTaskWorkOutcome.SUCCESS -> Result.success()
                PersonalTaskWorkOutcome.RETRY -> Result.retry()
                PersonalTaskWorkOutcome.FAILURE -> Result.failure()
            }
        }
        val identity = PersonalTaskIdentity.parse(
            inputData.getLong(PersonalTaskIdentity.ID, -1),
            inputData.getLong(PersonalTaskIdentity.REVISION, -1),
        ) ?: return@withContext Result.failure()
        val work = PersonalTaskWork(identity, runAttemptCount > 0)
        when (PersonalTaskWorkerHosts.execute(work) { executeColdPayload(work.arguments) }) {
            PersonalTaskWorkOutcome.SUCCESS -> Result.success()
            PersonalTaskWorkOutcome.RETRY -> Result.retry()
            PersonalTaskWorkOutcome.FAILURE -> Result.failure()
        }
    }

    private suspend fun executeColdPayload(
        payload: Map<String, Any>,
    ): PersonalTaskWorkOutcome {
        val protocol = PersonalTaskWorkerProtocol(payload)
        val loader = FlutterInjector.instance().flutterLoader()
        val engine = try {
            FlutterEngine(applicationContext)
        } catch (_: RuntimeException) {
            Log.w("PersonalTaskWorker", "Headless engine unavailable")
            return PersonalTaskWorkOutcome.FAILURE
        }
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, WORKER_CHANNEL)
        val scheduling = PersonalTaskScheduling({ applicationContext }, { null })
        val schedulingChannel =
            MethodChannel(engine.dartExecutor.binaryMessenger, PERSONAL_TASKS_CHANNEL)
        return try {
            channel.setMethodCallHandler(protocol)
            schedulingChannel.setMethodCallHandler(scheduling)
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRYPOINT)
            )
            if (withTimeoutOrNull(STARTUP_TIMEOUT_MS) { protocol.taken.await() } == null) {
                Log.w("PersonalTaskWorker", "Headless entrypoint did not acknowledge the job")
                PersonalTaskWorkOutcome.FAILURE
            } else {
                protocol.outcome.await()
            }
        } finally {
            scheduling.detach()
            schedulingChannel.setMethodCallHandler(null)
            channel.setMethodCallHandler(null)
            engine.destroy()
        }
    }
}

internal enum class PersonalTaskWorkOutcome {
    SUCCESS, RETRY, FAILURE;

    companion object {
        fun parse(value: Any?): PersonalTaskWorkOutcome? = when (value) {
            "success" -> SUCCESS
            "retry" -> RETRY
            "failure" -> FAILURE
            else -> null
        }
    }
}

/** Opaque payload, common to dispatch via the UI and a cold engine. */
internal data class PersonalTaskWork(val identity: PersonalTaskIdentity, val retried: Boolean) {
    val arguments: Map<String, Any> get() = mapOf(
        PersonalTaskIdentity.ID to identity.id,
        PersonalTaskIdentity.REVISION to identity.revision,
        "retried" to retried,
    )
}

/** Delivers a single opaque job to Dart and accepts a bounded terminal outcome. */
internal class PersonalTaskWorkerProtocol(
    private val payload: Map<String, Any>,
) : MethodChannel.MethodCallHandler {
    constructor(work: PersonalTaskWork) : this(work.arguments)

    val taken = CompletableDeferred<Unit>()
    val outcome = CompletableDeferred<PersonalTaskWorkOutcome>()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "takeWork" -> {
                if (taken.isCompleted) {
                    result.error("personal_task_unavailable", null, null)
                    return
                }
                taken.complete(Unit)
                result.success(payload)
            }
            "finishWork" -> {
                val status = PersonalTaskWorkOutcome.parse((call.arguments as? Map<*, *>)?.get("status"))
                if (!taken.isCompleted || outcome.isCompleted || status == null) {
                    result.error("invalid_personal_task_outcome", null, null)
                    return
                }
                result.success(null)
                outcome.complete(status)
            }
            else -> result.notImplemented()
        }
    }
}
