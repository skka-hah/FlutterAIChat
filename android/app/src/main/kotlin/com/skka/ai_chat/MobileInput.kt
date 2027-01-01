package com.skka.ai_chat

import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.OpenableColumns
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.Writer
import java.util.concurrent.Executors

/** User-initiated picker, paste and system share. Never dereference file://
 * paths from external intents, or request access to broad device storage. */
class MobileInput(private val activity: Activity, messenger: BinaryMessenger) {
    private data class PickerRequest(val reply: MethodChannel.Result, val id: String?)

    private val channel = MethodChannel(messenger, "ai_chat/mobile_input")
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: PickerRequest? = null
    private val incoming = mutableListOf<Uri>()
    private var sharedText: String? = null
    private var processText: String? = null
    private var processTextTruncated = false
    private var skipped = 0

    companion object {
        const val PICK = 4716
        const val MAX_SIZE = 12 * 1024 * 1024
        const val MAX_TEXT = 24000
    }

    init {
        channel.setMethodCallHandler { call, reply ->
            val requestId = (call.arguments as? Map<*, *>)?.get("requestId") as? String
            when (call.method) {
                "pick" -> {
                    if (pending != null) {
                        reply.error("busy", null, null)
                        return@setMethodCallHandler
                    }
                    pending = PickerRequest(reply, requestId)
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(
                            "application/pdf", "text/plain", "text/markdown", "text/csv",
                            "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                            "application/vnd.openxmlformats-officedocument.presentationml.presentation"))
                    }
                    try {
                        activity.startActivityForResult(intent, PICK)
                    } catch (_: Exception) {
                        pending = null
                        reply.error("unavailable", null, null)
                    }
                }
                "paste" -> {
                    val clipboard = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    val clip = clipboard.primaryClip
                    val entry = if (clip != null && clip.itemCount > 0) clip.getItemAt(0) else null
                    read(listOfNotNull(entry?.uri), entry?.text?.toString(), reply, requestId = requestId)
                }
                "hasShared" -> reply.success(
                    incoming.isNotEmpty() || sharedText != null || processText != null || skipped > 0
                )
                "takeShared" -> {
                    val uris = incoming.toList()
                    val text = sharedText
                    val draft = processText
                    val draftTruncated = processTextTruncated
                    val omitted = skipped
                    skipped = 0
                    incoming.clear()
                    sharedText = null
                    processText = null
                    processTextTruncated = false
                    read(
                        uris,
                        text,
                        reply,
                        omitted = omitted,
                        requestId = requestId,
                        draftText = draft,
                        draftTruncated = draftTruncated,
                    )
                }
                else -> reply.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        worker.shutdownNow()
    }

    @Suppress("DEPRECATION")
    fun capture(intent: Intent?) {
        if (intent == null) return
        if (intent.action == Intent.ACTION_PROCESS_TEXT) {
            try {
                // Strictly read-only: never setResult() to overwrite source app text.
                val raw = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()?.trim()
                if (!raw.isNullOrEmpty()) {
                    val (truncated, didTruncate) = truncateProcessText(raw, MAX_TEXT)
                    processText = truncated
                    processTextTruncated = didTruncate
                }
            } catch (_: RuntimeException) {
                // Ignore malformed external extras without crashing.
            }
            intent.action = null
            if (processText != null) {
                channel.invokeMethod("incoming", null)
            }
            return
        }
        if (intent.action !in setOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) return
        try {
            val usesStream = intent.hasExtra(Intent.EXTRA_STREAM)
            val uris = mutableSetOf<Uri>()
            val stream = intent.extras?.get(Intent.EXTRA_STREAM)
            if (stream is Uri) uris.add(stream)
            if (stream is List<*>) uris.addAll(stream.filterIsInstance<Uri>())
            intent.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { uris.add(it) }
            }
            for (uri in uris) {
                if (uri.scheme != "content" || incoming.size >= 4) skipped++
                else incoming.add(uri)
            }
            if (uris.isEmpty()) {
                if (usesStream) skipped++
                else sharedText = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            }
        } catch (_: RuntimeException) {
            skipped++
        }
        intent.action = null
        channel.invokeMethod("incoming", null)
    }

    fun picked(resultCode: Int, intent: Intent?) {
        val request = pending ?: return
        pending = null
        val uri = intent?.data?.takeIf { resultCode == Activity.RESULT_OK }
        if (uri != null) notifyDocumentReadStarted(request.id)
        read(listOfNotNull(uri), null, request.reply)
    }

    private fun notifyDocumentReadStarted(requestId: String?) {
        if (requestId.isNullOrBlank()) return
        activity.runOnUiThread { channel.invokeMethod("documentReadStarted", requestId) }
    }

    private fun read(
        uris: List<Uri>,
        text: String?,
        reply: MethodChannel.Result,
        omitted: Int = 0,
        requestId: String? = null,
        draftText: String? = null,
        draftTruncated: Boolean = false,
    ) {
        worker.execute {
            var documentStarted = false
            fun reportDocument() {
                if (documentStarted) return
                documentStarted = true
                notifyDocumentReadStarted(requestId)
            }
            try {
                val values = uris.map {
                    try { extract(it, ::reportDocument) } catch (_: Exception) { mapOf("skipped" to 1) }
                }.toMutableList()
                if (omitted > 0) values.add(mapOf("skipped" to omitted))
                if (!draftText.isNullOrBlank()) {
                    values.add(mapOf("draftText" to draftText, "truncated" to draftTruncated))
                }
                if (values.isEmpty() && !text.isNullOrBlank()) {
                    require(text.length <= MAX_SIZE)
                    values.add(mapOf("name" to "Shared.txt", "bytes" to text.toByteArray()))
                }
                activity.runOnUiThread { reply.success(values) }
            } catch (_: Exception) {
                activity.runOnUiThread { reply.error("unreadable", null, null) }
            }
        }
    }

    private fun truncateProcessText(raw: String, maxLength: Int): Pair<String, Boolean> {
        if (raw.length <= maxLength) return raw to false
        // Avoid splitting a UTF-16 surrogate pair at the truncation boundary.
        val end = if (Character.isHighSurrogate(raw[maxLength - 1])) maxLength - 1 else maxLength
        return raw.substring(0, end) to true
    }

    private fun extract(uri: Uri, onDocument: () -> Unit): Map<String, Any> {
        require(uri.scheme == "content")
        val provider = activity.packageManager.resolveContentProvider(uri.authority.orEmpty(), 0)
        require(provider?.packageName != activity.packageName)
        val resolver = activity.contentResolver
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: when (resolver.getType(uri)) {
            "image/jpeg" -> "Image.jpg"
            "image/png" -> "Image.png"
            "application/pdf" -> "File.pdf"
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> "Document.docx"
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" -> "Spreadsheet.xlsx"
            "application/vnd.openxmlformats-officedocument.presentationml.presentation" -> "Presentation.pptx"
            else -> error("Missing display name")
        }
        val ext = name.substringAfterLast('.').lowercase()
        val image = ext in setOf("jpeg","jpg","png","webp")
        if (!image) onDocument()
        val buffer = ByteArrayOutputStream()
        requireNotNull(resolver.openInputStream(uri)).use {
            val chunk = ByteArray(16384)
            while (true) {
                val count = it.read(chunk)
                if (count < 0) break
                require(buffer.size() + count <= MAX_SIZE)
                buffer.write(chunk, 0, count)
            }
        }
        val data = buffer.toByteArray()
        if (image) {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
            require(bounds.outWidth > 0 && bounds.outHeight > 0)
            val file = File.createTempFile("incoming", "." + ext, activity.cacheDir)
            file.writeBytes(data)
            return mapOf("imagePath" to file.absolutePath)
        }
        if (ext != "pdf") return mapOf("name" to name, "bytes" to data)
        PDFBoxResourceLoader.init(activity.applicationContext)
        val (text, textTruncated) = PDDocument.load(data).use { doc ->
            require(!doc.isEncrypted && doc.currentAccessPermission.canExtractContent())
            val out = StringBuilder()
            val sink = object : Writer() {
                override fun flush() {}
                override fun close() {}
                override fun write(chars: CharArray, off: Int, len: Int) {
                    out.append(chars, off, minOf(len, MAX_TEXT + 1 - out.length))
                }
            }
            val reader = PDFTextStripper()
            reader.endPage = minOf(100, doc.numberOfPages)
            reader.writeText(doc, sink)
            out.toString() to (out.length > MAX_TEXT || doc.numberOfPages > 100)
        }
        if (text.isNotBlank()) return pdfResult(name, data.size, text, textTruncated)
        // Only render bytes that passed the same document and copy checks as
        // the native text path. Release PDFBox before allocating raster pages.
        val scan = ScannedPdfText.extract(data, activity.cacheDir, MAX_TEXT)
        return pdfResult(name, data.size, scan.text, scan.truncated)
    }

    private fun pdfResult(name: String, size: Int, text: String, truncated: Boolean) =
        mapOf("name" to name, "size" to size, "pdfText" to text, "truncated" to truncated)
}
