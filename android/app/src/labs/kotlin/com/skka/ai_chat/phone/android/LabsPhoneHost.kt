package com.skka.ai_chat.phone.android

import android.Manifest
import android.annotation.SuppressLint
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import com.skka.ai_chat.phone.A11yState
import com.skka.ai_chat.phone.ConfirmationDecision
import com.skka.ai_chat.phone.ConfirmationRequest
import com.skka.ai_chat.phone.GuideStepSpec
import com.skka.ai_chat.phone.GuideStyle
import com.skka.ai_chat.phone.GuideWaitResult
import com.skka.ai_chat.phone.GuideWaitStatus
import com.skka.ai_chat.phone.HandoffResult
import com.skka.ai_chat.phone.InstalledApp
import com.skka.ai_chat.phone.PhoneCaller
import com.skka.ai_chat.phone.PhoneCore
import com.skka.ai_chat.phone.PhoneDriver
import com.skka.ai_chat.phone.PhoneEnv
import com.skka.ai_chat.phone.PhoneErrorCodes
import com.skka.ai_chat.phone.PhoneOperationMode
import com.skka.ai_chat.phone.PhonePolicies
import com.skka.ai_chat.phone.PhoneRunCompletion
import com.skka.ai_chat.phone.PhoneRunCompletionKind
import com.skka.ai_chat.phone.PhoneUnlocks
import com.skka.ai_chat.phone.RectBounds
import com.skka.ai_chat.phone.ScreenElement
import com.skka.ai_chat.phone.ScreenFrame
import com.skka.ai_chat.phone.ScreenshotImage
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Android Labs host bridging Flutter (`ai_chat/labs_phone_control` & `ai_chat/labs_phone_events`)
 * to [PhoneCore], [LabsPhoneA11yService], [LabsOverlayIsland], [LabsPhoneForegroundService],
 * and [LabsIntentLauncher].
 *
 * Threading guarantees:
 * - Never invokes `contextProvider()` eagerly during `attach()` / `detach()`.
 * - Dispatches every `executeTool` and `runSelfCheck` call on a dedicated background executor so
 *   the Android main thread is never blocked.
 * - Marshals all [MethodChannel.Result] and [EventChannel.EventSink] callbacks onto the main thread.
 */
internal object LabsPhoneHost : PhoneEnv, PhoneDriver {
    const val METHOD_CHANNEL_NAME = "ai_chat/labs_phone_control"
    const val EVENT_CHANNEL_NAME = "ai_chat/labs_phone_events"

    private const val PREFS_NAME = "labs_phone_control_prefs"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_POLICIES_JSON = "policies_json"
    private const val KEY_OPERATION_MODE = "operation_mode"
    private const val KEY_GUIDE_STYLE = "guide_style"
    private const val KEY_TTS_ENABLED = "tts_enabled"
    private const val KEY_AUTO_RETURN_AFTER_QUERY = "auto_return_after_query"
    private const val DEFAULT_OPEN_SETTLE_MS = 380L
    private const val MAX_APP_LABEL_CACHE_SIZE = 128

    internal data class EndRunArgs(
        val sessionId: String,
        val runId: String,
        val cancelled: Boolean,
        val summary: String?,
        val completionHint: String?,
    )

    private val mainHandler: Handler by lazy { Handler(Looper.getMainLooper()) }
    private val workerExecutor by lazy {
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "labs-phone-core-worker").apply { isDaemon = true }
        }
    }
    private val selfCheckExecutor by lazy {
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "labs-phone-self-check").apply { isDaemon = true }
        }
    }

    private val stateLock = Any()
    private val interjections = ConcurrentLinkedQueue<String>()
    private val callbacksWired = AtomicBoolean(false)
    private val appDisplayNameCache = ConcurrentHashMap<String, String>()

    @Volatile private var appContext: Context? = null
    @Volatile private var eventSink: EventChannel.EventSink? = null
    @Volatile private var lastCapturedScreenId: String? = null
    @Volatile private var lastForegroundPackage: String? = null
    @Volatile private var lastTaskInterrupted: Boolean = false
    @Volatile private var pendingOpenWaitMs: Long? = null
    @Volatile private var cachedEnabled: Boolean? = null
    @Volatile private var cachedPolicies: PhonePolicies? = null
    @Volatile private var cachedMode: PhoneOperationMode? = null
    @Volatile private var cachedGuideStyle: GuideStyle? = null
    @Volatile private var cachedTtsEnabled: Boolean? = null
    @Volatile private var cachedAutoReturnAfterQuery: Boolean? = null
    @Volatile private var lastGuideSpeakText: String? = null
    @Volatile private var activeGuideWaitHandle: LabsPhoneA11yService.GuideWaitHandle? = null

    private val core: PhoneCore = PhoneCore(env = this)

    /** Holder returned to [com.skka.ai_chat.ProductChannels] so reattach/detach is clean and lazy. */
    internal class ChannelBinding(
        private val methodChannel: MethodChannel,
        private val eventChannel: EventChannel,
    ) {
        fun detach() {
            methodChannel.setMethodCallHandler(null)
            eventChannel.setStreamHandler(null)
            eventSink = null
        }
    }

    fun attach(messenger: BinaryMessenger, contextProvider: () -> Context): ChannelBinding {
        val methodChannel = MethodChannel(messenger, METHOD_CHANNEL_NAME)
        val eventChannel = EventChannel(messenger, EVENT_CHANNEL_NAME)

        methodChannel.setMethodCallHandler { call, result ->
            val ctx = resolveContext(contextProvider)
            handleMethodCall(ctx, call, result)
        }
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                val ctx = resolveContext(contextProvider)
                eventSink = events
                emitEvent(
                    mapOf(
                        "type" to "status_changed",
                        "status" to buildStatusMap(ctx),
                    ),
                )
            }

            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
        return ChannelBinding(methodChannel, eventChannel)
    }

    // -------------------------------------------------------------------------
    // Lifecycle & External Hooks (A11yService, ForegroundService, Overlay)
    // -------------------------------------------------------------------------

    fun onScreenOff() {
        signalActiveGuideWait(GuideWaitResult(GuideWaitStatus.SCREEN_OFF, detail = "screen_off"))
        LabsGuideCanvasOverlay.clear()
        LabsGuideTts.stop()
        LabsOverlayIsland.clearGuideStepState(appContext)
        LabsOverlayIsland.cancelActivePrompts("screen_off")
        if (core.isBusy()) {
            stopActiveTask(reason = "屏幕已关闭，任务自动停止", interrupted = true)
        } else {
            notifyStatusChanged()
        }
    }

    fun onScreenUnlocked() {
        notifyStatusChanged()
    }

    fun notifyStatusChanged() {
        val ctx = appContext ?: return
        emitEvent(
            mapOf(
                "type" to "status_changed",
                "status" to buildStatusMap(ctx),
            ),
        )
    }

    fun stopActiveTask(
        reason: String = "用户主动停止任务",
        interrupted: Boolean = true,
    ) {
        lastTaskInterrupted = interrupted
        signalActiveGuideWait(GuideWaitResult(GuideWaitStatus.CANCELLED, detail = reason))
        LabsPhoneA11yService.instance?.clearRevealedGraceTarget()
        LabsGuideCanvasOverlay.clear()
        LabsGuideTts.stop()
        lastGuideSpeakText = null
        LabsOverlayIsland.cancelActivePrompts(reason)
        core.stopActiveTask(reason = reason, interrupted = interrupted)
        LabsOverlayIsland.dismiss()
        appContext?.let { ctx ->
            LabsPhoneForegroundService.stop(ctx)
            emitEvent(
                mapOf(
                    "type" to "task_stopped",
                    "interrupted" to interrupted,
                    "reason" to reason,
                    "status" to buildStatusMap(ctx),
                ),
            )
        }
    }

    fun endRun(
        sessionId: String,
        runId: String,
        cancelled: Boolean = false,
        summary: String? = null,
        completionHint: String? = null,
    ) {
        val ctx = appContext
        signalActiveGuideWait(GuideWaitResult(GuideWaitStatus.CANCELLED, detail = "run_ended"))
        LabsPhoneA11yService.instance?.clearRevealedGraceTarget()
        LabsGuideCanvasOverlay.clear()
        LabsGuideTts.stop()
        lastGuideSpeakText = null
        core.endRun(
            sessionId = sessionId,
            runId = runId,
            cancelled = cancelled,
            summary = summary,
            completionHint = completionHint,
        )
        lastCapturedScreenId = null
        lastTaskInterrupted = false
        // Stop foreground service cleanly while letting any active TYPE_APPLICATION_OVERLAY
        // completion card shown by core.endRun -> showRunCompletion live until dismissed.
        ctx?.let { LabsPhoneForegroundService.stop(it) }
        notifyStatusChanged()
    }

    fun bringLabsAppToForeground(context: Context? = appContext): Boolean {
        val ctx = (context ?: appContext)?.applicationContext ?: return false
        LabsPhoneForegroundService.cancelCompletionNotification(ctx)
        LabsOverlayIsland.dismissCompletionCard()
        val launchIntent = try {
            ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
        } catch (_: RuntimeException) {
            null
        } ?: return false
        launchIntent.addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
        )
        return try {
            ctx.startActivity(launchIntent)
            true
        } catch (_: RuntimeException) {
            false
        }
    }

    internal fun parseEndRunArgs(args: Map<*, *>?): EndRunArgs {
        val sessionId = (args?.get("sessionId") as? String)?.trim().orEmpty()
        val runId = (args?.get("runId") as? String)?.trim().orEmpty()
        val cancelled = args?.get("cancelled") as? Boolean ?: false
        val summary = (args?.get("summary") as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val completionHint = (args?.get("completionHint") as? String)?.trim()?.takeIf { it.isNotEmpty() }
        return EndRunArgs(
            sessionId = sessionId,
            runId = runId,
            cancelled = cancelled,
            summary = summary,
            completionHint = completionHint,
        )
    }

    internal fun formatInstalledAppsForChannel(apps: List<InstalledApp>): List<Map<String, Any?>> =
        apps.map { app ->
            mapOf(
                "package" to app.packageName,
                "packageName" to app.packageName,
                "label" to app.label,
            )
        }

    // -------------------------------------------------------------------------
    // MethodChannel Dispatch
    // -------------------------------------------------------------------------

    private fun handleMethodCall(ctx: Context, call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *>
        when (call.method) {
            "getStatus" -> {
                result.success(buildStatusMap(ctx))
            }

            "setEnabled" -> {
                val enabled = args?.get("enabled") as? Boolean ?: false
                persistEnabled(ctx, enabled)
                if (!enabled && core.isBusy()) {
                    stopActiveTask(reason = "用户关闭了手机操控总开关", interrupted = true)
                } else {
                    notifyStatusChanged()
                }
                result.success(buildStatusMap(ctx))
            }

            "setMode" -> {
                val rawMode = args?.get("mode") as? String
                val nextMode = PhoneOperationMode.fromWire(rawMode)
                applyOperationMode(ctx, nextMode, fromOverlay = false)
                result.success(buildStatusMap(ctx))
            }

            "setGuidePreferences",
            "updateSettings",
            -> {
                val rawMode = args?.get("mode") as? String
                if (!rawMode.isNullOrBlank()) {
                    applyOperationMode(ctx, PhoneOperationMode.fromWire(rawMode), fromOverlay = false)
                }
                val rawStyle = args?.get("guideStyle") as? String
                if (!rawStyle.isNullOrBlank()) {
                    persistGuideStyle(ctx, GuideStyle.fromWire(rawStyle))
                }
                val rawTts = args?.get("ttsEnabled") as? Boolean
                if (rawTts != null) {
                    persistTtsEnabled(ctx, rawTts)
                    if (!rawTts) {
                        LabsGuideTts.stop()
                    }
                }
                val rawAutoReturn = args?.get("autoReturnAfterQuery") as? Boolean
                if (rawAutoReturn != null) {
                    persistAutoReturnAfterQuery(ctx, rawAutoReturn)
                    val currentPolicies = loadPolicies(ctx)
                    if (currentPolicies.autoReturnAfterQuery != rawAutoReturn) {
                        persistPolicies(ctx, currentPolicies.copy(autoReturnAfterQuery = rawAutoReturn))
                    }
                }
                notifyStatusChanged()
                result.success(buildStatusMap(ctx))
            }

            "listInstalledApps" -> {
                val query = (args?.get("query") as? String)?.trim()?.takeIf { it.isNotEmpty() }
                selfCheckExecutor.execute {
                    val apps = LabsIntentLauncher(ctx).listInstalledApps(query)
                    val payload = formatInstalledAppsForChannel(apps)
                    mainHandler.post { result.success(payload) }
                }
            }

            "clearGuide" -> {
                clearGuideOverlay()
                notifyStatusChanged()
                result.success(true)
            }

            "setPolicies" -> {
                val rawPolicies = (args?.get("policies") as? Map<*, *>) ?: args
                if (rawPolicies == null) {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "status" to buildStatusMap(ctx),
                            "error" to "invalid_policies_payload",
                        ),
                    )
                    return
                }
                val current = loadPolicies(ctx)
                val busy = core.isBusy()
                val normalizedMap = normalizeIncomingPoliciesMap(rawPolicies)
                val updated = PhonePolicies.update(normalizedMap, current, isBusy = busy)
                if (updated == null) {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "status" to buildStatusMap(ctx),
                            "error" to "任务运行期间禁止放宽硬限制",
                        ),
                    )
                    return
                }
                if (busy && updated.alwaysAllowPackages.any { it !in current.alwaysAllowPackages }) {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "status" to buildStatusMap(ctx),
                            "error" to "任务运行期间禁止放宽始终允许名单",
                        ),
                    )
                    return
                }
                persistPolicies(ctx, updated)
                if (updated.autoReturnAfterQuery != loadAutoReturnAfterQuery(ctx)) {
                    persistAutoReturnAfterQuery(ctx, updated.autoReturnAfterQuery)
                }
                val statusMap = buildStatusMap(ctx)
                emitEvent(mapOf("type" to "status_changed", "status" to statusMap))
                result.success(
                    mapOf(
                        "ok" to true,
                        "status" to statusMap,
                        "error" to null,
                    ),
                )
            }

            "openSettings" -> {
                val target = (args?.get("target") as? String)?.trim()?.lowercase(Locale.ROOT).orEmpty()
                result.success(openSystemSettings(ctx, target))
            }

            "runSelfCheck" -> {
                selfCheckExecutor.execute {
                    val report = executeSelfCheck(ctx)
                    mainHandler.post { result.success(report) }
                }
            }

            "executeTool" -> {
                val tool = (args?.get("tool") as? String)?.trim().orEmpty()
                val rawToolArgs = args?.get("arguments") as? Map<*, *> ?: emptyMap<Any?, Any?>()
                val rawCaller = args?.get("caller") as? Map<*, *>
                val sessionId = (rawCaller?.get("sessionId") as? String)?.trim().orEmpty().ifEmpty { "default" }
                val runId = (rawCaller?.get("runId") as? String)?.trim().orEmpty().ifEmpty { "run" }
                val callId = (rawCaller?.get("callId") as? String)?.trim().orEmpty().ifEmpty { "call" }
                val caller = PhoneCaller(sessionId = sessionId, runId = runId, callId = callId)

                workerExecutor.execute {
                    val normalizedArgs = normalizeToolArguments(tool, rawToolArgs)
                    lastTaskInterrupted = false
                    if (isEnabled() && tool != "phone_apps") {
                        LabsPhoneForegroundService.cancelCompletionNotification(ctx)
                        LabsOverlayIsland.dismissCompletionCard()
                        LabsPhoneForegroundService.startOrUpdate(
                            ctx,
                            headline = "AI 手机操控运行中",
                            detail = friendlyToolDetail(tool),
                        )
                    }
                    val output = try {
                        core.dispatch(toolName = tool, args = normalizedArgs, caller = caller)
                    } catch (error: Exception) {
                        com.skka.ai_chat.phone.PhoneToolOutput(
                            ok = false,
                            text = "Phone control execution error: ${error.message ?: error.javaClass.simpleName}",
                            errorCode = PhoneErrorCodes.ACTION_FAILED,
                        )
                    } finally {
                        pendingOpenWaitMs = null
                    }
                    if (!output.screenId.isNullOrBlank()) {
                        lastCapturedScreenId = output.screenId
                    }
                    if (!output.foregroundPackage.isNullOrBlank()) {
                        lastForegroundPackage = output.foregroundPackage
                    }
                    notifyStatusChanged()
                    mainHandler.post { result.success(output.toMap()) }
                }
            }

            "endRun" -> {
                val parsed = parseEndRunArgs(args)
                endRun(
                    sessionId = parsed.sessionId,
                    runId = parsed.runId,
                    cancelled = parsed.cancelled,
                    summary = parsed.summary,
                    completionHint = parsed.completionHint,
                )
                result.success(true)
            }

            "stopActiveTask" -> {
                stopActiveTask(reason = "用户主动停止任务", interrupted = true)
                result.success(true)
            }

            "resumeHandoff" -> {
                val resumed = LabsOverlayIsland.resumeHandoffFromExternal("flutter_resumed")
                notifyStatusChanged()
                result.success(resumed)
            }

            "submitInterjection" -> {
                val text = (args?.get("text") as? String)?.trim().orEmpty()
                if (text.isEmpty()) {
                    result.success(false)
                } else {
                    enqueueInterjection(ctx, text)
                    result.success(true)
                }
            }

            else -> result.notImplemented()
        }
    }

    // -------------------------------------------------------------------------
    // PhoneEnv Implementation
    // -------------------------------------------------------------------------

    override val ownPackageName: String
        get() = appContext?.packageName.orEmpty()

    override fun isEnabled(): Boolean {
        val ctx = appContext ?: return false
        return loadEnabled(ctx)
    }

    override fun policies(): PhonePolicies {
        val ctx = appContext ?: return PhonePolicies.default()
        return loadPolicies(ctx)
    }

    override fun isScreenLocked(): Boolean {
        val ctx = appContext ?: return true
        val km = ctx.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val keyguardLocked = km?.isKeyguardLocked == true
        val screenInteractive = pm?.isInteractive != false
        return keyguardLocked || !screenInteractive
    }

    override fun a11yState(): A11yState {
        val ctx = appContext ?: return A11yState.DISABLED
        return LabsPhoneA11yService.a11yState(ctx)
    }

    override fun driver(): PhoneDriver? = if (appContext != null) this else null

    override fun requestConfirmation(
        request: ConfirmationRequest,
        timeoutMs: Long,
    ): ConfirmationDecision {
        val ctx = appContext ?: return ConfirmationDecision.CANCELLED
        notifyStatusChanged()
        val decision = LabsOverlayIsland.showConfirmation(ctx, request, timeoutMs)
        notifyStatusChanged()
        return decision
    }

    override fun requestHandoff(reason: String, packageName: String?): HandoffResult {
        val ctx = appContext ?: return HandoffResult(resumed = false, reason = "host_unavailable")
        notifyStatusChanged()
        val outcome = LabsOverlayIsland.showHandoff(ctx, reason, packageName)
        notifyStatusChanged()
        return outcome
    }

    override fun updateIslandStatus(
        appPackage: String?,
        headline: String,
        detail: String,
        stepSummary: String?,
    ) {
        val ctx = appContext ?: return
        if (!appPackage.isNullOrBlank()) {
            lastForegroundPackage = appPackage
        }
        if (core.isBusy()) {
            LabsOverlayIsland.updateStatus(ctx, appPackage, headline, detail, stepSummary)
            LabsPhoneForegroundService.startOrUpdate(ctx, headline, detail)
        }
    }

    override fun consumeInterjections(): List<String> {
        val drained = ArrayList<String>()
        while (true) {
            val next = interjections.poll() ?: break
            drained.add(next)
        }
        return drained
    }

    override fun nowMs(): Long = System.currentTimeMillis()

    override fun sleepMs(ms: Long) {
        LabsOverlayIsland.waitIfPaused()
        if (ms <= 0L) return
        try {
            Thread.sleep(ms)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    override fun operationMode(): PhoneOperationMode {
        val ctx = appContext ?: return cachedMode ?: PhoneOperationMode.AUTO
        return loadMode(ctx)
    }

    override fun guideStyle(): GuideStyle {
        val ctx = appContext ?: return cachedGuideStyle ?: GuideStyle.HIGHLIGHT
        return loadGuideStyle(ctx)
    }

    override fun ttsEnabled(): Boolean {
        val ctx = appContext ?: return cachedTtsEnabled ?: false
        return loadTtsEnabled(ctx)
    }

    override fun autoReturnAfterQuery(): Boolean {
        val ctx = appContext ?: return cachedAutoReturnAfterQuery ?: policies().autoReturnAfterQuery
        return loadAutoReturnAfterQuery(ctx)
    }

    override fun showAiActionIndicator(
        x: Int,
        y: Int,
        endX: Int?,
        endY: Int?,
        label: String?,
    ) {
        val ctx = appContext ?: return
        LabsGuideCanvasOverlay.showAiActionIndicator(
            context = ctx,
            x = x,
            y = y,
            endX = endX,
            endY = endY,
            label = label,
        )
    }

    override fun showThinkingStatus(statusText: String) {
        val ctx = appContext ?: return
        LabsOverlayIsland.showThinkingStatus(ctx, statusText)
    }

    override fun showRunCompletion(completion: PhoneRunCompletion) {
        val ctx = appContext ?: return
        LabsGuideCanvasOverlay.clear()
        if (completion.kind == PhoneRunCompletionKind.INFO_QUERY ||
            completion.kind == PhoneRunCompletionKind.HANDOFF_OR_BLOCKED
        ) {
            LabsPhoneForegroundService.postCompletionNotification(
                context = ctx,
                title = completion.title,
                summary = completion.summary,
            )
        }
        LabsOverlayIsland.showCompletionCard(
            context = ctx,
            completion = completion,
            onReturnToApp = { bringLabsAppToForeground(ctx) },
            onDismiss = { notifyStatusChanged() },
        )
    }

    override fun resolveAppDisplayName(packageName: String): String? {
        val normalized = packageName.trim()
        if (normalized.isEmpty()) return null
        appDisplayNameCache[normalized]?.let { return it }
        val ctx = appContext ?: return null
        val resolved = try {
            val pm = ctx.packageManager
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getApplicationInfo(normalized, PackageManager.ApplicationInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                pm.getApplicationInfo(normalized, 0)
            }
            pm.getApplicationLabel(info)?.toString()?.trim()?.takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        }
        if (resolved != null) {
            if (appDisplayNameCache.size >= MAX_APP_LABEL_CACHE_SIZE) {
                appDisplayNameCache.clear()
            }
            appDisplayNameCache[normalized] = resolved
        }
        return resolved
    }

    override fun highlightConfirmTarget(bounds: RectBounds?, label: String?) {
        val ctx = appContext ?: return
        LabsGuideCanvasOverlay.highlightConfirmTarget(
            context = ctx,
            bounds = bounds,
            label = label,
        )
    }

    override fun showGuideStep(spec: GuideStepSpec, frame: ScreenFrame?): GuideWaitResult {
        val ctx = appContext ?: return GuideWaitResult(GuideWaitStatus.CANCELLED, detail = "host_unavailable")
        if (!LabsOverlayIsland.canDraw(ctx)) {
            return GuideWaitResult(
                status = GuideWaitStatus.CANCELLED,
                detail = "overlay_permission_missing",
            )
        }

        val currentOpMode = loadMode(ctx)
        val screenW = frame?.screenWidth?.takeIf { it > 0 }
            ?: ctx.resources.displayMetrics.widthPixels.coerceAtLeast(1)
        val screenH = frame?.screenHeight?.takeIf { it > 0 }
            ?: ctx.resources.displayMetrics.heightPixels.coerceAtLeast(1)

        val speakText = spec.speakText?.trim()?.takeIf { it.isNotEmpty() }
        lastGuideSpeakText = speakText

        LabsOverlayIsland.setOperationMode(ctx, currentOpMode)
        LabsOverlayIsland.setGuideStepState(
            context = ctx,
            allowDelegateStep = spec.allowDelegateStep,
            hasSpeechText = speakText != null,
            stepLabel = spec.stepLabel,
            instruction = spec.instruction,
        )
        LabsGuideCanvasOverlay.show(
            context = ctx,
            spec = spec,
            screenWidth = screenW,
            screenHeight = screenH,
            sourceFrame = frame,
        )

        if (speakText != null) {
            LabsGuideTts.speak(ctx, speakText)
        }

        if (!spec.waitForUser) {
            return GuideWaitResult(GuideWaitStatus.NON_BLOCKING)
        }

        val waitHandle = LabsPhoneA11yService.GuideWaitHandle()
        synchronized(stateLock) {
            activeGuideWaitHandle?.signal(GuideWaitResult(GuideWaitStatus.CANCELLED, detail = "superseded"))
            activeGuideWaitHandle = waitHandle
        }

        return try {
            val service = LabsPhoneA11yService.instance
            val result = if (service != null) {
                service.waitForUserGuideAction(
                    spec = spec,
                    initialFrame = frame,
                    shouldCancel = { !core.isBusy() || isScreenLocked() },
                    waitHandle = waitHandle,
                    isPaused = { LabsOverlayIsland.isPaused() },
                )
            } else {
                waitHandle.sleepInterruptible(spec.timeoutMs.coerceAtLeast(1_000L))
                    ?: GuideWaitResult(GuideWaitStatus.TIMEOUT, detail = "timeout_${spec.timeoutMs}ms")
            }

            when (result.status) {
                GuideWaitStatus.DELEGATE_STEP,
                GuideWaitStatus.CANCELLED,
                GuideWaitStatus.SCREEN_OFF,
                GuideWaitStatus.SWITCH_TO_AUTO,
                GuideWaitStatus.SWITCH_TO_GUIDE,
                -> {
                    LabsGuideCanvasOverlay.clear()
                    LabsGuideTts.stop()
                }
                else -> Unit
            }
            result
        } finally {
            synchronized(stateLock) {
                if (activeGuideWaitHandle === waitHandle) {
                    activeGuideWaitHandle = null
                }
            }
            LabsOverlayIsland.clearGuideStepState(ctx)
        }
    }

    override fun clearGuideOverlay() {
        signalActiveGuideWait(GuideWaitResult(GuideWaitStatus.CANCELLED, detail = "cleared"))
        LabsGuideCanvasOverlay.clear()
        LabsGuideTts.stop()
        lastGuideSpeakText = null
        LabsOverlayIsland.clearGuideStepState(appContext)
    }

    // -------------------------------------------------------------------------
    // PhoneDriver Implementation
    // -------------------------------------------------------------------------

    override fun captureScreen(allowOcr: Boolean, includeDetails: Boolean): ScreenFrame? {
        LabsOverlayIsland.waitIfPaused()
        val service = LabsPhoneA11yService.instance ?: return null
        return service.captureScreen(allowOcr = allowOcr, includeDetails = includeDetails)
    }

    override fun captureVisualScreenshot(
        elements: List<ScreenElement>,
        drawSomLabels: Boolean,
    ): ScreenshotImage? {
        LabsOverlayIsland.waitIfPaused()
        val service = LabsPhoneA11yService.instance ?: return null
        return service.captureVisualScreenshot(elements = elements, drawSomLabels = drawSomLabels)
    }

    override fun listInstalledApps(query: String?): List<InstalledApp> {
        val ctx = appContext ?: return emptyList()
        return LabsIntentLauncher(ctx).listInstalledApps(query)
    }

    override fun launchApp(appQuery: String): Result<String> {
        LabsOverlayIsland.waitIfPaused()
        val ctx = appContext ?: return Result.failure(IllegalStateException("Host context unavailable"))
        val res = LabsIntentLauncher(ctx).launchApp(appQuery)
        if (res.isSuccess) {
            val wait = (pendingOpenWaitMs ?: DEFAULT_OPEN_SETTLE_MS).coerceIn(0L, 8_000L)
            if (wait > 0L) sleepMs(wait)
        }
        return res
    }

    override fun openUrl(url: String): Result<Unit> {
        LabsOverlayIsland.waitIfPaused()
        val ctx = appContext ?: return Result.failure(IllegalStateException("Host context unavailable"))
        val res = LabsIntentLauncher(ctx).openUrl(url)
        if (res.isSuccess) {
            sleepMs(DEFAULT_OPEN_SETTLE_MS)
        }
        return res
    }

    override fun launchIntent(kind: String, args: Map<String, Any?>): Result<String> {
        LabsOverlayIsland.waitIfPaused()
        val ctx = appContext ?: return Result.failure(IllegalStateException("Host context unavailable"))
        val res = LabsIntentLauncher(ctx).launchIntent(kind, args)
        if (res.isSuccess) {
            sleepMs(250L)
        }
        return res
    }

    override fun tapNode(element: ScreenElement, longPress: Boolean): Result<Unit> {
        LabsOverlayIsland.waitIfPaused()
        val service = LabsPhoneA11yService.instance
            ?: return Result.failure(IllegalStateException("Accessibility service not connected"))
        return service.tapNode(element, longPress)
    }

    override fun tapCoordinate(x: Int, y: Int, longPress: Boolean): Result<Unit> {
        LabsOverlayIsland.waitIfPaused()
        val service = LabsPhoneA11yService.instance
            ?: return Result.failure(IllegalStateException("Accessibility service not connected"))
        return service.tapCoordinate(x, y, longPress)
    }

    override fun typeText(element: ScreenElement?, text: String, submit: Boolean): Result<String> {
        LabsOverlayIsland.waitIfPaused()
        val service = LabsPhoneA11yService.instance
            ?: return Result.failure(IllegalStateException("Accessibility service not connected"))
        return service.typeText(element, text, submit)
    }

    override fun scroll(element: ScreenElement?, direction: String): Result<Boolean> {
        LabsOverlayIsland.waitIfPaused()
        val service = LabsPhoneA11yService.instance
            ?: return Result.failure(IllegalStateException("Accessibility service not connected"))
        return service.scroll(element, direction)
    }

    override fun pressKey(key: String): Result<Unit> {
        LabsOverlayIsland.waitIfPaused()
        val service = LabsPhoneA11yService.instance
            ?: return Result.failure(IllegalStateException("Accessibility service not connected"))
        return service.pressKey(key)
    }

    // -------------------------------------------------------------------------
    // Status, Self-Check & System Settings
    // -------------------------------------------------------------------------

    private fun buildStatusMap(ctx: Context): Map<String, Any?> {
        val a11y = LabsPhoneA11yService.a11yState(ctx)
        val a11yWire = when (a11y) {
            A11yState.CONNECTED -> "connected"
            A11yState.ENABLED_NOT_CONNECTED -> "enabled_not_connected"
            A11yState.DISABLED -> "disabled"
        }
        val overlayGranted = LabsOverlayIsland.canDraw(ctx)
        val notificationGranted = isNotificationGranted(ctx)
        val batteryIgnored = isBatteryOptimizationIgnored(ctx)
        val policies = loadPolicies(ctx)
        val foreground = LabsPhoneA11yService.currentForegroundPackage ?: lastForegroundPackage

        return mapOf(
            "supported" to true,
            "enabled" to loadEnabled(ctx),
            "mode" to loadMode(ctx).wire,
            "guideStyle" to loadGuideStyle(ctx).wire,
            "ttsEnabled" to loadTtsEnabled(ctx),
            "autoReturnAfterQuery" to loadAutoReturnAfterQuery(ctx),
            "a11yState" to a11yWire,
            "overlayGranted" to overlayGranted,
            "notificationGranted" to notificationGranted,
            "batteryOptimizationIgnored" to batteryIgnored,
            "sdkInt" to Build.VERSION.SDK_INT,
            "activeTask" to core.isBusy(),
            "paused" to LabsOverlayIsland.isPaused(),
            "interrupted" to lastTaskInterrupted,
            "foregroundPackage" to foreground,
            "policies" to serializePoliciesForFlutter(policies),
        )
    }

    private fun friendlyToolDetail(tool: String): String = when (tool) {
        "phone_open" -> "正在打开目标应用"
        "phone_intent" -> "正在跳转系统功能"
        "phone_screen" -> "正在读取当前屏幕"
        "phone_tap" -> "正在点击页面控件"
        "phone_type" -> "正在输入文本内容"
        "phone_scroll" -> "正在滑动浏览页面"
        "phone_key" -> "正在执行系统按键"
        "phone_collect" -> "正在整理页面信息"
        "phone_run" -> "正在连续执行操作步骤"
        "phone_guide" -> "正在引导当前操作步骤"
        "phone_guide_clear" -> "正在清理屏幕指引"
        "phone_handoff" -> "等待你手动接管"
        else -> "正在执行跨应用任务"
    }

    private fun executeSelfCheck(ctx: Context): Map<String, Any?> {
        val checks = ArrayList<Map<String, Any>>()

        // 1. Accessibility service check.
        val a11y = LabsPhoneA11yService.a11yState(ctx)
        val a11yService = LabsPhoneA11yService.instance
        val a11yPassed = a11y == A11yState.CONNECTED && a11yService != null
        val a11yDetail = when (a11y) {
            A11yState.CONNECTED -> {
                val sample = a11yService?.captureScreen(allowOcr = false, includeDetails = false)
                if (sample != null) {
                    "服务已连接，当前前台 ${sample.packageName.ifEmpty { "系统" }}（${sample.elements.size} 个元素）"
                } else {
                    "服务已连接，等待前台窗口就绪"
                }
            }
            A11yState.ENABLED_NOT_CONNECTED -> "系统已开启但进程被回收，请前往无障碍设置关闭后重开"
            A11yState.DISABLED -> "未开启无障碍服务，请前往系统无障碍设置开启"
        }
        checks.add(
            mapOf(
                "id" to "a11y",
                "title" to "无障碍服务与界面树",
                "passed" to a11yPassed,
                "detail" to a11yDetail,
            ),
        )

        // 2. Overlay permission check.
        val overlayOk = LabsOverlayIsland.canDraw(ctx)
        checks.add(
            mapOf(
                "id" to "overlay",
                "title" to "悬浮窗控制岛权限",
                "passed" to overlayOk,
                "detail" to if (overlayOk) "已授权，可显示悬浮控制岛与高敏操作确认卡" else "未授权，请开启「显示在其他应用上层」",
            ),
        )

        // 3. Offline ML Kit Chinese OCR probe.
        val ocrOk = LabsLocalOcr.isAvailable()
        checks.add(
            mapOf(
                "id" to "ocr",
                "title" to "离线中文 OCR 引擎",
                "passed" to ocrOk,
                "detail" to if (ocrOk) "ML Kit 中文离线识别已就绪" else "离线 OCR 初始化失败",
            ),
        )

        // 4. Screenshot capability probe (API 30+).
        val (shotOk, shotDetail) = if (a11yService != null) {
            a11yService.probeScreenshotCapability()
        } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            false to "系统版本低于 Android 11 (API 30)"
        } else {
            false to "需先连接无障碍服务后才能验证截屏通道"
        }
        checks.add(
            mapOf(
                "id" to "screenshot",
                "title" to "无障碍截屏通道",
                "passed" to shotOk,
                "detail" to shotDetail,
            ),
        )

        // 5. Notification permission.
        val notifOk = isNotificationGranted(ctx)
        checks.add(
            mapOf(
                "id" to "notifications",
                "title" to "前台保活通知权限",
                "passed" to notifOk,
                "detail" to if (notifOk) "通知权限已开启" else "未开启通知，后台切换应用可能被系统清理",
            ),
        )

        // 6. Battery optimization whitelist.
        val batteryOk = isBatteryOptimizationIgnored(ctx)
        checks.add(
            mapOf(
                "id" to "battery",
                "title" to "忽略电池优化",
                "passed" to batteryOk,
                "detail" to if (batteryOk) "已加入电池白名单" else "未忽略电池优化，厂商省电策略可能回收无障碍服务",
            ),
        )

        return mapOf(
            "ok" to checks.all { it["passed"] == true },
            "checks" to checks,
        )
    }

    @SuppressLint("BatteryLife")
    private fun openSystemSettings(ctx: Context, target: String): Boolean {
        val pkg = ctx.packageName
        val primary: Intent = when (target) {
            "accessibility" -> Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
            "overlay" -> Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$pkg"))
            "battery" -> {
                val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
                if (pm?.isIgnoringBatteryOptimizations(pkg) == true) {
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg"))
                } else {
                    Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$pkg"))
                }
            }
            "notifications" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                        putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
                    }
                } else {
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg"))
                }
            }
            else -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg"))
        }
        if (tryStartActivity(ctx, primary)) return true

        // Fallback to general settings or app details.
        val fallback = when (target) {
            "battery" -> Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
            else -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg"))
        }
        return tryStartActivity(ctx, fallback) ||
            tryStartActivity(ctx, Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg")))
    }

    private fun tryStartActivity(ctx: Context, intent: Intent): Boolean = try {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ctx.startActivity(intent)
        true
    } catch (_: RuntimeException) {
        false
    }

    private fun isNotificationGranted(ctx: Context): Boolean {
        val manager = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        val channelEnabled = manager?.areNotificationsEnabled() != false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val perm = ctx.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
            return perm == PackageManager.PERMISSION_GRANTED && channelEnabled
        }
        return channelEnabled
    }

    private fun isBatteryOptimizationIgnored(ctx: Context): Boolean {
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
        return pm?.isIgnoringBatteryOptimizations(ctx.packageName) == true
    }

    // -------------------------------------------------------------------------
    // Tool Argument Bridge (Flutter Dart schemas <-> PhoneCore Kotlin schemas)
    // -------------------------------------------------------------------------

    private fun normalizeToolArguments(tool: String, raw: Map<*, *>): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>()
        for ((k, v) in raw.entries) {
            if (k is String) map[k] = v
        }

        when (tool) {
            "phone_open" -> {
                val pkg = (map["packageName"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                val app = (map["app"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                if (pkg != null) {
                    map["app"] = pkg
                } else if (app != null) {
                    map["app"] = app
                }
                val waitMs = parseLongArg(map["waitMs"])
                if (waitMs != null) {
                    pendingOpenWaitMs = waitMs.coerceIn(0L, 8_000L)
                }
            }

            "phone_intent" -> {
                if (map["kind"] == null && map["uri"] != null) {
                    map["kind"] = "uri"
                }
            }

            "phone_screen" -> {
                if (!map.containsKey("ocr") && map["includeOcr"] is Boolean) {
                    map["ocr"] = map["includeOcr"]
                }
                if (!map.containsKey("image") && map["includeImage"] is Boolean) {
                    map["image"] = map["includeImage"]
                }
                if (!map.containsKey("som")) {
                    val somAlias = (map["drawSom"] as? Boolean)
                        ?: (map["drawSomLabels"] as? Boolean)
                        ?: (map["somLabels"] as? Boolean)
                    if (somAlias != null) {
                        map["som"] = somAlias
                    }
                }
            }

            "phone_guide" -> {
                if (map["id"] == null && map["elementId"] != null) {
                    map["id"] = map["elementId"]
                }
                normalizeScreenAndId(map)
                if (!map.containsKey("speak") && map["speakText"] is String) {
                    map["speak"] = map["speakText"]
                }
                if (!map.containsKey("step_label") && map["stepLabel"] is String) {
                    map["step_label"] = map["stepLabel"]
                }
                if (!map.containsKey("scroll_hint") && map["scrollHint"] is String) {
                    map["scroll_hint"] = map["scrollHint"]
                }
                if (!map.containsKey("scroll_target_keywords") && map["scrollTargetKeywords"] != null) {
                    map["scroll_target_keywords"] = map["scrollTargetKeywords"]
                }
                if (!map.containsKey("wait_for_user") && map["waitForUser"] is Boolean) {
                    map["wait_for_user"] = map["waitForUser"]
                }
                if (!map.containsKey("timeout_ms") && map["timeoutMs"] != null) {
                    map["timeout_ms"] = map["timeoutMs"]
                }
                val rawAnnotations = map["annotations"] as? List<*>
                if (rawAnnotations != null) {
                    map["annotations"] = rawAnnotations.map { item ->
                        if (item is Map<*, *>) normalizeGuideAnnotation(item) else item
                    }
                }
            }

            "phone_tap" -> {
                normalizeScreenAndId(map)
                if (map["on"] == null && map["id"] == null && map["x"] == null && map["text"] is String) {
                    val text = (map["text"] as String).trim()
                    if (text.isNotEmpty()) {
                        map["on"] = mapOf("text" to text)
                    }
                }
            }

            "phone_type" -> {
                normalizeScreenAndId(map)
            }

            "phone_scroll" -> {
                normalizeScreenAndId(map)
            }

            "phone_key" -> {
                val key = (map["key"] as? String)?.trim()?.lowercase(Locale.ROOT)
                if (key == "recents") {
                    map["key"] = "recent"
                }
            }

            "phone_collect" -> {
                val stopText = (map["stopText"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                if (stopText != null && map["until"] == null) {
                    map["until"] = mapOf("exists" to mapOf("text" to stopText))
                }
            }

            "phone_run" -> {
                val defaultScreen = ((map["screen"] ?: map["screenId"]) as? String)
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() }
                    ?: lastCapturedScreenId
                val rawSteps = map["steps"] as? List<*>
                if (rawSteps != null) {
                    map["steps"] = rawSteps.map { step ->
                        if (step is Map<*, *>) normalizePlanStep(step, defaultScreen) else step
                    }
                }
            }
        }
        return map
    }

    private fun normalizeScreenAndId(map: MutableMap<String, Any?>) {
        if (map["screen"] == null && map["screenId"] is String) {
            map["screen"] = map["screenId"]
        }
        val parsedId = parseElementId(map["id"])
        if (parsedId != null) {
            map["id"] = parsedId
        }
        val needsScreen = map["id"] != null || (map["x"] != null && map["y"] != null)
        if (needsScreen && (map["screen"] as? String).isNullOrBlank()) {
            lastCapturedScreenId?.let { map["screen"] = it }
        }
    }

    private fun normalizePlanStep(rawStep: Map<*, *>, defaultScreenId: String?): Map<String, Any?> {
        val step = LinkedHashMap<String, Any?>()
        for ((k, v) in rawStep.entries) {
            if (k is String) step[k] = v
        }
        val action = ((step["action"] ?: step["type"] ?: step["op"]) as? String)
            ?.trim()
            ?.lowercase(Locale.ROOT)
            .orEmpty()

        when (action) {
            "open" -> {
                val pkg = (step["packageName"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                if (pkg != null && step["app"] == null) {
                    step["app"] = pkg
                }
            }
            "tap" -> {
                if (step["on"] == null) {
                    val id = parseElementId(step["id"])
                    val screen = ((step["screen"] ?: step["screenId"]) as? String)
                        ?.trim()
                        ?.takeIf { it.isNotEmpty() }
                        ?: defaultScreenId
                    val text = (step["text"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                    when {
                        id != null && screen != null -> step["on"] = mapOf("screen" to screen, "id" to id)
                        text != null -> step["on"] = mapOf("text" to text)
                    }
                }
            }
            "type" -> {
                if (step["on"] == null) {
                    val id = parseElementId(step["id"])
                    val screen = ((step["screen"] ?: step["screenId"]) as? String)
                        ?.trim()
                        ?.takeIf { it.isNotEmpty() }
                        ?: defaultScreenId
                    if (id != null && screen != null) {
                        step["on"] = mapOf("screen" to screen, "id" to id)
                    }
                }
            }
            "scroll" -> {
                if (step["on"] == null) {
                    val id = parseElementId(step["id"])
                    val screen = ((step["screen"] ?: step["screenId"]) as? String)
                        ?.trim()
                        ?.takeIf { it.isNotEmpty() }
                        ?: defaultScreenId
                    if (id != null && screen != null) {
                        step["on"] = mapOf("screen" to screen, "id" to id)
                    }
                }
            }
            "key" -> {
                val key = (step["key"] as? String)?.trim()?.lowercase(Locale.ROOT)
                if (key == "recents") {
                    step["key"] = "recent"
                }
            }
            "wait" -> {
                if (step["until"] == null && step["ms"] != null) {
                    val ms = parseLongArg(step["ms"])?.coerceIn(50L, 5_000L) ?: 500L
                    step["until"] = mapOf("changed" to true)
                    step["timeout_ms"] = ms
                    step["optional"] = true
                }
            }
        }
        return step
    }

    private fun normalizeGuideAnnotation(raw: Map<*, *>): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        for ((k, v) in raw.entries) {
            if (k is String) out[k] = v
        }
        val rawElId = out["element_id"] ?: out["elementId"]
        if (rawElId != null) {
            val parsed = parseElementId(rawElId)
            if (parsed != null) {
                out["element_id"] = parsed
            }
        }
        if (!out.containsKey("ttl_ms") && out["ttlMs"] != null) {
            out["ttl_ms"] = out["ttlMs"]
        }
        if (!out.containsKey("scroll_target_keywords") && out["scrollTargetKeywords"] != null) {
            out["scroll_target_keywords"] = out["scrollTargetKeywords"]
        }
        return out
    }

    private fun parseElementId(raw: Any?): Int? = when (raw) {
        is Int -> raw
        is Long -> raw.toInt()
        is Number -> raw.toInt()
        is String -> raw.trim().removePrefix("[").removeSuffix("]").trim().toIntOrNull()
        else -> null
    }

    private fun parseLongArg(raw: Any?): Long? = when (raw) {
        is Long -> raw
        is Int -> raw.toLong()
        is Number -> raw.toLong()
        is String -> raw.trim().toLongOrNull()
        else -> null
    }

    // -------------------------------------------------------------------------
    // SharedPreferences Persistence & Policy Wire Mapping
    // -------------------------------------------------------------------------

    internal fun normalizeIncomingPoliciesMap(raw: Map<*, *>): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()

        // Deny / blocked packages.
        val deny = raw["denyPackages"] ?: raw["blockedPackages"] ?: raw["denylistPackages"]
        if (deny != null) out["denyPackages"] = deny

        // Confirm-every-write / sensitive packages.
        val confirm = raw["confirmEveryWritePackages"] ?: raw["sensitivePackages"] ?: raw["highRiskPackages"]
        if (confirm != null) out["confirmEveryWritePackages"] = confirm

        // Always-allow packages.
        val alwaysAllow = raw["alwaysAllowPackages"] ?: raw["alwaysAllowedPackages"] ?: raw["allowlistPackages"]
        if (alwaysAllow != null) {
            out["alwaysAllowPackages"] = alwaysAllow
            if (raw.containsKey("alwaysAllowEnabled")) {
                out["alwaysAllowEnabled"] = raw["alwaysAllowEnabled"]
            } else {
                val list = alwaysAllow as? List<*>
                out["alwaysAllowEnabled"] = list?.any { (it as? String)?.isNotBlank() == true } == true
            }
        } else if (raw.containsKey("alwaysAllowEnabled")) {
            out["alwaysAllowEnabled"] = raw["alwaysAllowEnabled"]
        }

        // Auto-dismiss popups.
        val autoDismiss = raw["autoDismissEnabled"] ?: raw["autoDismissPopups"] ?: raw["autoDismissSafePopups"]
        if (autoDismiss != null) out["autoDismissEnabled"] = autoDismiss

        if (raw.containsKey("autoReturnAfterQuery")) {
            out["autoReturnAfterQuery"] = raw["autoReturnAfterQuery"]
        }
        if (raw.containsKey("autoDegradeOnHighRisk")) {
            out["autoDegradeOnHighRisk"] = raw["autoDegradeOnHighRisk"]
        }

        // Unlocks (accept both Dart and Kotlin key names).
        val rawUnlocks = raw["unlocks"] as? Map<*, *>
        if (rawUnlocks != null) {
            val unlocksOut = LinkedHashMap<String, Any?>()
            val sys = rawUnlocks["systemPages"] ?: rawUnlocks["systemSettings"] ?: rawUnlocks["allowSystemSettings"]
            if (sys is Boolean) unlocksOut["systemPages"] = sys
            val secret = rawUnlocks["secretFields"]
                ?: rawUnlocks["sensitiveInputs"]
                ?: rawUnlocks["passwordAndOtp"]
                ?: rawUnlocks["allowSensitiveInputs"]
            if (secret is Boolean) unlocksOut["secretFields"] = secret
            val own = rawUnlocks["ownApp"] ?: rawUnlocks["selfApp"] ?: rawUnlocks["allowSelfApp"]
            if (own is Boolean) unlocksOut["ownApp"] = own
            out["unlocks"] = unlocksOut
        }
        return out
    }

    internal fun serializePoliciesForFlutter(policies: PhonePolicies): Map<String, Any> = mapOf(
        "autoDismissPopups" to policies.autoDismissEnabled,
        "autoReturnAfterQuery" to policies.autoReturnAfterQuery,
        "autoDegradeOnHighRisk" to policies.autoDegradeOnHighRisk,
        "sensitivePackages" to policies.confirmEveryWritePackages,
        "blockedPackages" to policies.denyPackages,
        "alwaysAllowedPackages" to policies.alwaysAllowPackages,
        "unlocks" to mapOf(
            "systemSettings" to policies.unlocks.systemPages,
            "sensitiveInputs" to policies.unlocks.secretFields,
            "selfApp" to policies.unlocks.ownApp,
        ),
    )

    private fun loadEnabled(ctx: Context): Boolean {
        cachedEnabled?.let { return it }
        val value = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_ENABLED, false)
        cachedEnabled = value
        return value
    }

    private fun persistEnabled(ctx: Context, enabled: Boolean) {
        cachedEnabled = enabled
        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ENABLED, enabled)
            .apply()
    }

    private fun loadMode(ctx: Context): PhoneOperationMode {
        cachedMode?.let { return it }
        val raw = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_OPERATION_MODE, null)
        val parsed = PhoneOperationMode.fromWire(raw)
        cachedMode = parsed
        return parsed
    }

    private fun persistMode(ctx: Context, mode: PhoneOperationMode) {
        cachedMode = mode
        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_OPERATION_MODE, mode.wire)
            .apply()
    }

    private fun loadGuideStyle(ctx: Context): GuideStyle {
        cachedGuideStyle?.let { return it }
        val raw = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_GUIDE_STYLE, null)
        val parsed = GuideStyle.fromWire(raw)
        cachedGuideStyle = parsed
        return parsed
    }

    private fun persistGuideStyle(ctx: Context, style: GuideStyle) {
        cachedGuideStyle = style
        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_GUIDE_STYLE, style.wire)
            .apply()
    }

    private fun loadTtsEnabled(ctx: Context): Boolean {
        cachedTtsEnabled?.let { return it }
        val value = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_TTS_ENABLED, false)
        cachedTtsEnabled = value
        return value
    }

    private fun persistTtsEnabled(ctx: Context, enabled: Boolean) {
        cachedTtsEnabled = enabled
        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_TTS_ENABLED, enabled)
            .apply()
    }

    private fun loadAutoReturnAfterQuery(ctx: Context): Boolean {
        cachedAutoReturnAfterQuery?.let { return it }
        val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val value = if (prefs.contains(KEY_AUTO_RETURN_AFTER_QUERY)) {
            prefs.getBoolean(KEY_AUTO_RETURN_AFTER_QUERY, false)
        } else {
            loadPolicies(ctx).autoReturnAfterQuery
        }
        cachedAutoReturnAfterQuery = value
        return value
    }

    private fun persistAutoReturnAfterQuery(ctx: Context, enabled: Boolean) {
        cachedAutoReturnAfterQuery = enabled
        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_AUTO_RETURN_AFTER_QUERY, enabled)
            .apply()
    }

    private fun applyOperationMode(
        ctx: Context,
        nextMode: PhoneOperationMode,
        fromOverlay: Boolean,
    ) {
        val prevMode = loadMode(ctx)
        persistMode(ctx, nextMode)
        LabsOverlayIsland.setOperationMode(ctx, nextMode)

        val waiting = synchronized(stateLock) { activeGuideWaitHandle }
        if (waiting != null && nextMode != prevMode) {
            when (nextMode) {
                PhoneOperationMode.AUTO -> waiting.signal(
                    GuideWaitResult(
                        status = GuideWaitStatus.SWITCH_TO_AUTO,
                        detail = if (fromOverlay) "overlay_switched_to_auto" else "flutter_switched_to_auto",
                    ),
                )
                PhoneOperationMode.GUIDE,
                PhoneOperationMode.GUIDE_READONLY,
                -> waiting.signal(
                    GuideWaitResult(
                        status = GuideWaitStatus.SWITCH_TO_GUIDE,
                        detail = if (fromOverlay) "overlay_switched_to_${nextMode.wire}" else "flutter_switched_to_${nextMode.wire}",
                    ),
                )
            }
        } else if (fromOverlay && core.isBusy() && prevMode == PhoneOperationMode.AUTO && nextMode == PhoneOperationMode.GUIDE) {
            enqueueInterjection(
                ctx,
                "用户已在悬浮控制岛切换为领航模式（改由我点），后续步骤请优先使用 phone_guide 视觉引导用户手动操作。",
            )
        }
        notifyStatusChanged()
    }

    private fun signalActiveGuideWait(result: GuideWaitResult) {
        val handle = synchronized(stateLock) { activeGuideWaitHandle }
        handle?.signal(result)
    }

    private fun loadPolicies(ctx: Context): PhonePolicies {
        cachedPolicies?.let { return it }
        val raw = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_POLICIES_JSON, null)
        val parsed = if (raw.isNullOrBlank()) {
            PhonePolicies.default()
        } else {
            decodePoliciesJson(raw)
        }
        cachedPolicies = parsed
        return parsed
    }

    private fun persistPolicies(ctx: Context, policies: PhonePolicies) {
        cachedPolicies = policies
        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_POLICIES_JSON, encodePoliciesJson(policies))
            .apply()
    }

    private fun encodePoliciesJson(policies: PhonePolicies): String {
        val obj = JSONObject()
        obj.put("denyPackages", JSONArray(policies.denyPackages))
        obj.put("confirmEveryWritePackages", JSONArray(policies.confirmEveryWritePackages))
        obj.put("alwaysAllowEnabled", policies.alwaysAllowEnabled)
        obj.put("alwaysAllowPackages", JSONArray(policies.alwaysAllowPackages))
        obj.put("autoDismissEnabled", policies.autoDismissEnabled)
        obj.put("autoReturnAfterQuery", policies.autoReturnAfterQuery)
        obj.put("autoDegradeOnHighRisk", policies.autoDegradeOnHighRisk)
        val unlocks = JSONObject().apply {
            put("systemPages", policies.unlocks.systemPages)
            put("secretFields", policies.unlocks.secretFields)
            put("ownApp", policies.unlocks.ownApp)
        }
        obj.put("unlocks", unlocks)
        return obj.toString()
    }

    private fun decodePoliciesJson(raw: String): PhonePolicies {
        return try {
            val obj = JSONObject(raw)
            val unlocksObj = obj.optJSONObject("unlocks")
            val unlocks = if (unlocksObj != null) {
                PhoneUnlocks(
                    systemPages = unlocksObj.optBoolean("systemPages", false),
                    secretFields = unlocksObj.optBoolean("secretFields", false),
                    ownApp = unlocksObj.optBoolean("ownApp", false),
                )
            } else {
                PhoneUnlocks()
            }
            val alwaysAllow = jsonArrayToList(obj.optJSONArray("alwaysAllowPackages"))
            PhonePolicies(
                denyPackages = if (obj.has("denyPackages")) {
                    jsonArrayToList(obj.optJSONArray("denyPackages"))
                } else {
                    PhonePolicies.default().denyPackages
                },
                confirmEveryWritePackages = if (obj.has("confirmEveryWritePackages")) {
                    jsonArrayToList(obj.optJSONArray("confirmEveryWritePackages"))
                } else {
                    PhonePolicies.default().confirmEveryWritePackages
                },
                alwaysAllowEnabled = obj.optBoolean("alwaysAllowEnabled", alwaysAllow.isNotEmpty()),
                alwaysAllowPackages = alwaysAllow,
                autoDismissEnabled = obj.optBoolean("autoDismissEnabled", true),
                unlocks = unlocks,
                autoReturnAfterQuery = obj.optBoolean("autoReturnAfterQuery", false),
                autoDegradeOnHighRisk = obj.optBoolean("autoDegradeOnHighRisk", false),
            )
        } catch (_: Exception) {
            PhonePolicies.default()
        }
    }

    private fun jsonArrayToList(array: JSONArray?): List<String> {
        if (array == null) return emptyList()
        val list = ArrayList<String>(array.length())
        for (i in 0 until array.length()) {
            val value = array.optString(i).trim()
            if (value.isNotEmpty()) list.add(value)
        }
        return list.distinct()
    }

    // -------------------------------------------------------------------------
    // Internal Helpers
    // -------------------------------------------------------------------------

    private fun resolveContext(contextProvider: () -> Context): Context {
        val existing = appContext
        if (existing != null) {
            wireOverlayCallbacks(existing)
            return existing
        }
        val resolved = contextProvider().applicationContext
        synchronized(stateLock) {
            if (appContext == null) {
                appContext = resolved
            }
        }
        wireOverlayCallbacks(resolved)
        return resolved
    }

    private fun wireOverlayCallbacks(ctx: Context) {
        if (!callbacksWired.compareAndSet(false, true)) return
        LabsOverlayIsland.setOperationMode(ctx, loadMode(ctx))
        LabsOverlayIsland.onStopRequested = {
            stopActiveTask(reason = "用户在悬浮控制岛停止了任务", interrupted = true)
        }
        LabsOverlayIsland.onInterjectionSubmitted = { text ->
            enqueueInterjection(ctx, text)
        }
        LabsOverlayIsland.onPauseChanged = {
            synchronized(stateLock) { activeGuideWaitHandle }?.notifyStateChanged()
            notifyStatusChanged()
        }
        LabsOverlayIsland.guideCallbacks = LabsOverlayIsland.GuideIslandCallbacks(
            onDelegateStep = {
                signalActiveGuideWait(
                    GuideWaitResult(
                        status = GuideWaitStatus.DELEGATE_STEP,
                        detail = "user_clicked_delegate_step",
                    ),
                )
            },
            onNeedClarification = {
                signalActiveGuideWait(
                    GuideWaitResult(
                        status = GuideWaitStatus.NEED_CLARIFICATION,
                        detail = "user_clicked_need_clarification",
                    ),
                )
            },
            onReplaySpeech = {
                val text = lastGuideSpeakText
                if (!text.isNullOrBlank()) {
                    LabsGuideTts.speak(ctx, text)
                }
            },
            onSwitchMode = { nextMode ->
                applyOperationMode(ctx, nextMode, fromOverlay = true)
            },
        )
    }

    private fun enqueueInterjection(ctx: Context, text: String) {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return
        interjections.offer(trimmed)
        // Wake any blocked Guide wait immediately so the model receives the user's interjection
        // without blocking until the 30s guide timeout expires.
        signalActiveGuideWait(
            GuideWaitResult(
                status = GuideWaitStatus.NEED_CLARIFICATION,
                detail = "user_interjection:$trimmed",
            ),
        )
        emitEvent(
            mapOf(
                "type" to "interjection",
                "text" to trimmed,
                "status" to buildStatusMap(ctx),
            ),
        )
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        val sink = eventSink ?: return
        mainHandler.post {
            try {
                sink.success(payload)
            } catch (_: RuntimeException) {
            }
        }
    }
}
