package com.skka.ai_chat

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Dispatches to the registered UI engine, including while its Activity is backgrounded. */
internal class PersonalTaskUiHost(messenger: BinaryMessenger, context: () -> Context) {
    private data class Dispatch(
        val work: PersonalTaskWork,
        val outcome: CompletableDeferred<PersonalTaskWorkOutcome>,
    )

    private val channel = MethodChannel(messenger, PERSONAL_TASKS_CHANNEL)
    private val scheduling = PersonalTaskScheduling(context) { PersonalTaskWorkerHosts.register(this) }
    private var active: Dispatch? = null

    init {
        channel.setMethodCallHandler(scheduling)
    }

    suspend fun execute(work: PersonalTaskWork): PersonalTaskWorkOutcome {
        val result = CompletableDeferred<PersonalTaskWorkOutcome>()
        val dispatch = Dispatch(work, result)
        active = dispatch
        return try {
            channel.invokeMethod("executeScheduled", work.arguments, object : MethodChannel.Result {
                override fun success(value: Any?) {
                    result.complete(PersonalTaskWorkOutcome.parse(value) ?: PersonalTaskWorkOutcome.FAILURE)
                }

                override fun error(code: String, message: String?, details: Any?) {
                    result.complete(PersonalTaskWorkOutcome.FAILURE)
                }

                override fun notImplemented() {
                    result.complete(PersonalTaskWorkOutcome.FAILURE)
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

    suspend fun reconcile(): PersonalTaskWorkOutcome {
        val result = CompletableDeferred<PersonalTaskWorkOutcome>()
        channel.invokeMethod("reconcileScheduled", null, object : MethodChannel.Result {
            override fun success(value: Any?) {
                result.complete(PersonalTaskWorkOutcome.parse(value) ?: PersonalTaskWorkOutcome.SUCCESS)
            }

            override fun error(code: String, message: String?, details: Any?) {
                result.complete(PersonalTaskWorkOutcome.RETRY)
            }

            override fun notImplemented() {
                result.complete(PersonalTaskWorkOutcome.SUCCESS)
            }
        })
        return result.await()
    }

    fun coldWorkerReleased(work: PersonalTaskWork) {
        channel.invokeMethod("coldWorkerReleased", work.arguments)
    }

    fun detach() {
        scheduling.detach()
        PersonalTaskWorkerHosts.detach(this)
        val pending = active
        active = null
        if (pending != null && !pending.outcome.isCompleted) {
            channel.invokeMethod("cancelScheduled", pending.work.arguments)
            pending.outcome.complete(PersonalTaskWorkOutcome.FAILURE)
        }
        channel.setMethodCallHandler(null)
    }
}

/** Main-looper registry. Only one scheduled dispatch can own a native worker at once. */
internal object PersonalTaskWorkerHosts {
    private val workerSlot = Mutex()
    private var host: PersonalTaskUiHost? = null
    private var coldActive: PersonalTaskWork? = null

    fun register(newHost: PersonalTaskUiHost): PersonalTaskWork? {
        host = newHost
        return coldActive
    }

    fun detach(oldHost: PersonalTaskUiHost) {
        if (host === oldHost) host = null
    }

    suspend fun reconcile(cold: suspend () -> PersonalTaskWorkOutcome): PersonalTaskWorkOutcome =
        workerSlot.withLock {
            val current = host
            if (current != null) return@withLock current.reconcile()
            cold()
        }

    suspend fun execute(work: PersonalTaskWork, cold: suspend () -> PersonalTaskWorkOutcome):
        PersonalTaskWorkOutcome = workerSlot.withLock {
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
