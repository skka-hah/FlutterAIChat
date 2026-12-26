package com.example.ai_chat

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Exports one copy to a document chosen by the user. No storage permissions. */
class ConversationFileSave(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val CREATE_DOCUMENT = 4717
    }

    private class Request(val bytes: ByteArray, val reply: MethodChannel.Result)

    private val channel = MethodChannel(messenger, "ai_chat/conversation_file_save")
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: Request? = null

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "save") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (pending != null) {
                result.error("busy", null, null)
                return@setMethodCallHandler
            }
            val name = call.argument<String>("name")
            val mimeType = call.argument<String>("mimeType")
            val bytes = call.argument<ByteArray>("bytes")
            if (name.isNullOrBlank() || mimeType.isNullOrBlank() || bytes == null) {
                result.error("invalid_document", null, null)
                return@setMethodCallHandler
            }
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mimeType
                putExtra(Intent.EXTRA_TITLE, name)
            }
            // Only the suggested name and type leave the app before selection.
            pending = Request(bytes, result)
            try {
                activity.startActivityForResult(intent, CREATE_DOCUMENT)
            } catch (_: Exception) {
                pending = null
                result.error("picker_unavailable", null, null)
            }
        }
    }

    /** Handle the transient write grant returned by the system picker. */
    fun selected(resultCode: Int, data: Intent?) {
        val request = pending ?: return
        if (resultCode == Activity.RESULT_CANCELED) {
            pending = null
            request.reply.success(false)
            return
        }
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || uri.scheme != ContentResolver.SCHEME_CONTENT) {
            pending = null
            request.reply.error("invalid_destination", null, null)
            return
        }
        val resolver = activity.applicationContext.contentResolver
        worker.execute {
            val saved = try {
                checkNotNull(resolver.openOutputStream(uri, "wt")).use { it.write(request.bytes) }
                true
            } catch (_: Exception) {
                false
            }
            activity.runOnUiThread {
                if (pending !== request) return@runOnUiThread
                pending = null
                if (saved) request.reply.success(true)
                else request.reply.error("write_failed", null, null)
            }
        }
    }

    /** Detach callbacks while allowing a confirmed write to finish. */
    fun dispose() {
        channel.setMethodCallHandler(null)
        pending?.reply?.error("detached", null, null)
        pending = null
        worker.shutdown()
    }
}
