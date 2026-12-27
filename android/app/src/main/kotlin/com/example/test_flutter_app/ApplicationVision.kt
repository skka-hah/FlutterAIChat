package com.example.ai_chat

import android.graphics.BitmapFactory
import android.media.ExifInterface
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

/** Runs one local recognition request at a time on a Flutter background queue. */
internal class ApplicationVision(messenger: BinaryMessenger) {
    private val channel = MethodChannel(
        messenger, "ai_chat/application_vision", StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue()
    )

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "ocr.read" && call.method != "scan.code") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            // The host resolves the temporary photo ID. No paths or URIs accepted.
            val bytes = call.arguments as? ByteArray
            if (bytes == null || bytes.size !in 1..16_777_216) {
                result.error("invalid_argument", null, null)
                return@setMethodCallHandler
            }
            try {
                val reply = recognize(bytes, call.method)
                if (reply == null) result.error("not_found", null, null)
                else result.success(reply)
            } catch (_: Exception) {
                result.error("failed", null, null)
            } catch (_: LinkageError) {
                result.error("unavailable", null, null)
            }
        }
    }

    private fun recognize(bytes: ByteArray, method: String): Any? {
        // Read bounds before allocating pixels, including for very large photos.
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        require(options.outWidth > 0 && options.outHeight > 0)
        options.inJustDecodeBounds = false
        options.inSampleSize = 1
        while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize > 2560) {
            options.inSampleSize *= 2
        }
        val bitmap = requireNotNull(BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options))
        try {
            val orientation = runCatching {
                ExifInterface(bytes.inputStream()).getAttributeInt(ExifInterface.TAG_ORIENTATION, 0)
            }.getOrDefault(0)
            val rotation = when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90
                ExifInterface.ORIENTATION_ROTATE_180 -> 180
                ExifInterface.ORIENTATION_ROTATE_270 -> 270
                else -> 0
            }
            val image = InputImage.fromBitmap(bitmap, rotation)
            return if (method == "ocr.read") {
                // The Chinese model recognizes both Han and Latin text.
                TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build()).use {
                    Tasks.await(it.process(image)).textBlocks.flatMap { block ->
                        block.lines.map { line -> line.text }
                    }.ifEmpty { null }
                }
            } else {
                BarcodeScanning.getClient().use {
                    val code = Tasks.await(it.process(image)).firstOrNull { item ->
                        !item.rawValue.isNullOrEmpty()
                    } ?: return null
                    mapOf("value" to code.rawValue, "format" to format(code.format))
                }
            }
        } finally {
            bitmap.recycle()
        }
    }

    private fun format(type: Int) = when (type) {
        Barcode.FORMAT_QR_CODE -> "qr"
        Barcode.FORMAT_EAN_8 -> "ean8"
        Barcode.FORMAT_EAN_13 -> "ean13"
        Barcode.FORMAT_UPC_A -> "upca"
        Barcode.FORMAT_UPC_E -> "upce"
        Barcode.FORMAT_CODE_39 -> "code39"
        Barcode.FORMAT_CODE_93 -> "code93"
        Barcode.FORMAT_CODE_128 -> "code128"
        Barcode.FORMAT_CODABAR -> "codabar"
        Barcode.FORMAT_ITF -> "itf"
        Barcode.FORMAT_PDF417 -> "pdf417"
        Barcode.FORMAT_AZTEC -> "aztec"
        Barcode.FORMAT_DATA_MATRIX -> "dataMatrix"
        else -> "unknown"
    }

    /** Stop accepting new recognition requests when the engine detaches. */
    fun dispose() {
        channel.setMethodCallHandler(null)
    }
}
