package com.skka.ai_chat

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** A Flutter engine owns the handler. The process owns the embedded host. */
internal class ProductChannels {
    private var channel: MethodChannel? = null

    fun attach(messenger: BinaryMessenger, context: () -> Context) {
        detach()
        val current = MethodChannel(messenger, "ai_chat/dsh_android_host")
        channel = current
        current.setMethodCallHandler { call, result ->
            AndroidDshHost.handle(context(), call, result) { runId ->
                if (channel === current) current.invokeMethod("hostExited", runId)
            }
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
