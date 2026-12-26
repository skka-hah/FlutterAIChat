package com.example.ai_chat

import android.graphics.Matrix
import android.view.View
import io.flutter.embedding.android.AndroidTouchProcessor
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.webviewflutter.WebViewFlutterAndroidExternalApi

/** Keeps touches in Flutter coordinates as an inline WebView moves with its row. */
internal class InlineWebViewTouches(engine: FlutterEngine) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "ai_chat/inline_webview")
    private val processor = AndroidTouchProcessor(engine.renderer, true)

    init {
        channel.setMethodCallHandler { call, result ->
            val id = call.arguments as? Number
            if (call.method != "trackTouches" || id == null) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val view = WebViewFlutterAndroidExternalApi.getWebView(engine, id.toLong())
            if (view != null) {
                val binding = Binding(processor)
                view.addOnAttachStateChangeListener(binding)
                if (view.isAttachedToWindow) binding.onViewAttachedToWindow(view)
            }
            result.success(view != null)
        }
    }

    fun dispose() = channel.setMethodCallHandler(null)

    // A leased WebView can detach and return inside a new platform view host.
    private class Binding(private val processor: AndroidTouchProcessor) :
        View.OnAttachStateChangeListener {
        private var host: View? = null
        private val origin = IntArray(2)
        private val transform = Matrix()

        override fun onViewAttachedToWindow(view: View) {
            val container = view.parent as? View ?: return
            val flutter = container.parent as? FlutterView ?: return
            host = container
            container.setOnTouchListener { _, event ->
                // The embedding uses the preceding MOVE's host offset. During
                // a scroll that offset already belongs to a different frame.
                // Derive this event's translation from its own screen position.
                // Keep the original event tracked for Flutter's gesture arena
                // and subsequent WebView delivery of taps and horizontal drags.
                flutter.getLocationOnScreen(origin)
                transform.setTranslate(
                    event.rawX - event.x - origin[0],
                    event.rawY - event.y - origin[1]
                )
                processor.onTouchEvent(event, transform)
            }
        }

        override fun onViewDetachedFromWindow(view: View) {
            host?.setOnTouchListener(null)
            host = null
        }
    }
}
