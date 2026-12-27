package com.example.ai_chat

import io.flutter.plugin.common.BinaryMessenger
import java.nio.ByteBuffer

/** Only registration is allowed during engine setup. */
internal class RecordingMessenger : BinaryMessenger {
    val registrations = mutableListOf<Pair<String, Boolean>>()

    override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
        registrations.add(channel to (handler != null))
    }

    override fun send(channel: String, message: ByteBuffer?) = error("Unexpected send")

    override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) =
        error("Unexpected send")
}
