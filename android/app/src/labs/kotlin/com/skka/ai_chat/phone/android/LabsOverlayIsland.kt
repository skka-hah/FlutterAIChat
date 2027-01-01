package com.skka.ai_chat.phone.android

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.TextUtils
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import com.skka.ai_chat.phone.ConfirmationDecision
import com.skka.ai_chat.phone.ConfirmationRequest
import com.skka.ai_chat.phone.HandoffResult
import com.skka.ai_chat.phone.PhoneOperationMode
import java.util.ArrayDeque
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs

/**
 * Commercial-grade 3-state floating control island + native non-modal confirmation & handoff cards.
 *
 * States:
 * 1. [IslandMode.CAPSULE] — default compact top pill showing app icon, 2-line status, pause/resume & stop.
 * 2. [IslandMode.EXPANDED] — compact card with recent step log, live interjection input, handoff resume & stop.
 * 3. [IslandMode.MINIMIZED_BALL] — compact edge-docked circular floating button.
 *
 * Safety invariants:
 * - Confirmation card offers only "拒绝" and "仅本次允许" (never an "always allow" toggle).
 * - All blocking waits (confirmation / handoff / pause) unblock immediately on stop or screen-off.
 * - Gracefully no-ops when [Settings.canDrawOverlays] is false.
 */
object LabsOverlayIsland {
    const val WINDOW_TITLE = "LabsPhoneOverlayIsland"
    private const val CONFIRM_WINDOW_TITLE = "LabsPhoneConfirmCard"
    private const val TAG = "LabsOverlayIsland"
    private const val MAX_STEP_LOG = 6
    private const val CAPTURE_HIDE_SETTLE_MS = 45L

    enum class IslandMode {
        CAPSULE,
        EXPANDED,
        MINIMIZED_BALL,
    }

    data class GuideIslandCallbacks(
        val onDelegateStep: () -> Unit,
        val onNeedClarification: () -> Unit,
        val onReplaySpeech: () -> Unit,
        val onSwitchMode: (PhoneOperationMode) -> Unit,
    )

    private data class ActiveGuideUiState(
        val allowDelegateStep: Boolean,
        val hasSpeechText: Boolean,
        val stepLabel: String?,
        val instruction: String,
    )

    private val mainHandler: Handler by lazy { Handler(Looper.getMainLooper()) }
    private val stateLock = Any()

    // Callbacks wired by LabsPhoneHost.
    @Volatile var onStopRequested: (() -> Unit)? = null
    @Volatile var onInterjectionSubmitted: ((String) -> Unit)? = null
    @Volatile var onPauseChanged: ((Boolean) -> Unit)? = null
    @Volatile var guideCallbacks: GuideIslandCallbacks? = null

    // Runtime state.
    private var mode: IslandMode = IslandMode.CAPSULE
    private var operationMode: PhoneOperationMode = PhoneOperationMode.AUTO
    private var activeGuideState: ActiveGuideUiState? = null
    private var currentAppPackage: String? = null
    private var currentHeadline: String = "手机操控运行中"
    private var currentDetail: String = "准备就绪"
    private val recentSteps = ArrayDeque<String>(MAX_STEP_LOG)
    private var isPausedFlag: Boolean = false
    private var activeHandoffReason: String? = null
    private var edgeDockedRight: Boolean = true
    private var islandPosX: Int = 0
    private var islandPosY: Int = 0
    private var islandPosInitialized: Boolean = false
    private var inputFocusableActive: Boolean = false

    // Attached overlay windows (touched ONLY on main thread).
    private var appContextRef: Context? = null
    private var islandRoot: FrameLayout? = null
    private var islandParams: WindowManager.LayoutParams? = null
    private var confirmRoot: FrameLayout? = null
    private var confirmParams: WindowManager.LayoutParams? = null

    // Active blocking prompts.
    private class PendingConfirmation {
        val latch = CountDownLatch(1)
        val decision = AtomicReference(ConfirmationDecision.CANCELLED)
        val resolved = AtomicBoolean(false)

        fun resolve(value: ConfirmationDecision): Boolean {
            if (!resolved.compareAndSet(false, true)) return false
            decision.set(value)
            latch.countDown()
            return true
        }
    }

    private class PendingHandoff {
        val latch = CountDownLatch(1)
        val result = AtomicReference(HandoffResult(resumed = false, reason = "cancelled"))
        val resolved = AtomicBoolean(false)

        fun resolve(value: HandoffResult): Boolean {
            if (!resolved.compareAndSet(false, true)) return false
            result.set(value)
            latch.countDown()
            return true
        }
    }

    private var pendingConfirmation: PendingConfirmation? = null
    private var pendingHandoff: PendingHandoff? = null
    private var pauseLatch: CountDownLatch? = null

    fun isPaused(): Boolean = synchronized(stateLock) { isPausedFlag || activeHandoffReason != null }

    fun canDraw(context: Context): Boolean = try {
        Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(context.applicationContext)
    } catch (_: Exception) {
        false
    }

    /**
     * Updates the island's status and ensures the floating capsule is visible when overlay permission is granted.
     */
    fun updateStatus(
        context: Context,
        appPackage: String?,
        headline: String,
        detail: String,
        stepSummary: String?,
    ) {
        val app = context.applicationContext
        synchronized(stateLock) {
            appContextRef = app
            if (!appPackage.isNullOrBlank()) {
                currentAppPackage = appPackage
            }
            if (headline.isNotBlank()) currentHeadline = headline
            if (detail.isNotBlank()) currentDetail = detail
            if (!stepSummary.isNullOrBlank()) {
                if (recentSteps.size >= MAX_STEP_LOG) {
                    recentSteps.removeFirst()
                }
                recentSteps.addLast(stepSummary.trim())
            }
        }
        if (!canDraw(app)) return
        runOnMain {
            ensureIslandAttached(app)
            renderIsland(app, animate = false)
        }
    }

    fun setOperationMode(context: Context?, nextMode: PhoneOperationMode) {
        val app = context?.applicationContext ?: synchronized(stateLock) { appContextRef }
        val changed = synchronized(stateLock) {
            if (context != null) appContextRef = context.applicationContext
            val diff = operationMode != nextMode
            operationMode = nextMode
            diff
        }
        if (changed && app != null) {
            runOnMain {
                if (islandRoot != null) {
                    renderIsland(app, animate = false)
                }
            }
        }
    }

    fun setGuideStepState(
        context: Context,
        allowDelegateStep: Boolean,
        hasSpeechText: Boolean,
        stepLabel: String?,
        instruction: String,
    ) {
        val app = context.applicationContext
        synchronized(stateLock) {
            appContextRef = app
            activeGuideState = ActiveGuideUiState(
                allowDelegateStep = allowDelegateStep,
                hasSpeechText = hasSpeechText,
                stepLabel = stepLabel,
                instruction = instruction,
            )
        }
        if (!canDraw(app)) return
        runOnMain {
            ensureIslandAttached(app)
            renderIsland(app, animate = false)
        }
    }

    fun clearGuideStepState(context: Context? = null) {
        val app = context?.applicationContext ?: synchronized(stateLock) { appContextRef }
        val hadState = synchronized(stateLock) {
            val prev = activeGuideState != null
            activeGuideState = null
            prev
        }
        if (hadState && app != null) {
            runOnMain {
                if (islandRoot != null) {
                    renderIsland(app, animate = false)
                }
            }
        }
    }

    /**
     * Temporarily hides all attached overlay windows (island, confirmation card, and Skydive
     * guide canvas) while taking screenshots or dispatching coordinate gestures, restoring
     * visibility in `finally`.
     */
    fun <T> withHiddenForCapture(block: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return block()
        }
        val didHideIsland = AtomicBoolean(false)
        val didHideGuide = AtomicBoolean(false)
        val hideLatch = CountDownLatch(1)
        mainHandler.post {
            try {
                val iView = islandRoot
                val cView = confirmRoot
                if ((iView != null && iView.visibility == View.VISIBLE) ||
                    (cView != null && cView.visibility == View.VISIBLE)
                ) {
                    iView?.visibility = View.INVISIBLE
                    cView?.visibility = View.INVISIBLE
                    didHideIsland.set(true)
                }
                if (LabsGuideCanvasOverlay.setHiddenForCapture(true)) {
                    didHideGuide.set(true)
                }
            } finally {
                hideLatch.countDown()
            }
        }
        try {
            hideLatch.await(300L, TimeUnit.MILLISECONDS)
            if (didHideIsland.get() || didHideGuide.get()) {
                Thread.sleep(CAPTURE_HIDE_SETTLE_MS)
            }
            return block()
        } finally {
            if (didHideIsland.get() || didHideGuide.get()) {
                mainHandler.post {
                    if (didHideIsland.get()) {
                        islandRoot?.visibility = View.VISIBLE
                        confirmRoot?.visibility = View.VISIBLE
                    }
                    if (didHideGuide.get()) {
                        LabsGuideCanvasOverlay.setHiddenForCapture(false)
                    }
                }
            }
        }
    }

    /**
     * Displays a native non-modal bottom confirmation card over any app and blocks the caller
     * thread until user responds, times out, or [cancelActivePrompts] is invoked.
     */
    fun showConfirmation(
        context: Context,
        request: ConfirmationRequest,
        timeoutMs: Long,
    ): ConfirmationDecision {
        val app = context.applicationContext
        if (!canDraw(app)) {
            Log.w(TAG, "Overlay permission missing; cannot show confirmation card.")
            return ConfirmationDecision.CANCELLED
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            Log.w(TAG, "showConfirmation called on main thread; refusing to block UI.")
            return ConfirmationDecision.CANCELLED
        }

        val pending = PendingConfirmation()
        synchronized(stateLock) {
            appContextRef = app
            pendingConfirmation?.resolve(ConfirmationDecision.CANCELLED)
            pendingConfirmation = pending
        }

        runOnMain {
            showConfirmationCardOnMain(app, request, pending)
        }

        val completed = try {
            pending.latch.await(timeoutMs.coerceIn(1_000L, 120_000L), TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            pending.resolve(ConfirmationDecision.CANCELLED)
            true
        }

        if (!completed) {
            pending.resolve(ConfirmationDecision.TIMEOUT)
        }

        synchronized(stateLock) {
            if (pendingConfirmation === pending) {
                pendingConfirmation = null
            }
        }
        runOnMain { dismissConfirmationCardOnMain(app) }
        return pending.decision.get()
    }

    /**
     * Switches the island into Handoff mode with clear user instructions and blocks until
     * the user taps "我已完成，继续", Flutter calls [resumeHandoffFromExternal], or the task stops.
     */
    fun showHandoff(
        context: Context,
        reason: String,
        packageName: String?,
    ): HandoffResult {
        val app = context.applicationContext
        if (!canDraw(app)) {
            return HandoffResult(resumed = false, reason = "overlay_permission_missing")
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return HandoffResult(resumed = false, reason = "cannot_block_main_thread")
        }

        val pending = PendingHandoff()
        synchronized(stateLock) {
            appContextRef = app
            pendingHandoff?.resolve(HandoffResult(resumed = false, reason = "superseded"))
            pendingHandoff = pending
            activeHandoffReason = reason
            if (!packageName.isNullOrBlank()) {
                currentAppPackage = packageName
            }
            currentHeadline = "等待人工接管"
            currentDetail = reason
            mode = IslandMode.EXPANDED
        }
        onPauseChanged?.invoke(true)

        runOnMain {
            ensureIslandAttached(app)
            renderIsland(app, animate = true)
        }

        try {
            pending.latch.await()
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            pending.resolve(HandoffResult(resumed = false, reason = "interrupted"))
        }

        synchronized(stateLock) {
            if (pendingHandoff === pending) {
                pendingHandoff = null
            }
            activeHandoffReason = null
            if (mode == IslandMode.EXPANDED) {
                mode = IslandMode.CAPSULE
            }
        }
        onPauseChanged?.invoke(isPaused())
        runOnMain {
            if (islandRoot != null) {
                renderIsland(app, animate = true)
            }
        }
        return pending.result.get()
    }

    /** Called by Flutter `resumeHandoff` or the overlay's "我已完成，继续" button. */
    fun resumeHandoffFromExternal(reason: String = "user_resumed"): Boolean {
        var resumedAny = false
        val handoff = synchronized(stateLock) { pendingHandoff }
        if (handoff != null && handoff.resolve(HandoffResult(resumed = true, reason = reason))) {
            resumedAny = true
        }
        synchronized(stateLock) {
            if (isPausedFlag) {
                isPausedFlag = false
                pauseLatch?.countDown()
                pauseLatch = null
                resumedAny = true
            }
        }
        if (resumedAny) {
            onPauseChanged?.invoke(false)
            val app = synchronized(stateLock) { appContextRef }
            if (app != null) {
                runOnMain {
                    if (islandRoot != null) renderIsland(app, animate = true)
                }
            }
        }
        return resumedAny
    }

    /** Blocks the caller thread while the user has paused execution from the island capsule. */
    fun waitIfPaused() {
        if (Looper.myLooper() == Looper.getMainLooper()) return
        val latch = synchronized(stateLock) {
            if (!isPausedFlag) return
            pauseLatch ?: CountDownLatch(1).also { pauseLatch = it }
        }
        try {
            latch.await()
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    /** Immediately unblocks any pending confirmation, handoff, or pause wait (e.g. on stop or screen-off). */
    fun cancelActivePrompts(reason: String = "cancelled") {
        val confirm: PendingConfirmation?
        val handoff: PendingHandoff?
        val pLatch: CountDownLatch?
        synchronized(stateLock) {
            confirm = pendingConfirmation
            pendingConfirmation = null
            handoff = pendingHandoff
            pendingHandoff = null
            activeHandoffReason = null
            isPausedFlag = false
            pLatch = pauseLatch
            pauseLatch = null
        }
        confirm?.resolve(ConfirmationDecision.CANCELLED)
        handoff?.resolve(HandoffResult(resumed = false, reason = reason))
        pLatch?.countDown()
        val app = synchronized(stateLock) { appContextRef }
        if (app != null) {
            runOnMain { dismissConfirmationCardOnMain(app) }
        }
    }

    /** Dismisses all overlay windows and resets task state. */
    fun dismiss() {
        cancelActivePrompts("dismissed")
        val app = synchronized(stateLock) {
            recentSteps.clear()
            currentAppPackage = null
            currentHeadline = "手机操控运行中"
            currentDetail = "准备就绪"
            activeGuideState = null
            mode = IslandMode.CAPSULE
            inputFocusableActive = false
            appContextRef
        }
        if (app != null) {
            runOnMain {
                dismissConfirmationCardOnMain(app)
                dismissIslandOnMain(app)
            }
        }
    }

    // -------------------------------------------------------------------------
    // Main-thread View construction & rendering
    // -------------------------------------------------------------------------

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private fun overlayWindowType(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

    private fun ensureIslandAttached(app: Context) {
        if (islandRoot != null || !canDraw(app)) return
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return
        val metrics = app.resources.displayMetrics
        if (!islandPosInitialized) {
            islandPosX = 0
            islandPosY = dp(app, 42)
            islandPosInitialized = true
        }
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayWindowType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            x = islandPosX.coerceIn(-(metrics.widthPixels / 2), metrics.widthPixels / 2)
            y = islandPosY.coerceIn(dp(app, 12), (metrics.heightPixels * 0.8f).toInt())
            title = WINDOW_TITLE
        }
        val container = FrameLayout(app).apply {
            clipToPadding = false
            clipChildren = false
        }
        try {
            wm.addView(container, params)
            islandRoot = container
            islandParams = params
        } catch (error: RuntimeException) {
            Log.w(TAG, "Failed to attach overlay island: ${error.javaClass.simpleName}")
        }
    }

    private fun dismissIslandOnMain(app: Context) {
        val view = islandRoot ?: return
        islandRoot = null
        islandParams = null
        inputFocusableActive = false
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return
        try {
            wm.removeViewImmediate(view)
        } catch (_: RuntimeException) {
            try {
                wm.removeView(view)
            } catch (_: RuntimeException) {
            }
        }
    }

    private fun renderIsland(app: Context, animate: Boolean) {
        val root = islandRoot ?: return
        val params = islandParams ?: return
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return

        val snapshotMode: IslandMode
        val snapshotOpMode: PhoneOperationMode
        val snapshotGuide: ActiveGuideUiState?
        val pkg: String?
        val headline: String
        val detail: String
        val steps: List<String>
        val paused: Boolean
        val handoffReason: String?
        synchronized(stateLock) {
            snapshotMode = mode
            snapshotOpMode = operationMode
            snapshotGuide = activeGuideState
            pkg = currentAppPackage
            headline = currentHeadline
            detail = currentDetail
            steps = recentSteps.toList()
            paused = isPausedFlag
            handoffReason = activeHandoffReason
        }

        // Restore non-focusable whenever leaving expanded card.
        if (snapshotMode != IslandMode.EXPANDED && inputFocusableActive) {
            setIslandFocusable(app, false, null)
        }

        val child: View = when (snapshotMode) {
            IslandMode.CAPSULE -> buildCapsuleView(
                app = app,
                pkg = pkg,
                headline = headline,
                detail = detail,
                paused = paused,
                isHandoff = handoffReason != null,
                opMode = snapshotOpMode,
                guideState = snapshotGuide,
            )
            IslandMode.EXPANDED -> buildExpandedCardView(
                app = app,
                pkg = pkg,
                headline = headline,
                detail = detail,
                steps = steps,
                paused = paused,
                handoffReason = handoffReason,
                opMode = snapshotOpMode,
                guideState = snapshotGuide,
            )
            IslandMode.MINIMIZED_BALL -> buildMinimizedBallView(
                app = app,
                pkg = pkg,
                paused = paused,
                isHandoff = handoffReason != null,
                opMode = snapshotOpMode,
            )
        }

        root.removeAllViews()
        val childLp = when (snapshotMode) {
            IslandMode.EXPANDED -> FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            else -> FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        root.addView(child, childLp)

        val metrics = app.resources.displayMetrics
        when (snapshotMode) {
            IslandMode.CAPSULE -> {
                params.gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                params.width = WindowManager.LayoutParams.WRAP_CONTENT
                params.x = islandPosX.coerceIn(-(metrics.widthPixels / 3), metrics.widthPixels / 3)
                params.y = islandPosY.coerceIn(dp(app, 12), (metrics.heightPixels * 0.78f).toInt())
            }
            IslandMode.EXPANDED -> {
                params.gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                params.width = minOf(metrics.widthPixels - dp(app, 28), dp(app, 360))
                params.x = 0
                params.y = dp(app, 48)
            }
            IslandMode.MINIMIZED_BALL -> {
                params.gravity = Gravity.TOP or (if (edgeDockedRight) Gravity.END else Gravity.START)
                params.width = WindowManager.LayoutParams.WRAP_CONTENT
                params.x = dp(app, 8)
                params.y = islandPosY.coerceIn(dp(app, 80), (metrics.heightPixels * 0.72f).toInt())
            }
        }

        try {
            wm.updateViewLayout(root, params)
        } catch (_: RuntimeException) {
        }

        if (animate) {
            child.alpha = 0f
            child.scaleX = 0.94f
            child.scaleY = 0.94f
            child.animate()
                .alpha(1f)
                .scaleX(1f)
                .scaleY(1f)
                .setDuration(180L)
                .start()
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun buildCapsuleView(
        app: Context,
        pkg: String?,
        headline: String,
        detail: String,
        paused: Boolean,
        isHandoff: Boolean,
        opMode: PhoneOperationMode,
        guideState: ActiveGuideUiState?,
    ): View {
        val accentColor = when {
            isHandoff || paused -> COLOR_AMBER
            opMode == PhoneOperationMode.GUIDE -> COLOR_CORAL
            opMode == PhoneOperationMode.GUIDE_READONLY -> COLOR_INFO_BLUE
            else -> COLOR_EMERALD
        }
        val wrapper = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = pillDrawable(
                fillColor = COLOR_GLASS_BG,
                strokeColor = when {
                    isHandoff -> COLOR_AMBER
                    guideState != null -> COLOR_CORAL_BORDER
                    else -> COLOR_GLASS_BORDER
                },
                radiusPx = dp(app, if (guideState != null) 22 else 28).toFloat(),
                strokePx = dp(app, 1),
            )
            elevation = dp(app, 12).toFloat()
            setPadding(dp(app, 10), dp(app, 6), dp(app, 8), dp(app, 6))
        }

        val row = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }

        // Left: App icon or glowing badge.
        val iconBadge = buildAppIconBadge(app, pkg, sizeDp = 32, ringColor = accentColor)
        row.addView(iconBadge)

        // Center: Mode pill + 2-line crisp status (tap expands into State 2).
        val textCol = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                dp(app, 162),
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                marginStart = dp(app, 9)
                marginEnd = dp(app, 6)
            }
        }
        val titleRow = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        titleRow.addView(buildModePill(app, opMode))
        val headlineView = TextView(app).apply {
            text = headline
            setTextColor(COLOR_TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setTypeface(typeface, Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(app, 5)
            }
        }
        titleRow.addView(headlineView)

        val detailView = TextView(app).apply {
            text = detail
            setTextColor(if (isHandoff) COLOR_AMBER else COLOR_TEXT_SECONDARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        textCol.addView(titleRow)
        textCol.addView(detailView)
        row.addView(textCol)

        // Pause / Resume button (44dp touch target).
        val pauseBtn = buildCircleActionButton(
            app = app,
            label = if (paused || isHandoff) "▶" else "❚❚",
            contentDescriptionText = if (paused || isHandoff) "继续" else "暂停",
            bgColor = if (paused || isHandoff) COLOR_EMERALD_SOFT else COLOR_SURFACE_SUBTLE,
            fgColor = if (paused || isHandoff) COLOR_EMERALD else COLOR_TEXT_PRIMARY,
        ) {
            togglePauseOrResume(app)
        }
        row.addView(pauseBtn)

        // Red Stop button (44dp touch target).
        val stopBtn = buildCircleActionButton(
            app = app,
            label = "■",
            contentDescriptionText = "停止任务",
            bgColor = COLOR_RED_BG,
            fgColor = Color.WHITE,
        ) {
            onStopRequested?.invoke()
        }
        (stopBtn.layoutParams as LinearLayout.LayoutParams).marginStart = dp(app, 4)
        row.addView(stopBtn)

        wrapper.addView(row)

        // Compact Guide quick-action chips row when a Guide step is active.
        if (guideState != null) {
            val chipRow = buildGuideActionChipsRow(app, opMode, guideState, compact = true)
            (chipRow.layoutParams as LinearLayout.LayoutParams).topMargin = dp(app, 6)
            wrapper.addView(chipRow)
        }

        attachDraggableBehavior(
            app = app,
            targetView = wrapper,
            isBall = false,
            onTap = {
                synchronized(stateLock) { mode = IslandMode.EXPANDED }
                renderIsland(app, animate = true)
            },
        )
        return wrapper
    }

    private fun buildExpandedCardView(
        app: Context,
        pkg: String?,
        headline: String,
        detail: String,
        steps: List<String>,
        paused: Boolean,
        handoffReason: String?,
        opMode: PhoneOperationMode,
        guideState: ActiveGuideUiState?,
    ): View {
        val isHandoff = handoffReason != null
        val accentColor = when {
            isHandoff || paused -> COLOR_AMBER
            opMode == PhoneOperationMode.GUIDE -> COLOR_CORAL
            opMode == PhoneOperationMode.GUIDE_READONLY -> COLOR_INFO_BLUE
            else -> COLOR_EMERALD
        }

        val card = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            background = pillDrawable(
                fillColor = COLOR_GLASS_CARD_BG,
                strokeColor = when {
                    isHandoff -> COLOR_AMBER
                    guideState != null -> COLOR_CORAL_BORDER
                    else -> COLOR_GLASS_BORDER
                },
                radiusPx = dp(app, 20).toFloat(),
                strokePx = dp(app, 1),
            )
            elevation = dp(app, 16).toFloat()
            setPadding(dp(app, 14), dp(app, 12), dp(app, 14), dp(app, 14))
        }

        // Header row: App icon + Mode pill + title + Collapse + Minimize.
        val header = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(buildAppIconBadge(app, pkg, sizeDp = 34, ringColor = accentColor))

        val titleCol = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(app, 10)
            }
        }
        val headerTop = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        headerTop.addView(buildModePill(app, opMode))
        headerTop.addView(TextView(app).apply {
            text = headline
            setTextColor(COLOR_TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTypeface(typeface, Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(app, 6)
            }
        })
        titleCol.addView(headerTop)
        val appDisplay = resolveAppLabel(app, pkg)
        titleCol.addView(TextView(app).apply {
            text = if (appDisplay != null) "$appDisplay · $detail" else detail
            setTextColor(COLOR_TEXT_SECONDARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
        })
        header.addView(titleCol)

        // Collapse to Capsule (44dp).
        val collapseBtn = buildCircleActionButton(
            app = app,
            label = "▴",
            contentDescriptionText = "收起为胶囊",
            bgColor = COLOR_SURFACE_SUBTLE,
            fgColor = COLOR_TEXT_PRIMARY,
        ) {
            synchronized(stateLock) { mode = IslandMode.CAPSULE }
            renderIsland(app, animate = true)
        }
        header.addView(collapseBtn)

        // Minimize to Edge Ball (44dp).
        val minimizeBtn = buildCircleActionButton(
            app = app,
            label = "●",
            contentDescriptionText = "最小化到边缘悬浮球",
            bgColor = COLOR_SURFACE_SUBTLE,
            fgColor = COLOR_TEXT_SECONDARY,
        ) {
            synchronized(stateLock) { mode = IslandMode.MINIMIZED_BALL }
            renderIsland(app, animate = true)
        }
        (minimizeBtn.layoutParams as LinearLayout.LayoutParams).marginStart = dp(app, 4)
        header.addView(minimizeBtn)
        card.addView(header)

        // Handoff callout banner when manual action is requested.
        if (isHandoff) {
            val banner = TextView(app).apply {
                text = "需要你手动操作：$handoffReason"
                setTextColor(COLOR_AMBER_LIGHT)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                setTypeface(typeface, Typeface.BOLD)
                background = pillDrawable(
                    fillColor = COLOR_AMBER_SOFT,
                    strokeColor = COLOR_AMBER,
                    radiusPx = dp(app, 12).toFloat(),
                    strokePx = dp(app, 1),
                )
                setPadding(dp(app, 12), dp(app, 10), dp(app, 12), dp(app, 10))
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = dp(app, 10) }
            }
            card.addView(banner)
        }

        // Scrollable recent steps log (last 6 steps).
        val logScroll = ScrollView(app).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                dp(app, 96),
            ).apply { topMargin = dp(app, 10) }
            background = pillDrawable(
                fillColor = COLOR_LOG_BG,
                strokeColor = COLOR_GLASS_BORDER,
                radiusPx = dp(app, 12).toFloat(),
                strokePx = dp(app, 1),
            )
            setPadding(dp(app, 10), dp(app, 8), dp(app, 10), dp(app, 8))
        }
        val logList = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
        }
        if (steps.isEmpty()) {
            logList.addView(TextView(app).apply {
                text = "暂无步骤记录，等待操作更新…"
                setTextColor(COLOR_TEXT_MUTED)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            })
        } else {
            for ((idx, item) in steps.withIndex()) {
                logList.addView(TextView(app).apply {
                    text = "${idx + 1}. $item"
                    setTextColor(if (idx == steps.lastIndex) COLOR_TEXT_PRIMARY else COLOR_TEXT_SECONDARY)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
                    setPadding(0, dp(app, 2), 0, dp(app, 2))
                })
            }
        }
        logScroll.addView(logList)
        card.addView(logScroll)

        // Prominent "我已完成，继续" button in Handoff or Paused mode.
        if (isHandoff || paused) {
            val resumeBtn = Button(app).apply {
                text = "我已完成，继续"
                isAllCaps = false
                setTextColor(Color.parseColor("#06281E"))
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                setTypeface(typeface, Typeface.BOLD)
                background = pillDrawable(
                    fillColor = COLOR_EMERALD,
                    strokeColor = COLOR_EMERALD,
                    radiusPx = dp(app, 12).toFloat(),
                    strokePx = 0,
                )
                minHeight = dp(app, 44)
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    dp(app, 46),
                ).apply { topMargin = dp(app, 10) }
                setOnClickListener {
                    resumeHandoffFromExternal("user_clicked_continue")
                }
            }
            card.addView(resumeBtn)
        }

        // Live Interjection input row (dynamically toggles FLAG_NOT_FOCUSABLE only while typing).
        val interjectRow = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(app, 10) }
        }
        val input = EditText(app).apply {
            hint = "插话补充指示..."
            setHintTextColor(COLOR_TEXT_MUTED)
            setTextColor(COLOR_TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEND
            background = pillDrawable(
                fillColor = COLOR_SURFACE_SUBTLE,
                strokeColor = COLOR_GLASS_BORDER,
                radiusPx = dp(app, 12).toFloat(),
                strokePx = dp(app, 1),
            )
            setPadding(dp(app, 12), dp(app, 10), dp(app, 12), dp(app, 10))
            minHeight = dp(app, 44)
            layoutParams = LinearLayout.LayoutParams(0, dp(app, 44), 1f)
        }
        val sendInterjection = {
            val text = input.text?.toString()?.trim().orEmpty()
            if (text.isNotEmpty()) {
                input.setText("")
                setIslandFocusable(app, false, input)
                onInterjectionSubmitted?.invoke(text)
                synchronized(stateLock) {
                    if (recentSteps.size >= MAX_STEP_LOG) recentSteps.removeFirst()
                    recentSteps.addLast("插话：$text")
                }
                renderIsland(app, animate = false)
            } else {
                setIslandFocusable(app, false, input)
            }
        }
        input.setOnClickListener {
            setIslandFocusable(app, true, input)
        }
        input.setOnFocusChangeListener { _, hasFocus ->
            if (!hasFocus && inputFocusableActive) {
                setIslandFocusable(app, false, input)
            }
        }
        input.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_SEND || actionId == EditorInfo.IME_ACTION_DONE) {
                sendInterjection()
                true
            } else {
                false
            }
        }
        val sendBtn = Button(app).apply {
            text = "发送"
            isAllCaps = false
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setTypeface(typeface, Typeface.BOLD)
            background = pillDrawable(
                fillColor = COLOR_ACCENT_BLUE,
                strokeColor = COLOR_ACCENT_BLUE,
                radiusPx = dp(app, 12).toFloat(),
                strokePx = 0,
            )
            minWidth = dp(app, 58)
            minHeight = dp(app, 44)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                dp(app, 44),
            ).apply { marginStart = dp(app, 8) }
            setOnClickListener { sendInterjection() }
        }
        interjectRow.addView(input)
        interjectRow.addView(sendBtn)
        card.addView(interjectRow)

        // Guide quick-action chips in expanded card when a Guide step is active.
        if (guideState != null) {
            val guideChips = buildGuideActionChipsRow(app, opMode, guideState, compact = false)
            (guideChips.layoutParams as LinearLayout.LayoutParams).topMargin = dp(app, 10)
            card.addView(guideChips)
        } else if (opMode == PhoneOperationMode.AUTO) {
            // In AUTO mode expanded card: smooth switch to Guided Co-Pilot ("改由我点").
            val switchToGuideBtn = Button(app).apply {
                text = "改由我点（切换领航模式）"
                isAllCaps = false
                setTextColor(COLOR_CORAL_LIGHT)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                setTypeface(typeface, Typeface.BOLD)
                background = pillDrawable(
                    fillColor = COLOR_CORAL_SOFT,
                    strokeColor = COLOR_CORAL_BORDER,
                    radiusPx = dp(app, 12).toFloat(),
                    strokePx = dp(app, 1),
                )
                minHeight = dp(app, 42)
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    dp(app, 42),
                ).apply { topMargin = dp(app, 10) }
                setOnClickListener {
                    guideCallbacks?.onSwitchMode?.invoke(PhoneOperationMode.GUIDE)
                }
            }
            card.addView(switchToGuideBtn)
        }

        // Stop button (full width, 44dp height).
        val stopBtn = Button(app).apply {
            text = if (isHandoff) "结束任务" else "停止任务"
            isAllCaps = false
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            setTypeface(typeface, Typeface.BOLD)
            background = pillDrawable(
                fillColor = COLOR_RED_BG,
                strokeColor = COLOR_RED_BG,
                radiusPx = dp(app, 12).toFloat(),
                strokePx = 0,
            )
            minHeight = dp(app, 44)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                dp(app, 44),
            ).apply { topMargin = dp(app, 10) }
            setOnClickListener {
                setIslandFocusable(app, false, input)
                onStopRequested?.invoke()
            }
        }
        card.addView(stopBtn)
        return card
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun buildMinimizedBallView(
        app: Context,
        pkg: String?,
        paused: Boolean,
        isHandoff: Boolean,
        opMode: PhoneOperationMode,
    ): View {
        val ringColor = when {
            isHandoff || paused -> COLOR_AMBER
            opMode == PhoneOperationMode.GUIDE -> COLOR_CORAL
            opMode == PhoneOperationMode.GUIDE_READONLY -> COLOR_INFO_BLUE
            else -> COLOR_EMERALD
        }
        val ball = buildAppIconBadge(app, pkg, sizeDp = 48, ringColor = ringColor).apply {
            elevation = dp(app, 12).toFloat()
            contentDescription = "展开手机操控控制岛"
        }
        attachDraggableBehavior(
            app = app,
            targetView = ball,
            isBall = true,
            onTap = {
                synchronized(stateLock) {
                    mode = if (activeHandoffReason != null) IslandMode.EXPANDED else IslandMode.CAPSULE
                }
                renderIsland(app, animate = true)
            },
        )
        return ball
    }

    private fun buildModePill(app: Context, opMode: PhoneOperationMode): TextView {
        val (label, bgColor, fgColor, borderColor) = when (opMode) {
            PhoneOperationMode.AUTO -> ModePillStyle("自动", COLOR_EMERALD_SOFT, COLOR_EMERALD, COLOR_EMERALD_BORDER)
            PhoneOperationMode.GUIDE -> ModePillStyle("领航", COLOR_CORAL_SOFT, COLOR_CORAL_LIGHT, COLOR_CORAL_BORDER)
            PhoneOperationMode.GUIDE_READONLY -> ModePillStyle("只读", COLOR_INFO_SOFT, COLOR_INFO_LIGHT, COLOR_INFO_BORDER)
        }
        return TextView(app).apply {
            text = label
            setTextColor(fgColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
            setTypeface(typeface, Typeface.BOLD)
            background = pillDrawable(
                fillColor = bgColor,
                strokeColor = borderColor,
                radiusPx = dp(app, 8).toFloat(),
                strokePx = dp(app, 1),
            )
            setPadding(dp(app, 6), dp(app, 2), dp(app, 6), dp(app, 2))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
    }

    private data class ModePillStyle(
        val label: String,
        val bgColor: Int,
        val fgColor: Int,
        val borderColor: Int,
    )

    private fun buildGuideActionChipsRow(
        app: Context,
        opMode: PhoneOperationMode,
        guideState: ActiveGuideUiState,
        compact: Boolean,
    ): LinearLayout {
        val row = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                if (compact) ViewGroup.LayoutParams.WRAP_CONTENT else ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }

        val addChip = { label: String, bgColor: Int, fgColor: Int, borderColor: Int, onClick: () -> Unit ->
            val chip = TextView(app).apply {
                text = label
                gravity = Gravity.CENTER
                setTextColor(fgColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, if (compact) 11.5f else 12.5f)
                setTypeface(typeface, Typeface.BOLD)
                background = pillDrawable(
                    fillColor = bgColor,
                    strokeColor = borderColor,
                    radiusPx = dp(app, 14).toFloat(),
                    strokePx = dp(app, 1),
                )
                setPadding(dp(app, 11), dp(app, 6), dp(app, 11), dp(app, 6))
                minHeight = dp(app, if (compact) 30 else 36)
                layoutParams = if (compact) {
                    LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    ).apply {
                        if (row.childCount > 0) marginStart = dp(app, 6)
                    }
                } else {
                    LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                        if (row.childCount > 0) marginStart = dp(app, 6)
                    }
                }
                setOnClickListener { onClick() }
            }
            row.addView(chip)
        }

        // "听不懂" — always available during an active guide step.
        addChip("听不懂", COLOR_SURFACE_SUBTLE, COLOR_TEXT_PRIMARY, COLOR_GLASS_BORDER) {
            guideCallbacks?.onNeedClarification?.invoke()
        }

        // "帮我点" — ONLY visible when allowDelegateStep == true AND mode != GUIDE_READONLY.
        if (guideState.allowDelegateStep && opMode != PhoneOperationMode.GUIDE_READONLY) {
            addChip("帮我点", COLOR_CORAL_SOFT, COLOR_CORAL_LIGHT, COLOR_CORAL_BORDER) {
                guideCallbacks?.onDelegateStep?.invoke()
            }
        }

        // "重听" — visible whenever current guide step has TTS speech text.
        if (guideState.hasSpeechText) {
            addChip("重听", COLOR_INFO_SOFT, COLOR_INFO_LIGHT, COLOR_INFO_BORDER) {
                guideCallbacks?.onReplaySpeech?.invoke()
            }
        }

        return row
    }

    private fun buildAppIconBadge(
        app: Context,
        pkg: String?,
        sizeDp: Int,
        ringColor: Int,
    ): FrameLayout {
        val sizePx = dp(app, sizeDp)
        val badge = FrameLayout(app).apply {
            layoutParams = LinearLayout.LayoutParams(sizePx, sizePx)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(COLOR_BADGE_BG)
                setStroke(dp(app, 2), ringColor)
            }
            setPadding(dp(app, 4), dp(app, 4), dp(app, 4), dp(app, 4))
        }
        val iconDrawable = loadAppIcon(app, pkg)
        if (iconDrawable != null) {
            badge.addView(ImageView(app).apply {
                setImageDrawable(iconDrawable)
                scaleType = ImageView.ScaleType.FIT_CENTER
                layoutParams = FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT,
                )
            })
        } else {
            badge.addView(TextView(app).apply {
                text = "AI"
                gravity = Gravity.CENTER
                setTextColor(ringColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, if (sizeDp >= 44) 13f else 11f)
                setTypeface(typeface, Typeface.BOLD)
                layoutParams = FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT,
                )
            })
        }
        return badge
    }

    private fun buildCircleActionButton(
        app: Context,
        label: String,
        contentDescriptionText: String,
        bgColor: Int,
        fgColor: Int,
        onClick: () -> Unit,
    ): TextView {
        val sizePx = dp(app, 44)
        return TextView(app).apply {
            text = label
            contentDescription = contentDescriptionText
            gravity = Gravity.CENTER
            setTextColor(fgColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setTypeface(typeface, Typeface.BOLD)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(bgColor)
            }
            layoutParams = LinearLayout.LayoutParams(sizePx, sizePx)
            setOnClickListener { onClick() }
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun attachDraggableBehavior(
        app: Context,
        targetView: View,
        isBall: Boolean,
        onTap: () -> Unit,
    ) {
        val touchSlop = ViewConfiguration.get(app).scaledTouchSlop
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return
        var downRawX = 0f
        var downRawY = 0f
        var startX = 0
        var startY = 0
        var dragging = false

        targetView.setOnTouchListener { _, event ->
            val params = islandParams ?: return@setOnTouchListener false
            val root = islandRoot ?: return@setOnTouchListener false
            val metrics = app.resources.displayMetrics
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downRawX = event.rawX
                    downRawY = event.rawY
                    startX = params.x
                    startY = params.y
                    dragging = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (event.rawX - downRawX).toInt()
                    val dy = (event.rawY - downRawY).toInt()
                    if (!dragging && (abs(dx) > touchSlop || abs(dy) > touchSlop)) {
                        dragging = true
                    }
                    if (dragging) {
                        val nextY = (startY + dy).coerceIn(dp(app, 12), (metrics.heightPixels * 0.80f).toInt())
                        params.y = nextY
                        islandPosY = nextY
                        if (!isBall) {
                            val nextX = (startX + dx).coerceIn(-(metrics.widthPixels / 2), metrics.widthPixels / 2)
                            params.x = nextX
                            islandPosX = nextX
                        }
                        try {
                            wm.updateViewLayout(root, params)
                        } catch (_: RuntimeException) {
                        }
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!dragging) {
                        onTap()
                    } else if (!isBall) {
                        // Dragging capsule near screen edge snaps into Minimized Edge Ball.
                        val edgeThreshold = metrics.widthPixels * 0.34f
                        if (abs(params.x) > edgeThreshold) {
                            edgeDockedRight = params.x > 0
                            synchronized(stateLock) { mode = IslandMode.MINIMIZED_BALL }
                            renderIsland(app, animate = true)
                        }
                    }
                    true
                }
                else -> false
            }
        }
    }

    private fun togglePauseOrResume(app: Context) {
        val hasHandoff = synchronized(stateLock) { pendingHandoff != null }
        if (hasHandoff) {
            resumeHandoffFromExternal("user_resumed_capsule")
            return
        }
        val nowPaused: Boolean
        synchronized(stateLock) {
            isPausedFlag = !isPausedFlag
            nowPaused = isPausedFlag
            if (nowPaused) {
                pauseLatch = CountDownLatch(1)
            } else {
                pauseLatch?.countDown()
                pauseLatch = null
            }
        }
        onPauseChanged?.invoke(nowPaused)
        renderIsland(app, animate = false)
    }

    private fun setIslandFocusable(app: Context, focusable: Boolean, editText: EditText?) {
        val root = islandRoot ?: return
        val params = islandParams ?: return
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return
        inputFocusableActive = focusable
        params.flags = if (focusable) {
            (params.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()) or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        } else {
            params.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        }
        try {
            wm.updateViewLayout(root, params)
        } catch (_: RuntimeException) {
        }
        val imm = app.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        if (focusable && editText != null) {
            editText.requestFocus()
            editText.post {
                imm?.showSoftInput(editText, InputMethodManager.SHOW_IMPLICIT)
            }
        } else {
            editText?.clearFocus()
            imm?.hideSoftInputFromWindow(root.windowToken, 0)
        }
    }

    // -------------------------------------------------------------------------
    // Native Non-Modal Confirmation Card (NO "always allow" checkbox!)
    // -------------------------------------------------------------------------

    private fun showConfirmationCardOnMain(
        app: Context,
        request: ConfirmationRequest,
        pending: PendingConfirmation,
    ) {
        dismissConfirmationCardOnMain(app)
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: run {
            pending.resolve(ConfirmationDecision.CANCELLED)
            return
        }
        val metrics = app.resources.displayMetrics
        val cardWidth = minOf(metrics.widthPixels - dp(app, 28), dp(app, 380))

        val container = FrameLayout(app)
        val card = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            background = pillDrawable(
                fillColor = COLOR_GLASS_CARD_BG,
                strokeColor = COLOR_AMBER,
                radiusPx = dp(app, 20).toFloat(),
                strokePx = dp(app, 1),
            )
            elevation = dp(app, 18).toFloat()
            setPadding(dp(app, 16), dp(app, 14), dp(app, 16), dp(app, 16))
        }

        // Top header with app icon + title.
        val header = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(buildAppIconBadge(app, request.packageName, sizeDp = 34, ringColor = COLOR_AMBER))

        val titleCol = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(app, 10)
            }
        }
        titleCol.addView(TextView(app).apply {
            text = request.title.ifBlank { "确认本机操作" }
            setTextColor(COLOR_TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            setTypeface(typeface, Typeface.BOLD)
        })
        val appLabel = resolveAppLabel(app, request.packageName) ?: request.packageName
        titleCol.addView(TextView(app).apply {
            text = "$appLabel (${request.packageName})"
            setTextColor(COLOR_AMBER_LIGHT)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        header.addView(titleCol)
        card.addView(header)

        // Action detail box.
        val detailBox = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            background = pillDrawable(
                fillColor = COLOR_LOG_BG,
                strokeColor = COLOR_GLASS_BORDER,
                radiusPx = dp(app, 12).toFloat(),
                strokePx = dp(app, 1),
            )
            setPadding(dp(app, 12), dp(app, 10), dp(app, 12), dp(app, 10))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(app, 10) }
        }
        detailBox.addView(TextView(app).apply {
            text = "动作：${request.detail.ifBlank { request.actionKind }}"
            setTextColor(COLOR_TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setTypeface(typeface, Typeface.BOLD)
        })
        if (request.summary.isNotBlank()) {
            detailBox.addView(TextView(app).apply {
                text = request.summary
                setTextColor(COLOR_TEXT_SECONDARY)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                setPadding(0, dp(app, 4), 0, 0)
            })
        }
        card.addView(detailBox)

        // Two explicit buttons ONLY: "拒绝" & "仅本次允许" (never "always allow").
        val actions = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(app, 14) }
        }
        val denyBtn = Button(app).apply {
            text = "拒绝"
            isAllCaps = false
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTypeface(typeface, Typeface.BOLD)
            background = pillDrawable(
                fillColor = COLOR_RED_BG,
                strokeColor = COLOR_RED_BG,
                radiusPx = dp(app, 12).toFloat(),
                strokePx = 0,
            )
            layoutParams = LinearLayout.LayoutParams(0, dp(app, 48), 1f).apply {
                marginEnd = dp(app, 8)
            }
            setOnClickListener {
                pending.resolve(ConfirmationDecision.DENIED)
                dismissConfirmationCardOnMain(app)
            }
        }
        val allowOnceBtn = Button(app).apply {
            text = "仅本次允许"
            isAllCaps = false
            setTextColor(Color.parseColor("#06281E"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTypeface(typeface, Typeface.BOLD)
            background = pillDrawable(
                fillColor = COLOR_EMERALD,
                strokeColor = COLOR_EMERALD,
                radiusPx = dp(app, 12).toFloat(),
                strokePx = 0,
            )
            layoutParams = LinearLayout.LayoutParams(0, dp(app, 48), 1f).apply {
                marginStart = dp(app, 8)
            }
            setOnClickListener {
                pending.resolve(ConfirmationDecision.ALLOWED)
                dismissConfirmationCardOnMain(app)
            }
        }
        actions.addView(denyBtn)
        actions.addView(allowOnceBtn)
        card.addView(actions)

        container.addView(card)

        val params = WindowManager.LayoutParams(
            cardWidth,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayWindowType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            y = dp(app, 32)
            title = CONFIRM_WINDOW_TITLE
        }

        try {
            wm.addView(container, params)
            confirmRoot = container
            confirmParams = params
            card.alpha = 0f
            card.translationY = dp(app, 20).toFloat()
            card.animate()
                .alpha(1f)
                .translationY(0f)
                .setDuration(180L)
                .start()
        } catch (error: RuntimeException) {
            Log.w(TAG, "Failed to show confirmation overlay: ${error.javaClass.simpleName}")
            pending.resolve(ConfirmationDecision.CANCELLED)
        }
    }

    private fun dismissConfirmationCardOnMain(app: Context) {
        val view = confirmRoot ?: return
        confirmRoot = null
        confirmParams = null
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return
        try {
            wm.removeViewImmediate(view)
        } catch (_: RuntimeException) {
            try {
                wm.removeView(view)
            } catch (_: RuntimeException) {
            }
        }
    }

    private fun resolveAppLabel(app: Context, pkg: String?): String? {
        val target = pkg?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        return try {
            val pm = app.packageManager
            val info = pm.getApplicationInfo(target, 0)
            pm.getApplicationLabel(info)?.toString()?.trim()?.takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        }
    }

    private fun loadAppIcon(app: Context, pkg: String?): Drawable? {
        val target = pkg?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        return try {
            app.packageManager.getApplicationIcon(target)
        } catch (_: Exception) {
            null
        }
    }

    private fun pillDrawable(
        fillColor: Int,
        strokeColor: Int,
        radiusPx: Float,
        strokePx: Int,
    ): GradientDrawable = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        cornerRadius = radiusPx
        setColor(fillColor)
        if (strokePx > 0) {
            setStroke(strokePx, strokeColor)
        }
    }

    private fun dp(context: Context, value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            context.resources.displayMetrics,
        ).toInt()

    // Color palette (modern dark-glass aesthetic).
    private val COLOR_GLASS_BG = Color.parseColor("#EB121820")
    private val COLOR_GLASS_CARD_BG = Color.parseColor("#F5111720")
    private val COLOR_GLASS_BORDER = Color.parseColor("#33FFFFFF")
    private val COLOR_SURFACE_SUBTLE = Color.parseColor("#24FFFFFF")
    private val COLOR_LOG_BG = Color.parseColor("#66090D12")
    private val COLOR_BADGE_BG = Color.parseColor("#FF1C2430")
    private val COLOR_TEXT_PRIMARY = Color.parseColor("#F8FAFC")
    private val COLOR_TEXT_SECONDARY = Color.parseColor("#A6B3C2")
    private val COLOR_TEXT_MUTED = Color.parseColor("#738194")
    private val COLOR_EMERALD = Color.parseColor("#38D39F")
    private val COLOR_EMERALD_SOFT = Color.parseColor("#2E38D39F")
    private val COLOR_EMERALD_BORDER = Color.parseColor("#6638D39F")
    private val COLOR_CORAL = Color.parseColor("#D97757")
    private val COLOR_CORAL_LIGHT = Color.parseColor("#F4B39D")
    private val COLOR_CORAL_SOFT = Color.parseColor("#33D97757")
    private val COLOR_CORAL_BORDER = Color.parseColor("#80D97757")
    private val COLOR_INFO_BLUE = Color.parseColor("#3B82F6")
    private val COLOR_INFO_LIGHT = Color.parseColor("#93C5FD")
    private val COLOR_INFO_SOFT = Color.parseColor("#2E3B82F6")
    private val COLOR_INFO_BORDER = Color.parseColor("#733B82F6")
    private val COLOR_AMBER = Color.parseColor("#F5A623")
    private val COLOR_AMBER_LIGHT = Color.parseColor("#FDE68A")
    private val COLOR_AMBER_SOFT = Color.parseColor("#2EF5A623")
    private val COLOR_RED_BG = Color.parseColor("#DC2626")
    private val COLOR_ACCENT_BLUE = Color.parseColor("#2563EB")
}
