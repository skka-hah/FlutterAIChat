package com.example.ai_chat

import org.junit.Assert.assertEquals
import org.junit.Test

class ProductChannelsTest {
    @Test fun reattachingClearsPreviousHandlerAndFinalTeardownIsIdempotent() {
        val channel = "ai_chat/dsh_android_host"
        val old = RecordingMessenger()
        val current = RecordingMessenger()
        val channels = ProductChannels()
        channels.attach(old) { error("Unexpected eager startup") }
        channels.attach(current) { error("Unexpected eager startup") }
        assertEquals(listOf(channel to true, channel to false), old.registrations)
        assertEquals(listOf(channel to true), current.registrations)
        channels.detach()
        channels.detach()
        assertEquals(listOf(channel to true, channel to false), current.registrations)
    }
}
