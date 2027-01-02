package com.skka.ai_chat.phone.android

import android.Manifest
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.text.TextUtils
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import com.skka.ai_chat.phone.ConfirmationDecision
import com.skka.ai_chat.phone.ConfirmationRequest
import com.skka.ai_chat.phone.HandoffResult
import com.skka.ai_chat.phone.PhoneOperationMode
import com.skka.ai_chat.phone.PhoneRunCompletion
import com.skka.ai_chat.phone.PhoneRunCompletionKind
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
    const val COMPLETION_WINDOW_TITLE = "LabsPhoneCompletionCard"
    private const val CONFIRM_WINDOW_TITLE = "LabsPhoneConfirmCard"
    private const val TAG = "LabsOverlayIsland"
    private const val MAX_STEP_LOG = 6
    private const val CAPTURE_HIDE_SETTLE_MS = 45L
    private const val ACTION_IN_APP_DISMISS_MS = 3_000L
    private const val INFO_QUERY_DISMISS_MS = 8_000L
    private const val THINKING_TICK_MS = 360L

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
    private var thinkingStatusText: String? = null
    private var thinkingDotPhase: Int = 0
    private var isVoiceListening: Boolean = false

    // Attached overlay windows (touched ONLY on main thread).
    private var appContextRef: Context? = null
    private var islandRoot: FrameLayout? = null
    private var islandParams: WindowManager.LayoutParams? = null
    private var activeInterjectInput: EditText? = null
    private var confirmRoot: FrameLayout? = null
    private var confirmParams: WindowManager.LayoutParams? = null
    private var completionRoot: FrameLayout? = null
    private var completionParams: WindowManager.LayoutParams? = null
    private var completionTimerRunnable: Runnable? = null
    private var completionCountdownRunnable: Runnable? = null
    private var thinkingTickRunnable: Runnable? = null
    private var thinkingLabelView: TextView? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var ballSnapAnimator: ValueAnimator? = null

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
            thinkingStatusText = null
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
            stopThinkingAnimationOnMain()
            dismissCompletionCardOnMain(app)
            ensureIslandAttached(app)
            renderIsland(app, animate = false)
        }
    }

    /**
     * Shows an immediate animated thinking-state pill on the island (e.g. right after the user
     * taps a guided step while the model plans the next step).
     */
    fun showThinkingStatus(context: Context, statusText: String) {
        val app = context.applicationContext
        val cleanText = statusText.trim().ifEmpty { "已操作，正在分析下一步…" }
        synchronized(stateLock) {
            appContextRef = app
            thinkingStatusText = cleanText
            thinkingDotPhase = 0
        }
        if (!canDraw(app)) return
        runOnMain {
            dismissCompletionCardOnMain(app)
            ensureIslandAttached(app)
            renderIsland(app, animate = false)
            startThinkingAnimationOnMain()
        }
    }

    /**
     * Displays the tiered completion handback UI after a run ends without stealing focus from
     * the foreground app unless the user taps return or an explicit opt-in countdown finishes.
     */
    fun showCompletionCard(
        context: Context,
        completion: PhoneRunCompletion,
        onReturnToApp: () -> Unit,
        onDismiss: () -> Unit,
    ) {
        val app = context.applicationContext
        synchronized(stateLock) {
            appContextRef = app
        }
        if (completion.kind == PhoneRunCompletionKind.IDLE_NO_PHONE_USE) {
            dismiss()
            onDismiss()
            return
        }
        // Clear active task island / confirmation first while keeping the completion card independent.
        cancelActivePrompts("run_completed")
        synchronized(stateLock) {
            recentSteps.clear()
            activeGuideState = null
            thinkingStatusText = null
            mode = IslandMode.CAPSULE
            inputFocusableActive = false
        }
        if (!canDraw(app)) {
            runOnMain {
                stopThinkingAnimationOnMain()
                stopVoiceRecognitionOnMain()
                dismissConfirmationCardOnMain(app)
                dismissIslandOnMain(app)
            }
            onDismiss()
            return
        }
        runOnMain {
            stopThinkingAnimationOnMain()
            stopVoiceRecognitionOnMain()
            dismissConfirmationCardOnMain(app)
            dismissIslandOnMain(app)
            showCompletionCardOnMain(app, completion, onReturnToApp, onDismiss)
        }
    }

    fun dismissCompletionCard() {
        val app = synchronized(stateLock) { appContextRef } ?: return
        runOnMain {
            dismissCompletionCardOnMain(app)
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
            thinkingStatusText = null
            activeGuideState = ActiveGuideUiState(
                allowDelegateStep = allowDelegateStep,
                hasSpeechText = hasSpeechText,
                stepLabel = stepLabel,
                instruction = instruction,
            )
        }
        if (!canDraw(app)) return
        runOnMain {
            stopThinkingAnimationOnMain()
            dismissCompletionCardOnMain(app)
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
                val compView = completionRoot
                if ((iView != null && iView.visibility == View.VISIBLE) ||
                    (cView != null && cView.visibility == View.VISIBLE) ||
                    (compView != null && compView.visibility == View.VISIBLE)
                ) {
                    iView?.visibility = View.INVISIBLE
                    cView?.visibility = View.INVISIBLE
                    compView?.visibility = View.INVISIBLE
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
                        completionRoot?.visibility = View.VISIBLE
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
            thinkingStatusText = null
            mode = IslandMode.CAPSULE
            inputFocusableActive = false
            isVoiceListening = false
            appContextRef
        }
        if (app != null) {
            runOnMain {
                stopThinkingAnimationOnMain()
                stopVoiceRecognitionOnMain()
                dismissConfirmationCardOnMain(app)
                dismissCompletionCardOnMain(app)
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

    @SuppressLint("ClickableViewAccessibility")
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
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_PAN
            title = WINDOW_TITLE
        }
        val container = FrameLayout(app).apply {
            clipToPadding = false
            clipChildren = false
            setOnTouchListener { _, event ->
                if (event.actionMasked == MotionEvent.ACTION_OUTSIDE && inputFocusableActive) {
                    setIslandFocusable(app, false, activeInterjectInput)
                    true
                } else {
                    false
                }
            }
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
                reportIslandBoundsOnMain()
            }
        }
        try {
            wm.addView(container, params)
            islandRoot = container
            islandParams = params
            container.post { reportIslandBoundsOnMain() }
        } catch (error: RuntimeException) {
            Log.w(TAG, "Failed to attach overlay island: ${error.javaClass.simpleName}")
        }
    }

    private fun dismissIslandOnMain(app: Context) {
        ballSnapAnimator?.cancel()
        ballSnapAnimator = null
        activeInterjectInput = null
        thinkingLabelView = null
        LabsGuideCanvasOverlay.updateIslandExclusionRect(null)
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

    private fun reportIslandBoundsOnMain() {
        val root = islandRoot
        if (root == null || root.visibility != View.VISIBLE || root.width <= 0 || root.height <= 0) {
            LabsGuideCanvasOverlay.updateIslandExclusionRect(null)
            return
        }
        val loc = IntArray(2)
        root.getLocationOnScreen(loc)
        val rect = Rect(
            loc[0],
            loc[1],
            loc[0] + root.width,
            loc[1] + root.height,
        )
        LabsGuideCanvasOverlay.updateIslandExclusionRect(rect)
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
        val thinkingText: String?
        val voiceActive: Boolean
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
            thinkingText = thinkingStatusText
            voiceActive = isVoiceListening
        }

        // Restore non-focusable and stop voice recognition whenever leaving expanded card.
        if (snapshotMode != IslandMode.EXPANDED) {
            if (inputFocusableActive) {
                setIslandFocusable(app, false, activeInterjectInput)
            }
            if (voiceActive) {
                stopVoiceRecognitionOnMain()
            }
            activeInterjectInput = null
        }

        thinkingLabelView = null
        val displayHeadline = if (paused && handoffReason == null) "已暂停" else headline
        val displayDetail = if (paused && handoffReason == null) "点击继续以恢复任务" else detail

        val child: View = when (snapshotMode) {
            IslandMode.CAPSULE -> buildCapsuleView(
                app = app,
                pkg = pkg,
                headline = displayHeadline,
                detail = displayDetail,
                paused = paused,
                isHandoff = handoffReason != null,
                opMode = snapshotOpMode,
                guideState = snapshotGuide,
                thinkingText = thinkingText,
            )
            IslandMode.EXPANDED -> buildExpandedCardView(
                app = app,
                pkg = pkg,
                headline = displayHeadline,
                detail = displayDetail,
                steps = steps,
                paused = paused,
                handoffReason = handoffReason,
                opMode = snapshotOpMode,
                guideState = snapshotGuide,
                thinkingText = thinkingText,
                voiceListening = voiceActive,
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

        ballSnapAnimator?.cancel()
        ballSnapAnimator = null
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
                val ballSizePx = dp(app, 48)
                val edgeMargin = dp(app, 8)
                params.gravity = Gravity.TOP or Gravity.START
                params.width = WindowManager.LayoutParams.WRAP_CONTENT
                params.x = if (edgeDockedRight) {
                    (metrics.widthPixels - ballSizePx - edgeMargin).coerceAtLeast(edgeMargin)
                } else {
                    edgeMargin
                }
                params.y = islandPosY.coerceIn(dp(app, 80), (metrics.heightPixels * 0.72f).toInt())
            }
        }

        try {
            wm.updateViewLayout(root, params)
        } catch (_: RuntimeException) {
        }
        root.post { reportIslandBoundsOnMain() }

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
        thinkingText: String?,
    ): View {
        val accentColor = when {
            isHandoff || paused -> COLOR_AMBER
            thinkingText != null -> COLOR_INFO_BLUE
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
                    thinkingText != null -> COLOR_INFO_BORDER
                    guideState != null -> COLOR_CORAL_BORDER
                    else -> COLOR_GLASS_BORDER
                },
                radiusPx = dp(app, if (guideState != null || thinkingText != null) 22 else 28).toFloat(),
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

        // Immediate thinking-state pill while waiting for LLM after user action.
        if (thinkingText != null) {
            val thinkingPill = buildThinkingPill(app, thinkingText)
            (thinkingPill.layoutParams as LinearLayout.LayoutParams).topMargin = dp(app, 6)
            wrapper.addView(thinkingPill)
        } else if (guideState != null) {
            // Compact Guide quick-action chips row when a Guide step is active.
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
        thinkingText: String?,
        voiceListening: Boolean,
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
        } else if (thinkingText != null) {
            val thinkingBanner = buildThinkingPill(app, thinkingText, matchParent = true)
            (thinkingBanner.layoutParams as LinearLayout.LayoutParams).topMargin = dp(app, 10)
            card.addView(thinkingBanner)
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
            hint = if (voiceListening) "正在聆听，请说话…" else "插话补充指示..."
            setHintTextColor(if (voiceListening) COLOR_CORAL_LIGHT else COLOR_TEXT_MUTED)
            setTextColor(COLOR_TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEND
            background = pillDrawable(
                fillColor = COLOR_SURFACE_SUBTLE,
                strokeColor = if (voiceListening) COLOR_CORAL_BORDER else COLOR_GLASS_BORDER,
                radiusPx = dp(app, 12).toFloat(),
                strokePx = dp(app, 1),
            )
            setPadding(dp(app, 12), dp(app, 10), dp(app, 12), dp(app, 10))
            minHeight = dp(app, 44)
            layoutParams = LinearLayout.LayoutParams(0, dp(app, 44), 1f)
        }
        activeInterjectInput = input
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
        // Voice barge-in mic chip (44dp touch target; gracefully falls back to text if permission absent).
        val voiceBtn = TextView(app).apply {
            text = if (voiceListening) "停" else "语音"
            contentDescription = if (voiceListening) "停止语音插嘴" else "语音插嘴"
            gravity = Gravity.CENTER
            setTextColor(if (voiceListening) Color.WHITE else COLOR_CORAL_LIGHT)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTypeface(typeface, Typeface.BOLD)
            background = pillDrawable(
                fillColor = if (voiceListening) COLOR_CORAL else COLOR_CORAL_SOFT,
                strokeColor = COLOR_CORAL_BORDER,
                radiusPx = dp(app, 12).toFloat(),
                strokePx = dp(app, 1),
            )
            minWidth = dp(app, 48)
            minHeight = dp(app, 44)
            setPadding(dp(app, 10), 0, dp(app, 10), 0)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                dp(app, 44),
            ).apply { marginStart = dp(app, 6) }
            setOnClickListener {
                toggleVoiceBargeInOnMain(app, input)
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
            minWidth = dp(app, 54)
            minHeight = dp(app, 44)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                dp(app, 44),
            ).apply { marginStart = dp(app, 6) }
            setOnClickListener { sendInterjection() }
        }
        interjectRow.addView(input)
        interjectRow.addView(voiceBtn)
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
                minHeight = dp(app, 44)
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    dp(app, 44),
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
                setTextSize(TypedValue.COMPLEX_UNIT_SP, if (compact) 12f else 12.5f)
                setTypeface(typeface, Typeface.BOLD)
                background = pillDrawable(
                    fillColor = bgColor,
                    strokeColor = borderColor,
                    radiusPx = dp(app, 14).toFloat(),
                    strokePx = dp(app, 1),
                )
                setPadding(dp(app, 11), dp(app, 8), dp(app, 11), dp(app, 8))
                minHeight = dp(app, 44)
                layoutParams = if (compact) {
                    LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        dp(app, 44),
                    ).apply {
                        if (row.childCount > 0) marginStart = dp(app, 6)
                    }
                } else {
                    LinearLayout.LayoutParams(0, dp(app, 44), 1f).apply {
                        if (row.childCount > 0) marginStart = dp(app, 6)
                    }
                }
                setOnClickListener { onClick() }
            }
            row.addView(chip)
        }

        // "帮我点" — ONLY visible when allowDelegateStep == true AND mode != GUIDE_READONLY.
        if (guideState.allowDelegateStep && opMode != PhoneOperationMode.GUIDE_READONLY) {
            addChip("帮我点", COLOR_CORAL_SOFT, COLOR_CORAL_LIGHT, COLOR_CORAL_BORDER) {
                guideCallbacks?.onDelegateStep?.invoke()
            }
        }

        // "重指" — always available during an active guide step to clarify or redraw.
        addChip("重指", COLOR_SURFACE_SUBTLE, COLOR_TEXT_PRIMARY, COLOR_GLASS_BORDER) {
            guideCallbacks?.onNeedClarification?.invoke()
        }

        // "转自动" — available in GUIDE mode (strictly hidden in GUIDE_READONLY).
        if (opMode == PhoneOperationMode.GUIDE) {
            addChip("转自动", COLOR_EMERALD_SOFT, COLOR_EMERALD, COLOR_EMERALD_BORDER) {
                guideCallbacks?.onSwitchMode?.invoke(PhoneOperationMode.AUTO)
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

    private fun buildThinkingPill(
        app: Context,
        statusText: String,
        matchParent: Boolean = false,
    ): LinearLayout {
        val pill = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = pillDrawable(
                fillColor = COLOR_INFO_SOFT,
                strokeColor = COLOR_INFO_BORDER,
                radiusPx = dp(app, 14).toFloat(),
                strokePx = dp(app, 1),
            )
            setPadding(dp(app, 12), dp(app, 8), dp(app, 12), dp(app, 8))
            minimumHeight = dp(app, 36)
            layoutParams = LinearLayout.LayoutParams(
                if (matchParent) ViewGroup.LayoutParams.MATCH_PARENT else ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        val dot = View(app).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(COLOR_INFO_LIGHT)
            }
            layoutParams = LinearLayout.LayoutParams(dp(app, 8), dp(app, 8)).apply {
                marginEnd = dp(app, 8)
            }
        }
        val baseLabel = statusText.trimEnd('.', '…').ifBlank { "已操作，正在分析下一步" }
        val textView = TextView(app).apply {
            text = "$baseLabel…"
            setTextColor(COLOR_INFO_LIGHT)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTypeface(typeface, Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        thinkingLabelView = textView
        pill.addView(dot)
        pill.addView(textView)
        return pill
    }

    private fun startThinkingAnimationOnMain() {
        stopThinkingAnimationOnMain()
        val runnable = object : Runnable {
            override fun run() {
                val base = synchronized(stateLock) {
                    val raw = thinkingStatusText ?: return
                    thinkingDotPhase = (thinkingDotPhase + 1) % 3
                    raw.trimEnd('.', '…').ifBlank { "已操作，正在分析下一步" }
                }
                val suffix = when (thinkingDotPhase) {
                    0 -> "·"
                    1 -> "··"
                    else -> "···"
                }
                thinkingLabelView?.text = "$base$suffix"
                mainHandler.postDelayed(this, THINKING_TICK_MS)
            }
        }
        thinkingTickRunnable = runnable
        mainHandler.postDelayed(runnable, THINKING_TICK_MS)
    }

    private fun stopThinkingAnimationOnMain() {
        thinkingTickRunnable?.let { mainHandler.removeCallbacks(it) }
        thinkingTickRunnable = null
    }

    private fun toggleVoiceBargeInOnMain(app: Context, input: EditText) {
        val currentlyListening = synchronized(stateLock) { isVoiceListening }
        if (currentlyListening) {
            stopVoiceRecognitionOnMain()
            renderIsland(app, animate = false)
            return
        }

        val hasAudioPermission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
            } catch (_: RuntimeException) {
                false
            }
        } else {
            true
        }
        if (!hasAudioPermission) {
            setIslandFocusable(app, true, input)
            try {
                Toast.makeText(app, "请先授予麦克风权限或直接文字输入", Toast.LENGTH_SHORT).show()
            } catch (_: RuntimeException) {
            }
            return
        }

        val available = try {
            SpeechRecognizer.isRecognitionAvailable(app)
        } catch (_: RuntimeException) {
            false
        }
        if (!available) {
            setIslandFocusable(app, true, input)
            try {
                Toast.makeText(app, "当前设备暂不支持语音识别，请直接文字输入", Toast.LENGTH_SHORT).show()
            } catch (_: RuntimeException) {
            }
            return
        }

        stopVoiceRecognitionOnMain()
        val recognizer = try {
            SpeechRecognizer.createSpeechRecognizer(app)
        } catch (error: RuntimeException) {
            Log.w(TAG, "Unable to create SpeechRecognizer: ${error.javaClass.simpleName}")
            setIslandFocusable(app, true, input)
            try {
                Toast.makeText(app, "无法启动语音识别，请直接文字输入", Toast.LENGTH_SHORT).show()
            } catch (_: RuntimeException) {
            }
            return
        }

        speechRecognizer = recognizer
        synchronized(stateLock) { isVoiceListening = true }
        recognizer.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) = Unit
            override fun onBeginningOfSpeech() = Unit
            override fun onRmsChanged(rmsdB: Float) = Unit
            override fun onBufferReceived(buffer: ByteArray?) = Unit
            override fun onEndOfSpeech() = Unit
            override fun onEvent(eventType: Int, params: Bundle?) = Unit

            override fun onPartialResults(partialResults: Bundle?) {
                val partial = partialResults
                    ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    ?.firstOrNull()
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() }
                    ?: return
                activeInterjectInput?.setText(partial)
            }

            override fun onResults(results: Bundle?) {
                val spoken = results
                    ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    ?.firstOrNull()
                    ?.trim()
                    .orEmpty()
                stopVoiceRecognitionOnMain()
                if (spoken.isNotEmpty()) {
                    setIslandFocusable(app, false, activeInterjectInput)
                    onInterjectionSubmitted?.invoke(spoken)
                    synchronized(stateLock) {
                        if (recentSteps.size >= MAX_STEP_LOG) recentSteps.removeFirst()
                        recentSteps.addLast("语音插话：$spoken")
                    }
                }
                if (islandRoot != null) {
                    renderIsland(app, animate = false)
                }
            }

            override fun onError(error: Int) {
                stopVoiceRecognitionOnMain()
                if (islandRoot != null) {
                    renderIsland(app, animate = false)
                }
                if (error != SpeechRecognizer.ERROR_CLIENT) {
                    try {
                        Toast.makeText(app, "未识别到语音，可重试或直接输入", Toast.LENGTH_SHORT).show()
                    } catch (_: RuntimeException) {
                    }
                }
            }
        })

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }
        try {
            recognizer.startListening(intent)
            renderIsland(app, animate = false)
        } catch (error: RuntimeException) {
            Log.w(TAG, "SpeechRecognizer.startListening failed: ${error.javaClass.simpleName}")
            stopVoiceRecognitionOnMain()
            setIslandFocusable(app, true, input)
            try {
                Toast.makeText(app, "请先授予麦克风权限或直接文字输入", Toast.LENGTH_SHORT).show()
            } catch (_: RuntimeException) {
            }
        }
    }

    private fun stopVoiceRecognitionOnMain() {
        synchronized(stateLock) { isVoiceListening = false }
        val recognizer = speechRecognizer ?: return
        speechRecognizer = null
        try {
            recognizer.stopListening()
        } catch (_: RuntimeException) {
        }
        try {
            recognizer.cancel()
        } catch (_: RuntimeException) {
        }
        try {
            recognizer.destroy()
        } catch (_: RuntimeException) {
        }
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
                    ballSnapAnimator?.cancel()
                    ballSnapAnimator = null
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
                        if (isBall) {
                            val ballW = root.width.takeIf { it > 0 } ?: dp(app, 48)
                            val maxX = (metrics.widthPixels - ballW).coerceAtLeast(0)
                            params.x = (startX + dx).coerceIn(0, maxX)
                        } else {
                            val nextX = (startX + dx).coerceIn(-(metrics.widthPixels / 2), metrics.widthPixels / 2)
                            params.x = nextX
                            islandPosX = nextX
                        }
                        try {
                            wm.updateViewLayout(root, params)
                            reportIslandBoundsOnMain()
                        } catch (_: RuntimeException) {
                        }
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!dragging) {
                        onTap()
                    } else if (isBall) {
                        val ballW = root.width.takeIf { it > 0 } ?: dp(app, 48)
                        val edgeMargin = dp(app, 8)
                        val centerX = params.x + ballW / 2
                        edgeDockedRight = centerX >= (metrics.widthPixels / 2)
                        val targetX = if (edgeDockedRight) {
                            (metrics.widthPixels - ballW - edgeMargin).coerceAtLeast(edgeMargin)
                        } else {
                            edgeMargin
                        }
                        animateBallSnapOnMain(wm, root, params, params.x, targetX)
                    } else {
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

    private fun animateBallSnapOnMain(
        wm: WindowManager,
        root: FrameLayout,
        params: WindowManager.LayoutParams,
        fromX: Int,
        toX: Int,
    ) {
        ballSnapAnimator?.cancel()
        if (fromX == toX) {
            reportIslandBoundsOnMain()
            return
        }
        val animator = ValueAnimator.ofInt(fromX, toX).apply {
            duration = 180L
            interpolator = DecelerateInterpolator()
            addUpdateListener { anim ->
                if (islandRoot !== root) {
                    anim.cancel()
                    return@addUpdateListener
                }
                params.x = anim.animatedValue as Int
                try {
                    wm.updateViewLayout(root, params)
                    reportIslandBoundsOnMain()
                } catch (_: RuntimeException) {
                    anim.cancel()
                }
            }
        }
        ballSnapAnimator = animator
        animator.start()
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
        params.softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_PAN
        params.flags = if (focusable) {
            (params.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()) or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
        } else {
            (params.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE) and
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH.inv()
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
        val appLabel = request.targetAppName?.trim()?.takeIf { it.isNotEmpty() }
            ?: resolveAppLabel(app, request.packageName)
            ?: "当前应用"
        titleCol.addView(TextView(app).apply {
            text = appLabel
            setTextColor(COLOR_AMBER_LIGHT)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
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

        val targetBounds = request.targetBounds
        val placeAtTop = targetBounds != null &&
            targetBounds.isValid &&
            targetBounds.centerY > (metrics.heightPixels * 0.48f)

        val params = WindowManager.LayoutParams(
            cardWidth,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayWindowType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = (if (placeAtTop) Gravity.TOP else Gravity.BOTTOM) or Gravity.CENTER_HORIZONTAL
            y = dp(app, if (placeAtTop) 48 else 32)
            title = CONFIRM_WINDOW_TITLE
        }

        try {
            wm.addView(container, params)
            confirmRoot = container
            confirmParams = params
            card.alpha = 0f
            card.translationY = dp(app, if (placeAtTop) -20 else 20).toFloat()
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

    // -------------------------------------------------------------------------
    // Tiered Run Completion Handback Overlay (P0-3)
    // -------------------------------------------------------------------------

    private fun showCompletionCardOnMain(
        app: Context,
        completion: PhoneRunCompletion,
        onReturnToApp: () -> Unit,
        onDismiss: () -> Unit,
    ) {
        dismissCompletionCardOnMain(app)
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: run {
            onDismiss()
            return
        }
        val metrics = app.resources.displayMetrics
        val container = FrameLayout(app)

        val finishDismiss = {
            dismissCompletionCardOnMain(app)
            onDismiss()
        }
        val finishReturn = {
            dismissCompletionCardOnMain(app)
            onReturnToApp()
        }

        val cardView: View
        val cardWidth: Int

        when (completion.kind) {
            PhoneRunCompletionKind.IDLE_NO_PHONE_USE -> {
                onDismiss()
                return
            }

            PhoneRunCompletionKind.ACTION_IN_APP -> {
                // Compact 3-second pill with subtle "回聊" button; never steals focus from target app.
                cardWidth = WindowManager.LayoutParams.WRAP_CONTENT
                val pill = LinearLayout(app).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    background = pillDrawable(
                        fillColor = COLOR_GLASS_BG,
                        strokeColor = COLOR_EMERALD_BORDER,
                        radiusPx = dp(app, 24).toFloat(),
                        strokePx = dp(app, 1),
                    )
                    elevation = dp(app, 12).toFloat()
                    setPadding(dp(app, 14), dp(app, 6), dp(app, 8), dp(app, 6))
                }
                pill.addView(TextView(app).apply {
                    text = completion.title.trim().takeIf { it.isNotEmpty() && it.length <= 12 } ?: "已完成 ✓"
                    setTextColor(COLOR_EMERALD)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                    setTypeface(typeface, Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
                val returnPillBtn = TextView(app).apply {
                    text = "回聊"
                    gravity = Gravity.CENTER
                    setTextColor(COLOR_TEXT_PRIMARY)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
                    setTypeface(typeface, Typeface.BOLD)
                    background = pillDrawable(
                        fillColor = COLOR_SURFACE_SUBTLE,
                        strokeColor = COLOR_GLASS_BORDER,
                        radiusPx = dp(app, 16).toFloat(),
                        strokePx = dp(app, 1),
                    )
                    minHeight = dp(app, 44)
                    minWidth = dp(app, 54)
                    setPadding(dp(app, 12), 0, dp(app, 12), 0)
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        dp(app, 44),
                    ).apply { marginStart = dp(app, 10) }
                    setOnClickListener { finishReturn() }
                }
                pill.addView(returnPillBtn)
                cardView = pill
                scheduleCompletionAutoDismiss(app, ACTION_IN_APP_DISMISS_MS, onDismiss)
            }

            PhoneRunCompletionKind.INFO_QUERY -> {
                cardWidth = minOf(metrics.widthPixels - dp(app, 28), dp(app, 360))
                val card = LinearLayout(app).apply {
                    orientation = LinearLayout.VERTICAL
                    background = pillDrawable(
                        fillColor = COLOR_GLASS_CARD_BG,
                        strokeColor = COLOR_EMERALD_BORDER,
                        radiusPx = dp(app, 20).toFloat(),
                        strokePx = dp(app, 1),
                    )
                    elevation = dp(app, 16).toFloat()
                    setPadding(dp(app, 16), dp(app, 12), dp(app, 14), dp(app, 14))
                }

                // Header row with title + close button.
                val header = LinearLayout(app).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                header.addView(TextView(app).apply {
                    text = completion.title.trim().ifEmpty { "查询已完成" }
                    setTextColor(COLOR_TEXT_PRIMARY)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
                    setTypeface(typeface, Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                })
                header.addView(buildCircleActionButton(
                    app = app,
                    label = "✕",
                    contentDescriptionText = "关闭提示",
                    bgColor = COLOR_SURFACE_SUBTLE,
                    fgColor = COLOR_TEXT_SECONDARY,
                ) { finishDismiss() })
                card.addView(header)

                if (completion.summary.isNotBlank()) {
                    card.addView(TextView(app).apply {
                        text = completion.summary.trim()
                        setTextColor(COLOR_TEXT_SECONDARY)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
                        maxLines = 2
                        ellipsize = TextUtils.TruncateAt.END
                        layoutParams = LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.WRAP_CONTENT,
                        ).apply { topMargin = dp(app, 6) }
                    })
                }

                val countdownView = TextView(app).apply {
                    setTextColor(COLOR_INFO_LIGHT)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                    setTypeface(typeface, Typeface.BOLD)
                    visibility = if (completion.autoReturnRecommended) View.VISIBLE else View.GONE
                    text = "2秒后返回聊天"
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    ).apply { topMargin = dp(app, 8) }
                }
                card.addView(countdownView)

                val actions = LinearLayout(app).apply {
                    orientation = LinearLayout.HORIZONTAL
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    ).apply { topMargin = dp(app, 10) }
                }

                val stayBtn = Button(app).apply {
                    text = "留在当前页"
                    isAllCaps = false
                    setTextColor(COLOR_TEXT_PRIMARY)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                    setTypeface(typeface, Typeface.BOLD)
                    background = pillDrawable(
                        fillColor = COLOR_SURFACE_SUBTLE,
                        strokeColor = COLOR_GLASS_BORDER,
                        radiusPx = dp(app, 12).toFloat(),
                        strokePx = dp(app, 1),
                    )
                    minHeight = dp(app, 44)
                    visibility = if (completion.autoReturnRecommended) View.VISIBLE else View.GONE
                    layoutParams = LinearLayout.LayoutParams(0, dp(app, 44), 1f).apply {
                        marginEnd = dp(app, 8)
                    }
                }
                stayBtn.setOnClickListener {
                    cancelCompletionTimersOnMain()
                    countdownView.visibility = View.GONE
                    stayBtn.visibility = View.GONE
                    scheduleCompletionAutoDismiss(app, INFO_QUERY_DISMISS_MS, onDismiss)
                }

                val returnBtn = Button(app).apply {
                    text = "回聊看详情"
                    isAllCaps = false
                    setTextColor(Color.parseColor("#06281E"))
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                    setTypeface(typeface, Typeface.BOLD)
                    background = pillDrawable(
                        fillColor = COLOR_EMERALD,
                        strokeColor = COLOR_EMERALD,
                        radiusPx = dp(app, 12).toFloat(),
                        strokePx = 0,
                    )
                    minHeight = dp(app, 44)
                    layoutParams = LinearLayout.LayoutParams(0, dp(app, 44), 1f)
                    setOnClickListener { finishReturn() }
                }
                actions.addView(stayBtn)
                actions.addView(returnBtn)
                card.addView(actions)
                cardView = card

                if (completion.autoReturnRecommended) {
                    var secondsLeft = 2
                    val tick = object : Runnable {
                        override fun run() {
                            if (completionRoot == null) return
                            secondsLeft -= 1
                            if (secondsLeft <= 0) {
                                finishReturn()
                            } else {
                                countdownView.text = "${secondsLeft}秒后返回聊天"
                                mainHandler.postDelayed(this, 1_000L)
                            }
                        }
                    }
                    completionCountdownRunnable = tick
                    mainHandler.postDelayed(tick, 1_000L)
                } else {
                    scheduleCompletionAutoDismiss(app, INFO_QUERY_DISMISS_MS, onDismiss)
                }
            }

            PhoneRunCompletionKind.HANDOFF_OR_BLOCKED,
            PhoneRunCompletionKind.CANCELLED,
            -> {
                // Persistent card until user interacts or dismisses.
                cardWidth = minOf(metrics.widthPixels - dp(app, 28), dp(app, 360))
                val isCancelled = completion.kind == PhoneRunCompletionKind.CANCELLED
                val accentColor = if (isCancelled) COLOR_GLASS_BORDER else COLOR_AMBER
                val defaultTitle = if (isCancelled) "任务已停止" else "需要你继续处理"

                val card = LinearLayout(app).apply {
                    orientation = LinearLayout.VERTICAL
                    background = pillDrawable(
                        fillColor = COLOR_GLASS_CARD_BG,
                        strokeColor = accentColor,
                        radiusPx = dp(app, 20).toFloat(),
                        strokePx = dp(app, 1),
                    )
                    elevation = dp(app, 16).toFloat()
                    setPadding(dp(app, 16), dp(app, 12), dp(app, 14), dp(app, 14))
                }
                val header = LinearLayout(app).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                header.addView(TextView(app).apply {
                    text = completion.title.trim().ifEmpty { defaultTitle }
                    setTextColor(if (isCancelled) COLOR_TEXT_PRIMARY else COLOR_AMBER_LIGHT)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
                    setTypeface(typeface, Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                })
                header.addView(buildCircleActionButton(
                    app = app,
                    label = "✕",
                    contentDescriptionText = "关闭提示",
                    bgColor = COLOR_SURFACE_SUBTLE,
                    fgColor = COLOR_TEXT_SECONDARY,
                ) { finishDismiss() })
                card.addView(header)

                if (completion.summary.isNotBlank()) {
                    card.addView(TextView(app).apply {
                        text = completion.summary.trim()
                        setTextColor(COLOR_TEXT_SECONDARY)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
                        maxLines = 3
                        ellipsize = TextUtils.TruncateAt.END
                        layoutParams = LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.WRAP_CONTENT,
                        ).apply { topMargin = dp(app, 6) }
                    })
                }

                val returnBtn = Button(app).apply {
                    text = "回聊天"
                    isAllCaps = false
                    setTextColor(Color.WHITE)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                    setTypeface(typeface, Typeface.BOLD)
                    background = pillDrawable(
                        fillColor = COLOR_ACCENT_BLUE,
                        strokeColor = COLOR_ACCENT_BLUE,
                        radiusPx = dp(app, 12).toFloat(),
                        strokePx = 0,
                    )
                    minHeight = dp(app, 44)
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        dp(app, 44),
                    ).apply { topMargin = dp(app, 12) }
                    setOnClickListener { finishReturn() }
                }
                card.addView(returnBtn)
                cardView = card
            }
        }

        container.addView(cardView)
        val params = WindowManager.LayoutParams(
            cardWidth,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayWindowType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            y = dp(app, 48)
            title = COMPLETION_WINDOW_TITLE
        }

        try {
            wm.addView(container, params)
            completionRoot = container
            completionParams = params
            cardView.alpha = 0f
            cardView.translationY = -dp(app, 16).toFloat()
            cardView.animate()
                .alpha(1f)
                .translationY(0f)
                .setDuration(180L)
                .start()
        } catch (error: RuntimeException) {
            Log.w(TAG, "Failed to show completion card: ${error.javaClass.simpleName}")
            cancelCompletionTimersOnMain()
            onDismiss()
        }
    }

    private fun scheduleCompletionAutoDismiss(
        app: Context,
        delayMs: Long,
        onDismiss: () -> Unit,
    ) {
        cancelCompletionTimersOnMain()
        val runnable = Runnable {
            dismissCompletionCardOnMain(app)
            onDismiss()
        }
        completionTimerRunnable = runnable
        mainHandler.postDelayed(runnable, delayMs)
    }

    private fun cancelCompletionTimersOnMain() {
        completionTimerRunnable?.let { mainHandler.removeCallbacks(it) }
        completionTimerRunnable = null
        completionCountdownRunnable?.let { mainHandler.removeCallbacks(it) }
        completionCountdownRunnable = null
    }

    private fun dismissCompletionCardOnMain(app: Context) {
        cancelCompletionTimersOnMain()
        val view = completionRoot ?: return
        completionRoot = null
        completionParams = null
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
