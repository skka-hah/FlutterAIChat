package com.skka.ai_chat.phone.android

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PathMeasure
import android.graphics.PixelFormat
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import com.skka.ai_chat.phone.GuideAnnotation
import com.skka.ai_chat.phone.GuideBrush
import com.skka.ai_chat.phone.GuideColor
import com.skka.ai_chat.phone.GuideLabelPlacer
import com.skka.ai_chat.phone.GuideStepSpec
import com.skka.ai_chat.phone.GuideStyle
import com.skka.ai_chat.phone.GuideTypography
import com.skka.ai_chat.phone.NormPoint
import com.skka.ai_chat.phone.PlacementRect
import com.skka.ai_chat.phone.RectBounds
import com.skka.ai_chat.phone.ScreenElement
import com.skka.ai_chat.phone.ScreenFrame
import java.util.Locale
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * Commercial-grade 100% touch-through full-screen Skydive-inspired annotation overlay.
 *
 * Key design properties:
 * - Always attaches with `FLAG_NOT_TOUCHABLE or FLAG_NOT_FOCUSABLE` so user taps and swipes
 *   pass straight through to the underlying app with zero interception.
 * - Supports Spotlight dim-and-cutout mode (`PorterDuff.Mode.CLEAR`), 4 Skydive brushes
 *   (`PEN`, `HIGHLIGHTER`, `DASHED`, `LASER`), progressive `PathMeasure` hand-drawn stroke
 *   reveal, animated swipe trails, and collision-free dark-glass callout bubbles via
 *   [GuideLabelPlacer].
 * - Zero-fps battery-saving sleep: stops calling `postInvalidateOnAnimation()` once stroke
 *   reveal and initial breathing pulse settle, using `postDelayed` solely for TTL expiry.
 * - Coordinates with [LabsOverlayIsland.withHiddenForCapture] via [setHiddenForCapture].
 */
internal object LabsGuideCanvasOverlay {
    const val WINDOW_TITLE = "LabsGuideCanvasOverlay"
    private const val TAG = "LabsGuideCanvasOverlay"

    private val mainHandler: Handler by lazy { Handler(Looper.getMainLooper()) }

    // Touched ONLY on main thread.
    private var appContextRef: Context? = null
    private var canvasView: GuideCanvasView? = null
    private var hiddenForCapture: Boolean = false
    private var wasVisibleBeforeCaptureHide: Boolean = false
    private var islandExclusionRect: Rect? = null

    fun canDraw(context: Context): Boolean = try {
        Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(context.applicationContext)
    } catch (_: Exception) {
        false
    }

    /**
     * Reports the live floating island bounding rectangle in screen coordinates so Skydive
     * callout bubbles dynamically avoid the island regardless of expansion or drag position.
     */
    fun updateIslandExclusionRect(rect: Rect?) {
        val copy = rect?.let { Rect(it) }
        runOnMain {
            islandExclusionRect = copy
            canvasView?.setIslandExclusionRect(copy)
        }
    }

    /**
     * Renders a pulsing amber caution highlight around the confirmation target control while a
     * confirmation card is visible. Passing `bounds = null` clears the highlight immediately.
     */
    fun highlightConfirmTarget(
        context: Context,
        bounds: RectBounds?,
        label: String? = null,
        screenWidth: Int = 0,
        screenHeight: Int = 0,
    ) {
        val app = context.applicationContext
        if (bounds == null || !bounds.isValid) {
            runOnMain {
                val view = canvasView ?: return@runOnMain
                view.clearConfirmHighlight()
                if (!view.hasAnyActiveVisual()) {
                    detachCanvasOnMain()
                }
            }
            return
        }
        if (!canDraw(app)) return
        runOnMain {
            appContextRef = app
            val view = ensureAttachedOnMain(app) ?: return@runOnMain
            val metrics = app.resources.displayMetrics
            val resolvedW = if (screenWidth > 0) screenWidth else metrics.widthPixels.coerceAtLeast(1)
            val resolvedH = if (screenHeight > 0) screenHeight else metrics.heightPixels.coerceAtLeast(1)
            view.setConfirmHighlight(bounds, label, resolvedW, resolvedH)
            if (!hiddenForCapture) {
                view.visibility = View.VISIBLE
            } else {
                wasVisibleBeforeCaptureHide = true
            }
        }
    }

    /**
     * Renders a brief touch-through animated virtual AI cursor ripple (tap) or curved swipe trail
     * (~440–560ms) and automatically returns to 0fps idle sleep once the animation finishes.
     */
    fun showAiActionIndicator(
        context: Context,
        x: Int,
        y: Int,
        endX: Int? = null,
        endY: Int? = null,
        label: String? = null,
        screenWidth: Int = 0,
        screenHeight: Int = 0,
    ) {
        val app = context.applicationContext
        if (!canDraw(app)) return
        runOnMain {
            appContextRef = app
            val view = ensureAttachedOnMain(app) ?: return@runOnMain
            val metrics = app.resources.displayMetrics
            val resolvedW = if (screenWidth > 0) screenWidth else metrics.widthPixels.coerceAtLeast(1)
            val resolvedH = if (screenHeight > 0) screenHeight else metrics.heightPixels.coerceAtLeast(1)
            view.showAiActionIndicator(
                x = x,
                y = y,
                endX = endX,
                endY = endY,
                label = label,
                screenWidth = resolvedW,
                screenHeight = resolvedH,
            )
            if (!hiddenForCapture) {
                view.visibility = View.VISIBLE
            } else {
                wasVisibleBeforeCaptureHide = true
            }
        }
    }

    fun show(
        context: Context,
        spec: GuideStepSpec,
        screenWidth: Int,
        screenHeight: Int,
        sourceFrame: ScreenFrame? = null,
    ) {
        val app = context.applicationContext
        if (!canDraw(app)) return
        runOnMain {
            appContextRef = app
            val view = ensureAttachedOnMain(app) ?: return@runOnMain
            view.setSpec(spec, screenWidth, screenHeight, sourceFrame = sourceFrame)
            if (!hiddenForCapture) {
                view.visibility = View.VISIBLE
            } else {
                wasVisibleBeforeCaptureHide = true
            }
        }
    }

    /**
     * Instantly switches any active swipe guide into a crisp green target-revealed highlight box!
     */
    fun flashTargetRevealed(
        context: Context,
        element: ScreenElement,
        instruction: String,
    ) {
        val app = context.applicationContext
        if (!canDraw(app)) return
        runOnMain {
            appContextRef = app
            val view = ensureAttachedOnMain(app) ?: return@runOnMain
            val metrics = app.resources.displayMetrics
            val screenW = metrics.widthPixels.coerceAtLeast(1)
            val screenH = metrics.heightPixels.coerceAtLeast(1)
            val revealedSpec = GuideStepSpec(
                instruction = instruction,
                stepLabel = "找到了",
                style = GuideStyle.HIGHLIGHT,
                targetElement = element,
                annotations = listOf(
                    GuideAnnotation.Rect(
                        bounds = element.bounds,
                        brush = GuideBrush.LASER,
                        color = GuideColor.SUCCESS,
                        badge = "✓",
                    ),
                ),
                waitForUser = false,
            )
            view.setSpec(revealedSpec, screenW, screenH, primaryAccentOverride = GuideColor.SUCCESS)
            if (!hiddenForCapture) {
                view.visibility = View.VISIBLE
            } else {
                wasVisibleBeforeCaptureHide = true
            }
        }
    }

    fun clear() {
        runOnMain {
            hiddenForCapture = false
            wasVisibleBeforeCaptureHide = false
            detachCanvasOnMain()
        }
    }

    private fun detachCanvasOnMain() {
        val app = appContextRef
        val view = canvasView
        canvasView = null
        if (view != null) {
            view.clearState()
            val wm = app?.getSystemService(Context.WINDOW_SERVICE) as? WindowManager
            if (wm != null) {
                try {
                    wm.removeViewImmediate(view)
                } catch (_: RuntimeException) {
                    try {
                        wm.removeView(view)
                    } catch (_: RuntimeException) {
                    }
                }
            }
        }
    }

    /**
     * Must be invoked on main thread from [LabsOverlayIsland.withHiddenForCapture].
     * Returns `true` if a visible guide overlay was actually hidden (so caller should wait settle ms).
     */
    fun setHiddenForCapture(hidden: Boolean): Boolean {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { setHiddenForCapture(hidden) }
            return false
        }
        val view = canvasView
        if (hidden) {
            hiddenForCapture = true
            if (view != null && view.visibility == View.VISIBLE) {
                wasVisibleBeforeCaptureHide = true
                view.visibility = View.INVISIBLE
                return true
            }
            wasVisibleBeforeCaptureHide = false
            return false
        } else {
            hiddenForCapture = false
            if (view != null && wasVisibleBeforeCaptureHide) {
                view.visibility = View.VISIBLE
            }
            wasVisibleBeforeCaptureHide = false
            return false
        }
    }

    private fun ensureAttachedOnMain(app: Context): GuideCanvasView? {
        canvasView?.let { return it }
        if (!canDraw(app)) return null
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return null
        val view = GuideCanvasView(app) {
            mainHandler.post {
                val current = canvasView
                if (current != null && !current.hasAnyActiveVisual()) {
                    detachCanvasOnMain()
                }
            }
        }.apply {
            setIslandExclusionRect(islandExclusionRect)
        }
        val windowType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }
        val flags = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS

        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            windowType,
            flags,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            title = WINDOW_TITLE
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }

        return try {
            wm.addView(view, params)
            canvasView = view
            view
        } catch (error: RuntimeException) {
            Log.w(TAG, "Failed to attach GuideCanvasView: ${error.javaClass.simpleName}")
            null
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    // -------------------------------------------------------------------------
    // Custom Full-Screen Skydive Canvas View
    // -------------------------------------------------------------------------

    private class GuideCanvasView(
        context: Context,
        private val onVisualsIdle: () -> Unit,
    ) : View(context) {
        private val density = context.resources.displayMetrics.density
        private val scaledDensity = context.resources.displayMetrics.scaledDensity

        private data class AiActionIndicator(
            val x: Int,
            val y: Int,
            val endX: Int?,
            val endY: Int?,
            val label: String?,
            val startedAtMs: Long,
            val durationMs: Long,
            val sourceW: Int,
            val sourceH: Int,
        )

        private var activeSpec: GuideStepSpec? = null
        private var activeSourceFrame: ScreenFrame? = null
        private var logicalScreenW: Int = 1080
        private var logicalScreenH: Int = 2400
        private var primaryAccent: GuideColor = GuideColor.PRIMARY
        private var shownAtUptimeMs: Long = 0L

        private var islandExclusionRect: Rect? = null
        private var confirmHighlightBounds: RectBounds? = null
        private var confirmHighlightLabel: String? = null
        private var confirmHighlightStartMs: Long = 0L
        private var confirmScreenW: Int = 1080
        private var confirmScreenH: Int = 2400
        private var activeAiIndicator: AiActionIndicator? = null
        private var idleNotified: Boolean = false

        private val ttlRunnable = Runnable {
            invalidate()
        }

        // Reusable paints (allocated once, zero per-frame GC churn).
        private val dimPaint = Paint().apply {
            color = COLOR_SPOTLIGHT_DIM
            style = Paint.Style.FILL
        }
        private val clearPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR)
            style = Paint.Style.FILL
        }
        private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
        }
        private val bubbleBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = COLOR_CALLOUT_BG
            style = Paint.Style.FILL
            setShadowLayer(dp(8f), 0f, dp(3f), 0x66000000)
        }
        private val bubbleBorderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = dp(1.2f)
        }
        private val badgeBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
        }
        private val badgeTextPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = sp(11.5f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            textAlign = Paint.Align.CENTER
        }
        private val calloutTextPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = COLOR_CALLOUT_TEXT
            textSize = sp(13.5f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.NORMAL)
        }
        private val stepPillTextPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = sp(11f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            textAlign = Paint.Align.CENTER
        }

        private val scratchPath = Path()
        private val scratchPartial = Path()
        private val scratchRect = RectF()

        init {
            setWillNotDraw(false)
            // Software layer is NOT required globally because we use canvas.saveLayer only for spotlight.
            isClickable = false
            isFocusable = false
        }

        fun setSpec(
            spec: GuideStepSpec,
            screenWidth: Int,
            screenHeight: Int,
            primaryAccentOverride: GuideColor = GuideColor.PRIMARY,
            sourceFrame: ScreenFrame? = null,
        ) {
            removeCallbacks(ttlRunnable)
            activeSpec = spec
            activeSourceFrame = sourceFrame
            logicalScreenW = screenWidth.coerceAtLeast(1)
            logicalScreenH = screenHeight.coerceAtLeast(1)
            primaryAccent = primaryAccentOverride
            shownAtUptimeMs = SystemClock.uptimeMillis()
            idleNotified = false
            scheduleNextTtlWakeup(spec, elapsedMs = 0L)
            invalidate()
        }

        fun setIslandExclusionRect(rect: Rect?) {
            val copy = rect?.let { Rect(it) }
            if (islandExclusionRect == copy) return
            islandExclusionRect = copy
            if (activeSpec != null) {
                invalidate()
            }
        }

        fun setConfirmHighlight(
            bounds: RectBounds,
            label: String?,
            screenWidth: Int,
            screenHeight: Int,
        ) {
            confirmHighlightBounds = bounds
            confirmHighlightLabel = label?.trim()?.takeIf { it.isNotEmpty() }
            confirmHighlightStartMs = SystemClock.uptimeMillis()
            confirmScreenW = screenWidth.coerceAtLeast(1)
            confirmScreenH = screenHeight.coerceAtLeast(1)
            idleNotified = false
            invalidate()
        }

        fun clearConfirmHighlight() {
            if (confirmHighlightBounds == null) return
            confirmHighlightBounds = null
            confirmHighlightLabel = null
            invalidate()
        }

        fun showAiActionIndicator(
            x: Int,
            y: Int,
            endX: Int?,
            endY: Int?,
            label: String?,
            screenWidth: Int,
            screenHeight: Int,
        ) {
            val isSwipe = endX != null && endY != null
            activeAiIndicator = AiActionIndicator(
                x = x,
                y = y,
                endX = endX,
                endY = endY,
                label = label?.trim()?.takeIf { it.isNotEmpty() },
                startedAtMs = SystemClock.uptimeMillis(),
                durationMs = if (isSwipe) AI_SWIPE_INDICATOR_MS else AI_TAP_INDICATOR_MS,
                sourceW = screenWidth.coerceAtLeast(1),
                sourceH = screenHeight.coerceAtLeast(1),
            )
            idleNotified = false
            invalidate()
        }

        fun hasAnyActiveVisual(): Boolean =
            activeSpec != null || confirmHighlightBounds != null || activeAiIndicator != null

        fun clearState() {
            removeCallbacks(ttlRunnable)
            activeSpec = null
            activeSourceFrame = null
            confirmHighlightBounds = null
            confirmHighlightLabel = null
            activeAiIndicator = null
            idleNotified = true
            invalidate()
        }

        override fun onApplyWindowInsets(insets: WindowInsets): WindowInsets {
            if (activeSpec != null) {
                invalidate()
            }
            return super.onApplyWindowInsets(insets)
        }

        override fun onDetachedFromWindow() {
            removeCallbacks(ttlRunnable)
            super.onDetachedFromWindow()
        }

        override fun onDraw(canvas: Canvas) {
            val viewW = width.coerceAtLeast(1)
            val viewH = height.coerceAtLeast(1)
            val nowMs = SystemClock.uptimeMillis()
            var needsNextFrame = false

            val spec = activeSpec
            if (spec != null) {
                if (drawGuideSpec(canvas, spec, viewW, viewH, nowMs)) {
                    needsNextFrame = true
                }
            }

            val confirmBounds = confirmHighlightBounds
            if (confirmBounds != null && confirmBounds.isValid) {
                drawConfirmHighlight(canvas, confirmBounds, confirmHighlightLabel, viewW, viewH, nowMs)
                needsNextFrame = true
            }

            val aiIndicator = activeAiIndicator
            if (aiIndicator != null) {
                val stillAnimating = drawAiActionIndicator(canvas, aiIndicator, viewW, viewH, nowMs)
                if (stillAnimating) {
                    needsNextFrame = true
                } else {
                    activeAiIndicator = null
                }
            }

            // Zero-fps battery-saving sleep: only invalidate while an animation is active.
            if (needsNextFrame) {
                postInvalidateOnAnimation()
            } else {
                if (spec != null) {
                    val elapsedMs = (nowMs - shownAtUptimeMs).coerceAtLeast(0L)
                    scheduleNextTtlWakeup(spec, elapsedMs)
                }
                if (!hasAnyActiveVisual() && !idleNotified) {
                    idleNotified = true
                    onVisualsIdle()
                }
            }
        }

        private fun drawGuideSpec(
            canvas: Canvas,
            spec: GuideStepSpec,
            viewW: Int,
            viewH: Int,
            nowMs: Long,
        ): Boolean {
            val elapsedMs = (nowMs - shownAtUptimeMs).coerceAtLeast(0L)

            val scaleX = viewW.toFloat() / logicalScreenW.toFloat()
            val scaleY = viewH.toFloat() / logicalScreenH.toFloat()

            val effectiveAnnotations = buildEffectiveAnnotations(spec, elapsedMs)
            val targetRect = spec.targetElement?.bounds?.takeIf { it.isValid }?.let {
                scaleBounds(it, scaleX, scaleY)
            }

            // 1. Spotlight cutout backdrop (if SPOTLIGHT mode or any active annotation requests spotlight).
            val hasExplicitSpotlight = effectiveAnnotations.any { isSpotlightAnnotation(it) }
            val useSpotlight = spec.style == GuideStyle.SPOTLIGHT || hasExplicitSpotlight
            if (useSpotlight) {
                drawSpotlightBackdrop(
                    canvas = canvas,
                    viewW = viewW,
                    viewH = viewH,
                    targetRect = targetRect,
                    annotations = effectiveAnnotations,
                    explicitOnly = spec.style != GuideStyle.SPOTLIGHT && hasExplicitSpotlight,
                    scaleX = scaleX,
                    scaleY = scaleY,
                )
            }

            // Reveal progress [0..1] with cubic ease-out over 320ms.
            val rawReveal = (elapsedMs.toFloat() / STROKE_REVEAL_MS.toFloat()).coerceIn(0f, 1f)
            val revealProgress = 1f - (1f - rawReveal) * (1f - rawReveal) * (1f - rawReveal)
            var needsNextFrame = rawReveal < 1f

            // Track collision-free occupied rects for GuideLabelPlacer.
            val safeArea = computeSafeArea(viewW, viewH)
            val occupied = ArrayList<PlacementRect>(16)
            // Dynamically reserve the live floating island bounding rect (or top-center fallback)
            // so callout bubbles never cover the island even when expanded or dragged.
            val liveIsland = islandExclusionRect
            if (liveIsland != null && liveIsland.width() > 0 && liveIsland.height() > 0) {
                val pad = dp(6f)
                occupied.add(
                    PlacementRect(
                        left = (liveIsland.left - pad).coerceAtLeast(0f),
                        top = (liveIsland.top - pad).coerceAtLeast(0f),
                        right = (liveIsland.right + pad).coerceAtMost(viewW.toFloat()),
                        bottom = (liveIsland.bottom + pad).coerceAtMost(viewH.toFloat()),
                    ),
                )
            } else {
                occupied.add(
                    PlacementRect(
                        left = viewW * 0.12f,
                        top = safeArea.top,
                        right = viewW * 0.88f,
                        bottom = safeArea.top + dp(68f),
                    ),
                )
            }
            if (targetRect != null) {
                occupied.add(targetRect.toPlacementRect())
            }

            // Collect deferred callouts so they always draw cleanly ABOVE all strokes.
            data class PendingCallout(
                val target: PlacementRect,
                val text: String,
                val stepBadge: String?,
                val accentColor: Int,
                val typography: GuideTypography,
            )
            val pendingCallouts = ArrayList<PendingCallout>(8)

            // 2. Primary target highlight box + breathing pulse ring.
            if (targetRect != null) {
                val accentInt = colorFor(primaryAccent)
                // If an explicit rect/circle annotation already highlights the exact same target bounds,
                // skip duplicate stroke and only render the breathing pulse ring.
                val hasDuplicateTargetShape = effectiveAnnotations.any { ann ->
                    when (ann) {
                        is GuideAnnotation.Rect -> ann.bounds == spec.targetElement?.bounds
                        is GuideAnnotation.Circle -> ann.bounds == spec.targetElement?.bounds
                        else -> false
                    }
                }
                if (!hasDuplicateTargetShape) {
                    val path = buildRoundedRectPath(targetRect, dp(10f))
                    drawSkydivePath(
                        canvas = canvas,
                        path = path,
                        brush = GuideBrush.PEN,
                        colorInt = accentInt,
                        revealProgress = revealProgress,
                        elapsedMs = elapsedMs,
                    )
                }
                if (elapsedMs < TARGET_PULSE_TOTAL_MS) {
                    drawBreathingPulse(canvas, targetRect, accentInt, elapsedMs)
                    needsNextFrame = true
                }
                if (spec.instruction.isNotBlank()) {
                    pendingCallouts.add(
                        PendingCallout(
                            target = targetRect.toPlacementRect(),
                            text = spec.instruction,
                            stepBadge = spec.stepLabel,
                            accentColor = accentInt,
                            typography = GuideTypography.DEFAULT,
                        ),
                    )
                }
            }

            // 3. Render all active GuideAnnotations.
            var firstSwipeRect: PlacementRect? = null
            for (annotation in effectiveAnnotations) {
                when (annotation) {
                    is GuideAnnotation.Rect -> {
                        val r = resolveRectAnnotation(annotation, viewW, viewH, scaleX, scaleY) ?: continue
                        val colorInt = colorFor(annotation.color)
                        val path = buildRoundedRectPath(r, dp(10f))
                        drawSkydivePath(canvas, path, annotation.brush, colorInt, revealProgress, elapsedMs)
                        if (annotation.brush == GuideBrush.DASHED) needsNextFrame = true
                        if (!annotation.badge.isNullOrBlank() && annotation.label.isNullOrBlank()) {
                            drawCornerBadge(canvas, r.left, r.top, annotation.badge, colorInt)
                        }
                        occupied.add(r.toPlacementRect())
                        if (!annotation.label.isNullOrBlank()) {
                            pendingCallouts.add(
                                PendingCallout(
                                    target = r.toPlacementRect(),
                                    text = annotation.label,
                                    stepBadge = annotation.badge,
                                    accentColor = colorInt,
                                    typography = GuideTypography.DEFAULT,
                                ),
                            )
                        }
                    }

                    is GuideAnnotation.Circle -> {
                        val circleRect = resolveCircleAnnotation(annotation, viewW, viewH, scaleX, scaleY) ?: continue
                        val colorInt = colorFor(annotation.color)
                        val path = Path().apply {
                            addOval(circleRect, Path.Direction.CW)
                        }
                        drawSkydivePath(canvas, path, annotation.brush, colorInt, revealProgress, elapsedMs)
                        if (annotation.brush == GuideBrush.DASHED) needsNextFrame = true
                        if (!annotation.badge.isNullOrBlank() && annotation.label.isNullOrBlank()) {
                            drawCornerBadge(canvas, circleRect.left, circleRect.top, annotation.badge, colorInt)
                        }
                        occupied.add(circleRect.toPlacementRect())
                        if (!annotation.label.isNullOrBlank()) {
                            pendingCallouts.add(
                                PendingCallout(
                                    target = circleRect.toPlacementRect(),
                                    text = annotation.label,
                                    stepBadge = annotation.badge,
                                    accentColor = colorInt,
                                    typography = GuideTypography.DEFAULT,
                                ),
                            )
                        }
                    }

                    is GuideAnnotation.Arrow -> {
                        val fx = annotation.from.toPixelX(viewW)
                        val fy = annotation.from.toPixelY(viewH)
                        val tx = annotation.to.toPixelX(viewW)
                        val ty = annotation.to.toPixelY(viewH)
                        val colorInt = colorFor(annotation.color)
                        drawArrowAnnotation(
                            canvas = canvas,
                            fx = fx,
                            fy = fy,
                            tx = tx,
                            ty = ty,
                            brush = annotation.brush,
                            colorInt = colorInt,
                            revealProgress = revealProgress,
                            elapsedMs = elapsedMs,
                        )
                        if (annotation.brush == GuideBrush.DASHED) needsNextFrame = true
                        val anchorRect = PlacementRect(
                            left = min(fx, tx) - dp(8f),
                            top = min(fy, ty) - dp(8f),
                            right = max(fx, tx) + dp(8f),
                            bottom = max(fy, ty) + dp(8f),
                        )
                        if (!annotation.label.isNullOrBlank()) {
                            val midAnchor = PlacementRect(
                                left = (fx + tx) / 2f - dp(12f),
                                top = (fy + ty) / 2f - dp(12f),
                                right = (fx + tx) / 2f + dp(12f),
                                bottom = (fy + ty) / 2f + dp(12f),
                            )
                            pendingCallouts.add(
                                PendingCallout(
                                    target = midAnchor,
                                    text = annotation.label,
                                    stepBadge = null,
                                    accentColor = colorInt,
                                    typography = GuideTypography.DEFAULT,
                                ),
                            )
                        } else {
                            occupied.add(anchorRect)
                        }
                    }

                    is GuideAnnotation.Polyline -> {
                        if (annotation.points.size < 2) continue
                        val colorInt = colorFor(annotation.color)
                        val path = buildSmoothPolylinePath(annotation.points, viewW, viewH, annotation.closed)
                        drawSkydivePath(canvas, path, annotation.brush, colorInt, revealProgress, elapsedMs)
                        if (annotation.brush == GuideBrush.DASHED) needsNextFrame = true
                        if (!annotation.label.isNullOrBlank()) {
                            val bounds = RectF()
                            path.computeBounds(bounds, true)
                            pendingCallouts.add(
                                PendingCallout(
                                    target = bounds.toPlacementRect(),
                                    text = annotation.label,
                                    stepBadge = null,
                                    accentColor = colorInt,
                                    typography = GuideTypography.DEFAULT,
                                ),
                            )
                        }
                    }

                    is GuideAnnotation.Label -> {
                        val anchorRect = resolveLabelAnchor(annotation, viewW, viewH, scaleX, scaleY, safeArea)
                        pendingCallouts.add(
                            PendingCallout(
                                target = anchorRect,
                                text = annotation.text,
                                stepBadge = null,
                                accentColor = colorFor(annotation.color),
                                typography = annotation.typography,
                            ),
                        )
                    }

                    is GuideAnnotation.SwipeHint -> {
                        val colorInt = colorFor(annotation.color)
                        val swipeRect = drawSwipeHint(canvas, annotation, viewW, viewH, elapsedMs, colorInt)
                        if (firstSwipeRect == null) firstSwipeRect = swipeRect
                        needsNextFrame = true
                        val swipeText = annotation.label?.takeIf { it.isNotBlank() }
                            ?: buildDefaultSwipeLabel(annotation)
                        if (swipeText.isNotBlank()) {
                            pendingCallouts.add(
                                PendingCallout(
                                    target = swipeRect,
                                    text = swipeText,
                                    stepBadge = null,
                                    accentColor = colorInt,
                                    typography = GuideTypography.DEFAULT,
                                ),
                            )
                        }
                    }
                }
            }

            // If there was no targetElement, still show the primary instruction banner!
            if (targetRect == null && spec.instruction.isNotBlank()) {
                val alreadyShown = pendingCallouts.any { it.text == spec.instruction }
                if (!alreadyShown) {
                    val anchor = firstSwipeRect ?: PlacementRect(
                        left = viewW * 0.25f,
                        top = safeArea.top + dp(4f),
                        right = viewW * 0.75f,
                        bottom = safeArea.top + dp(12f),
                    )
                    pendingCallouts.add(
                        0,
                        PendingCallout(
                            target = anchor,
                            text = spec.instruction,
                            stepBadge = spec.stepLabel,
                            accentColor = colorFor(primaryAccent),
                            typography = GuideTypography.DEFAULT,
                        ),
                    )
                }
            }

            // 4. Lay out and draw collision-free dark-glass callout bubbles via GuideLabelPlacer!
            val maxBubbleW = min(safeArea.width - dp(8f), dp(268f)).coerceAtLeast(dp(120f))
            for (callout in pendingCallouts) {
                val measured = measureCalloutBubble(
                    text = callout.text,
                    stepBadge = callout.stepBadge,
                    typography = callout.typography,
                    maxWidthPx = maxBubbleW,
                )
                val placed = GuideLabelPlacer.placeCallout(
                    safeArea = safeArea,
                    target = callout.target,
                    calloutWidth = measured.totalWidth,
                    calloutHeight = measured.totalHeight,
                    occupied = occupied,
                    margin = dp(12f),
                )
                drawCalloutBubble(
                    canvas = canvas,
                    placedRect = placed.rect,
                    measured = measured,
                    stepBadge = callout.stepBadge,
                    accentColor = callout.accentColor,
                )
                occupied.add(placed.rect)
            }

            return needsNextFrame
        }

        // ---------------------------------------------------------------------
        // Confirmation Target Caution Highlight (P0-4)
        // ---------------------------------------------------------------------

        private fun drawConfirmHighlight(
            canvas: Canvas,
            bounds: RectBounds,
            label: String?,
            viewW: Int,
            viewH: Int,
            nowMs: Long,
        ) {
            val elapsedMs = (nowMs - confirmHighlightStartMs).coerceAtLeast(0L)
            val scaleX = viewW.toFloat() / confirmScreenW.toFloat()
            val scaleY = viewH.toFloat() / confirmScreenH.toFloat()
            val rect = scaleBounds(bounds, scaleX, scaleY)
            val pad = dp(4f)
            val padded = RectF(
                (rect.left - pad).coerceAtLeast(dp(2f)),
                (rect.top - pad).coerceAtLeast(dp(2f)),
                (rect.right + pad).coerceAtMost(viewW - dp(2f)),
                (rect.bottom + pad).coerceAtMost(viewH - dp(2f)),
            )
            val corner = dp(10f)

            // Soft translucent amber fill.
            fillPaint.color = withAlpha(COLOR_WARNING, 38)
            canvas.drawRoundRect(padded, corner, corner, fillPaint)

            // Continuous pulsing caution halo.
            drawBreathingPulse(canvas, padded, COLOR_WARNING, elapsedMs)

            // Animated dashed outer caution frame + crisp inner border.
            val dashPhase = -((elapsedMs % 900L) / 900f) * dp(16f)
            strokePaint.pathEffect = DashPathEffect(floatArrayOf(dp(8f), dp(6f)), dashPhase)
            strokePaint.color = withAlpha(COLOR_WARNING, 210)
            strokePaint.strokeWidth = dp(2.2f)
            scratchRect.set(
                padded.left - dp(3f),
                padded.top - dp(3f),
                padded.right + dp(3f),
                padded.bottom + dp(3f),
            )
            canvas.drawRoundRect(scratchRect, corner + dp(2f), corner + dp(2f), strokePaint)
            strokePaint.pathEffect = null

            strokePaint.color = COLOR_WARNING
            strokePaint.strokeWidth = dp(3.4f)
            canvas.drawRoundRect(padded, corner, corner, strokePaint)

            // Caution badge pill on top-left corner.
            val badgeText = label?.take(12) ?: "即将操作"
            drawCornerBadge(canvas, padded.left, padded.top, badgeText, COLOR_WARNING)
        }

        // ---------------------------------------------------------------------
        // Virtual AI Cursor / Click Ripple & Swipe Trail (P1)
        // ---------------------------------------------------------------------

        private fun drawAiActionIndicator(
            canvas: Canvas,
            indicator: AiActionIndicator,
            viewW: Int,
            viewH: Int,
            nowMs: Long,
        ): Boolean {
            val elapsedMs = (nowMs - indicator.startedAtMs).coerceAtLeast(0L)
            if (elapsedMs >= indicator.durationMs) return false

            val scaleX = viewW.toFloat() / indicator.sourceW.toFloat()
            val scaleY = viewH.toFloat() / indicator.sourceH.toFloat()
            val sx = (indicator.x * scaleX).coerceIn(0f, viewW.toFloat())
            val sy = (indicator.y * scaleY).coerceIn(0f, viewH.toFloat())
            val progress = (elapsedMs.toFloat() / indicator.durationMs.toFloat()).coerceIn(0f, 1f)

            if (indicator.endX != null && indicator.endY != null) {
                val ex = (indicator.endX * scaleX).coerceIn(0f, viewW.toFloat())
                val ey = (indicator.endY * scaleY).coerceIn(0f, viewH.toFloat())
                drawAiSwipeIndicator(canvas, sx, sy, ex, ey, indicator.label, progress, elapsedMs, viewW, viewH)
            } else {
                drawAiTapIndicator(canvas, sx, sy, indicator.label, progress, viewW, viewH)
            }
            return true
        }

        private fun drawAiTapIndicator(
            canvas: Canvas,
            cx: Float,
            cy: Float,
            label: String?,
            progress: Float,
            viewW: Int,
            viewH: Int,
        ) {
            val easeOut = 1f - (1f - progress) * (1f - progress) * (1f - progress)
            val fadeOut = (1f - ((progress - 0.55f) / 0.45f).coerceIn(0f, 1f))

            // Expanding outer cyan ripple ring.
            val outerRadius = dp(9f) + dp(30f) * easeOut
            val outerAlpha = ((1f - easeOut) * 195f).toInt().coerceIn(0, 255)
            strokePaint.pathEffect = null
            strokePaint.color = withAlpha(COLOR_AI_CYAN, outerAlpha)
            strokePaint.strokeWidth = dp(2.8f)
            canvas.drawCircle(cx, cy, outerRadius, strokePaint)

            // Secondary warm amber inner ripple ring (slightly delayed).
            val innerT = ((progress - 0.12f) / 0.88f).coerceIn(0f, 1f)
            val innerEase = 1f - (1f - innerT) * (1f - innerT)
            val innerRadius = dp(6f) + dp(20f) * innerEase
            val innerAlpha = ((1f - innerEase) * 175f).toInt().coerceIn(0, 255)
            strokePaint.color = withAlpha(COLOR_WARNING, innerAlpha)
            strokePaint.strokeWidth = dp(2.2f)
            canvas.drawCircle(cx, cy, innerRadius, strokePaint)

            // Translucent cyan halo + crisp AI cursor dot.
            fillPaint.color = withAlpha(COLOR_AI_CYAN, (75f * fadeOut).toInt())
            canvas.drawCircle(cx, cy, dp(14f), fillPaint)
            fillPaint.color = withAlpha(COLOR_AI_CYAN, (235f * fadeOut).toInt())
            canvas.drawCircle(cx, cy, dp(7.5f), fillPaint)
            fillPaint.color = withAlpha(Color.WHITE, (245f * fadeOut).toInt())
            canvas.drawCircle(cx, cy, dp(3.5f), fillPaint)

            if (!label.isNullOrBlank() && fadeOut > 0.08f) {
                drawAiActionPill(canvas, cx, cy - dp(28f), label, fadeOut, viewW, viewH)
            }
        }

        private fun drawAiSwipeIndicator(
            canvas: Canvas,
            sx: Float,
            sy: Float,
            ex: Float,
            ey: Float,
            label: String?,
            progress: Float,
            elapsedMs: Long,
            viewW: Int,
            viewH: Int,
        ) {
            val dx = ex - sx
            val dy = ey - sy
            val dist = hypot(dx, dy)
            val fadeOut = (1f - ((progress - 0.72f) / 0.28f).coerceIn(0f, 1f))
            val moveT = (progress / 0.78f).coerceIn(0f, 1f)
            val easedT = 1f - (1f - moveT) * (1f - moveT) * (1f - moveT)

            val curveOffset = if (dist > dp(48f)) min(dist * 0.12f, dp(30f)) else 0f
            val nx = if (dist > 1f) -dy / dist else 0f
            val ny = if (dist > 1f) dx / dist else 0f
            val ctrlX = (sx + ex) / 2f + nx * curveOffset
            val ctrlY = (sy + ey) / 2f + ny * curveOffset

            scratchPath.reset()
            scratchPath.moveTo(sx, sy)
            if (curveOffset > 0f) {
                scratchPath.quadTo(ctrlX, ctrlY, ex, ey)
            } else {
                scratchPath.lineTo(ex, ey)
            }

            val partial = extractRevealedPath(scratchPath, easedT, scratchPartial)
            val dashPhase = -((elapsedMs % 600L) / 600f) * dp(16f)
            strokePaint.pathEffect = DashPathEffect(floatArrayOf(dp(9f), dp(6f)), dashPhase)
            strokePaint.color = withAlpha(COLOR_AI_CYAN, (210f * fadeOut).toInt())
            strokePaint.strokeWidth = dp(4f)
            canvas.drawPath(partial, strokePaint)
            strokePaint.pathEffect = null

            // Arrowhead once swipe reaches near destination.
            if (easedT >= 0.75f && dist > dp(10f)) {
                val tx = if (curveOffset > 0f) ex - ctrlX else dx
                val ty = if (curveOffset > 0f) ey - ctrlY else dy
                val angle = atan2(ty.toDouble(), tx.toDouble())
                drawArrowHead(canvas, ex, ey, angle, dp(11f), withAlpha(COLOR_WARNING, (220f * fadeOut).toInt()))
            }

            // Moving AI cursor orb along quadratic Bezier.
            val inv = 1f - easedT
            val orbX = inv * inv * sx + 2f * inv * easedT * ctrlX + easedT * easedT * ex
            val orbY = inv * inv * sy + 2f * inv * easedT * ctrlY + easedT * easedT * ey

            fillPaint.color = withAlpha(COLOR_AI_CYAN, (85f * fadeOut).toInt())
            canvas.drawCircle(orbX, orbY, dp(16f), fillPaint)
            fillPaint.color = withAlpha(COLOR_AI_CYAN, (235f * fadeOut).toInt())
            canvas.drawCircle(orbX, orbY, dp(8.5f), fillPaint)
            fillPaint.color = withAlpha(Color.WHITE, (245f * fadeOut).toInt())
            canvas.drawCircle(orbX, orbY, dp(3.8f), fillPaint)

            if (!label.isNullOrBlank() && fadeOut > 0.08f) {
                drawAiActionPill(canvas, ctrlX, ctrlY - dp(22f), label, fadeOut, viewW, viewH)
            }
        }

        private fun drawAiActionPill(
            canvas: Canvas,
            centerX: Float,
            centerY: Float,
            label: String,
            alphaFactor: Float,
            viewW: Int,
            viewH: Int,
        ) {
            val text = label.trim().take(18)
            if (text.isEmpty()) return
            val padH = dp(10f)
            val pillH = dp(24f)
            val textW = stepPillTextPaint.measureText(text)
            val pillW = textW + padH * 2f
            val left = (centerX - pillW / 2f).coerceIn(dp(8f), (viewW - pillW - dp(8f)).coerceAtLeast(dp(8f)))
            val top = (centerY - pillH / 2f).coerceIn(dp(12f), (viewH - pillH - dp(12f)).coerceAtLeast(dp(12f)))

            scratchRect.set(left, top, left + pillW, top + pillH)
            fillPaint.color = withAlpha(COLOR_CALLOUT_BG, (230f * alphaFactor).toInt())
            canvas.drawRoundRect(scratchRect, pillH / 2f, pillH / 2f, fillPaint)

            strokePaint.pathEffect = null
            strokePaint.color = withAlpha(COLOR_AI_CYAN, (200f * alphaFactor).toInt())
            strokePaint.strokeWidth = dp(1.2f)
            canvas.drawRoundRect(scratchRect, pillH / 2f, pillH / 2f, strokePaint)

            val prevAlpha = stepPillTextPaint.alpha
            stepPillTextPaint.alpha = (255f * alphaFactor).toInt().coerceIn(0, 255)
            val fm = stepPillTextPaint.fontMetrics
            val baseline = scratchRect.centerY() - (fm.ascent + fm.descent) / 2f
            canvas.drawText(text, scratchRect.centerX(), baseline, stepPillTextPaint)
            stepPillTextPaint.alpha = prevAlpha
        }

        private fun buildEffectiveAnnotations(
            spec: GuideStepSpec,
            elapsedMs: Long,
        ): List<GuideAnnotation> {
            val active = ArrayList<GuideAnnotation>(spec.annotations.size + 1)
            var hasExplicitSwipe = false
            for (ann in spec.annotations) {
                val ttl = annotationTtlMs(ann)
                if (ttl != null && elapsedMs >= ttl) continue
                if (ann is GuideAnnotation.SwipeHint) hasExplicitSwipe = true
                active.add(ann)
            }
            if (!hasExplicitSwipe && !spec.scrollHint.isNullOrBlank()) {
                active.add(
                    GuideAnnotation.SwipeHint(
                        direction = spec.scrollHint,
                        label = null,
                        scrollTargetKeywords = spec.scrollTargetKeywords,
                        color = primaryAccent,
                    ),
                )
            }
            return active
        }

        private fun scheduleNextTtlWakeup(spec: GuideStepSpec, elapsedMs: Long) {
            removeCallbacks(ttlRunnable)
            var minRemaining = Long.MAX_VALUE
            for (ann in spec.annotations) {
                val ttl = annotationTtlMs(ann) ?: continue
                val remaining = ttl - elapsedMs
                if (remaining > 0L && remaining < minRemaining) {
                    minRemaining = remaining
                }
            }
            if (minRemaining != Long.MAX_VALUE) {
                postDelayed(ttlRunnable, minRemaining + 16L)
            }
        }

        private fun annotationTtlMs(annotation: GuideAnnotation): Long? = when (annotation) {
            is GuideAnnotation.Rect -> annotation.ttlMs
            is GuideAnnotation.Circle -> annotation.ttlMs
            is GuideAnnotation.Arrow -> annotation.ttlMs
            is GuideAnnotation.Polyline -> annotation.ttlMs
            is GuideAnnotation.Label -> annotation.ttlMs
            is GuideAnnotation.SwipeHint -> null
        }

        private fun isSpotlightAnnotation(annotation: GuideAnnotation): Boolean = when (annotation) {
            is GuideAnnotation.Rect -> annotation.spotlight
            is GuideAnnotation.Circle -> annotation.spotlight
            else -> false
        }

        // ---------------------------------------------------------------------
        // Spotlight Dim + Cutout Rendering
        // ---------------------------------------------------------------------

        private fun drawSpotlightBackdrop(
            canvas: Canvas,
            viewW: Int,
            viewH: Int,
            targetRect: RectF?,
            annotations: List<GuideAnnotation>,
            explicitOnly: Boolean,
            scaleX: Float,
            scaleY: Float,
        ) {
            val saveCount = canvas.saveLayer(0f, 0f, viewW.toFloat(), viewH.toFloat(), null)
            try {
                canvas.drawRect(0f, 0f, viewW.toFloat(), viewH.toFloat(), dimPaint)
                val pad = dp(6f)
                val corner = dp(12f)

                if (targetRect != null) {
                    scratchRect.set(
                        targetRect.left - pad,
                        targetRect.top - pad,
                        targetRect.right + pad,
                        targetRect.bottom + pad,
                    )
                    canvas.drawRoundRect(scratchRect, corner, corner, clearPaint)
                }

                for (ann in annotations) {
                    if (explicitOnly && !isSpotlightAnnotation(ann)) continue
                    when (ann) {
                        is GuideAnnotation.Rect -> {
                            val r = resolveRectAnnotation(ann, viewW, viewH, scaleX, scaleY) ?: continue
                            scratchRect.set(r.left - pad, r.top - pad, r.right + pad, r.bottom + pad)
                            canvas.drawRoundRect(scratchRect, corner, corner, clearPaint)
                        }
                        is GuideAnnotation.Circle -> {
                            val r = resolveCircleAnnotation(ann, viewW, viewH, scaleX, scaleY) ?: continue
                            scratchRect.set(r.left - pad, r.top - pad, r.right + pad, r.bottom + pad)
                            canvas.drawOval(scratchRect, clearPaint)
                        }
                        else -> Unit
                    }
                }
            } finally {
                canvas.restoreToCount(saveCount)
            }
        }

        // ---------------------------------------------------------------------
        // Skydive Brush & PathMeasure Stroke Reveal
        // ---------------------------------------------------------------------

        private fun drawSkydivePath(
            canvas: Canvas,
            path: Path,
            brush: GuideBrush,
            colorInt: Int,
            revealProgress: Float,
            elapsedMs: Long,
        ) {
            val drawTarget = if (revealProgress < 0.999f) {
                extractRevealedPath(path, revealProgress, scratchPartial)
            } else {
                path
            }

            when (brush) {
                GuideBrush.PEN -> {
                    strokePaint.pathEffect = null
                    strokePaint.color = withAlpha(colorInt, 56)
                    strokePaint.strokeWidth = dp(8.5f)
                    canvas.drawPath(drawTarget, strokePaint)

                    strokePaint.color = colorInt
                    strokePaint.strokeWidth = dp(3.5f)
                    canvas.drawPath(drawTarget, strokePaint)
                }

                GuideBrush.HIGHLIGHTER -> {
                    strokePaint.pathEffect = null
                    strokePaint.color = withAlpha(colorInt, 90)
                    strokePaint.strokeWidth = dp(14f)
                    canvas.drawPath(drawTarget, strokePaint)
                }

                GuideBrush.DASHED -> {
                    val phase = -((elapsedMs % 1_000L) / 1_000f) * dp(16f)
                    strokePaint.pathEffect = DashPathEffect(floatArrayOf(dp(10f), dp(6f)), phase)
                    strokePaint.color = withAlpha(colorInt, 48)
                    strokePaint.strokeWidth = dp(7f)
                    canvas.drawPath(drawTarget, strokePaint)

                    strokePaint.color = colorInt
                    strokePaint.strokeWidth = dp(3.2f)
                    canvas.drawPath(drawTarget, strokePaint)
                    strokePaint.pathEffect = null
                }

                GuideBrush.LASER -> {
                    strokePaint.pathEffect = null
                    strokePaint.color = withAlpha(colorInt, 52)
                    strokePaint.strokeWidth = dp(12f)
                    canvas.drawPath(drawTarget, strokePaint)

                    strokePaint.color = withAlpha(colorInt, 145)
                    strokePaint.strokeWidth = dp(6.2f)
                    canvas.drawPath(drawTarget, strokePaint)

                    strokePaint.color = blendTowardWhite(colorInt, 0.58f)
                    strokePaint.strokeWidth = dp(2.4f)
                    canvas.drawPath(drawTarget, strokePaint)
                }
            }
        }

        private fun extractRevealedPath(source: Path, progress: Float, out: Path): Path {
            out.reset()
            val pm = PathMeasure(source, false)
            val totalLen = pm.length
            if (totalLen <= 0f) return source
            pm.getSegment(0f, totalLen * progress.coerceIn(0f, 1f), out, true)
            return out
        }

        private fun drawBreathingPulse(
            canvas: Canvas,
            rect: RectF,
            colorInt: Int,
            elapsedMs: Long,
        ) {
            val cyclePhase = (elapsedMs % PULSE_CYCLE_MS).toFloat() / PULSE_CYCLE_MS.toFloat()
            val ease = 1f - (1f - cyclePhase) * (1f - cyclePhase)
            val expand = dp(3f) + dp(14f) * ease
            val alpha = ((1f - ease) * 155f).toInt().coerceIn(0, 255)
            if (alpha <= 2) return

            scratchRect.set(
                rect.left - expand,
                rect.top - expand,
                rect.right + expand,
                rect.bottom + expand,
            )
            strokePaint.pathEffect = null
            strokePaint.color = withAlpha(colorInt, alpha)
            strokePaint.strokeWidth = dp(2.2f)
            canvas.drawRoundRect(scratchRect, dp(12f) + expand * 0.35f, dp(12f) + expand * 0.35f, strokePaint)
        }

        private fun drawCornerBadge(
            canvas: Canvas,
            left: Float,
            top: Float,
            badge: String,
            colorInt: Int,
        ) {
            val text = badge.trim().take(10)
            if (text.isEmpty()) return
            val textW = badgeTextPaint.measureText(text)
            val radius = dp(11f)
            val pillW = max(radius * 2f, textW + dp(12f))
            val pillH = radius * 2f
            val bx = (left - dp(6f)).coerceIn(dp(6f), width - pillW - dp(6f))
            val by = (top - pillH * 0.65f).coerceIn(dp(6f), height - pillH - dp(6f))

            scratchRect.set(bx, by, bx + pillW, by + pillH)
            badgeBgPaint.color = colorInt
            canvas.drawRoundRect(scratchRect, radius, radius, badgeBgPaint)

            strokePaint.pathEffect = null
            strokePaint.color = COLOR_CALLOUT_BG
            strokePaint.strokeWidth = dp(1.5f)
            canvas.drawRoundRect(scratchRect, radius, radius, strokePaint)

            val fm = badgeTextPaint.fontMetrics
            val baseline = scratchRect.centerY() - (fm.ascent + fm.descent) / 2f
            canvas.drawText(text, scratchRect.centerX(), baseline, badgeTextPaint)
        }

        private fun drawArrowAnnotation(
            canvas: Canvas,
            fx: Float,
            fy: Float,
            tx: Float,
            ty: Float,
            brush: GuideBrush,
            colorInt: Int,
            revealProgress: Float,
            elapsedMs: Long,
        ) {
            val dx = tx - fx
            val dy = ty - fy
            val dist = hypot(dx, dy)
            if (dist < dp(4f)) return

            // Subtle natural curve for longer arrows; straight for short ones.
            val curveOffset = if (dist > dp(64f)) min(dist * 0.14f, dp(36f)) else 0f
            val nx = -dy / dist
            val ny = dx / dist
            val cx = (fx + tx) / 2f + nx * curveOffset
            val cy = (fy + ty) / 2f + ny * curveOffset

            scratchPath.reset()
            scratchPath.moveTo(fx, fy)
            if (curveOffset > 0f) {
                scratchPath.quadTo(cx, cy, tx, ty)
            } else {
                scratchPath.lineTo(tx, ty)
            }

            drawSkydivePath(canvas, scratchPath, brush, colorInt, revealProgress, elapsedMs)

            // Draw crisp triangular arrowhead as reveal approaches the tip.
            if (revealProgress >= 0.65f) {
                val headScale = ((revealProgress - 0.65f) / 0.35f).coerceIn(0f, 1f)
                val tangentX = if (curveOffset > 0f) tx - cx else dx
                val tangentY = if (curveOffset > 0f) ty - cy else dy
                val angle = atan2(tangentY.toDouble(), tangentX.toDouble())
                drawArrowHead(canvas, tx, ty, angle, dp(13f) * headScale, colorInt)
            }
        }

        private fun drawArrowHead(
            canvas: Canvas,
            tipX: Float,
            tipY: Float,
            angleRad: Double,
            headLen: Float,
            colorInt: Int,
        ) {
            val spread = PI / 6.0
            val x1 = tipX - (headLen * cos(angleRad - spread)).toFloat()
            val y1 = tipY - (headLen * sin(angleRad - spread)).toFloat()
            val x2 = tipX - (headLen * cos(angleRad + spread)).toFloat()
            val y2 = tipY - (headLen * sin(angleRad + spread)).toFloat()

            val headPath = Path().apply {
                moveTo(tipX, tipY)
                lineTo(x1, y1)
                lineTo(x2, y2)
                close()
            }
            fillPaint.color = colorInt
            canvas.drawPath(headPath, fillPaint)
        }

        private fun buildSmoothPolylinePath(
            points: List<NormPoint>,
            viewW: Int,
            viewH: Int,
            closed: Boolean,
        ): Path {
            val path = Path()
            val xs = FloatArray(points.size) { points[it].toPixelX(viewW) }
            val ys = FloatArray(points.size) { points[it].toPixelY(viewH) }
            path.moveTo(xs[0], ys[0])
            if (points.size == 2) {
                path.lineTo(xs[1], ys[1])
            } else {
                for (i in 1 until points.size - 1) {
                    val midX = (xs[i] + xs[i + 1]) / 2f
                    val midY = (ys[i] + ys[i + 1]) / 2f
                    path.quadTo(xs[i], ys[i], midX, midY)
                }
                path.lineTo(xs.last(), ys.last())
            }
            if (closed) path.close()
            return path
        }

        private fun drawSwipeHint(
            canvas: Canvas,
            hint: GuideAnnotation.SwipeHint,
            viewW: Int,
            viewH: Int,
            elapsedMs: Long,
            colorInt: Int,
        ): PlacementRect {
            val (sx, sy, ex, ey) = resolveSwipeCoordinates(hint, viewW, viewH)

            // Dashed directional rail.
            scratchPath.reset()
            scratchPath.moveTo(sx, sy)
            scratchPath.lineTo(ex, ey)
            val dashPhase = -((elapsedMs % 900L) / 900f) * dp(18f)
            strokePaint.pathEffect = DashPathEffect(floatArrayOf(dp(9f), dp(9f)), dashPhase)
            strokePaint.color = withAlpha(colorInt, 150)
            strokePaint.strokeWidth = dp(3.5f)
            canvas.drawPath(scratchPath, strokePaint)
            strokePaint.pathEffect = null

            val angle = atan2((ey - sy).toDouble(), (ex - sx).toDouble())
            drawArrowHead(canvas, ex, ey, angle, dp(13f), withAlpha(colorInt, 220))

            // Animated moving finger dot with smooth cubic ease-in-out and fading tail.
            val rawPhase = (elapsedMs % SWIPE_CYCLE_MS).toFloat() / SWIPE_CYCLE_MS.toFloat()
            val moveT = (rawPhase / 0.78f).coerceIn(0f, 1f)
            val easedT = if (moveT < 0.5f) {
                2f * moveT * moveT
            } else {
                1f - (-2f * moveT + 2f) * (-2f * moveT + 2f) / 2f
            }
            val dotAlphaFactor = when {
                rawPhase < 0.1f -> rawPhase / 0.1f
                rawPhase > 0.78f -> ((1f - rawPhase) / 0.22f).coerceIn(0f, 1f)
                else -> 1f
            }

            val dotX = sx + (ex - sx) * easedT
            val dotY = sy + (ey - sy) * easedT

            // Trail behind moving dot.
            val tailT = (easedT - 0.22f).coerceAtLeast(0f)
            val tailX = sx + (ex - sx) * tailT
            val tailY = sy + (ey - sy) * tailT
            strokePaint.color = withAlpha(colorInt, (130f * dotAlphaFactor).toInt())
            strokePaint.strokeWidth = dp(7f)
            canvas.drawLine(tailX, tailY, dotX, dotY, strokePaint)

            // Outer glowing ring + crisp finger orb.
            fillPaint.color = withAlpha(colorInt, (75f * dotAlphaFactor).toInt())
            canvas.drawCircle(dotX, dotY, dp(19f), fillPaint)
            fillPaint.color = withAlpha(colorInt, (235f * dotAlphaFactor).toInt())
            canvas.drawCircle(dotX, dotY, dp(10.5f), fillPaint)
            fillPaint.color = withAlpha(Color.WHITE, (235f * dotAlphaFactor).toInt())
            canvas.drawCircle(dotX, dotY, dp(4.5f), fillPaint)

            val pad = dp(20f)
            return PlacementRect(
                left = min(sx, ex) - pad,
                top = min(sy, ey) - pad,
                right = max(sx, ex) + pad,
                bottom = max(sy, ey) + pad,
            )
        }

        private data class QuadF(val x1: Float, val y1: Float, val x2: Float, val y2: Float)

        private fun resolveSwipeCoordinates(
            hint: GuideAnnotation.SwipeHint,
            viewW: Int,
            viewH: Int,
        ): QuadF {
            if (hint.from != null && hint.to != null) {
                return QuadF(
                    hint.from.toPixelX(viewW),
                    hint.from.toPixelY(viewH),
                    hint.to.toPixelX(viewW),
                    hint.to.toPixelY(viewH),
                )
            }
            val cx = viewW * 0.5f
            val cy = viewH * 0.54f
            // Scroll direction semantics:
            // "down" (scroll down to reveal content below) -> finger swipes UP!
            return when (hint.direction.trim().lowercase(Locale.ROOT)) {
                "down" -> QuadF(cx, viewH * 0.72f, cx, viewH * 0.34f)
                "up" -> QuadF(cx, viewH * 0.34f, cx, viewH * 0.72f)
                "right" -> QuadF(viewW * 0.76f, cy, viewW * 0.24f, cy)
                "left" -> QuadF(viewW * 0.24f, cy, viewW * 0.76f, cy)
                else -> QuadF(cx, viewH * 0.70f, cx, viewH * 0.36f)
            }
        }

        private fun buildDefaultSwipeLabel(hint: GuideAnnotation.SwipeHint): String {
            val actionVerb = when (hint.direction.trim().lowercase(Locale.ROOT)) {
                "down" -> "向上滑动"
                "up" -> "向下滑动"
                "right" -> "向左滑动"
                "left" -> "向右滑动"
                else -> "滑动屏幕"
            }
            val kw = hint.scrollTargetKeywords.firstOrNull()?.trim().orEmpty()
            return if (kw.isNotEmpty()) {
                "${actionVerb}找到「$kw」"
            } else {
                actionVerb
            }
        }

        // ---------------------------------------------------------------------
        // Collision-Free Dark-Glass Callout Bubbles
        // ---------------------------------------------------------------------

        private data class MeasuredBubble(
            val layout: StaticLayout,
            val pillWidth: Float,
            val pillHeight: Float,
            val totalWidth: Float,
            val totalHeight: Float,
            val padH: Float,
            val padV: Float,
            val pillGap: Float,
        )

        private fun measureCalloutBubble(
            text: String,
            stepBadge: String?,
            typography: GuideTypography,
            maxWidthPx: Float,
        ): MeasuredBubble {
            configureCalloutPaint(typography)
            val padH = dp(12f)
            val padV = dp(8.5f)
            val pillGap = if (!stepBadge.isNullOrBlank()) dp(7f) else 0f
            val pillW = if (!stepBadge.isNullOrBlank()) {
                max(dp(24f), stepPillTextPaint.measureText(stepBadge) + dp(12f))
            } else {
                0f
            }
            val pillH = if (!stepBadge.isNullOrBlank()) dp(20f) else 0f

            val availTextW = (maxWidthPx - padH * 2f - pillW - pillGap).coerceAtLeast(dp(72f)).toInt()
            val singleLineW = calloutTextPaint.measureText(text).toInt() + 2
            val layoutWidth = min(availTextW, singleLineW).coerceAtLeast(1)
            val layout = buildStaticLayout(text, calloutTextPaint, layoutWidth)

            var actualMaxLineW = 0f
            for (i in 0 until layout.lineCount) {
                actualMaxLineW = max(actualMaxLineW, layout.getLineWidth(i))
            }
            val contentH = max(layout.height.toFloat(), pillH)
            val totalW = padH * 2f + pillW + pillGap + actualMaxLineW
            val totalH = padV * 2f + contentH
            return MeasuredBubble(
                layout = layout,
                pillWidth = pillW,
                pillHeight = pillH,
                totalWidth = totalW,
                totalHeight = totalH,
                padH = padH,
                padV = padV,
                pillGap = pillGap,
            )
        }

        private fun drawCalloutBubble(
            canvas: Canvas,
            placedRect: PlacementRect,
            measured: MeasuredBubble,
            stepBadge: String?,
            accentColor: Int,
        ) {
            val radius = dp(12f)
            scratchRect.set(placedRect.left, placedRect.top, placedRect.right, placedRect.bottom)
            canvas.drawRoundRect(scratchRect, radius, radius, bubbleBgPaint)

            bubbleBorderPaint.color = withAlpha(accentColor, 175)
            canvas.drawRoundRect(scratchRect, radius, radius, bubbleBorderPaint)

            var cursorX = placedRect.left + measured.padH
            if (!stepBadge.isNullOrBlank() && measured.pillWidth > 0f) {
                val pillTop = placedRect.centerY - measured.pillHeight / 2f
                scratchRect.set(
                    cursorX,
                    pillTop,
                    cursorX + measured.pillWidth,
                    pillTop + measured.pillHeight,
                )
                badgeBgPaint.color = accentColor
                canvas.drawRoundRect(scratchRect, measured.pillHeight / 2f, measured.pillHeight / 2f, badgeBgPaint)
                val fm = stepPillTextPaint.fontMetrics
                val baseline = scratchRect.centerY() - (fm.ascent + fm.descent) / 2f
                canvas.drawText(stepBadge, scratchRect.centerX(), baseline, stepPillTextPaint)
                cursorX += measured.pillWidth + measured.pillGap
            }

            val textTop = placedRect.centerY - measured.layout.height / 2f
            canvas.save()
            canvas.translate(cursorX, textTop)
            measured.layout.draw(canvas)
            canvas.restore()
        }

        private fun configureCalloutPaint(typography: GuideTypography) {
            when (typography) {
                GuideTypography.DEFAULT -> {
                    calloutTextPaint.color = COLOR_CALLOUT_TEXT
                    calloutTextPaint.textSize = sp(13.5f)
                    calloutTextPaint.typeface = Typeface.create(Typeface.DEFAULT, Typeface.NORMAL)
                }
                GuideTypography.TITLE -> {
                    calloutTextPaint.color = Color.WHITE
                    calloutTextPaint.textSize = sp(15.5f)
                    calloutTextPaint.typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                }
                GuideTypography.MONO -> {
                    calloutTextPaint.color = COLOR_CALLOUT_TEXT
                    calloutTextPaint.textSize = sp(12.5f)
                    calloutTextPaint.typeface = Typeface.MONOSPACE
                }
                GuideTypography.CAPTION -> {
                    calloutTextPaint.color = COLOR_CALLOUT_CAPTION
                    calloutTextPaint.textSize = sp(11.5f)
                    calloutTextPaint.typeface = Typeface.create(Typeface.DEFAULT, Typeface.NORMAL)
                }
            }
        }

        @Suppress("DEPRECATION")
        private fun buildStaticLayout(
            text: String,
            paint: TextPaint,
            widthPx: Int,
        ): StaticLayout {
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                StaticLayout.Builder.obtain(text, 0, text.length, paint, widthPx)
                    .setAlignment(Layout.Alignment.ALIGN_NORMAL)
                    .setLineSpacing(dp(2f), 1f)
                    .setIncludePad(false)
                    .build()
            } else {
                StaticLayout(
                    text,
                    paint,
                    widthPx,
                    Layout.Alignment.ALIGN_NORMAL,
                    1f,
                    dp(2f),
                    false,
                )
            }
        }

        // ---------------------------------------------------------------------
        // Coordinate & Geometry Resolution Helpers
        // ---------------------------------------------------------------------

        private fun computeSafeArea(viewW: Int, viewH: Int): PlacementRect {
            var sysTop = dp(28f)
            var sysBottom = dp(24f)
            var sysLeft = 0f
            var sysRight = 0f

            val insets = rootWindowInsets
            if (insets != null) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val topBars = insets.getInsetsIgnoringVisibility(
                        WindowInsets.Type.statusBars() or WindowInsets.Type.displayCutout(),
                    )
                    val navBars = insets.getInsetsIgnoringVisibility(
                        WindowInsets.Type.navigationBars(),
                    )
                    sysTop = max(topBars.top.toFloat(), dp(12f))
                    sysBottom = max(navBars.bottom.toFloat(), dp(12f))
                    sysLeft = max(topBars.left, navBars.left).toFloat()
                    sysRight = max(topBars.right, navBars.right).toFloat()
                } else {
                    @Suppress("DEPRECATION")
                    run {
                        sysTop = max(insets.systemWindowInsetTop.toFloat(), dp(24f))
                        sysBottom = max(insets.systemWindowInsetBottom.toFloat(), dp(16f))
                        sysLeft = insets.systemWindowInsetLeft.toFloat()
                        sysRight = insets.systemWindowInsetRight.toFloat()
                    }
                }
            }

            val topInset = (sysTop + dp(8f)).coerceAtMost(viewH * 0.30f)
            val bottomInset = (sysBottom + dp(8f)).coerceAtMost(viewH * 0.25f)
            val leftInset = sysLeft + dp(12f)
            val rightInset = sysRight + dp(12f)
            return PlacementRect(
                left = leftInset,
                top = topInset,
                right = (viewW - rightInset).coerceAtLeast(leftInset + 1f),
                bottom = (viewH - bottomInset).coerceAtLeast(topInset + 1f),
            )
        }

        private fun scaleBounds(bounds: RectBounds, scaleX: Float, scaleY: Float): RectF =
            RectF(
                bounds.left * scaleX,
                bounds.top * scaleY,
                bounds.right * scaleX,
                bounds.bottom * scaleY,
            )

        private fun resolveRectAnnotation(
            ann: GuideAnnotation.Rect,
            viewW: Int,
            viewH: Int,
            scaleX: Float,
            scaleY: Float,
        ): RectF? {
            if (ann.bounds != null && ann.bounds.isValid) {
                return scaleBounds(ann.bounds, scaleX, scaleY)
            }
            val nb = ann.normBounds
            if (nb != null && nb.size == 4) {
                val l = (nb[0].coerceIn(0f, NormPoint.NORMALIZED_MAX) / NormPoint.NORMALIZED_MAX) * viewW
                val t = (nb[1].coerceIn(0f, NormPoint.NORMALIZED_MAX) / NormPoint.NORMALIZED_MAX) * viewH
                val r = (nb[2].coerceIn(0f, NormPoint.NORMALIZED_MAX) / NormPoint.NORMALIZED_MAX) * viewW
                val b = (nb[3].coerceIn(0f, NormPoint.NORMALIZED_MAX) / NormPoint.NORMALIZED_MAX) * viewH
                if (r > l && b > t) {
                    return RectF(l, t, r, b)
                }
            }
            return null
        }

        private fun resolveCircleAnnotation(
            ann: GuideAnnotation.Circle,
            viewW: Int,
            viewH: Int,
            scaleX: Float,
            scaleY: Float,
        ): RectF? {
            if (ann.bounds != null && ann.bounds.isValid) {
                val r = scaleBounds(ann.bounds, scaleX, scaleY)
                val pad = dp(4f)
                return RectF(r.left - pad, r.top - pad, r.right + pad, r.bottom + pad)
            }
            val center = ann.normCenter
            val normRadius = ann.normRadius
            if (center != null && normRadius != null && normRadius > 0f) {
                val cx = center.toPixelX(viewW)
                val cy = center.toPixelY(viewH)
                val radiusPx = (normRadius / NormPoint.NORMALIZED_MAX) * min(viewW, viewH)
                return RectF(cx - radiusPx, cy - radiusPx, cx + radiusPx, cy + radiusPx)
            }
            return null
        }

        private fun resolveLabelAnchor(
            ann: GuideAnnotation.Label,
            viewW: Int,
            viewH: Int,
            scaleX: Float,
            scaleY: Float,
            safeArea: PlacementRect,
        ): PlacementRect {
            val pt = ann.anchor
            if (pt != null) {
                val x = pt.toPixelX(viewW)
                val y = pt.toPixelY(viewH)
                val r = dp(4f)
                return PlacementRect(x - r, y - r, x + r, y + r)
            }
            val elementBounds = ann.elementId?.let { id ->
                activeSourceFrame?.elements?.firstOrNull { it.id == id }?.bounds?.takeIf { it.isValid }
            }
            if (elementBounds != null) {
                return scaleBounds(elementBounds, scaleX, scaleY).toPlacementRect()
            }
            return PlacementRect(
                left = viewW * 0.35f,
                top = safeArea.top + dp(6f),
                right = viewW * 0.65f,
                bottom = safeArea.top + dp(14f),
            )
        }

        private fun buildRoundedRectPath(rect: RectF, radius: Float): Path = Path().apply {
            addRoundRect(rect, radius, radius, Path.Direction.CW)
        }

        private fun RectF.toPlacementRect(): PlacementRect = PlacementRect(
            left = left,
            top = top,
            right = right,
            bottom = bottom,
        )

        private fun colorFor(color: GuideColor): Int = when (color) {
            GuideColor.PRIMARY -> COLOR_PRIMARY
            GuideColor.SUCCESS -> COLOR_SUCCESS
            GuideColor.WARNING -> COLOR_WARNING
            GuideColor.DANGER -> COLOR_DANGER
            GuideColor.INFO -> COLOR_INFO
        }

        private fun withAlpha(color: Int, alpha: Int): Int =
            (color and 0x00FFFFFF) or (alpha.coerceIn(0, 255) shl 24)

        private fun blendTowardWhite(color: Int, fraction: Float): Int {
            val f = fraction.coerceIn(0f, 1f)
            val r = (Color.red(color) + (255 - Color.red(color)) * f).toInt().coerceIn(0, 255)
            val g = (Color.green(color) + (255 - Color.green(color)) * f).toInt().coerceIn(0, 255)
            val b = (Color.blue(color) + (255 - Color.blue(color)) * f).toInt().coerceIn(0, 255)
            return Color.rgb(r, g, b)
        }

        private fun dp(value: Float): Float = value * density

        private fun sp(value: Float): Float =
            TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, value, resources.displayMetrics)
                .takeIf { it > 0f } ?: (value * scaledDensity)
    }

    private const val STROKE_REVEAL_MS = 320L
    private const val PULSE_CYCLE_MS = 1_200L
    private const val TARGET_PULSE_TOTAL_MS = 3_600L
    private const val SWIPE_CYCLE_MS = 1_450L
    private const val AI_TAP_INDICATOR_MS = 440L
    private const val AI_SWIPE_INDICATOR_MS = 560L

    private const val COLOR_SPOTLIGHT_DIM = 0x99000000.toInt()
    private val COLOR_CALLOUT_BG = Color.parseColor("#E61E1E24")
    private val COLOR_CALLOUT_TEXT = Color.parseColor("#F8FAFC")
    private val COLOR_CALLOUT_CAPTION = Color.parseColor("#CBD5E1")

    private val COLOR_PRIMARY = Color.parseColor("#D97757")
    private val COLOR_SUCCESS = Color.parseColor("#10B981")
    private val COLOR_WARNING = Color.parseColor("#F59E0B")
    private val COLOR_DANGER = Color.parseColor("#EF4444")
    private val COLOR_INFO = Color.parseColor("#3B82F6")
    private val COLOR_AI_CYAN = Color.parseColor("#06B6D4")
}
