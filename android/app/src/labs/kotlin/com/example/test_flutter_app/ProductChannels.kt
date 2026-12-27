package com.example.ai_chat

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** A Flutter engine owns the handler. The process owns the embedded host. */
internal class ProductChannels {
    private var channel: MethodChannel? = null

    fun attach(messenger: BinaryMessenger, context: () -> Context) {
        detach()
        channel = MethodChannel(messenger, "ai_chat/dsh_android_host").also {
            it.setMethodCallHandler { call, result ->
                AndroidDshHost.handle(context(), call, result)
            }
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
