package com.skka.ai_chat

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.webviewflutter.WebViewFlutterAndroidExternalApi
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Captures a bounded JPEG snapshot of the topmost visible Android WebView.
 * Uses PixelCopy on API 26+ so hardware-accelerated WebGL canvases are captured,
 * and strictly clamps the source rect to the WebView's own visible bounds.
 */
internal class ApplicationSnapshot(
    private val activity: Activity,
    private val engine: FlutterEngine,
) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val backgroundExecutor = Executors.newSingleThreadExecutor()

    @Volatile
    private var disposed = false
    private var inFlight = false

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != METHOD_CAPTURE) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val args = call.arguments as? Map<*, *>
            val webViewId = (args?.get("webViewIdentifier") as? Number)?.toLong()
            if (Looper.myLooper() == Looper.getMainLooper()) {
                captureCurrentWebView(webViewId, result)
            } else {
                mainHandler.post { captureCurrentWebView(webViewId, result) }
            }
        }
    }

    private fun captureCurrentWebView(
        webViewIdentifier: Long?,
        result: MethodChannel.Result,
    ) {
        if (disposed || inFlight) {
            result.success(null)
            return
        }
        val window = activity.window
        val decorView = window?.decorView
        if (window == null || decorView == null || decorView.width <= 0 || decorView.height <= 0) {
            result.success(null)
            return
        }

        val webView = if (webViewIdentifier != null) {
            val bound = WebViewFlutterAndroidExternalApi.getWebView(engine, webViewIdentifier)
            if (bound != null &&
                bound.isAttachedToWindow &&
                bound.windowVisibility == View.VISIBLE &&
                bound.visibility == View.VISIBLE &&
                bound.alpha >= 0.5f &&
                bound.width > 0 &&
                bound.height > 0
            ) {
                bound
            } else {
                null
            }
        } else {
            findTopmostVisibleWebView(decorView)
        }
        if (webView == null) {
            result.success(null)
            return
        }

        val visibleRectInWindow = computeVisibleRectInWindow(webView, decorView)
        if (visibleRectInWindow == null ||
            visibleRectInWindow.width() <= 0 ||
            visibleRectInWindow.height() <= 0
        ) {
            result.success(null)
            return
        }

        val (targetWidth, targetHeight) = computeTargetSize(
            visibleRectInWindow.width(),
            visibleRectInWindow.height(),
        )
        inFlight = true

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val bitmap = try {
                Bitmap.createBitmap(targetWidth, targetHeight, Bitmap.Config.ARGB_8888)
            } catch (_: OutOfMemoryError) {
                finish(result, null)
                return
            } catch (_: Exception) {
                finish(result, null)
                return
            }
            try {
                PixelCopy.request(
                    window,
                    visibleRectInWindow,
                    bitmap,
                    { copyResult ->
                        if (disposed) {
                            recycleSafely(bitmap)
                            inFlight = false
                            return@request
                        }
                        if (copyResult == PixelCopy.SUCCESS) {
                            encodeAndDeliver(bitmap, result)
                        } else {
                            recycleSafely(bitmap)
                            captureWithCanvas(webView, targetWidth, targetHeight, result)
                        }
                    },
                    mainHandler,
                )
            } catch (_: Exception) {
                recycleSafely(bitmap)
                captureWithCanvas(webView, targetWidth, targetHeight, result)
            }
        } else {
            captureWithCanvas(webView, targetWidth, targetHeight, result)
        }
    }

    private fun captureWithCanvas(
        webView: WebView,
        targetWidth: Int,
        targetHeight: Int,
        result: MethodChannel.Result,
    ) {
        if (disposed || webView.width <= 0 || webView.height <= 0) {
            finish(result, null)
            return
        }
        val bitmap = try {
            Bitmap.createBitmap(targetWidth, targetHeight, Bitmap.Config.ARGB_8888)
        } catch (_: OutOfMemoryError) {
            finish(result, null)
            return
        } catch (_: Exception) {
            finish(result, null)
            return
        }
        try {
            val canvas = Canvas(bitmap)
            val scaleX = targetWidth.toFloat() / webView.width.toFloat()
            val scaleY = targetHeight.toFloat() / webView.height.toFloat()
            canvas.scale(scaleX, scaleY)
            webView.draw(canvas)
        } catch (_: Exception) {
            recycleSafely(bitmap)
            finish(result, null)
            return
        }
        encodeAndDeliver(bitmap, result)
    }

    private fun encodeAndDeliver(bitmap: Bitmap, result: MethodChannel.Result) {
        try {
            backgroundExecutor.execute {
                val bytes = try {
                    compressBoundedJpeg(bitmap)
                } catch (_: Exception) {
                    null
                } finally {
                    recycleSafely(bitmap)
                }
                mainHandler.post { finish(result, bytes) }
            }
        } catch (_: RejectedExecutionException) {
            recycleSafely(bitmap)
            finish(result, null)
        }
    }

    private fun finish(result: MethodChannel.Result, bytes: ByteArray?) {
        inFlight = false
        if (!disposed) {
            result.success(bytes)
        }
    }

    private fun findTopmostVisibleWebView(view: View): WebView? {
        if (view.visibility != View.VISIBLE ||
            view.alpha <= 0.01f ||
            view.width <= 0 ||
            view.height <= 0 ||
            !view.isShown
        ) {
            return null
        }
        if (view is ViewGroup) {
            for (index in view.childCount - 1 downTo 0) {
                val child = view.getChildAt(index) ?: continue
                val found = findTopmostVisibleWebView(child)
                if (found != null) return found
            }
        }
        if (view is WebView) {
            val localVisible = Rect()
            if (view.getLocalVisibleRect(localVisible) &&
                localVisible.width() > 0 &&
                localVisible.height() > 0
            ) {
                return view
            }
        }
        return null
    }

    private fun computeVisibleRectInWindow(webView: WebView, decorView: View): Rect? {
        val localVisible = Rect()
        if (!webView.getLocalVisibleRect(localVisible)) return null
        val location = IntArray(2)
        webView.getLocationInWindow(location)
        val rect = Rect(
            location[0] + localVisible.left,
            location[1] + localVisible.top,
            location[0] + localVisible.right,
            location[1] + localVisible.bottom,
        )
        // Strictly clamp within both the WebView bounds and the window bounds.
        val webViewBoundsInWindow = Rect(
            location[0],
            location[1],
            location[0] + webView.width,
            location[1] + webView.height,
        )
        val windowBounds = Rect(0, 0, decorView.width, decorView.height)
        if (!rect.intersect(webViewBoundsInWindow) || !rect.intersect(windowBounds)) {
            return null
        }
        return rect
    }

    private fun computeTargetSize(width: Int, height: Int): Pair<Int, Int> {
        val longest = max(width, height)
        if (longest <= MAX_DIMENSION) return Pair(max(1, width), max(1, height))
        val ratio = MAX_DIMENSION.toFloat() / longest.toFloat()
        return Pair(
            max(1, (width * ratio).roundToInt()),
            max(1, (height * ratio).roundToInt()),
        )
    }

    private fun compressBoundedJpeg(bitmap: Bitmap): ByteArray? {
        val primary = encodeJpeg(bitmap, PRIMARY_JPEG_QUALITY)
        if (primary != null && primary.isNotEmpty() && primary.size <= MAX_BYTE_COUNT) {
            return primary
        }
        val fallback = encodeJpeg(bitmap, FALLBACK_JPEG_QUALITY)
        if (fallback != null && fallback.isNotEmpty() && fallback.size <= MAX_BYTE_COUNT) {
            return fallback
        }
        return null
    }

    private fun encodeJpeg(bitmap: Bitmap, quality: Int): ByteArray? {
        val out = ByteArrayOutputStream()
        return if (bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)) {
            out.toByteArray()
        } else {
            null
        }
    }

    private fun recycleSafely(bitmap: Bitmap) {
        if (!bitmap.isRecycled) {
            bitmap.recycle()
        }
    }

    fun dispose() {
        disposed = true
        inFlight = false
        channel.setMethodCallHandler(null)
        backgroundExecutor.shutdownNow()
    }

    private companion object {
        private const val CHANNEL_NAME = "ai_chat/application_snapshot"
        private const val METHOD_CAPTURE = "captureCurrentWebView"
        private const val MAX_DIMENSION = 1080
        private const val MAX_BYTE_COUNT = 1_048_576
        private const val PRIMARY_JPEG_QUALITY = 82
        private const val FALLBACK_JPEG_QUALITY = 65
    }
}
