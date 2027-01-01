package com.skka.ai_chat

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

private const val LABS_WORKER_CHANNEL = "com.skka.ai_chat/personal_task_worker"
private const val LABS_ENTRYPOINT = "personalTaskWorkerMain"
private const val LABS_STARTUP_TIMEOUT_MS = 30_000L
private const val LABS_EXECUTION_TIMEOUT_MS = 180_000L
private const val LABS_WAKE_LOCK_TIMEOUT_MS = 120_000L
private const val LABS_FG_CHANNEL_ID = "labs_personal_task_execution"
private const val LABS_FG_NOTIFICATION_ID = 42071
private const val LABS_RETRY_BACKOFF_MS = 60_000L

/** Receives Labs exact alarms and system reboot/clock broadcasts and hands off to the FG service. */
class LabsPersonalTaskAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val serviceIntent = Intent(context, LabsPersonalTaskExecutionService::class.java)
        when (action) {
            LABS_TASK_ACTION_EXECUTE -> {
                val id = intent.getLongExtra(LABS_TASK_EXTRA_ID, -1L)
                val revision = intent.getLongExtra(LABS_TASK_EXTRA_REVISION, -1L)
                if (id <= 0L || revision < 0L) return
                val retried = intent.getBooleanExtra(LABS_TASK_EXTRA_RETRIED, false)
                serviceIntent.action = LABS_TASK_ACTION_EXECUTE
                serviceIntent.putExtra(LABS_TASK_EXTRA_ID, id)
                serviceIntent.putExtra(LABS_TASK_EXTRA_REVISION, revision)
                serviceIntent.putExtra(LABS_TASK_EXTRA_RETRIED, retried)
            }
            LABS_TASK_ACTION_RECONCILE,
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED -> {
                serviceIntent.action = LABS_TASK_ACTION_RECONCILE
            }
            else -> return
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(serviceIntent)
            } else {
                context.startService(serviceIntent)
            }
        } catch (error: RuntimeException) {
            Log.w("LabsTaskReceiver", "Could not start execution service: ${error.javaClass.simpleName}")
        }
    }
}

/** Short-lived execution-time Foreground Service protecting scheduled task runs from OEM kills. */
class LabsPersonalTaskExecutionService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var activeCount = 0
    private var inForeground = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureForeground()
        val action = intent?.action
        if (action != LABS_TASK_ACTION_EXECUTE && action != LABS_TASK_ACTION_RECONCILE) {
            if (activeCount <= 0) {
                leaveForeground()
                stopSelf()
            }
            return START_NOT_STICKY
        }
        activeCount++
        scope.launch {
            val wakeLock = acquireWakeLock()
            try {
                if (action == LABS_TASK_ACTION_RECONCILE) {
                    LabsPersonalTaskWorkerHosts.reconcile {
                        executeColdPayload(mapOf(LABS_TASK_MODE_KEY to LABS_TASK_MODE_RECONCILE))
                    }
                } else {
                    val id = intent.getLongExtra(LABS_TASK_EXTRA_ID, -1L)
                    val revision = intent.getLongExtra(LABS_TASK_EXTRA_REVISION, -1L)
                    val retried = intent.getBooleanExtra(LABS_TASK_EXTRA_RETRIED, false)
                    val identity = LabsPersonalTaskIdentity.parse(id, revision)
                    if (identity != null) {
                        val work = LabsPersonalTaskWork(identity, retried = retried)
                        val outcome = LabsPersonalTaskWorkerHosts.execute(work) {
                            executeColdPayload(work.arguments)
                        }
                        if (shouldRescheduleLabsTaskRetry(outcome, retried)) {
                            LabsPersonalTaskScheduling.scheduleExactTask(
                                applicationContext,
                                identity,
                                System.currentTimeMillis() + LABS_RETRY_BACKOFF_MS,
                                retried = true,
                            )
                        }
                    }
                }
            } catch (error: RuntimeException) {
                Log.w("LabsTaskService", "Execution error: ${error.javaClass.simpleName}")
            } finally {
                if (wakeLock?.isHeld == true) wakeLock.release()
                activeCount--
                if (activeCount <= 0) {
                    leaveForeground()
                    stopSelf()
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun leaveForeground() {
        if (!inForeground) return
        inForeground = false
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (error: RuntimeException) {
            Log.w("LabsTaskService", "Could not stop foreground: ${error.javaClass.simpleName}")
        }
    }

    private fun ensureForeground() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                LABS_FG_CHANNEL_ID,
                "定时任务执行",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                setShowBadge(false)
            }
            manager.createNotificationChannel(channel)
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, LABS_FG_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setContentTitle("小伴正在执行定时任务")
            .setContentText("完成后自动结束，不常驻后台")
            .setSmallIcon(android.R.drawable.ic_popup_sync)
            .setOngoing(true)
            .build()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    LABS_FG_NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(LABS_FG_NOTIFICATION_ID, notification)
            }
            inForeground = true
        } catch (error: SecurityException) {
            Log.w("LabsTaskService", "Could not promote to foreground: ${error.javaClass.simpleName}")
        } catch (error: IllegalStateException) {
            Log.w("LabsTaskService", "Foreground start not allowed: ${error.javaClass.simpleName}")
        }
    }

    private fun acquireWakeLock(): PowerManager.WakeLock? {
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return null
        return pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ai_chat:labs_personal_task").apply {
            setReferenceCounted(false)
            acquire(LABS_WAKE_LOCK_TIMEOUT_MS)
        }
    }

    private suspend fun executeColdPayload(
        payload: Map<String, Any>,
    ): LabsPersonalTaskWorkOutcome {
        val protocol = LabsPersonalTaskWorkerProtocol(payload)
        val loader = FlutterInjector.instance().flutterLoader()
        val engine = try {
            FlutterEngine(applicationContext)
        } catch (_: RuntimeException) {
            Log.w("LabsTaskService", "Headless engine unavailable")
            return LabsPersonalTaskWorkOutcome.FAILURE
        }
        val workerChannel = MethodChannel(engine.dartExecutor.binaryMessenger, LABS_WORKER_CHANNEL)
        val scheduling = LabsPersonalTaskScheduling({ applicationContext }, { null })
        val schedulingChannel =
            MethodChannel(engine.dartExecutor.binaryMessenger, PERSONAL_TASKS_CHANNEL)
        return try {
            workerChannel.setMethodCallHandler(protocol)
            schedulingChannel.setMethodCallHandler(scheduling)
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(loader.findAppBundlePath(), LABS_ENTRYPOINT)
            )
            val outcome = awaitColdWorkerOutcome(protocol)
            if (!protocol.taken.isCompleted) {
                Log.w("LabsTaskService", "Headless entrypoint did not acknowledge the job")
            } else if (!protocol.outcome.isCompleted) {
                Log.w("LabsTaskService", "Headless entrypoint timed out before finishing the job")
            }
            outcome
        } finally {
            schedulingChannel.setMethodCallHandler(null)
            workerChannel.setMethodCallHandler(null)
            engine.destroy()
        }
    }
}

internal fun shouldRescheduleLabsTaskRetry(
    outcome: LabsPersonalTaskWorkOutcome,
    retried: Boolean,
): Boolean = outcome == LabsPersonalTaskWorkOutcome.RETRY && !retried

internal suspend fun awaitColdWorkerOutcome(
    protocol: LabsPersonalTaskWorkerProtocol,
    startupTimeoutMs: Long = LABS_STARTUP_TIMEOUT_MS,
    executionTimeoutMs: Long = LABS_EXECUTION_TIMEOUT_MS,
): LabsPersonalTaskWorkOutcome {
    if (withTimeoutOrNull(startupTimeoutMs) { protocol.taken.await() } == null) {
        return LabsPersonalTaskWorkOutcome.FAILURE
    }
    return withTimeoutOrNull(executionTimeoutMs) { protocol.outcome.await() }
        ?: LabsPersonalTaskWorkOutcome.FAILURE
}

internal class LabsPersonalTaskWorkerProtocol(
    private val payload: Map<String, Any>,
) : MethodChannel.MethodCallHandler {
    val taken = CompletableDeferred<Unit>()
    val outcome = CompletableDeferred<LabsPersonalTaskWorkOutcome>()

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
                val status = LabsPersonalTaskWorkOutcome.parse(
                    (call.arguments as? Map<*, *>)?.get("status"),
                )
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
