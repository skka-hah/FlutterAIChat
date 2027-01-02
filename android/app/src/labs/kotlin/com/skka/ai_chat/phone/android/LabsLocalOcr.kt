package com.skka.ai_chat.phone.android

import android.graphics.Bitmap
import com.google.android.gms.tasks.Task
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.skka.ai_chat.phone.ElementSource
import com.skka.ai_chat.phone.PhoneSafetyGate
import com.skka.ai_chat.phone.RectBounds
import com.skka.ai_chat.phone.ScreenElement
import com.skka.ai_chat.phone.ScreenFormatter
import java.util.concurrent.Executor
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/**
 * Offline Chinese + Latin OCR helper backed by the bundled ML Kit Chinese text recognizer.
 *
 * Security & lifecycle guarantees:
 * - Never logs raw recognized text.
 * - Masks secret-looking text before emitting [ScreenElement]s.
 * - Copies the caller's bitmap into a software ARGB_8888 buffer and retains ownership of that copy
 *   until the ML Kit task finishes, so callers may safely recycle their own bitmap even on timeout.
 */
object LabsLocalOcr {
    private const val MAX_OCR_ELEMENTS = 160
    private const val OVERLAP_DEDUP_THRESHOLD = 0.50
    private val active = Semaphore(1)
    private val directExecutor = Executor { it.run() }

    /** Quick self-check probe verifying that the offline ML Kit Chinese recognizer can be initialized. */
    fun isAvailable(): Boolean {
        var client: TextRecognizer? = null
        return try {
            client = TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
            true
        } catch (_: Exception) {
            false
        } catch (_: LinkageError) {
            false
        } finally {
            try {
                client?.close()
            } catch (_: Exception) {
            }
        }
    }

    /**
     * Extracts text regions from [bitmap] that do not strongly overlap already-labeled
     * accessibility elements in [existingElements].
     */
    fun extractTextElements(
        bitmap: Bitmap,
        startId: Int,
        existingElements: List<ScreenElement>,
        timeoutMs: Long = 3000L,
    ): List<ScreenElement> {
        if (bitmap.isRecycled || bitmap.width <= 0 || bitmap.height <= 0) {
            return emptyList()
        }
        val effectiveTimeoutMs = timeoutMs.coerceIn(250L, 15_000L)
        val acquired = try {
            active.tryAcquire(500L, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return emptyList()
        }
        if (!acquired) return emptyList()

        var client: TextRecognizer? = null
        var ownedCopy: Bitmap? = null
        var pendingTask: Task<Text>? = null
        return try {
            // Convert hardware/immutable bitmaps to an owned ARGB_8888 software copy so ML Kit
            // can read pixels safely and caller can recycle its source bitmap immediately.
            val copy = bitmap.copy(Bitmap.Config.ARGB_8888, false) ?: return emptyList()
            ownedCopy = copy

            val recognizer = TextRecognition.getClient(
                ChineseTextRecognizerOptions.Builder().build(),
            )
            client = recognizer

            val image = InputImage.fromBitmap(copy, 0)
            val task = recognizer.process(image)
            pendingTask = task
            val visionText = Tasks.await(task, effectiveTimeoutMs, TimeUnit.MILLISECONDS)

            val labeledA11yElements = existingElements
                .filter { el ->
                    el.bounds.isValid && (el.text.isNotBlank() || el.contentDesc.isNotBlank())
                }

            val results = ArrayList<ScreenElement>()
            var nextId = startId.coerceAtLeast(1)

            for (block in visionText.textBlocks) {
                for (line in block.lines) {
                    if (results.size >= MAX_OCR_ELEMENTS) break
                    val rawText = line.text.trim()
                    if (rawText.isEmpty()) continue
                    val box = line.boundingBox ?: continue
                    val bounds = RectBounds(
                        left = box.left.coerceAtLeast(0),
                        top = box.top.coerceAtLeast(0),
                        right = box.right.coerceAtMost(bitmap.width),
                        bottom = box.bottom.coerceAtMost(bitmap.height),
                    )
                    if (!bounds.isValid) continue
                    if (isRedundantWithLabeledA11y(rawText, bounds, labeledA11yElements)) continue

                    val isSecret = PhoneSafetyGate.matchesSecretPattern(rawText)
                    val safeText = if (isSecret) {
                        ScreenFormatter.PROTECTED_INPUT_PLACEHOLDER
                    } else {
                        rawText
                    }
                    results.add(
                        ScreenElement(
                            id = nextId++,
                            text = safeText,
                            role = "text_region",
                            clickable = true,
                            password = isSecret,
                            bounds = bounds,
                            source = ElementSource.OCR,
                        ),
                    )
                }
                if (results.size >= MAX_OCR_ELEMENTS) break
            }
            results
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            emptyList()
        } catch (_: Exception) {
            emptyList()
        } catch (_: LinkageError) {
            emptyList()
        } finally {
            release(client, ownedCopy, pendingTask)
        }
    }

    /**
     * Deduplicates an OCR text line against already-labeled A11y elements WITHOUT letting large
     * labeled container views (such as a titled WebView or section wrapper) swallow inner
     * `<canvas>` / custom-view OCR hits.
     */
    private fun isRedundantWithLabeledA11y(
        ocrText: String,
        candidate: RectBounds,
        existing: List<ScreenElement>,
    ): Boolean {
        val candidateArea = candidate.area()
        if (candidateArea <= 0L) return true
        val normalizedOcr = ocrText.replace(Regex("\\s+"), "").lowercase()
        for (el in existing) {
            val other = el.bounds
            val otherArea = other.area()
            if (otherArea <= 0L) continue
            val interLeft = maxOf(candidate.left, other.left)
            val interTop = maxOf(candidate.top, other.top)
            val interRight = minOf(candidate.right, other.right)
            val interBottom = minOf(candidate.bottom, other.bottom)
            if (interRight <= interLeft || interBottom <= interTop) continue
            val interArea = (interRight - interLeft).toLong() * (interBottom - interTop).toLong()
            val unionArea = (candidateArea + otherArea - interArea).coerceAtLeast(1L)
            val iou = interArea.toDouble() / unionArea.toDouble()
            if (iou >= OVERLAP_DEDUP_THRESHOLD) {
                return true
            }
            // If an enclosing A11y button/text node already carries the same text, dedup even when
            // the button padding makes its box larger than the OCR text glyph box.
            val containedRatio = interArea.toDouble() / candidateArea.toDouble()
            if (containedRatio >= 0.70 && normalizedOcr.isNotEmpty()) {
                val elText = (el.text + " " + el.contentDesc).replace(Regex("\\s+"), "").lowercase()
                if (elText.contains(normalizedOcr) || (elText.isNotEmpty() && normalizedOcr.contains(elText))) {
                    return true
                }
            }
        }
        return false
    }

    private fun release(
        client: TextRecognizer?,
        ownedCopy: Bitmap?,
        pendingTask: Task<Text>?,
    ) {
        val cleanup = Runnable {
            try {
                if (ownedCopy != null && !ownedCopy.isRecycled) {
                    ownedCopy.recycle()
                }
            } catch (_: Exception) {
            }
            try {
                client?.close()
            } catch (_: Exception) {
            } finally {
                active.release()
            }
        }
        if (pendingTask == null || pendingTask.isComplete) {
            cleanup.run()
        } else {
            pendingTask.addOnCompleteListener(directExecutor) { cleanup.run() }
        }
    }
}
