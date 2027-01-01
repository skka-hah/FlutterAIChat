package com.skka.ai_chat

import android.content.Context
import com.skka.ai_chat.phone.android.LabsPhoneHost
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Labs-only platform endpoints attached for the lifetime of the UI engine. */
internal class ProductChannels {
    private var dshChannel: MethodChannel? = null
    private var powerChannel: MethodChannel? = null
    private var personalTasks: LabsPersonalTaskUiHost? = null
    private var phoneControl: LabsPhoneHost.ChannelBinding? = null

    fun attach(messenger: BinaryMessenger, context: () -> Context) {
        detach()
        val current = MethodChannel(messenger, "ai_chat/dsh_android_host")
        dshChannel = current
        current.setMethodCallHandler { call, result ->
            AndroidDshHost.handle(context(), call, result) { runId ->
                if (dshChannel === current) current.invokeMethod("hostExited", runId)
            }
        }
        val power = MethodChannel(messenger, LABS_POWER_SETTINGS_CHANNEL)
        powerChannel = power
        power.setMethodCallHandler(LabsPowerSettingsHost(context))
        personalTasks = LabsPersonalTaskUiHost(messenger, context)
        phoneControl = LabsPhoneHost.attach(messenger, context)
    }

    fun detach() {
        phoneControl?.detach()
        phoneControl = null
        personalTasks?.detach()
        personalTasks = null
        powerChannel?.setMethodCallHandler(null)
        powerChannel = null
        dshChannel?.setMethodCallHandler(null)
        dshChannel = null
    }
}
