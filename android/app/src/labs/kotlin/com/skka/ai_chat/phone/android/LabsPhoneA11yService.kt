package com.skka.ai_chat.phone.android

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.util.Base64
import android.util.Log
import android.view.Display
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import com.skka.ai_chat.phone.A11yState
import com.skka.ai_chat.phone.ElementSource
import com.skka.ai_chat.phone.GuideAnnotation
import com.skka.ai_chat.phone.GuideStepSpec
import com.skka.ai_chat.phone.GuideWaitResult
import com.skka.ai_chat.phone.GuideWaitStatus
import com.skka.ai_chat.phone.PhoneCore
import com.skka.ai_chat.phone.PhoneErrorCodes
import com.skka.ai_chat.phone.PhonePolicies
import com.skka.ai_chat.phone.PhoneSafetyBlockException
import com.skka.ai_chat.phone.PhoneSafetyGate
import com.skka.ai_chat.phone.RectBounds
import com.skka.ai_chat.phone.ScreenElement
import com.skka.ai_chat.phone.ScreenFormatter
import com.skka.ai_chat.phone.ScreenFrame
import com.skka.ai_chat.phone.ScreenshotImage
import java.io.ByteArrayOutputStream
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.random.Random

/**
 * Labs-only AccessibilityService powering screen inspection (A11y tree + API 30+ OCR fallback),
 * layered Chinese text input, gesture dispatch, and immediate screen-off task termination.
 */
class LabsPhoneA11yService : AccessibilityService() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val screenshotExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "labs-phone-screenshot").apply { isDaemon = true }
    }
    private data class SecureProbeCacheEntry(
        val key: String,
        val isSecure: Boolean,
        val checkedAtMs: Long,
    )
    @Volatile
    private var secureProbeCache: SecureProbeCacheEntry? = null

    @Volatile
    private var guideEventListener: GuideEventListener? = null

    private data class RevealedGraceTarget(
        val element: ScreenElement,
        val packageName: String,
        val revealedDigest: String,
        val revealedAtMs: Long,
        val tappedDuringGrace: AtomicBoolean = AtomicBoolean(false),
        @Volatile var tapDetail: String? = null,
    )

    @Volatile
    private var revealedGraceTarget: RevealedGraceTarget? = null

    fun interface GuideEventListener {
        fun onGuideAccessibilityEvent(eventType: Int, packageName: String)
    }

    fun setGuideEventListener(listener: GuideEventListener?) {
        guideEventListener = listener
    }

    fun clearRevealedGraceTarget() {
        revealedGraceTarget = null
    }

    internal class GuideWaitHandle {
        private val lock = Object()
        @Volatile private var signalResult: GuideWaitResult? = null
        private var pendingEventType: Int = 0

        fun signal(result: GuideWaitResult) {
            synchronized(lock) {
                if (signalResult == null) {
                    signalResult = result
                    lock.notifyAll()
                }
            }
        }

        fun currentSignal(): GuideWaitResult? = signalResult

        internal fun notifyStateChanged() {
            synchronized(lock) {
                lock.notifyAll()
            }
        }

        internal fun notifyA11yEvent(eventType: Int) {
            synchronized(lock) {
                if (pendingEventType == 0 ||
                    eventType == AccessibilityEvent.TYPE_VIEW_CLICKED ||
                    eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED ||
                    (eventType == AccessibilityEvent.TYPE_VIEW_SCROLLED &&
                        pendingEventType == AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
                ) {
                    pendingEventType = eventType
                }
                lock.notifyAll()
            }
        }

        internal fun awaitWakeup(timeoutMs: Long): Pair<GuideWaitResult?, Int> {
            synchronized(lock) {
                signalResult?.let { return it to 0 }
                if (pendingEventType != 0) {
                    val ev = pendingEventType
                    pendingEventType = 0
                    return null to ev
                }
                if (timeoutMs > 0L) {
                    try {
                        lock.wait(timeoutMs)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                        return GuideWaitResult(GuideWaitStatus.CANCELLED, detail = "interrupted") to 0
                    }
                }
                signalResult?.let { return it to 0 }
                val ev = pendingEventType
                pendingEventType = 0
                return null to ev
            }
        }

        internal fun sleepInterruptible(ms: Long): GuideWaitResult? {
            if (ms <= 0L) return signalResult
            val deadline = SystemClock.uptimeMillis() + ms
            synchronized(lock) {
                while (signalResult == null) {
                    val rem = deadline - SystemClock.uptimeMillis()
                    if (rem <= 0L) break
                    try {
                        lock.wait(rem)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                        return GuideWaitResult(GuideWaitStatus.CANCELLED, detail = "interrupted")
                    }
                }
                return signalResult
            }
        }
    }

    private var screenReceiverRegistered = false
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    LabsPhoneHost.onScreenOff()
                }
                Intent.ACTION_USER_PRESENT -> {
                    LabsPhoneHost.onScreenUnlocked()
                }
            }
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        registerScreenBroadcasts()
        LabsPhoneHost.notifyStatusChanged()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val pkg = event?.packageName?.toString()?.trim()?.takeIf { it.isNotEmpty() } ?: return
        val eventType = event.eventType
        if (eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            if (pkg != applicationContext.packageName) {
                currentForegroundPackage = pkg
            } else {
                // Only update foreground package to own app if it is an activity window (not overlay).
                val cls = event.className?.toString().orEmpty()
                if (!cls.contains("FrameLayout") && !cls.contains("LinearLayout")) {
                    currentForegroundPackage = pkg
                }
            }
        }
        if (eventType == AccessibilityEvent.TYPE_VIEW_CLICKED ||
            eventType == AccessibilityEvent.TYPE_VIEW_SCROLLED ||
            eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED ||
            eventType == AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
        ) {
            guideEventListener?.onGuideAccessibilityEvent(eventType, pkg)
            observeRevealedGraceWindow(event, eventType, pkg)
        }
    }

    private fun observeRevealedGraceWindow(
        event: AccessibilityEvent,
        eventType: Int,
        pkg: String,
    ) {
        val grace = revealedGraceTarget ?: return
        val now = SystemClock.uptimeMillis()
        if (now - grace.revealedAtMs > REVEAL_GRACE_WINDOW_MS) {
            revealedGraceTarget = null
            return
        }
        if (pkg == applicationContext.packageName) return
        if (eventType != AccessibilityEvent.TYPE_VIEW_CLICKED &&
            eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
        ) {
            return
        }
        val matchesTargetOrTransition = if (eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            true
        } else {
            val source = try {
                event.source
            } catch (_: RuntimeException) {
                null
            }
            if (source != null) {
                try {
                    val r = Rect()
                    source.getBoundsInScreen(r)
                    val b = grace.element.bounds
                    val tol = 48
                    r.right + tol >= b.left &&
                        r.left - tol <= b.right &&
                        r.bottom + tol >= b.top &&
                        r.top - tol <= b.bottom
                } finally {
                    safeRecycle(source)
                }
            } else {
                true
            }
        }
        if (matchesTargetOrTransition && grace.tappedDuringGrace.compareAndSet(false, true)) {
            grace.tapDetail = if (eventType == AccessibilityEvent.TYPE_VIEW_CLICKED) {
                "grace_captured_click"
            } else {
                "grace_captured_window_change"
            }
            LabsGuideCanvasOverlay.clear()
            LabsGuideTts.stop()
            LabsPhoneHost.showThinkingStatus("已操作，正在分析下一步…")
        }
    }

    override fun onInterrupt() {
        // No-op: service remains connected unless unbound/destroyed.
    }

    override fun onUnbind(intent: Intent?): Boolean {
        teardownInstance()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        teardownInstance()
        screenshotExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun teardownInstance() {
        if (instance === this) {
            instance = null
        }
        unregisterScreenBroadcasts()
        LabsPhoneHost.notifyStatusChanged()
    }

    private fun registerScreenBroadcasts() {
        if (screenReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(screenReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(screenReceiver, filter)
            }
            screenReceiverRegistered = true
        } catch (error: RuntimeException) {
            Log.w(TAG, "Could not register screen-off receiver: ${error.javaClass.simpleName}")
        }
    }

    private fun unregisterScreenBroadcasts() {
        if (!screenReceiverRegistered) return
        screenReceiverRegistered = false
        try {
            unregisterReceiver(screenReceiver)
        } catch (_: RuntimeException) {
        }
    }

    // -------------------------------------------------------------------------
    // Screen Capture (A11y tree + sparse-tree ML Kit Chinese OCR fallback)
    // -------------------------------------------------------------------------

    fun captureScreen(allowOcr: Boolean, includeDetails: Boolean): ScreenFrame? {
        val (screenW, screenH) = getScreenDimensions()
        val root = obtainTargetRootNode() ?: return null

        val packageName: String
        val windowId: Int
        val elements = ArrayList<ScreenElement>()
        try {
            packageName = root.packageName?.toString()?.trim().orEmpty()
                .ifEmpty { currentForegroundPackage.orEmpty() }
            windowId = root.windowId
            if (packageName.isNotEmpty() && packageName != applicationContext.packageName) {
                currentForegroundPackage = packageName
            }
            val idCounter = intArrayOf(0)
            traverseNode(
                node = root,
                depth = 0,
                parentElementId = null,
                screenW = screenW,
                screenH = screenH,
                includeDetails = includeDetails,
                idCounter = idCounter,
                out = elements,
            )
        } finally {
            safeRecycle(root)
        }

        val nowMs = System.currentTimeMillis()
        val preliminary = ScreenFrame(
            screenId = "pending",
            packageName = packageName,
            elements = elements,
            capturedAtMs = nowMs,
            secureWindow = false,
            ocrApplied = false,
            screenWidth = screenW,
            screenHeight = screenH,
        )

        // PhoneCore already applies AUTO_OCR_SPARSE_THRESHOLD when allowOcr is null;
        // reaching here with allowOcr == true means OCR was either explicitly requested
        // (e.g. <canvas>/custom views) or already triggered by a sparse accessibility tree.
        val needsOcr = allowOcr
        val currentPolicies = try {
            LabsPhoneHost.policies()
        } catch (_: RuntimeException) {
            PhonePolicies.default()
        }
        val probeKey = "$packageName#$windowId"
        val cachedProbe = secureProbeCache?.takeIf {
            it.key == probeKey && nowMs - it.checkedAtMs in 0..SECURE_PROBE_CACHE_TTL_MS
        }
        if (cachedProbe?.isSecure == true) {
            return preliminary.copy(
                secureWindow = true,
                ocrApplied = false,
                ocrSkippedReason = "secure_window",
            )
        }

        val shouldProbeSecure = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            cachedProbe == null &&
            shouldProbeSecureWindow(packageName, elements, currentPolicies)

        if (!needsOcr && !shouldProbeSecure) {
            return preliminary
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return if (allowOcr) {
                preliminary.copy(ocrSkippedReason = "api_below_30")
            } else {
                preliminary
            }
        }

        return when (val shot = captureBitmapForOcr()) {
            is ScreenshotOutcome.Success -> {
                secureProbeCache = SecureProbeCacheEntry(
                    key = probeKey,
                    isSecure = false,
                    checkedAtMs = System.currentTimeMillis(),
                )
                val bitmap = shot.bitmap
                if (!needsOcr) {
                    if (!bitmap.isRecycled) bitmap.recycle()
                    return preliminary
                }
                val ocrElements = try {
                    LabsLocalOcr.extractTextElements(
                        bitmap = bitmap,
                        startId = elements.size + 1,
                        existingElements = elements,
                    )
                } finally {
                    if (!bitmap.isRecycled) {
                        bitmap.recycle()
                    }
                }
                preliminary.copy(
                    elements = elements + ocrElements,
                    ocrApplied = ocrElements.isNotEmpty(),
                    ocrSkippedReason = if (ocrElements.isEmpty()) "ocr_empty" else null,
                )
            }
            is ScreenshotOutcome.SecureWindow -> {
                secureProbeCache = SecureProbeCacheEntry(
                    key = probeKey,
                    isSecure = true,
                    checkedAtMs = System.currentTimeMillis(),
                )
                preliminary.copy(
                    secureWindow = true,
                    ocrApplied = false,
                    ocrSkippedReason = "secure_window",
                )
            }
            is ScreenshotOutcome.Failed -> {
                if (needsOcr) {
                    preliminary.copy(
                        ocrApplied = false,
                        ocrSkippedReason = shot.reason,
                    )
                } else {
                    preliminary
                }
            }
        }
    }

    /**
     * L3 Visual Screenshot capture with privacy secret-field masking and optional Set-of-Mark (SoM) tags.
     * Hides both the floating island and guide canvas cleanly during capture and returns `null` on
     * `FLAG_SECURE` windows or capture failure.
     */
    fun captureVisualScreenshot(
        elements: List<ScreenElement>,
        drawSomLabels: Boolean,
    ): ScreenshotImage? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val shot = captureBitmapForOcr()
        if (shot !is ScreenshotOutcome.Success) return null

        val rawBitmap = shot.bitmap
        var workingBitmap: Bitmap? = null
        try {
            val srcW = rawBitmap.width.coerceAtLeast(1)
            val srcH = rawBitmap.height.coerceAtLeast(1)
            val maxDim = maxOf(srcW, srcH)
            val scale = if (maxDim > MAX_VISUAL_SCREENSHOT_DIM) {
                MAX_VISUAL_SCREENSHOT_DIM.toFloat() / maxDim.toFloat()
            } else {
                1f
            }
            val outW = (srcW * scale).toInt().coerceAtLeast(1)
            val outH = (srcH * scale).toInt().coerceAtLeast(1)

            workingBitmap = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(workingBitmap)
            val bitmapPaint = Paint(Paint.FILTER_BITMAP_FLAG)
            canvas.drawBitmap(
                rawBitmap,
                Rect(0, 0, srcW, srcH),
                Rect(0, 0, outW, outH),
                bitmapPaint,
            )

            val (screenW, screenH) = getScreenDimensions()
            val elemScaleX = outW.toFloat() / screenW.coerceAtLeast(1).toFloat()
            val elemScaleY = outH.toFloat() / screenH.coerceAtLeast(1).toFloat()

            // 1. Mask all password/secret element regions with solid opaque dark rectangles.
            val maskPaint = Paint().apply {
                color = COLOR_SECRET_MASK
                style = Paint.Style.FILL
            }
            for (el in elements) {
                if (!el.bounds.isValid) continue
                if (isSecretElementForMasking(el)) {
                    val pad = 3f
                    val l = (el.bounds.left * elemScaleX - pad).coerceIn(0f, outW.toFloat())
                    val t = (el.bounds.top * elemScaleY - pad).coerceIn(0f, outH.toFloat())
                    val r = (el.bounds.right * elemScaleX + pad).coerceIn(0f, outW.toFloat())
                    val b = (el.bounds.bottom * elemScaleY + pad).coerceIn(0f, outH.toFloat())
                    if (r > l && b > t) {
                        canvas.drawRect(l, t, r, b, maskPaint)
                    }
                }
            }

            // 2. Optionally draw numbered Set-of-Mark corner tags ([1], [2]...) on clearest interactive elements.
            if (drawSomLabels) {
                drawSomTagsOnCanvas(
                    canvas = canvas,
                    elements = elements,
                    scaleX = elemScaleX,
                    scaleY = elemScaleY,
                    outW = outW,
                    outH = outH,
                )
            }

            val baos = ByteArrayOutputStream()
            if (!workingBitmap.compress(Bitmap.CompressFormat.JPEG, VISUAL_SCREENSHOT_JPEG_QUALITY, baos)) {
                return null
            }
            val encoded = Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
            return ScreenshotImage(
                base64Jpeg = encoded,
                mimeType = "image/jpeg",
                width = outW,
                height = outH,
                somAnnotated = drawSomLabels,
            )
        } catch (error: RuntimeException) {
            Log.w(TAG, "captureVisualScreenshot failed: ${error.javaClass.simpleName}")
            return null
        } finally {
            if (workingBitmap != null && !workingBitmap.isRecycled) {
                workingBitmap.recycle()
            }
            if (!rawBitmap.isRecycled) {
                rawBitmap.recycle()
            }
        }
    }

    private fun isSecretElementForMasking(el: ScreenElement): Boolean =
        el.password ||
            PhoneSafetyGate.matchesSecretPattern(el.text) ||
            PhoneSafetyGate.matchesSecretPattern(el.contentDesc) ||
            PhoneSafetyGate.matchesSecretPattern(el.viewId)

    private fun drawSomTagsOnCanvas(
        canvas: Canvas,
        elements: List<ScreenElement>,
        scaleX: Float,
        scaleY: Float,
        outW: Int,
        outH: Int,
    ) {
        val candidates = elements
            .filter { el ->
                el.bounds.isValid &&
                    !isSecretElementForMasking(el) &&
                    el.bounds.width >= 10 &&
                    el.bounds.height >= 10 &&
                    (el.clickable || el.editable || el.checkable || el.text.isNotBlank() || el.contentDesc.isNotBlank())
            }
            .sortedWith(
                compareByDescending<ScreenElement> {
                    var score = 0
                    if (it.clickable || it.editable || it.checkable) score += 4
                    if (it.text.isNotBlank() || it.contentDesc.isNotBlank()) score += 2
                    if (it.bounds.area() < (outW.toLong() * outH.toLong() * 3L)) score += 1
                    score
                }.thenBy { it.bounds.top }.thenBy { it.bounds.left },
            )
            .take(MAX_SOM_ELEMENTS)

        val outlinePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.parseColor("#99D97757")
            style = Paint.Style.STROKE
            strokeWidth = 1.6f
        }
        val tagBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.parseColor("#E618181F")
            style = Paint.Style.FILL
        }
        val tagBorderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.parseColor("#FFD97757")
            style = Paint.Style.STROKE
            strokeWidth = 1.2f
        }
        val tagTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = (minOf(outW, outH) * 0.024f).coerceIn(13f, 20f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            textAlign = Paint.Align.CENTER
        }

        val placedTags = ArrayList<RectF>(candidates.size)
        val fm = tagTextPaint.fontMetrics
        val tagHeight = (fm.descent - fm.ascent) + 6f

        for (el in candidates) {
            val l = (el.bounds.left * scaleX).coerceIn(0f, outW.toFloat())
            val t = (el.bounds.top * scaleY).coerceIn(0f, outH.toFloat())
            val r = (el.bounds.right * scaleX).coerceIn(0f, outW.toFloat())
            val b = (el.bounds.bottom * scaleY).coerceIn(0f, outH.toFloat())
            if (r - l < 4f || b - t < 4f) continue

            canvas.drawRoundRect(RectF(l, t, r, b), 5f, 5f, outlinePaint)

            val label = "[${el.id}]"
            val tagWidth = tagTextPaint.measureText(label) + 10f
            var tagLeft = l.coerceIn(2f, (outW - tagWidth - 2f).coerceAtLeast(2f))
            var tagTop = (t - tagHeight * 0.35f).coerceIn(2f, (outH - tagHeight - 2f).coerceAtLeast(2f))

            // Light de-confliction so adjacent SoM corner badges remain readable.
            var rect = RectF(tagLeft, tagTop, tagLeft + tagWidth, tagTop + tagHeight)
            for (attempt in 0 until 3) {
                if (placedTags.none { RectF.intersects(it, rect) }) break
                tagLeft = (tagLeft + tagWidth * 0.8f).coerceIn(2f, (outW - tagWidth - 2f).coerceAtLeast(2f))
                rect = RectF(tagLeft, tagTop, tagLeft + tagWidth, tagTop + tagHeight)
            }
            placedTags.add(rect)

            canvas.drawRoundRect(rect, 5f, 5f, tagBgPaint)
            canvas.drawRoundRect(rect, 5f, 5f, tagBorderPaint)
            val baseline = rect.centerY() - (fm.ascent + fm.descent) / 2f
            canvas.drawText(label, rect.centerX(), baseline, tagTextPaint)
        }
    }

    // -------------------------------------------------------------------------
    // Event-Driven Guide Step Observer + Zero-Token Local Scroll Hunter
    // -------------------------------------------------------------------------

    internal fun waitForUserGuideAction(
        spec: GuideStepSpec,
        initialFrame: ScreenFrame?,
        shouldCancel: () -> Boolean,
        waitHandle: GuideWaitHandle,
        isPaused: () -> Boolean = { LabsOverlayIsland.isPaused() },
    ): GuideWaitResult {
        val ownPkg = applicationContext.packageName
        val initialPkg = initialFrame?.packageName?.trim().orEmpty()
        val initialDigest = initialFrame?.let { ScreenFormatter.digest(it) }

        // If the user already tapped a Scroll-Hunter revealed target during the post-reveal
        // grace window while the LLM was thinking, capture that action smoothly right away.
        consumeRevealedGraceTapIfApplicable(spec, initialFrame, initialDigest, ownPkg)?.let { graceResult ->
            LabsGuideCanvasOverlay.clear()
            LabsGuideTts.stop()
            return graceResult
        }

        val scrollKeywords = buildList {
            addAll(spec.scrollTargetKeywords)
            for (ann in spec.annotations) {
                if (ann is GuideAnnotation.SwipeHint) {
                    addAll(ann.scrollTargetKeywords)
                }
            }
        }.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        val isScrollHunterActive = scrollKeywords.isNotEmpty()

        val listener = GuideEventListener { eventType, pkg ->
            // Ignore clicks/changes coming from our own floating capsule when guiding another app.
            if (pkg == ownPkg && initialPkg.isNotEmpty() && initialPkg != ownPkg) {
                return@GuideEventListener
            }
            waitHandle.notifyA11yEvent(eventType)
        }

        setGuideEventListener(listener)
        var remainingBudgetMs = spec.timeoutMs.coerceAtLeast(1_000L)
        var lastClockMs = SystemClock.uptimeMillis()
        var lastScrollHuntAtMs = 0L
        var lastActionPollAtMs = 0L
        var sawClickOrStateChange = false

        try {
            while (true) {
                waitHandle.currentSignal()?.let { return it }
                if (shouldCancel()) {
                    return GuideWaitResult(GuideWaitStatus.CANCELLED, detail = "cancelled")
                }

                val now = SystemClock.uptimeMillis()
                val pausedNow = isPaused()
                if (!pausedNow) {
                    remainingBudgetMs -= (now - lastClockMs).coerceAtLeast(0L)
                }
                lastClockMs = now

                if (!pausedNow && remainingBudgetMs <= 0L) {
                    return GuideWaitResult(GuideWaitStatus.TIMEOUT, detail = "timeout_${spec.timeoutMs}ms")
                }

                val waitSlice = if (pausedNow) {
                    GUIDE_POLL_INTERVAL_MS
                } else {
                    minOf(GUIDE_POLL_INTERVAL_MS, remainingBudgetMs.coerceAtLeast(1L))
                }
                val (signal, eventType) = waitHandle.awaitWakeup(waitSlice)
                if (signal != null) return signal
                if (shouldCancel()) {
                    return GuideWaitResult(GuideWaitStatus.CANCELLED, detail = "cancelled")
                }
                if (isPaused()) {
                    // Freeze timeout clock and ignore transient UI churn while paused.
                    lastClockMs = SystemClock.uptimeMillis()
                    continue
                }

                if (eventType == AccessibilityEvent.TYPE_VIEW_CLICKED ||
                    eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
                ) {
                    sawClickOrStateChange = true
                }

                val checkNow = SystemClock.uptimeMillis()

                // 1. Zero-token Local Scroll Hunter: watch scroll/content events without OCR or LLM.
                if (isScrollHunterActive &&
                    (eventType == AccessibilityEvent.TYPE_VIEW_SCROLLED ||
                        eventType == AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED ||
                        eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED ||
                        eventType == 0) &&
                    (checkNow - lastScrollHuntAtMs >= SCROLL_HUNTER_THROTTLE_MS)
                ) {
                    lastScrollHuntAtMs = checkNow
                    val fresh = captureScreen(allowOcr = false, includeDetails = false)
                    if (fresh != null) {
                        if (initialPkg.isNotEmpty() &&
                            fresh.packageName.isNotEmpty() &&
                            fresh.packageName != initialPkg &&
                            fresh.packageName != ownPkg
                        ) {
                            LabsGuideCanvasOverlay.clear()
                            LabsGuideTts.stop()
                            return GuideWaitResult(
                                status = GuideWaitStatus.USER_ACTED,
                                detail = "app_switched:${fresh.packageName}",
                            )
                        }
                        val matched = findScrollHunterMatch(fresh, scrollKeywords)
                        if (matched != null) {
                            val (element, keyword) = matched
                            val label = ScreenFormatter.safeDisplayText(element).ifEmpty { keyword }
                            LabsGuideCanvasOverlay.flashTargetRevealed(
                                context = applicationContext,
                                element = element,
                                instruction = "找到了，请点击「$label」",
                            )
                            triggerGentleHaptic()
                            if (LabsPhoneHost.ttsEnabled()) {
                                LabsGuideTts.speak(applicationContext, "找到了，点这里")
                            }
                            val freshDigest = ScreenFormatter.digest(fresh)
                            revealedGraceTarget = RevealedGraceTarget(
                                element = element,
                                packageName = fresh.packageName,
                                revealedDigest = freshDigest,
                                revealedAtMs = SystemClock.uptimeMillis(),
                            )
                            // Short grace beat: if user immediately taps the newly revealed target,
                            // capture it cleanly as USER_ACTED instead of losing the tap.
                            val quickWake = waitHandle.awaitWakeup(SCROLL_REVEAL_QUICK_TAP_MS)
                            if (quickWake.first != null) return quickWake.first!!
                            if (quickWake.second == AccessibilityEvent.TYPE_VIEW_CLICKED ||
                                quickWake.second == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
                            ) {
                                val debounceSig = waitHandle.sleepInterruptible(USER_ACTION_DEBOUNCE_MS)
                                if (debounceSig != null) return debounceSig
                                val afterTap = captureScreen(allowOcr = false, includeDetails = false)
                                if (afterTap != null) {
                                    val tappedReason = detectMeaningfulUserAction(
                                        initialFrame = fresh,
                                        initialDigest = freshDigest,
                                        freshFrame = afterTap,
                                        targetElement = element,
                                        sawClickOrStateChange = true,
                                        ownPkg = ownPkg,
                                    )
                                    if (tappedReason != null) {
                                        revealedGraceTarget = null
                                        LabsGuideCanvasOverlay.clear()
                                        LabsGuideTts.stop()
                                        return GuideWaitResult(
                                            status = GuideWaitStatus.USER_ACTED,
                                            detail = "tapped_revealed_target:$keyword:$tappedReason",
                                            matchedElement = element,
                                        )
                                    }
                                }
                            }
                            return GuideWaitResult(
                                status = GuideWaitStatus.TARGET_REVEALED,
                                detail = "matched '$keyword'",
                                matchedElement = element,
                            )
                        }
                    }
                    // Continue waiting for scroll target unless user clicked something meaningful.
                    if (!sawClickOrStateChange) continue
                }

                // 2. Event-driven User Acted detection (debounced 320ms on clicks/state/content changes).
                val shouldInspectAction = when (eventType) {
                    AccessibilityEvent.TYPE_VIEW_CLICKED,
                    AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED,
                    AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED,
                    -> {
                        val interrupted = waitHandle.sleepInterruptible(USER_ACTION_DEBOUNCE_MS)
                        if (interrupted != null) return interrupted
                        if (shouldCancel()) {
                            return GuideWaitResult(GuideWaitStatus.CANCELLED, detail = "cancelled")
                        }
                        if (isPaused()) {
                            lastClockMs = SystemClock.uptimeMillis()
                            false
                        } else {
                            true
                        }
                    }
                    0 -> (checkNow - lastActionPollAtMs >= GUIDE_POLL_INTERVAL_MS)
                    else -> false
                }
                if (!shouldInspectAction) continue

                lastActionPollAtMs = SystemClock.uptimeMillis()
                val fresh = captureScreen(allowOcr = false, includeDetails = false) ?: continue
                val reason = detectMeaningfulUserAction(
                    initialFrame = initialFrame,
                    initialDigest = initialDigest,
                    freshFrame = fresh,
                    targetElement = spec.targetElement,
                    sawClickOrStateChange = sawClickOrStateChange,
                    ownPkg = ownPkg,
                )
                if (reason != null) {
                    LabsGuideCanvasOverlay.clear()
                    LabsGuideTts.stop()
                    return GuideWaitResult(
                        status = GuideWaitStatus.USER_ACTED,
                        detail = reason,
                    )
                }
            }
        } finally {
            setGuideEventListener(null)
        }
    }

    private fun consumeRevealedGraceTapIfApplicable(
        spec: GuideStepSpec,
        initialFrame: ScreenFrame?,
        initialDigest: String?,
        ownPkg: String,
    ): GuideWaitResult? {
        val grace = revealedGraceTarget ?: return null
        val ageMs = SystemClock.uptimeMillis() - grace.revealedAtMs
        if (ageMs > REVEAL_GRACE_WINDOW_MS) {
            revealedGraceTarget = null
            return null
        }
        if (!grace.tappedDuringGrace.get()) return null

        val targetsSameControl = spec.targetElement == null ||
            (abs(spec.targetElement.bounds.centerX - grace.element.bounds.centerX) <= 84 &&
                abs(spec.targetElement.bounds.centerY - grace.element.bounds.centerY) <= 84)
        if (!targetsSameControl) return null

        val fresh = captureScreen(allowOcr = false, includeDetails = false) ?: return null
        val reason = detectMeaningfulUserAction(
            initialFrame = initialFrame,
            initialDigest = initialDigest ?: grace.revealedDigest,
            freshFrame = fresh,
            targetElement = spec.targetElement ?: grace.element,
            sawClickOrStateChange = true,
            ownPkg = ownPkg,
        )
        if (reason != null) {
            revealedGraceTarget = null
            return GuideWaitResult(
                status = GuideWaitStatus.USER_ACTED,
                detail = "${grace.tapDetail ?: "grace_window_tap"}:$reason",
                matchedElement = grace.element,
            )
        }
        return null
    }

    private fun findScrollHunterMatch(
        frame: ScreenFrame,
        keywords: List<String>,
    ): Pair<ScreenElement, String>? {
        for (el in frame.elements) {
            if (!el.bounds.isValid) continue
            if (isSecretElementForMasking(el)) continue
            val text = el.text.trim()
            val desc = el.contentDesc.trim()
            if (text.isEmpty() && desc.isEmpty()) continue
            for (kw in keywords) {
                if ((text.isNotEmpty() && text.contains(kw, ignoreCase = true)) ||
                    (desc.isNotEmpty() && desc.contains(kw, ignoreCase = true))
                ) {
                    return el to kw
                }
            }
        }
        return null
    }

    private fun detectMeaningfulUserAction(
        initialFrame: ScreenFrame?,
        initialDigest: String?,
        freshFrame: ScreenFrame,
        targetElement: ScreenElement?,
        sawClickOrStateChange: Boolean,
        ownPkg: String,
    ): String? {
        val initialPkg = initialFrame?.packageName?.trim().orEmpty()
        val freshPkg = freshFrame.packageName.trim()

        if (initialPkg.isNotEmpty() &&
            freshPkg.isNotEmpty() &&
            freshPkg != initialPkg &&
            freshPkg != ownPkg
        ) {
            return "package_changed:$freshPkg"
        }

        val freshDigest = ScreenFormatter.digest(freshFrame)
        val digestChanged = initialDigest != null && freshDigest != initialDigest

        if (targetElement != null) {
            val matched = findCorrespondingElement(freshFrame, targetElement)
            if (matched == null) {
                return "target_vanished"
            }
            if (targetElement.checkable && matched.checked != targetElement.checked) {
                return "target_checked_toggled"
            }
            if (sawClickOrStateChange && digestChanged) {
                return "target_clicked_screen_changed"
            }
            return null
        }

        if (sawClickOrStateChange && digestChanged) {
            return "user_acted_screen_changed"
        }
        if (initialFrame != null && digestChanged) {
            val prevLabels = initialFrame.elements
                .map { ScreenFormatter.safeDisplayText(it) }
                .filter { it.isNotEmpty() }
                .toSet()
            val currLabels = freshFrame.elements
                .map { ScreenFormatter.safeDisplayText(it) }
                .filter { it.isNotEmpty() }
                .toSet()
            val diffCount = (prevLabels - currLabels).size + (currLabels - prevLabels).size
            if (diffCount >= 3 && (prevLabels.isEmpty() || diffCount * 100 / maxOf(prevLabels.size, 1) >= 35)) {
                return "screen_content_changed"
            }
        }
        return null
    }

    private fun findCorrespondingElement(
        frame: ScreenFrame,
        target: ScreenElement,
    ): ScreenElement? {
        return frame.elements.firstOrNull { candidate ->
            val sameViewId = target.viewId.isNotEmpty() && candidate.viewId == target.viewId
            val sameText = target.text.isNotEmpty() && candidate.text == target.text
            val sameDesc = target.contentDesc.isNotEmpty() && candidate.contentDesc == target.contentDesc
            val nearBounds = abs(candidate.bounds.centerX - target.bounds.centerX) <= 72 &&
                abs(candidate.bounds.centerY - target.bounds.centerY) <= 72
            when {
                sameViewId && (sameText || sameDesc || nearBounds) -> true
                (sameText || sameDesc) && nearBounds -> true
                target.text.isEmpty() && target.contentDesc.isEmpty() && nearBounds && candidate.role == target.role -> true
                else -> false
            }
        }
    }

    private fun triggerGentleHaptic() {
        try {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            if (vibrator?.hasVibrator() == true) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    vibrator.vibrate(VibrationEffect.createOneShot(35L, VibrationEffect.DEFAULT_AMPLITUDE))
                } else {
                    @Suppress("DEPRECATION")
                    vibrator.vibrate(35L)
                }
            }
        } catch (_: Throwable) {
            // Optional feedback; safely ignored when VIBRATE permission is absent or device lacks vibrator.
        }
    }

    /** Self-check probe verifying API 30+ AccessibilityService screenshot capability. */
    fun probeScreenshotCapability(): Pair<Boolean, String> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return false to "当前系统 API ${Build.VERSION.SDK_INT} 低于 Android 11 (API 30)，无法使用无障碍截屏"
        }
        return when (val outcome = captureBitmapForOcr()) {
            is ScreenshotOutcome.Success -> {
                val w = outcome.bitmap.width
                val h = outcome.bitmap.height
                if (!outcome.bitmap.isRecycled) outcome.bitmap.recycle()
                true to "截屏通道正常 (${w}x${h})"
            }
            is ScreenshotOutcome.SecureWindow -> {
                true to "截屏通道可用（当前窗口启用了 FLAG_SECURE 保护）"
            }
            is ScreenshotOutcome.Failed -> {
                if (outcome.reason == "interval_too_short") {
                    true to "截屏通道可用（触发系统频率节流保护）"
                } else {
                    false to "截屏失败：${outcome.reason}"
                }
            }
        }
    }

    private sealed class ScreenshotOutcome {
        data class Success(val bitmap: Bitmap) : ScreenshotOutcome()
        data object SecureWindow : ScreenshotOutcome()
        data class Failed(val reason: String) : ScreenshotOutcome()
    }

    private fun captureBitmapForOcr(): ScreenshotOutcome {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return ScreenshotOutcome.Failed("api_below_30")
        }
        return LabsOverlayIsland.withHiddenForCapture {
            val latch = CountDownLatch(1)
            val resultRef = AtomicReference<ScreenshotOutcome>(ScreenshotOutcome.Failed("timeout"))
            try {
                takeScreenshot(
                    Display.DEFAULT_DISPLAY,
                    screenshotExecutor,
                    object : TakeScreenshotCallback {
                        override fun onSuccess(screenshot: ScreenshotResult) {
                            val buffer = screenshot.hardwareBuffer
                            try {
                                val wrapped = Bitmap.wrapHardwareBuffer(buffer, screenshot.colorSpace)
                                if (wrapped == null) {
                                    resultRef.set(ScreenshotOutcome.Failed("wrap_bitmap_null"))
                                } else {
                                    val copy = wrapped.copy(Bitmap.Config.ARGB_8888, false)
                                    wrapped.recycle()
                                    if (copy != null) {
                                        resultRef.set(ScreenshotOutcome.Success(copy))
                                    } else {
                                        resultRef.set(ScreenshotOutcome.Failed("copy_bitmap_null"))
                                    }
                                }
                            } catch (error: Exception) {
                                resultRef.set(ScreenshotOutcome.Failed(error.javaClass.simpleName))
                            } finally {
                                try {
                                    buffer.close()
                                } catch (_: Exception) {
                                }
                                latch.countDown()
                            }
                        }

                        override fun onFailure(errorCode: Int) {
                            val mapped = when (errorCode) {
                                ERROR_TAKE_SCREENSHOT_SECURE_WINDOW -> ScreenshotOutcome.SecureWindow
                                ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT -> ScreenshotOutcome.Failed("interval_too_short")
                                ERROR_TAKE_SCREENSHOT_NO_ACCESSIBILITY_ACCESS -> ScreenshotOutcome.Failed("no_accessibility_access")
                                ERROR_TAKE_SCREENSHOT_INVALID_DISPLAY -> ScreenshotOutcome.Failed("invalid_display")
                                else -> ScreenshotOutcome.Failed("error_$errorCode")
                            }
                            resultRef.set(mapped)
                            latch.countDown()
                        }
                    },
                )
            } catch (error: RuntimeException) {
                resultRef.set(ScreenshotOutcome.Failed(error.javaClass.simpleName))
                latch.countDown()
            }

            try {
                latch.await(SCREENSHOT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return@withHiddenForCapture ScreenshotOutcome.Failed("interrupted")
            }
            resultRef.get()
        }
    }

    private fun obtainTargetRootNode(): AccessibilityNodeInfo? {
        // Inspect interactive windows first so we skip our own floating overlay window cleanly.
        val windowList = try {
            windows
        } catch (_: RuntimeException) {
            null
        }
        if (!windowList.isNullOrEmpty()) {
            // Prefer active or focused TYPE_APPLICATION window.
            val appWindows = windowList
                .filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
                .sortedWith(
                    compareByDescending<AccessibilityWindowInfo> { it.isActive }
                        .thenByDescending { it.isFocused }
                        .thenByDescending { it.layer },
                )
            for (win in appWindows) {
                if (isOwnOverlayWindow(win)) continue
                val root = try {
                    win.root
                } catch (_: RuntimeException) {
                    null
                }
                if (root != null) {
                    return root
                }
            }
        }

        val activeRoot = try {
            rootInActiveWindow
        } catch (_: RuntimeException) {
            null
        }
        return activeRoot
    }

    private fun isOwnOverlayWindow(window: AccessibilityWindowInfo): Boolean {
        val title = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            window.title?.toString().orEmpty()
        } else {
            ""
        }
        if (title == LabsOverlayIsland.WINDOW_TITLE ||
            title == LabsGuideCanvasOverlay.WINDOW_TITLE ||
            title == LabsOverlayIsland.COMPLETION_WINDOW_TITLE ||
            title == "LabsPhoneConfirmCard"
        ) {
            return true
        }
        if (window.type != AccessibilityWindowInfo.TYPE_APPLICATION) {
            val root = try {
                window.root
            } catch (_: RuntimeException) {
                null
            }
            val pkg = root?.packageName?.toString()
            safeRecycle(root)
            if (pkg == applicationContext.packageName) return true
        }
        return false
    }

    private fun traverseNode(
        node: AccessibilityNodeInfo,
        depth: Int,
        parentElementId: Int?,
        screenW: Int,
        screenH: Int,
        includeDetails: Boolean,
        idCounter: IntArray,
        out: MutableList<ScreenElement>,
    ) {
        if (depth > MAX_TREE_DEPTH || out.size >= MAX_TREE_NODES) return
        if (!node.isVisibleToUser) return

        val rect = Rect()
        node.getBoundsInScreen(rect)
        val clamped = RectBounds(
            left = rect.left.coerceIn(0, screenW),
            top = rect.top.coerceIn(0, screenH),
            right = rect.right.coerceIn(0, screenW),
            bottom = rect.bottom.coerceIn(0, screenH),
        )
        if (!clamped.isValid) return

        val text = node.text?.toString()?.trim().orEmpty()
        val contentDesc = node.contentDescription?.toString()?.trim().orEmpty()
        val viewId = node.viewIdResourceName?.trim().orEmpty()
        val className = node.className?.toString()?.trim().orEmpty()
        val editable = node.isEditable || className.contains("EditText", ignoreCase = true)
        val clickable = node.isClickable || node.isLongClickable
        val scrollable = node.isScrollable
        val checkable = node.isCheckable
        @Suppress("DEPRECATION")
        val checked = node.isChecked
        val password = node.isPassword

        val meaningful = text.isNotEmpty() ||
            contentDesc.isNotEmpty() ||
            clickable ||
            editable ||
            scrollable ||
            checkable ||
            (includeDetails && viewId.isNotEmpty())

        var currentId = parentElementId
        if (meaningful && out.size < MAX_TREE_NODES) {
            val id = ++idCounter[0]
            currentId = id
            out.add(
                ScreenElement(
                    id = id,
                    text = text,
                    contentDesc = contentDesc,
                    viewId = viewId,
                    role = className,
                    clickable = clickable,
                    editable = editable,
                    scrollable = scrollable,
                    checkable = checkable,
                    checked = checked,
                    password = password,
                    bounds = clamped,
                    source = ElementSource.A11Y,
                    parentId = parentElementId,
                ),
            )
        }

        val childCount = node.childCount
        for (i in 0 until childCount) {
            if (out.size >= MAX_TREE_NODES) break
            val child = try {
                node.getChild(i)
            } catch (_: RuntimeException) {
                null
            } ?: continue
            try {
                traverseNode(
                    node = child,
                    depth = depth + 1,
                    parentElementId = currentId,
                    screenW = screenW,
                    screenH = screenH,
                    includeDetails = includeDetails,
                    idCounter = idCounter,
                    out = out,
                )
            } finally {
                safeRecycle(child)
            }
        }
    }

    // -------------------------------------------------------------------------
    // Actions: Tap, Layered Chinese Input, Scroll, PressKey
    // -------------------------------------------------------------------------

    fun tapNode(element: ScreenElement, longPress: Boolean): Result<Unit> {
        if (element.source == ElementSource.A11Y) {
            val root = obtainTargetRootNode()
            if (root != null) {
                try {
                    val live = findMatchingLiveNode(root, element)
                    if (live != null) {
                        try {
                            val actionTarget = findActionableNodeOrAncestor(
                                live,
                                wantLongClick = longPress,
                            )
                            if (actionTarget != null) {
                                val actionId = if (longPress) {
                                    AccessibilityNodeInfo.ACTION_LONG_CLICK
                                } else {
                                    AccessibilityNodeInfo.ACTION_CLICK
                                }
                                val ok = actionTarget.performAction(actionId)
                                if (actionTarget !== live) safeRecycle(actionTarget)
                                if (ok) {
                                    return Result.success(Unit)
                                }
                            }
                        } finally {
                            safeRecycle(live)
                        }
                    }
                } finally {
                    safeRecycle(root)
                }
            }
        }

        if (!element.bounds.isValid) {
            return Result.failure(IllegalArgumentException("Element [${element.id}] has invalid bounds."))
        }
        return tapCoordinate(element.bounds.centerX, element.bounds.centerY, longPress)
    }

    fun tapCoordinate(x: Int, y: Int, longPress: Boolean): Result<Unit> {
        val (screenW, screenH) = getScreenDimensions()
        val jitterX = Random.nextInt(-2, 3)
        val jitterY = Random.nextInt(-2, 3)
        val tx = (x + jitterX).coerceIn(1, (screenW - 1).coerceAtLeast(1)).toFloat()
        val ty = (y + jitterY).coerceIn(1, (screenH - 1).coerceAtLeast(1)).toFloat()
        val durationMs = if (longPress) {
            Random.nextLong(650L, 781L)
        } else {
            Random.nextLong(65L, 111L)
        }

        val path = Path().apply { moveTo(tx, ty) }
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return LabsOverlayIsland.withHiddenForCapture {
            dispatchGestureBlocking(gesture)
        }
    }

    /**
     * Layered Chinese text input:
     * 1. Focus/tap target element if specified.
     * 2. Attempt [AccessibilityNodeInfo.ACTION_SET_TEXT] and verify readback (unless password).
     * 3. Fallback: preserve system clipboard, write text, perform select-all + [AccessibilityNodeInfo.ACTION_PASTE],
     *    then restore prior clipboard content.
     * 4. Optionally submit via [AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER] (API 30+).
     */
    fun typeText(element: ScreenElement?, text: String, submit: Boolean): Result<String> {
        if (element != null) {
            val tapRes = tapNode(element, longPress = false)
            if (tapRes.isFailure) {
                return Result.failure(tapRes.exceptionOrNull() ?: IllegalStateException("Failed to focus input"))
            }
            sleepQuietly(160L)
        }

        val root = obtainTargetRootNode()
            ?: return Result.failure(IllegalStateException("No active window for text input."))

        var targetNode: AccessibilityNodeInfo? = null
        try {
            targetNode = resolveEditableNode(root, element)
                ?: return Result.failure(IllegalStateException("No editable input field found."))

            if (!targetNode.isFocused) {
                targetNode.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                targetNode.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                sleepQuietly(100L)
                targetNode.refresh()
            }

            val isSecret = targetNode.isPassword ||
                (element?.password == true) ||
                PhoneSafetyGate.matchesSecretPattern(targetNode.text?.toString().orEmpty()) ||
                PhoneSafetyGate.matchesSecretPattern(targetNode.contentDescription?.toString().orEmpty()) ||
                PhoneSafetyGate.matchesSecretPattern(targetNode.viewIdResourceName.orEmpty())
            val allowSecretFields = try {
                LabsPhoneHost.policies().unlocks.secretFields
            } catch (_: RuntimeException) {
                false
            }
            if (isSecret && !allowSecretFields) {
                return Result.failure(
                    PhoneSafetyBlockException(
                        code = PhoneErrorCodes.SECRET_FIELD_BLOCKED,
                        message = "Typing into protected secret/password field is blocked unless secretFields unlock is enabled.",
                    ),
                )
            }
            var inputSucceeded = false

            // Layer 1: Direct ACTION_SET_TEXT + readback verification.
            val setArgs = Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
            }
            val setOk = targetNode.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, setArgs)
            if (setOk) {
                sleepQuietly(90L)
                targetNode.refresh()
                val readback = targetNode.text?.toString()
                if (isSecret || readback == text || (text.isEmpty() && readback.isNullOrEmpty())) {
                    inputSucceeded = true
                }
            }

            // Layer 2: Clipboard preserve -> paste -> restore fallback (handles WebView/Flutter/OEM editors).
            // Never copy secret/password fields into the system clipboard.
            if (!inputSucceeded && !isSecret) {
                inputSucceeded = pasteViaClipboardFallback(targetNode, text)
            }

            if (!inputSucceeded) {
                return Result.failure(IllegalStateException("Both ACTION_SET_TEXT and clipboard paste failed."))
            }

            // Optional Layer 3: IME Enter submit.
            if (submit) {
                sleepQuietly(80L)
                targetNode.refresh()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    targetNode.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
                }
            }

            val readbackLabel = if (isSecret) {
                ScreenFormatter.PROTECTED_INPUT_PLACEHOLDER
            } else {
                "ok"
            }
            return Result.success(readbackLabel)
        } finally {
            if (targetNode != null && targetNode !== root) {
                safeRecycle(targetNode)
            }
            safeRecycle(root)
        }
    }

    fun scroll(element: ScreenElement?, direction: String): Result<Boolean> {
        val dir = direction.trim().lowercase(Locale.ROOT)
        // 1. Try native accessibility scroll when an element is specified or scrollable ancestor exists.
        val root = obtainTargetRootNode()
        if (root != null) {
            try {
                val anchor = if (element != null && element.source == ElementSource.A11Y) {
                    findMatchingLiveNode(root, element)
                } else {
                    null
                }
                val scrollable = findScrollableNode(anchor ?: root)
                if (scrollable != null) {
                    val action = when (dir) {
                        "down", "right" -> AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
                        "up", "left" -> AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
                        else -> 0
                    }
                    val ok = action != 0 && scrollable.performAction(action)
                    if (scrollable !== anchor && scrollable !== root) safeRecycle(scrollable)
                    if (anchor != null && anchor !== root) safeRecycle(anchor)
                    if (ok) {
                        sleepQuietly(180L)
                        return Result.success(true)
                    }
                } else if (anchor != null && anchor !== root) {
                    safeRecycle(anchor)
                }
            } finally {
                safeRecycle(root)
            }
        }

        // 2. Fallback: smooth curved swipe gesture via dispatchGesture (350-450ms).
        val (screenW, screenH) = getScreenDimensions()
        val box = if (element != null && element.bounds.isValid) {
            element.bounds
        } else {
            RectBounds(
                left = (screenW * 0.14f).toInt(),
                top = (screenH * 0.20f).toInt(),
                right = (screenW * 0.86f).toInt(),
                bottom = (screenH * 0.80f).toInt(),
            )
        }

        val cx = box.centerX.toFloat()
        val cy = box.centerY.toFloat()
        val dxSpan = (box.width * 0.35f).coerceAtLeast(80f)
        val dySpan = (box.height * 0.35f).coerceAtLeast(120f)

        val (startX, startY, endX, endY) = when (dir) {
            "down" -> Quad(cx, (cy + dySpan).coerceAtMost(screenH - 40f), cx, (cy - dySpan).coerceAtLeast(40f))
            "up" -> Quad(cx, (cy - dySpan).coerceAtLeast(40f), cx, (cy + dySpan).coerceAtMost(screenH - 40f))
            "right" -> Quad((cx + dxSpan).coerceAtMost(screenW - 40f), cy, (cx - dxSpan).coerceAtLeast(40f), cy)
            "left" -> Quad((cx - dxSpan).coerceAtLeast(40f), cy, (cx + dxSpan).coerceAtMost(screenW - 40f), cy)
            else -> return Result.failure(IllegalArgumentException("Unsupported scroll direction '$direction'."))
        }

        val midX = (startX + endX) / 2f + Random.nextInt(-10, 11)
        val midY = (startY + endY) / 2f + Random.nextInt(-10, 11)
        val path = Path().apply {
            moveTo(startX, startY)
            quadTo(midX, midY, endX, endY)
        }
        val durationMs = Random.nextLong(350L, 451L)
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()

        val gestureResult = LabsOverlayIsland.withHiddenForCapture {
            dispatchGestureBlocking(gesture)
        }
        return gestureResult.map { true }
    }

    fun pressKey(key: String): Result<Unit> {
        return when (key.trim().lowercase(Locale.ROOT)) {
            "back" -> performGlobalActionResult(GLOBAL_ACTION_BACK, "back")
            "home" -> performGlobalActionResult(GLOBAL_ACTION_HOME, "home")
            "recent", "recents" -> performGlobalActionResult(GLOBAL_ACTION_RECENTS, "recents")
            "notifications" -> performGlobalActionResult(GLOBAL_ACTION_NOTIFICATIONS, "notifications")
            "quick_settings" -> performGlobalActionResult(GLOBAL_ACTION_QUICK_SETTINGS, "quick_settings")
            "enter" -> performFocusedImeEnter()
            "delete" -> performFocusedBackspace()
            "tab" -> performFocusedNext()
            else -> Result.failure(IllegalArgumentException("Unsupported key '$key'."))
        }
    }

    // -------------------------------------------------------------------------
    // Internal helpers
    // -------------------------------------------------------------------------

    private data class Quad(val x1: Float, val y1: Float, val x2: Float, val y2: Float)

    private fun performGlobalActionResult(action: Int, name: String): Result<Unit> =
        if (performGlobalAction(action)) {
            Result.success(Unit)
        } else {
            Result.failure(IllegalStateException("Global action '$name' failed."))
        }

    private fun performFocusedImeEnter(): Result<Unit> {
        val root = obtainTargetRootNode()
            ?: return Result.failure(IllegalStateException("No active window for enter key."))
        var focused: AccessibilityNodeInfo? = null
        try {
            focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                ?: return Result.failure(IllegalStateException("No focused input for enter key."))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                focused.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
            ) {
                return Result.success(Unit)
            }
            return Result.failure(IllegalStateException("IME enter action unsupported on focused field."))
        } finally {
            if (focused != null && focused !== root) safeRecycle(focused)
            safeRecycle(root)
        }
    }

    private fun performFocusedBackspace(): Result<Unit> {
        val root = obtainTargetRootNode()
            ?: return Result.failure(IllegalStateException("No active window for delete key."))
        var focused: AccessibilityNodeInfo? = null
        try {
            focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                ?: return Result.failure(IllegalStateException("No focused input for delete key."))
            val current = focused.text?.toString().orEmpty()
            val next = if (current.isNotEmpty()) current.dropLast(1) else ""
            val args = Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, next)
            }
            return if (focused.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
                Result.success(Unit)
            } else {
                Result.failure(IllegalStateException("Delete action failed on focused field."))
            }
        } finally {
            if (focused != null && focused !== root) safeRecycle(focused)
            safeRecycle(root)
        }
    }

    private fun performFocusedNext(): Result<Unit> {
        val root = obtainTargetRootNode()
            ?: return Result.failure(IllegalStateException("No active window for tab key."))
        var focused: AccessibilityNodeInfo? = null
        try {
            focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            val ok = focused?.performAction(AccessibilityNodeInfo.ACTION_NEXT_HTML_ELEMENT) == true
            return if (ok) Result.success(Unit) else Result.failure(IllegalStateException("Tab action not handled."))
        } finally {
            if (focused != null && focused !== root) safeRecycle(focused)
            safeRecycle(root)
        }
    }

    private fun pasteViaClipboardFallback(node: AccessibilityNodeInfo, text: String): Boolean {
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return false
        var savedClip: ClipData? = null
        val setLatch = CountDownLatch(1)
        val setOk = AtomicBoolean(false)

        mainHandler.post {
            try {
                if (clipboard.hasPrimaryClip()) {
                    savedClip = clipboard.primaryClip
                }
                val clip = ClipData.newPlainText("labs_agent_input", text).apply {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        description.extras = PersistableBundle().apply {
                            putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                        }
                    }
                }
                clipboard.setPrimaryClip(clip)
                setOk.set(true)
            } catch (_: RuntimeException) {
            } finally {
                setLatch.countDown()
            }
        }
        try {
            setLatch.await(1_000L, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return false
        }
        if (!setOk.get()) return false

        val pasted = try {
            // Select existing text so paste replaces cleanly.
            val existingLen = node.text?.length ?: 0
            if (existingLen > 0) {
                val selArgs = Bundle().apply {
                    putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 0)
                    putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, existingLen)
                }
                node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selArgs)
            }
            val ok = node.performAction(AccessibilityNodeInfo.ACTION_PASTE)
            sleepQuietly(100L)
            ok
        } finally {
            // Always restore prior clipboard content on main thread.
            val restoreLatch = CountDownLatch(1)
            mainHandler.post {
                try {
                    val prev = savedClip
                    if (prev != null) {
                        clipboard.setPrimaryClip(prev)
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        clipboard.clearPrimaryClip()
                    }
                } catch (_: RuntimeException) {
                } finally {
                    restoreLatch.countDown()
                }
            }
            try {
                restoreLatch.await(500L, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
        return pasted
    }

    private fun resolveEditableNode(
        root: AccessibilityNodeInfo,
        element: ScreenElement?,
    ): AccessibilityNodeInfo? {
        if (element != null) {
            if (element.source == ElementSource.A11Y) {
                val matched = findMatchingLiveNode(root, element)
                if (matched != null && isEditableNode(matched)) {
                    return matched
                }
                if (matched != null) safeRecycle(matched)
            }
            val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            if (focused != null) {
                if (isEditableNode(focused) && matchesFocusedEditableTarget(focused, element)) {
                    return focused
                }
                safeRecycle(focused)
            }
            if (element.viewId.isNotEmpty()) {
                val byViewId = findEditableByViewId(root, element.viewId, depth = 0)
                if (byViewId != null) {
                    return byViewId
                }
            }
            // Never silently fall back to findFirstEditableNode(root) when an explicit element was requested.
            return null
        }
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        if (focused != null) {
            if (isEditableNode(focused)) return focused
            safeRecycle(focused)
        }
        return findFirstEditableNode(root, depth = 0)
    }

    private fun extractShortViewId(raw: String?): String =
        raw?.substringAfterLast('/')?.trim().orEmpty()

    private fun matchesFocusedEditableTarget(
        focused: AccessibilityNodeInfo,
        element: ScreenElement,
    ): Boolean {
        val targetViewId = element.viewId.trim()
        val focusedViewId = extractShortViewId(focused.viewIdResourceName)
        if (targetViewId.isNotEmpty() && focusedViewId.isNotEmpty()) {
            if (focusedViewId.equals(targetViewId, ignoreCase = true)) {
                return true
            }
            // Focused node explicitly belongs to a different resource ID (e.g. Chrome url_bar).
            return false
        }
        if (isNodeNearTargetBounds(focused, element.bounds)) {
            return true
        }
        // Tapping a lower-viewport field in WebView/Chrome opens the soft keyboard and pans the
        // field vertically while preserving its horizontal column and focus ownership.
        if (!element.bounds.isValid) return true
        val rect = Rect()
        focused.getBoundsInScreen(rect)
        val horizTol = 80
        val sameColumn = rect.right + horizTol >= element.bounds.left &&
            rect.left - horizTol <= element.bounds.right
        val pannedUp = rect.bottom <= element.bounds.bottom + 120
        return sameColumn && pannedUp
    }

    private fun findEditableByViewId(
        node: AccessibilityNodeInfo,
        shortId: String,
        depth: Int,
    ): AccessibilityNodeInfo? {
        if (depth > MAX_TREE_DEPTH) return null
        if (isEditableNode(node) && extractShortViewId(node.viewIdResourceName).equals(shortId, ignoreCase = true)) {
            return AccessibilityNodeInfo.obtain(node)
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            try {
                val found = findEditableByViewId(child, shortId, depth + 1)
                if (found != null) return found
            } finally {
                safeRecycle(child)
            }
        }
        return null
    }

    private fun isEditableNode(node: AccessibilityNodeInfo): Boolean =
        node.isEditable || node.className?.toString()?.contains("EditText", ignoreCase = true) == true

    private fun isNodeNearTargetBounds(node: AccessibilityNodeInfo, target: RectBounds): Boolean {
        if (!target.isValid) return true
        val rect = Rect()
        node.getBoundsInScreen(rect)
        val tol = 60
        return rect.right + tol >= target.left &&
            rect.left - tol <= target.right &&
            rect.bottom + tol >= target.top &&
            rect.top - tol <= target.bottom
    }

    private fun findFirstEditableNode(node: AccessibilityNodeInfo, depth: Int): AccessibilityNodeInfo? {
        if (depth > MAX_TREE_DEPTH) return null
        if (node.isVisibleToUser &&
            (node.isEditable || node.className?.toString()?.contains("EditText", true) == true)
        ) {
            return node
        }
        for (i in 0 until node.childCount) {
            val child = try {
                node.getChild(i)
            } catch (_: RuntimeException) {
                null
            } ?: continue
            val found = findFirstEditableNode(child, depth + 1)
            if (found != null) {
                if (found !== child) safeRecycle(child)
                return found
            }
            safeRecycle(child)
        }
        return null
    }

    private fun findMatchingLiveNode(
        root: AccessibilityNodeInfo,
        target: ScreenElement,
    ): AccessibilityNodeInfo? {
        var bestNode: AccessibilityNodeInfo? = null
        var bestScore = Int.MIN_VALUE

        fun visit(node: AccessibilityNodeInfo, depth: Int) {
            if (depth > MAX_TREE_DEPTH) return
            if (!node.isVisibleToUser) return
            val rect = Rect()
            node.getBoundsInScreen(rect)
            val dx = abs(rect.centerX() - target.bounds.centerX)
            val dy = abs(rect.centerY() - target.bounds.centerY)
            val dist = dx + dy

            if (dist <= 60) {
                var score = 100 - dist
                val viewId = node.viewIdResourceName?.trim().orEmpty()
                if (target.viewId.isNotEmpty() && viewId == target.viewId) score += 80
                val text = node.text?.toString()?.trim().orEmpty()
                if (target.text.isNotEmpty() && text == target.text) score += 60
                val desc = node.contentDescription?.toString()?.trim().orEmpty()
                if (target.contentDesc.isNotEmpty() && desc == target.contentDesc) score += 50
                if (target.clickable && node.isClickable) score += 20
                if (target.editable && node.isEditable) score += 20
                if (score > bestScore) {
                    if (bestNode != null && bestNode !== root) safeRecycle(bestNode)
                    bestNode = copyNode(node)
                    bestScore = score
                }
            }
            for (i in 0 until node.childCount) {
                val child = try {
                    node.getChild(i)
                } catch (_: RuntimeException) {
                    null
                } ?: continue
                try {
                    visit(child, depth + 1)
                } finally {
                    safeRecycle(child)
                }
            }
        }

        visit(root, 0)
        return bestNode
    }

    private fun findActionableNodeOrAncestor(
        node: AccessibilityNodeInfo,
        wantLongClick: Boolean,
    ): AccessibilityNodeInfo? {
        val matches = { n: AccessibilityNodeInfo ->
            if (wantLongClick) n.isLongClickable else n.isClickable
        }
        if (matches(node)) return node
        var current = try {
            node.parent
        } catch (_: RuntimeException) {
            null
        }
        var hops = 0
        while (current != null && hops < 4) {
            if (matches(current)) return current
            val next = try {
                current.parent
            } catch (_: RuntimeException) {
                null
            }
            safeRecycle(current)
            current = next
            hops++
        }
        safeRecycle(current)
        return null
    }

    private fun findScrollableNode(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isScrollable) return node
        var parent = try {
            node.parent
        } catch (_: RuntimeException) {
            null
        }
        var hops = 0
        while (parent != null && hops < 5) {
            if (parent.isScrollable) return parent
            val next = try {
                parent.parent
            } catch (_: RuntimeException) {
                null
            }
            safeRecycle(parent)
            parent = next
            hops++
        }
        safeRecycle(parent)
        return null
    }

    private fun dispatchGestureBlocking(gesture: GestureDescription): Result<Unit> {
        val latch = CountDownLatch(1)
        val completed = AtomicBoolean(false)
        val dispatched = try {
            dispatchGesture(
                gesture,
                object : GestureResultCallback() {
                    override fun onCompleted(gestureDescription: GestureDescription?) {
                        completed.set(true)
                        latch.countDown()
                    }

                    override fun onCancelled(gestureDescription: GestureDescription?) {
                        completed.set(false)
                        latch.countDown()
                    }
                },
                mainHandler,
            )
        } catch (error: RuntimeException) {
            return Result.failure(error)
        }
        if (!dispatched) {
            return Result.failure(IllegalStateException("AccessibilityService rejected gesture dispatch."))
        }
        try {
            if (!latch.await(GESTURE_TIMEOUT_MS, TimeUnit.MILLISECONDS)) {
                return Result.failure(IllegalStateException("Gesture dispatch timed out."))
            }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return Result.failure(IllegalStateException("Gesture interrupted."))
        }
        return if (completed.get()) {
            Result.success(Unit)
        } else {
            Result.failure(IllegalStateException("Gesture was cancelled by the system."))
        }
    }

    private fun getScreenDimensions(): Pair<Int, Int> {
        return try {
            val wm = getSystemService(Context.WINDOW_SERVICE) as? WindowManager
            if (wm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bounds = wm.currentWindowMetrics.bounds
                bounds.width().coerceAtLeast(1) to bounds.height().coerceAtLeast(1)
            } else {
                val metrics = resources.displayMetrics
                metrics.widthPixels.coerceAtLeast(1) to metrics.heightPixels.coerceAtLeast(1)
            }
        } catch (_: Exception) {
            1080 to 2400
        }
    }

    private fun sleepQuietly(ms: Long) {
        try {
            Thread.sleep(ms)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    private fun copyNode(node: AccessibilityNodeInfo): AccessibilityNodeInfo =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            AccessibilityNodeInfo(node)
        } else {
            @Suppress("DEPRECATION")
            AccessibilityNodeInfo.obtain(node)
        }

    private fun safeRecycle(node: AccessibilityNodeInfo?) {
        if (node == null) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            @Suppress("DEPRECATION")
            try {
                node.recycle()
            } catch (_: RuntimeException) {
            }
        }
    }

    companion object {
        private const val TAG = "LabsPhoneA11yService"
        private const val MAX_TREE_DEPTH = 36
        private const val MAX_TREE_NODES = 250
        private const val SCREENSHOT_TIMEOUT_MS = 3_500L
        private const val GESTURE_TIMEOUT_MS = 3_000L
        private const val SECURE_PROBE_CACHE_TTL_MS = 2_000L
        private const val MAX_VISUAL_SCREENSHOT_DIM = 1080
        private const val VISUAL_SCREENSHOT_JPEG_QUALITY = 72
        private const val MAX_SOM_ELEMENTS = 40
        private const val GUIDE_POLL_INTERVAL_MS = 300L
        private const val SCROLL_HUNTER_THROTTLE_MS = 250L
        private const val USER_ACTION_DEBOUNCE_MS = 320L
        private const val SCROLL_REVEAL_QUICK_TAP_MS = 450L
        private const val REVEAL_GRACE_WINDOW_MS = 4_000L
        private const val COLOR_SECRET_MASK = 0xFF1A1A1E.toInt()

        private val SENSITIVE_PACKAGE_TOKENS: List<String> = listOf(
            "bank",
            "wallet",
            "alipay",
            "unionpay",
            "finance",
            "credit",
            "icbc",
            "cmbchina",
            "chinamworld",
            "boc",
        )

        internal fun shouldProbeSecureWindow(
            packageName: String,
            elements: List<ScreenElement>,
            policies: PhonePolicies,
        ): Boolean {
            val pkg = packageName.trim()
            val pkgLower = pkg.lowercase(Locale.ROOT)
            if (pkg in policies.confirmEveryWritePackages) return true
            if (SENSITIVE_PACKAGE_TOKENS.any { token -> pkgLower.contains(token) }) return true
            return elements.any { el ->
                el.password ||
                    PhoneSafetyGate.matchesSecretPattern(el.text) ||
                    PhoneSafetyGate.matchesSecretPattern(el.contentDesc) ||
                    PhoneSafetyGate.matchesSecretPattern(el.viewId) ||
                    PhoneSafetyGate.findSensitiveKeyword(el.text) != null ||
                    PhoneSafetyGate.findSensitiveKeyword(el.contentDesc) != null
            }
        }

        @Volatile
        var instance: LabsPhoneA11yService? = null
            private set

        @Volatile
        var currentForegroundPackage: String? = null
            private set

        /**
         * Distinguishes live connected service, OEM-killed service that is still enabled in Settings,
         * and completely disabled service.
         */
        fun a11yState(context: Context): A11yState {
            if (instance != null) return A11yState.CONNECTED
            val app = context.applicationContext
            val enabledFlag = try {
                Settings.Secure.getInt(app.contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 0)
            } catch (_: Exception) {
                0
            }
            if (enabledFlag != 1) return A11yState.DISABLED

            val enabledServices = try {
                Settings.Secure.getString(
                    app.contentResolver,
                    Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
                ).orEmpty()
            } catch (_: Exception) {
                ""
            }
            if (enabledServices.isBlank()) return A11yState.DISABLED

            val expectedPkg = app.packageName
            val expectedClass = LabsPhoneA11yService::class.java.name
            val listed = enabledServices.split(':').any { raw ->
                val cn = ComponentName.unflattenFromString(raw.trim()) ?: return@any false
                cn.packageName == expectedPkg &&
                    (cn.className == expectedClass || cn.className.endsWith(".LabsPhoneA11yService"))
            }
            return if (listed) A11yState.ENABLED_NOT_CONNECTED else A11yState.DISABLED
        }
    }
}
