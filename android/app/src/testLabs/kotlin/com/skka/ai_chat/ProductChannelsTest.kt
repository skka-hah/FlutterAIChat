package com.skka.ai_chat

import com.skka.ai_chat.phone.InstalledApp
import com.skka.ai_chat.phone.PhonePolicies
import com.skka.ai_chat.phone.android.LabsPhoneHost
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProductChannelsTest {
    @Test fun reattachingClearsPreviousHandlerAndFinalTeardownIsIdempotent() {
        val expectedAttach = listOf(
            "ai_chat/dsh_android_host",
            "ai_chat/labs_power_settings",
            "com.skka.ai_chat/personal_tasks",
            "ai_chat/labs_phone_control",
            "ai_chat/labs_phone_events",
        ).map { it to true }
        val expectedDetach = listOf(
            "ai_chat/labs_phone_control",
            "ai_chat/labs_phone_events",
            "com.skka.ai_chat/personal_tasks",
            "ai_chat/labs_power_settings",
            "ai_chat/dsh_android_host",
        ).map { it to false }
        val old = RecordingMessenger()
        val current = RecordingMessenger()
        val channels = ProductChannels()
        channels.attach(old) { error("Unexpected eager startup") }
        channels.attach(current) { error("Unexpected eager startup") }
        assertEquals(expectedAttach + expectedDetach, old.registrations)
        assertEquals(expectedAttach, current.registrations)
        channels.detach()
        channels.detach()
        assertEquals(expectedAttach + expectedDetach, current.registrations)
    }

    @Test fun endRunArgsParsingForwardsOptionalCompletionFieldsAndDefaults() {
        val full = LabsPhoneHost.parseEndRunArgs(
            mapOf(
                "sessionId" to " sess-1 ",
                "runId" to " run-42 ",
                "cancelled" to true,
                "summary" to " 已完成查询 ",
                "completionHint" to " info_query ",
            ),
        )
        assertEquals("sess-1", full.sessionId)
        assertEquals("run-42", full.runId)
        assertTrue(full.cancelled)
        assertEquals("已完成查询", full.summary)
        assertEquals("info_query", full.completionHint)

        val minimal = LabsPhoneHost.parseEndRunArgs(
            mapOf(
                "sessionId" to "sess-2",
                "runId" to "run-43",
                "summary" to "   ",
            ),
        )
        assertEquals("sess-2", minimal.sessionId)
        assertEquals("run-43", minimal.runId)
        assertFalse(minimal.cancelled)
        assertNull(minimal.summary)
        assertNull(minimal.completionHint)
    }

    @Test fun listInstalledAppsPayloadIncludesPackageAndLabelKeys() {
        val formatted = LabsPhoneHost.formatInstalledAppsForChannel(
            listOf(
                InstalledApp(label = "微信", packageName = "com.tencent.mm"),
                InstalledApp(label = "高德地图", packageName = "com.autonavi.minimap"),
            ),
        )
        assertEquals(2, formatted.size)
        assertEquals("com.tencent.mm", formatted[0]["package"])
        assertEquals("com.tencent.mm", formatted[0]["packageName"])
        assertEquals("微信", formatted[0]["label"])
        assertEquals("com.autonavi.minimap", formatted[1]["package"])
        assertEquals("高德地图", formatted[1]["label"])
    }

    @Test fun autoReturnAfterQueryWiresThroughPolicyNormalizationAndSerialization() {
        val normalized = LabsPhoneHost.normalizeIncomingPoliciesMap(
            mapOf(
                "autoReturnAfterQuery" to true,
                "autoDegradeOnHighRisk" to true,
            ),
        )
        assertEquals(true, normalized["autoReturnAfterQuery"])
        assertEquals(true, normalized["autoDegradeOnHighRisk"])

        val updated = PhonePolicies.update(normalized, PhonePolicies.default(), isBusy = false)!!
        assertTrue(updated.autoReturnAfterQuery)
        assertTrue(updated.autoDegradeOnHighRisk)

        val serialized = LabsPhoneHost.serializePoliciesForFlutter(updated)
        assertEquals(true, serialized["autoReturnAfterQuery"])
        assertEquals(true, serialized["autoDegradeOnHighRisk"])
    }
}
