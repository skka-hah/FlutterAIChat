package com.skka.ai_chat

import org.junit.Assert.assertEquals
import org.junit.Test

class ProductChannelsTest {
    @Test fun standardAttachesOnlyThePersonalTaskChannel() {
        val messenger = RecordingMessenger()
        val channels = ProductChannels()
        channels.attach(messenger) { error("Unexpected context access") }
        channels.detach()
        assertEquals(listOf(PERSONAL_TASKS_CHANNEL to true, PERSONAL_TASKS_CHANNEL to false),
            messenger.registrations)
    }
}
