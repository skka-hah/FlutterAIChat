package com.example.ai_chat

import org.junit.Assert.assertTrue
import org.junit.Test

class ProductChannelsTest {
    @Test fun standardNeverRegistersAProductChannel() {
        val messenger = RecordingMessenger()
        val channels = ProductChannels()
        channels.attach(messenger) { error("Unexpected context access") }
        channels.detach()
        assertTrue(messenger.registrations.isEmpty())
    }
}
