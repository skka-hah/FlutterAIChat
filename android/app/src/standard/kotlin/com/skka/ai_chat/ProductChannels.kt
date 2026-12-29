package com.skka.ai_chat

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger

/** Standard-only platform endpoints, attached for the lifetime of the UI engine. */
internal class ProductChannels {
    private var personalTasks: PersonalTaskUiHost? = null

    fun attach(messenger: BinaryMessenger, context: () -> Context) {
        detach()
        personalTasks = PersonalTaskUiHost(messenger, context)
    }

    fun detach() {
        personalTasks?.detach()
        personalTasks = null
    }
}
