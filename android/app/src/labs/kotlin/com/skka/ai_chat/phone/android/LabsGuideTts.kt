package com.skka.ai_chat.phone.android

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.util.Log
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong

/**
 * Clean offline Android [TextToSpeech] manager for Guided Co-Pilot voice prompts.
 *
 * - Lazily initialized on first [speak] call with [Locale.SIMPLIFIED_CHINESE]
 *   (falling back gracefully to [Locale.getDefault] if Chinese TTS data is unavailable).
 * - Uses [TextToSpeech.QUEUE_FLUSH] to interrupt prior utterances cleanly.
 * - Gracefully no-ops on devices without a TTS engine or when initialization fails.
 */
internal object LabsGuideTts {
    private const val TAG = "LabsGuideTts"
    private const val DEFAULT_SPEECH_RATE = 0.95f

    private val lock = Any()
    private val mainHandler: Handler by lazy { Handler(Looper.getMainLooper()) }
    private val utteranceSeq = AtomicLong(0L)

    private var tts: TextToSpeech? = null
    private var initialized: Boolean = false
    private var initializing: Boolean = false
    private var pendingText: String? = null
    private var pendingRate: Float = DEFAULT_SPEECH_RATE

    fun speak(
        context: Context,
        text: String,
        speechRate: Float = DEFAULT_SPEECH_RATE,
    ) {
        val cleaned = text.trim()
        if (cleaned.isEmpty()) return
        val clampedRate = speechRate.coerceIn(0.5f, 2.0f)
        val app = context.applicationContext

        val readyEngine: TextToSpeech?
        var shouldStartInit = false
        synchronized(lock) {
            if (initialized && tts != null) {
                readyEngine = tts
                pendingText = null
            } else {
                readyEngine = null
                pendingText = cleaned
                pendingRate = clampedRate
                if (!initializing) {
                    initializing = true
                    shouldStartInit = true
                }
            }
        }

        if (readyEngine != null) {
            dispatchSpeak(readyEngine, cleaned, clampedRate)
            return
        }

        if (shouldStartInit) {
            runOnMain {
                initializeEngineOnMain(app)
            }
        }
    }

    fun stop() {
        val engine = synchronized(lock) {
            pendingText = null
            tts
        }
        if (engine != null) {
            try {
                engine.stop()
            } catch (error: RuntimeException) {
                Log.w(TAG, "Failed to stop TTS: ${error.javaClass.simpleName}")
            }
        }
    }

    fun shutdown() {
        val engine = synchronized(lock) {
            pendingText = null
            initialized = false
            initializing = false
            val current = tts
            tts = null
            current
        }
        if (engine != null) {
            try {
                engine.stop()
            } catch (_: RuntimeException) {
            }
            try {
                engine.shutdown()
            } catch (error: RuntimeException) {
                Log.w(TAG, "Failed to shutdown TTS: ${error.javaClass.simpleName}")
            }
        }
    }

    private fun initializeEngineOnMain(app: Context) {
        var created: TextToSpeech? = null
        try {
            created = TextToSpeech(app) { status ->
                onEngineInitialized(created, status)
            }
            synchronized(lock) {
                // If shutdown() raced while constructing, discard immediately.
                if (!initializing) {
                    try {
                        created.shutdown()
                    } catch (_: RuntimeException) {
                    }
                    return
                }
                tts = created
            }
        } catch (error: Throwable) {
            Log.w(TAG, "TTS unavailable on device: ${error.javaClass.simpleName}")
            synchronized(lock) {
                initializing = false
                initialized = false
                pendingText = null
                tts = null
            }
        }
    }

    private fun onEngineInitialized(engine: TextToSpeech?, status: Int) {
        if (engine == null || status != TextToSpeech.SUCCESS) {
            Log.w(TAG, "TTS initialization failed (status=$status)")
            synchronized(lock) {
                if (tts === engine) {
                    tts = null
                }
                initializing = false
                initialized = false
                pendingText = null
            }
            try {
                engine?.shutdown()
            } catch (_: RuntimeException) {
            }
            return
        }

        configureLocale(engine)

        val queuedText: String?
        val queuedRate: Float
        val stillActive: Boolean
        synchronized(lock) {
            if (tts !== engine) {
                stillActive = false
                queuedText = null
                queuedRate = DEFAULT_SPEECH_RATE
            } else {
                stillActive = true
                initializing = false
                initialized = true
                queuedText = pendingText
                queuedRate = pendingRate
                pendingText = null
            }
        }

        if (!stillActive) {
            try {
                engine.shutdown()
            } catch (_: RuntimeException) {
            }
            return
        }

        if (!queuedText.isNullOrBlank()) {
            dispatchSpeak(engine, queuedText, queuedRate)
        }
    }

    private fun configureLocale(engine: TextToSpeech) {
        try {
            val zhResult = engine.setLanguage(Locale.SIMPLIFIED_CHINESE)
            if (zhResult == TextToSpeech.LANG_MISSING_DATA ||
                zhResult == TextToSpeech.LANG_NOT_SUPPORTED
            ) {
                engine.setLanguage(Locale.getDefault())
            }
        } catch (error: RuntimeException) {
            Log.w(TAG, "Could not configure TTS locale: ${error.javaClass.simpleName}")
        }
    }

    private fun dispatchSpeak(engine: TextToSpeech, text: String, speechRate: Float) {
        try {
            engine.setSpeechRate(speechRate)
            val utteranceId = "labs_guide_${utteranceSeq.incrementAndGet()}"
            engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, utteranceId)
        } catch (error: RuntimeException) {
            Log.w(TAG, "TTS speak failed: ${error.javaClass.simpleName}")
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }
}
