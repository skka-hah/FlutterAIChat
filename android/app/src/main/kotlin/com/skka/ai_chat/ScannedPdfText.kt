package com.skka.ai_chat

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import com.google.android.gms.tasks.Task
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import java.io.File
import java.util.concurrent.Executor
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import kotlin.math.sqrt

/** Extracts a local OCR excerpt from a copy-allowed PDF with no selectable text. */
internal object ScannedPdfText {
    private const val MAX_PAGES = 8
    private const val MAX_EDGE = 2200
    private const val MAX_PIXELS = 3_000_000
    private const val TOTAL_MILLIS = 15_000L
    private const val PAGE_MILLIS = 5_000L

    // A timed-out ML Kit task may still reference its bitmap. Keep ownership
    // until it completes, including when a replaced Activity starts an import.
    private val active = Semaphore(1)
    private val direct = Executor { it.run() }

    /** Text captured in page order and whether any pages or text were omitted. */
    data class Excerpt(val text: String, val truncated: Boolean)

    /** [bytes] must already have passed PDF parsing and copy-permission checks. */
    fun extract(bytes: ByteArray, cacheDir: File, maxText: Int): Excerpt {
        if (!active.tryAcquire()) return Excerpt("", true)
        val deadline = SystemClock.elapsedRealtime() + TOTAL_MILLIS
        val text = StringBuilder()
        var recognizer: TextRecognizer? = null
        var bitmap: Bitmap? = null
        var reading: Task<Text>? = null
        return try {
            val client = TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
            recognizer = client
            val file = File.createTempFile("scanned-pdf-", ".pdf", cacheDir)
            try {
                file.writeBytes(bytes)
                openRenderer(file).use { pdf ->
                    // PdfRenderer holds the descriptor. Unlink the source
                    // before recognition, and retry cleanup on any exit.
                    file.delete()
                    var processed = 0
                    for (index in 0 until minOf(pdf.pageCount, MAX_PAGES)) {
                        if (Thread.currentThread().isInterrupted || remaining(deadline) == 0L) break
                        val pageBitmap = pdf.openPage(index).use { page ->
                            renderPage(page).also { bitmap = it }
                        }
                        if (Thread.currentThread().isInterrupted || remaining(deadline) == 0L) break
                        val task = client.process(InputImage.fromBitmap(pageBitmap, 0))
                        reading = task
                        val timeout = minOf(PAGE_MILLIS, remaining(deadline))
                        val pageText = Tasks.await(task, timeout, TimeUnit.MILLISECONDS).text.trim()
                        pageBitmap.recycle()
                        bitmap = null
                        reading = null
                        processed++
                        if (pageText.isNotEmpty()) {
                            val nextPage = if (text.isEmpty()) pageText else "\n\n$pageText"
                            text.append(nextPage, 0, minOf(nextPage.length, maxText + 1 - text.length))
                        }
                        if (text.length > maxText) break
                    }
                    Excerpt(text.toString(), processed < pdf.pageCount || text.length > maxText)
                }
            } finally {
                file.delete()
            }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            Excerpt(text.toString(), true)
        } catch (_: Exception) {
            Excerpt(text.toString(), true)
        } catch (_: LinkageError) {
            Excerpt(text.toString(), true)
        } finally {
            release(recognizer, bitmap, reading)
        }
    }

    private fun remaining(deadline: Long) = (deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0L)

    private fun openRenderer(file: File): PdfRenderer {
        val fd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        return try {
            PdfRenderer(fd) // The renderer owns the descriptor after successful construction.
        } catch (error: Throwable) {
            try {
                fd.close()
            } catch (closeError: Exception) {
                error.addSuppressed(closeError)
            }
            throw error
        }
    }

    private fun renderPage(page: PdfRenderer.Page): Bitmap {
        val width = page.width
        val height = page.height
        require(width > 0 && height > 0)
        val edgeScale = MAX_EDGE.toDouble() / maxOf(width, height)
        val areaScale = sqrt(MAX_PIXELS.toDouble() / (width.toDouble() * height))
        val scale = minOf(edgeScale, areaScale)
        val bitmap = Bitmap.createBitmap(
            (width * scale).toInt().coerceAtLeast(1),
            (height * scale).toInt().coerceAtLeast(1),
            Bitmap.Config.ARGB_8888,
        )
        try {
            bitmap.eraseColor(Color.WHITE)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            return bitmap
        } catch (error: Throwable) {
            bitmap.recycle()
            throw error
        }
    }

    private fun release(client: TextRecognizer?, bitmap: Bitmap?, reading: Task<Text>?) {
        val cleanup = Runnable {
            try {
                bitmap?.recycle()
                client?.close()
            } finally {
                active.release()
            }
        }
        if (reading == null || reading.isComplete) cleanup.run()
        else reading.addOnCompleteListener(direct) { cleanup.run() }
    }
}
