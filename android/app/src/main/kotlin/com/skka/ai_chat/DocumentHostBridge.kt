package com.skka.ai_chat

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.text.PDFTextStripper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.Writer
import java.util.concurrent.Executors
import kotlin.math.sqrt

/**
 * Shared Android PDF host bridge backing `ai_chat/document_host`.
 *
 * Uses PDFBox for metadata and page-scoped text extraction plus Android's
 * built-in [PdfRenderer] for bounded rasterization on a single background
 * worker. Callers must validate sandbox containment before invoking.
 */
class DocumentHostBridge(
    private val context: Context,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val worker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    companion object {
        const val CHANNEL_NAME = "ai_chat/document_host"
        private const val MAX_FILE_BYTES = 12L * 1024L * 1024L
        private const val MAX_RENDER_PAGES = 3
        private const val MAX_RENDER_DIMENSION = 1536
        private const val MIN_RENDER_DIMENSION = 128
        private const val MAX_RENDER_PIXELS = 2_400_000
        private const val DEFAULT_MAX_CHARS = 16_000
        private const val MAX_EXTRACT_CHARS = 64_000
        private const val JPEG_QUALITY = 88
    }

    init {
        channel.setMethodCallHandler { call, reply ->
            val args = call.arguments as? Map<*, *>
            when (call.method) {
                "inspectPdf" -> {
                    val hostFilePath = args?.get("hostFilePath") as? String
                    if (hostFilePath.isNullOrBlank()) {
                        reply.error("invalid_arguments", "Missing hostFilePath", null)
                        return@setMethodCallHandler
                    }
                    runAsync(reply) { inspectPdf(hostFilePath) }
                }
                "extractPdfPageText" -> {
                    val hostFilePath = args?.get("hostFilePath") as? String
                    val startPage = (args?.get("startPage") as? Number)?.toInt()
                    val endPage = (args?.get("endPage") as? Number)?.toInt()
                    val maxChars = (args?.get("maxChars") as? Number)?.toInt() ?: DEFAULT_MAX_CHARS
                    if (hostFilePath.isNullOrBlank() || startPage == null || endPage == null) {
                        reply.error("invalid_arguments", "Missing PDF page range arguments", null)
                        return@setMethodCallHandler
                    }
                    runAsync(reply) {
                        extractPdfPageText(
                            hostFilePath = hostFilePath,
                            startPage = startPage,
                            endPage = endPage,
                            maxChars = maxChars.coerceIn(256, MAX_EXTRACT_CHARS),
                        )
                    }
                }
                "renderPdfPages" -> {
                    val hostFilePath = args?.get("hostFilePath") as? String
                    val rawPages = args?.get("pages") as? List<*>
                    val maxDimension =
                        (args?.get("maxDimension") as? Number)?.toInt() ?: MAX_RENDER_DIMENSION
                    val pages = rawPages
                        ?.mapNotNull { (it as? Number)?.toInt() }
                        ?.filter { it > 0 }
                        ?.distinct()
                        ?.take(MAX_RENDER_PAGES)
                        .orEmpty()
                    if (hostFilePath.isNullOrBlank() || pages.isEmpty()) {
                        reply.error("invalid_arguments", "Missing PDF pages to render", null)
                        return@setMethodCallHandler
                    }
                    runAsync(reply) {
                        renderPdfPages(
                            hostFilePath = hostFilePath,
                            pages = pages,
                            maxDimension = maxDimension.coerceIn(
                                MIN_RENDER_DIMENSION,
                                MAX_RENDER_DIMENSION,
                            ),
                        )
                    }
                }
                else -> reply.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        worker.shutdownNow()
    }

    private class BridgeFailure(val code: String, override val message: String) : Exception(message)

    private fun runAsync(reply: MethodChannel.Result, block: () -> Any?) {
        worker.execute {
            try {
                val result = block()
                mainHandler.post { reply.success(result) }
            } catch (error: BridgeFailure) {
                mainHandler.post { reply.error(error.code, error.message, null) }
            } catch (_: Exception) {
                mainHandler.post {
                    reply.error("pdf_unreadable", "Unable to process PDF document", null)
                }
            }
        }
    }

    private fun requireValidatedFile(hostFilePath: String): File {
        val file = File(hostFilePath)
        if (!file.exists() || !file.isFile || !file.canRead()) {
            throw BridgeFailure("file_not_found", "PDF file is not readable")
        }
        val size = file.length()
        if (size <= 0L) {
            throw BridgeFailure("pdf_unreadable", "PDF file is empty")
        }
        if (size > MAX_FILE_BYTES) {
            throw BridgeFailure("file_too_large", "PDF file exceeds 12 MiB limit")
        }
        return file
    }

    private fun inspectPdf(hostFilePath: String): Map<String, Any?> {
        val file = requireValidatedFile(hostFilePath)
        PDFBoxResourceLoader.init(context.applicationContext)
        return try {
            PDDocument.load(file).use { doc ->
                val encrypted = doc.isEncrypted
                val canExtract = !encrypted && doc.currentAccessPermission.canExtractContent()
                val title = if (canExtract) {
                    doc.documentInformation?.title?.trim()?.takeIf { it.isNotEmpty() }
                } else {
                    null
                }
                mapOf(
                    "pageCount" to doc.numberOfPages,
                    "title" to title,
                    "isEncrypted" to encrypted,
                    "canExtractText" to canExtract,
                )
            }
        } catch (_: InvalidPasswordException) {
            mapOf(
                "pageCount" to 0,
                "title" to null,
                "isEncrypted" to true,
                "canExtractText" to false,
            )
        }
    }

    private fun extractPdfPageText(
        hostFilePath: String,
        startPage: Int,
        endPage: Int,
        maxChars: Int,
    ): String {
        val file = requireValidatedFile(hostFilePath)
        PDFBoxResourceLoader.init(context.applicationContext)
        return try {
            PDDocument.load(file).use { doc ->
                if (doc.isEncrypted) {
                    throw BridgeFailure("pdf_encrypted", "PDF document is password-protected")
                }
                if (!doc.currentAccessPermission.canExtractContent()) {
                    throw BridgeFailure("pdf_copy_restricted", "PDF document restricts text extraction")
                }
                val totalPages = doc.numberOfPages
                if (totalPages <= 0) {
                    return ""
                }
                val safeStart = startPage.coerceIn(1, totalPages)
                val safeEnd = endPage.coerceIn(safeStart, totalPages)
                val out = StringBuilder()
                val stripper = PDFTextStripper()
                for (page in safeStart..safeEnd) {
                    if (out.length >= maxChars || Thread.currentThread().isInterrupted) break
                    val pageBuffer = StringBuilder()
                    val budget = maxChars - out.length
                    val sink = object : Writer() {
                        override fun flush() {}
                        override fun close() {}
                        override fun write(chars: CharArray, off: Int, len: Int) {
                            val remaining = budget - pageBuffer.length
                            if (remaining > 0) {
                                pageBuffer.append(chars, off, minOf(len, remaining))
                            }
                        }
                    }
                    stripper.startPage = page
                    stripper.endPage = page
                    stripper.writeText(doc, sink)
                    val trimmed = pageBuffer.toString().trim()
                    if (trimmed.isNotEmpty()) {
                        if (out.isNotEmpty()) {
                            appendBounded(out, "\n\n", maxChars)
                        }
                        appendBounded(out, "[Page $page]\n", maxChars)
                        appendBounded(out, trimmed, maxChars)
                    }
                }
                out.toString()
            }
        } catch (error: BridgeFailure) {
            throw error
        } catch (_: InvalidPasswordException) {
            throw BridgeFailure("pdf_encrypted", "PDF document is password-protected")
        }
    }

    private fun renderPdfPages(
        hostFilePath: String,
        pages: List<Int>,
        maxDimension: Int,
    ): List<Map<String, Any>> {
        val file = requireValidatedFile(hostFilePath)
        PDFBoxResourceLoader.init(context.applicationContext)
        // Enforce encryption and copy restrictions before allocating raster buffers.
        try {
            PDDocument.load(file).use { doc ->
                if (doc.isEncrypted) {
                    throw BridgeFailure("pdf_encrypted", "PDF document is password-protected")
                }
                if (!doc.currentAccessPermission.canExtractContent()) {
                    throw BridgeFailure("pdf_copy_restricted", "PDF document restricts page rendering")
                }
            }
        } catch (error: BridgeFailure) {
            throw error
        } catch (_: InvalidPasswordException) {
            throw BridgeFailure("pdf_encrypted", "PDF document is password-protected")
        }

        val rendered = mutableListOf<Map<String, Any>>()
        openRenderer(file).use { renderer ->
            val totalPages = renderer.pageCount
            for (pageNumber in pages) {
                if (Thread.currentThread().isInterrupted) break
                if (pageNumber < 1 || pageNumber > totalPages) continue
                renderer.openPage(pageNumber - 1).use { page ->
                    val bitmap = renderPageBitmap(page, maxDimension)
                    try {
                        val encoded = ByteArrayOutputStream()
                        val compressed =
                            bitmap.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, encoded)
                        if (compressed && encoded.size() > 0) {
                            rendered.add(
                                mapOf(
                                    "pageNumber" to pageNumber,
                                    "bytes" to encoded.toByteArray(),
                                    "mimeType" to "image/jpeg",
                                    "width" to bitmap.width,
                                    "height" to bitmap.height,
                                )
                            )
                        }
                    } finally {
                        bitmap.recycle()
                    }
                }
            }
        }
        return rendered
    }

    private fun openRenderer(file: File): PdfRenderer {
        val fd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        return try {
            PdfRenderer(fd)
        } catch (error: Throwable) {
            try {
                fd.close()
            } catch (closeError: Exception) {
                error.addSuppressed(closeError)
            }
            throw error
        }
    }

    private fun renderPageBitmap(page: PdfRenderer.Page, maxDimension: Int): Bitmap {
        val width = page.width
        val height = page.height
        require(width > 0 && height > 0)
        val edgeScale = maxDimension.toDouble() / maxOf(width, height).toDouble()
        val areaScale = sqrt(MAX_RENDER_PIXELS.toDouble() / (width.toDouble() * height.toDouble()))
        val scale = minOf(edgeScale, areaScale)
        val targetWidth = (width * scale).toInt().coerceAtLeast(1)
        val targetHeight = (height * scale).toInt().coerceAtLeast(1)
        val bitmap = Bitmap.createBitmap(targetWidth, targetHeight, Bitmap.Config.ARGB_8888)
        try {
            bitmap.eraseColor(Color.WHITE)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            return bitmap
        } catch (error: Throwable) {
            bitmap.recycle()
            throw error
        }
    }

    private fun appendBounded(out: StringBuilder, text: String, maxChars: Int) {
        val remaining = maxChars - out.length
        if (remaining <= 0) return
        out.append(text, 0, minOf(text.length, remaining))
    }
}
