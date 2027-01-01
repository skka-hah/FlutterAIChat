package com.skka.ai_chat

import org.junit.Assert.assertEquals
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
}
