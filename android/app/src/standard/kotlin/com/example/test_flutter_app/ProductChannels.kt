package com.example.ai_chat

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger

/** Standard adds no product-specific platform channels. */
internal class ProductChannels {
    @Suppress("UNUSED_PARAMETER")
    fun attach(messenger: BinaryMessenger, context: () -> Context) = Unit

    fun detach() = Unit
}
