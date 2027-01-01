package com.skka.ai_chat

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LabsPersonalTaskSchedulingTest {

    @Test
    fun retryReschedulesAtMostOnceAndStopsStorm() {
        assertTrue(shouldRescheduleLabsTaskRetry(LabsPersonalTaskWorkOutcome.RETRY, retried = false))
        assertFalse(shouldRescheduleLabsTaskRetry(LabsPersonalTaskWorkOutcome.RETRY, retried = true))
        assertFalse(shouldRescheduleLabsTaskRetry(LabsPersonalTaskWorkOutcome.SUCCESS, retried = false))
        assertFalse(shouldRescheduleLabsTaskRetry(LabsPersonalTaskWorkOutcome.FAILURE, retried = false))
    }

    @Test
    fun distinctTasksWithSameRequestCodeHaveDistinctIntentUris() {
        val first = LabsPersonalTaskIdentity(id = 1L, revision = 31L)
        val second = LabsPersonalTaskIdentity(id = 2L, revision = 0L)
        assertEquals(first.requestCode, second.requestCode)
        val uri1 = LabsPersonalTaskScheduling.taskIntentUriString(first)
        val uri2 = LabsPersonalTaskScheduling.taskIntentUriString(second)
        assertEquals("aichat://labs-task/1/31", uri1)
        assertEquals("aichat://labs-task/2/0", uri2)
        assertNotEquals(uri1, uri2)
    }

    @Test
    fun awaitColdWorkerOutcomeTimesOutInsteadOfDeadlocking() = runBlocking {
        // 1. Startup never acknowledged -> FAILURE.
        val neverTaken = LabsPersonalTaskWorkerProtocol(mapOf("id" to 1L, "revision" to 0L))
        assertEquals(
            LabsPersonalTaskWorkOutcome.FAILURE,
            awaitColdWorkerOutcome(neverTaken, startupTimeoutMs = 20L, executionTimeoutMs = 20L),
        )

        // 2. Taken acknowledged, but finishWork never called -> bounded timeout returns FAILURE.
        val hungExecution = LabsPersonalTaskWorkerProtocol(mapOf("id" to 1L, "revision" to 0L))
        hungExecution.onMethodCall(MethodCall("takeWork", null), NoopReply())
        assertTrue(hungExecution.taken.isCompleted)
        assertFalse(hungExecution.outcome.isCompleted)
        assertEquals(
            LabsPersonalTaskWorkOutcome.FAILURE,
            awaitColdWorkerOutcome(hungExecution, startupTimeoutMs = 50L, executionTimeoutMs = 30L),
        )

        // 3. Completed cleanly -> returns reported outcome.
        val completed = LabsPersonalTaskWorkerProtocol(mapOf("id" to 1L, "revision" to 0L))
        completed.onMethodCall(MethodCall("takeWork", null), NoopReply())
        completed.onMethodCall(
            MethodCall("finishWork", mapOf("status" to "retry")),
            NoopReply(),
        )
        assertEquals(
            LabsPersonalTaskWorkOutcome.RETRY,
            awaitColdWorkerOutcome(completed, startupTimeoutMs = 50L, executionTimeoutMs = 50L),
        )
    }

    @Test
    fun detachMidReconcileUnblocksWorkerSlot() = runBlocking {
        val messenger = HangingHostMessenger()
        val host = LabsPersonalTaskUiHost(messenger) { error("Unexpected context access") }
        try {
            assertNull(messenger.call("registerWorkerHost"))
            val inFlightReconcile = async(start = CoroutineStart.UNDISPATCHED) {
                LabsPersonalTaskWorkerHosts.reconcile { error("Unexpected cold reconcile") }
            }
            assertEquals(listOf("reconcileScheduled"), messenger.calls.map { it.method })
            assertFalse(inFlightReconcile.isCompleted)

            // Activity destroyed mid-reconcile -> detach must complete pending reconcile deferred.
            host.detach()
            assertEquals(LabsPersonalTaskWorkOutcome.FAILURE, inFlightReconcile.await())

            // Worker slot is now free for a subsequent cold execution.
            val followUpWork = LabsPersonalTaskWork(LabsPersonalTaskIdentity(9L, 1L), retried = false)
            val followUpOutcome = LabsPersonalTaskWorkerHosts.execute(followUpWork) {
                LabsPersonalTaskWorkOutcome.SUCCESS
            }
            assertEquals(LabsPersonalTaskWorkOutcome.SUCCESS, followUpOutcome)
        } finally {
            host.detach()
        }
    }

    private class NoopReply : MethodChannel.Result {
        override fun success(result: Any?) = Unit
        override fun error(code: String, message: String?, details: Any?) = Unit
        override fun notImplemented() = Unit
    }

    private class HangingHostMessenger : BinaryMessenger {
        private val codec = StandardMethodCodec.INSTANCE
        private var handler: BinaryMessenger.BinaryMessageHandler? = null
        val calls = mutableListOf<MethodCall>()

        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            assertEquals(PERSONAL_TASKS_CHANNEL, channel)
            this.handler = handler
        }

        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)

        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            assertEquals(PERSONAL_TASKS_CHANNEL, channel)
            calls.add(codec.decodeMethodCall(checkNotNull(message).apply { flip() }))
            // Intentionally never reply to simulate Activity destruction mid-call.
        }

        fun call(method: String): Any? {
            var response: Any? = null
            val encoded = codec.encodeMethodCall(MethodCall(method, null)).apply { flip() }
            checkNotNull(handler).onMessage(encoded) { envelope ->
                response = codec.decodeEnvelope(checkNotNull(envelope).apply { flip() })
            }
            return response
        }
    }
}
