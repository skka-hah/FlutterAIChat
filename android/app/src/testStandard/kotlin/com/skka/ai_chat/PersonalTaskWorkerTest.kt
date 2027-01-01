package com.skka.ai_chat

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PersonalTaskWorkerTest {
    private val work = PersonalTaskWork(PersonalTaskIdentity(12, 3), retried = true)

    @Test fun acceptsCodecIntegersAndSeparatesPlanRevisions() {
        assertEquals(PersonalTaskIdentity(12, 0), PersonalTaskIdentity.parse(12L, 0))
        assertEquals("personal-task:12:3", work.identity.workName)
        assertEquals("personal-task:12:4", PersonalTaskIdentity(12, 4).workName)
        assertNull(PersonalTaskIdentity.parse(12.0, 3))
        assertNull(PersonalTaskIdentity.parse(12, "3"))
        assertNull(PersonalTaskIdentity.parse(0, 3))
        assertNull(PersonalTaskIdentity.parse(12, -1L))
    }

    @Test fun coldProtocolDeliversOneOpaquePayloadAndOneTerminalStatus() = runBlocking {
        for (outcome in PersonalTaskWorkOutcome.entries) {
            val protocol = PersonalTaskWorkerProtocol(work)
            val status = mapOf("status" to outcome.name.lowercase())
            assertEquals("invalid_personal_task_outcome", protocol.call("finishWork", status).error)
            assertEquals(mapOf("id" to 12L, "revision" to 3L, "retried" to true),
                protocol.call("takeWork").value)
            assertTrue(protocol.taken.isCompleted)
            assertEquals("personal_task_unavailable", protocol.call("takeWork").error)
            assertEquals("invalid_personal_task_outcome",
                protocol.call("finishWork", mapOf("status" to "unexpected")).error)
            assertFalse(protocol.outcome.isCompleted)
            assertTrue(protocol.call("finishWork", status).responded)
            assertEquals(outcome, protocol.outcome.await())
            assertEquals("invalid_personal_task_outcome", protocol.call("finishWork", status).error)
        }
    }

    @Test fun registersTheLiveEngineWhileOneColdWorkerOwnsTheSlot() = runBlocking {
        val messenger = HostMessenger()
        val host = PersonalTaskUiHost(messenger) { error("Unexpected context access") }
        val finishCold = CompletableDeferred<Unit>()
        val nextWork = PersonalTaskWork(PersonalTaskIdentity(13, 4), retried = false)
        try {
            val first = async(start = CoroutineStart.UNDISPATCHED) {
                PersonalTaskWorkerHosts.execute(work) {
                    finishCold.await()
                    PersonalTaskWorkOutcome.SUCCESS
                }
            }
            val second = async(start = CoroutineStart.UNDISPATCHED) {
                PersonalTaskWorkerHosts.execute(nextWork) { error("Started a second cold engine") }
            }
            assertEquals(work.arguments, messenger.call("registerWorkerHost"))
            assertFalse(second.isCompleted)
            assertTrue(messenger.calls.isEmpty())

            finishCold.complete(Unit)
            assertEquals(PersonalTaskWorkOutcome.SUCCESS, first.await())
            assertEquals(PersonalTaskWorkOutcome.SUCCESS, second.await())
            assertEquals(listOf("coldWorkerReleased", "executeScheduled"),
                messenger.calls.map { it.method })
            assertEquals(work.arguments, messenger.calls.first().arguments)
            assertEquals(nextWork.arguments, messenger.calls.last().arguments)
            assertNull(messenger.call("registerWorkerHost"))
        } finally {
            finishCold.complete(Unit)
            host.detach()
        }
    }

    @Test fun stoppingLiveDispatchCancelsItAndNeverStartsAColdReplay() = runBlocking {
        val messenger = HostMessenger().apply { reply = null }
        val host = PersonalTaskUiHost(messenger) { error("Unexpected context access") }
        try {
            assertNull(messenger.call("registerWorkerHost"))
            val active = async(start = CoroutineStart.UNDISPATCHED) {
                PersonalTaskWorkerHosts.execute(work) { error("Unexpected cold replay") }
            }
            assertEquals("executeScheduled", messenger.calls.single().method)
            active.cancelAndJoin()
            assertEquals(listOf("executeScheduled", "cancelScheduled"),
                messenger.calls.map { it.method })
            assertEquals(work.arguments, messenger.calls.last().arguments)

            messenger.reply = "failure"
            assertEquals(PersonalTaskWorkOutcome.FAILURE,
                PersonalTaskWorkerHosts.execute(work) { error("Unexpected cold replay") })
        } finally {
            host.detach()
        }
    }

    @Test fun reconcileDelegatesToLiveHostOrColdPayloadProtocol() = runBlocking {
        val protocol = PersonalTaskWorkerProtocol(
            mapOf(PERSONAL_TASK_MODE_KEY to PERSONAL_TASK_MODE_RECONCILE)
        )
        assertEquals(
            mapOf(PERSONAL_TASK_MODE_KEY to PERSONAL_TASK_MODE_RECONCILE),
            protocol.call("takeWork").value,
        )
        assertTrue(protocol.call("finishWork", mapOf("status" to "success")).responded)
        assertEquals(PersonalTaskWorkOutcome.SUCCESS, protocol.outcome.await())

        val messenger = HostMessenger()
        val host = PersonalTaskUiHost(messenger) { error("Unexpected context access") }
        try {
            assertNull(messenger.call("registerWorkerHost"))
            assertEquals(
                PersonalTaskWorkOutcome.SUCCESS,
                PersonalTaskWorkerHosts.reconcile { error("Unexpected cold reconcile") },
            )
            assertEquals(listOf("reconcileScheduled"), messenger.calls.map { it.method })
        } finally {
            host.detach()
        }
    }

    private fun PersonalTaskWorkerProtocol.call(method: String, arguments: Any? = null): Reply =
        Reply().also { onMethodCall(MethodCall(method, arguments), it) }

    private class Reply : MethodChannel.Result {
        var responded = false
        var value: Any? = null
        var error: String? = null

        override fun success(result: Any?) {
            responded = true
            value = result
        }

        override fun error(code: String, message: String?, details: Any?) {
            responded = true
            error = code
        }

        override fun notImplemented() = error("Unexpected unsupported method")
    }

    private class HostMessenger : BinaryMessenger {
        private val codec = StandardMethodCodec.INSTANCE
        private var handler: BinaryMessenger.BinaryMessageHandler? = null
        val calls = mutableListOf<MethodCall>()
        var reply: String? = "success"

        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            assertEquals(PERSONAL_TASKS_CHANNEL, channel)
            this.handler = handler
        }

        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)

        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            assertEquals(PERSONAL_TASKS_CHANNEL, channel)
            calls.add(codec.decodeMethodCall(checkNotNull(message).apply { flip() }))
            val value = reply ?: return
            callback?.reply(codec.encodeSuccessEnvelope(value).apply { flip() })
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
