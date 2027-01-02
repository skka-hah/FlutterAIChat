package com.skka.ai_chat.phone

import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger

class PhoneCore(
    private val env: PhoneEnv,
    private val safetyGate: PhoneSafetyGate = PhoneSafetyGate(),
    private val confirmationTimeoutMs: Long = DEFAULT_CONFIRMATION_TIMEOUT_MS,
    ticketTtlMs: Long = PhoneSafetyGate.DEFAULT_TICKET_TTL_MS,
    private val planPollIntervalMs: Long = PhonePlanInterpreter.DEFAULT_POLL_INTERVAL_MS,
    private val launchWaitTimeoutMs: Long = DEFAULT_LAUNCH_WAIT_TIMEOUT_MS,
    private val onCancelPrompts: (String) -> Unit = { reason ->
        try {
            com.skka.ai_chat.phone.android.LabsOverlayIsland.cancelActivePrompts(reason)
        } catch (_: Throwable) {
        }
    },
) {
    private val stateLock = Any()
    private val screenCounter = AtomicInteger(0)
    private val ticketCache = ScreenTicketCache(ttlMs = ticketTtlMs)

    private var activeRunKey: String? = null
    private var activeToken: Long = 0L
    private var inFlightCount: Int = 0
    private val cancelledRuns = LinkedHashSet<String>()
    private val approvedAppsInRun = LinkedHashSet<String>()
    private var previousFrame: ScreenFrame? = null
    private var stopReason: String? = null
    private val guideTraces = ArrayDeque<GuideStepTrace>()
    private var touchedPhone: Boolean = false
    private var performedActionInApp: Boolean = false
    private var endedWithHandoffOrBlock: Boolean = false
    private var lastHandoffOrBlockReason: String? = null
    private var lastUserFriendlySummary: String? = null

    fun dispatch(
        toolName: String,
        args: Map<String, Any?>,
        caller: PhoneCaller,
    ): PhoneToolOutput {
        if (toolName !in TOOL_NAMES) {
            return withInterjections(
                PhoneToolOutput(
                    ok = false,
                    text = "Unknown phone tool '$toolName'.",
                    errorCode = PhoneErrorCodes.UNKNOWN_TOOL,
                ),
            )
        }

        val token = acquireRunToken(caller)
            ?: return withInterjections(
                runRejectionOutput(caller),
            )

        synchronized(stateLock) {
            touchedPhone = true
        }

        val collectedInterjections = mutableListOf<String>()
        try {
            val output = when (toolName) {
                "phone_apps" -> handleApps(args, caller, token)
                "phone_open" -> handleOpen(args, caller, token)
                "phone_intent" -> handleIntent(args, caller, token)
                "phone_screen" -> handleScreen(args, caller, token)
                "phone_tap" -> handleTap(args, caller, token)
                "phone_type" -> handleType(args, caller, token)
                "phone_scroll" -> handleScroll(args, caller, token)
                "phone_key" -> handleKey(args, caller, token)
                "phone_collect" -> handleCollect(args, caller, token)
                "phone_run" -> handleRun(args, caller, token, collectedInterjections)
                "phone_handoff" -> handleHandoff(args, caller, token)
                "phone_guide" -> handleGuide(args, caller, token)
                "phone_guide_clear" -> handleGuideClear(caller, token)
                else -> PhoneToolOutput(
                    ok = false,
                    text = "Unknown phone tool '$toolName'.",
                    errorCode = PhoneErrorCodes.UNKNOWN_TOOL,
                )
            }
            recordToolOutcomeForRun(toolName, output)
            return withInterjections(output, collectedInterjections)
        } finally {
            synchronized(stateLock) {
                inFlightCount = (inFlightCount - 1).coerceAtLeast(0)
            }
        }
    }

    fun endRun(
        sessionId: String,
        runId: String,
        cancelled: Boolean = false,
        summary: String? = null,
        completionHint: String? = null,
    ) {
        val key = "$sessionId::$runId"
        var shouldCancelPrompts = false
        var wasTouched = false
        var didAction = false
        var hadHandoffOrBlock = false
        var blockReason: String? = null
        var lastSummary: String? = null
        var wasCancelled = cancelled
        var savedStopReason: String? = null

        synchronized(stateLock) {
            if (activeRunKey == key) {
                val hadInFlight = inFlightCount > 0
                wasTouched = touchedPhone
                didAction = performedActionInApp
                hadHandoffOrBlock = endedWithHandoffOrBlock
                blockReason = lastHandoffOrBlockReason
                lastSummary = lastUserFriendlySummary
                wasCancelled = cancelled || (key in cancelledRuns) || hadInFlight
                savedStopReason = stopReason

                if (hadInFlight) {
                    rememberCancelledRun(key)
                    stopReason = "任务已结束"
                } else {
                    stopReason = null
                }
                activeToken += 1L
                activeRunKey = null
                approvedAppsInRun.clear()
                previousFrame = null
                ticketCache.invalidateAll()
                resetRunTrackingLocked()
                shouldCancelPrompts = true
            }
        }

        if (shouldCancelPrompts) {
            onCancelPrompts("run_ended")
            env.clearGuideOverlay()
        }

        val trimmedSummary = summary?.trim()?.takeIf { it.isNotEmpty() }
        val normalizedHint = completionHint?.trim()?.lowercase(Locale.ROOT)
        val completion = when {
            !wasTouched -> PhoneRunCompletion(
                kind = PhoneRunCompletionKind.IDLE_NO_PHONE_USE,
                title = "",
                summary = "",
                autoReturnRecommended = false,
            )
            wasCancelled -> PhoneRunCompletion(
                kind = PhoneRunCompletionKind.CANCELLED,
                title = "已停止操作",
                summary = trimmedSummary
                    ?: savedStopReason?.takeIf { it.isNotBlank() }
                    ?: "本次手机操作已停止",
                autoReturnRecommended = false,
            )
            hadHandoffOrBlock -> PhoneRunCompletion(
                kind = PhoneRunCompletionKind.HANDOFF_OR_BLOCKED,
                title = "需要你继续操作",
                summary = trimmedSummary
                    ?: blockReason?.takeIf { it.isNotBlank() }
                    ?: "当前步骤需要你亲自完成",
                autoReturnRecommended = false,
            )
            didAction && normalizedHint != "info_query" -> PhoneRunCompletion(
                kind = PhoneRunCompletionKind.ACTION_IN_APP,
                title = "已完成",
                summary = trimmedSummary
                    ?: lastSummary?.takeIf { it.isNotBlank() }
                    ?: "已完成手机上的操作",
                autoReturnRecommended = false,
            )
            else -> PhoneRunCompletion(
                kind = PhoneRunCompletionKind.INFO_QUERY,
                title = "已完成，点此查看结果",
                summary = trimmedSummary
                    ?: lastSummary?.takeIf { it.isNotBlank() }
                    ?: "已完成信息查询，可点此返回查看结果",
                autoReturnRecommended = env.autoReturnAfterQuery(),
            )
        }
        env.showRunCompletion(completion)
    }

    fun stopActiveTask(
        reason: String = "用户主动停止",
        interrupted: Boolean = true,
    ) {
        synchronized(stateLock) {
            activeRunKey?.let { key ->
                rememberCancelledRun(key)
            }
            activeToken += 1L
            stopReason = reason
            if (interrupted) {
                approvedAppsInRun.clear()
                previousFrame = null
                ticketCache.invalidateAll()
            }
        }
        onCancelPrompts(reason)
        env.clearGuideOverlay()
        env.updateIslandStatus(
            appPackage = null,
            headline = "已停止操控",
            detail = reason,
            stepSummary = null,
        )
    }

    private fun resetRunTrackingLocked() {
        touchedPhone = false
        performedActionInApp = false
        endedWithHandoffOrBlock = false
        lastHandoffOrBlockReason = null
        lastUserFriendlySummary = null
    }

    private fun recordToolOutcomeForRun(toolName: String, output: PhoneToolOutput) {
        synchronized(stateLock) {
            if (output.errorCode == PhoneErrorCodes.RUN_CANCELLED) {
                return
            }
            val guideStatus = output.data["guideStatus"] as? String
            val guideNeedsUserContinuation = toolName == "phone_guide" &&
                guideStatus in setOf(
                    GuideWaitStatus.TIMEOUT.name,
                    GuideWaitStatus.NEED_CLARIFICATION.name,
                )
            if (output.handoff ||
                output.errorCode in HANDOFF_OR_BLOCK_ERROR_CODES ||
                guideNeedsUserContinuation
            ) {
                endedWithHandoffOrBlock = true
                lastHandoffOrBlockReason = buildFriendlyBlockReason(toolName, output)
                return
            }
            if (output.ok) {
                endedWithHandoffOrBlock = false
                lastHandoffOrBlockReason = null
                val performedAction = when (toolName) {
                    "phone_open",
                    "phone_intent",
                    "phone_tap",
                    "phone_type",
                    "phone_scroll",
                    "phone_key",
                    "phone_guide",
                    -> true
                    "phone_run" -> output.data["performedAction"] as? Boolean ?: false
                    else -> false
                }
                if (performedAction) {
                    performedActionInApp = true
                }
                lastUserFriendlySummary = buildFriendlyToolSummary(toolName, output)
            }
        }
    }

    private fun buildFriendlyBlockReason(toolName: String, output: PhoneToolOutput): String {
        val appName = output.foregroundPackage?.let { resolveFriendlyAppName(it) }
        return when (output.errorCode) {
            PhoneErrorCodes.SECURE_WINDOW_HANDOFF ->
                if (appName != null) "「$appName」当前页面受隐私保护，请亲自操作" else "当前页面受隐私保护，请亲自操作"
            PhoneErrorCodes.HANDOFF_DECLINED -> "等待你手动完成后再继续"
            PhoneErrorCodes.CONFIRMATION_DENIED -> "你已取消该敏感操作，请按需手动处理"
            PhoneErrorCodes.CONFIRMATION_TIMEOUT -> "等待操作确认超时，请亲自处理"
            PhoneErrorCodes.CONFIRMATION_CANCELLED -> "操作确认已取消"
            PhoneErrorCodes.SECRET_FIELD_BLOCKED -> "检测到密码或验证码输入框，请亲自填写"
            PhoneErrorCodes.SYSTEM_PAGE_BLOCKED -> "系统安全设置页面受保护，请亲自操作"
            PhoneErrorCodes.DENIED_PACKAGE -> "当前应用受安全策略保护，请亲自操作"
            PhoneErrorCodes.OWN_APP_BLOCKED -> "当前页面为应用自身界面，请亲自操作"
            PhoneErrorCodes.READONLY_MODE_BLOCKED -> "当前处于只读指引模式，请按指引亲自点击"
            PhoneErrorCodes.GUIDE_MODE_REQUIRES_GUIDE_TOOL -> "当前处于领航指引模式，请跟随屏幕指引亲自操作"
            PhoneErrorCodes.SCREEN_LOCKED -> "设备已锁屏，请解锁后继续"
            PhoneErrorCodes.A11Y_DISABLED,
            PhoneErrorCodes.A11Y_NOT_CONNECTED,
            -> "无障碍服务未连接，请检查权限设置"
            else -> {
                if (toolName == "phone_handoff") {
                    "当前步骤需要你亲自操作"
                } else if (toolName == "phone_guide") {
                    "请跟随屏幕指引继续完成操作"
                } else {
                    "当前步骤需要你亲自继续处理"
                }
            }
        }
    }

    private fun buildFriendlyToolSummary(toolName: String, output: PhoneToolOutput): String {
        val appName = output.foregroundPackage?.let { resolveFriendlyAppName(it) }
        return when (toolName) {
            "phone_open" -> if (appName != null) "已打开「$appName」" else "已打开目标应用"
            "phone_intent" -> "已完成页面跳转"
            "phone_tap" -> if (appName != null) "已在「$appName」中完成点击" else "已完成屏幕点击"
            "phone_type" -> if (appName != null) "已在「$appName」中完成输入" else "已完成文字输入"
            "phone_scroll" -> if (appName != null) "已在「$appName」中完成滑动" else "已完成页面滑动"
            "phone_key" -> "已执行按键操作"
            "phone_guide" -> "已完成屏幕领航指引"
            "phone_run" -> if (appName != null) "已在「$appName」中完成多步操作" else "已完成多步操作"
            "phone_collect" -> {
                val count = output.data["count"] as? Int
                if (count != null) "已采集 $count 条内容" else "已完成页面内容采集"
            }
            "phone_screen" -> if (appName != null) "已读取「$appName」屏幕信息" else "已读取当前屏幕信息"
            "phone_apps" -> "已查询本机已安装应用"
            else -> "已完成手机操作"
        }
    }

    fun recentGuideTraces(): List<GuideStepTrace> = synchronized(stateLock) {
        guideTraces.toList()
    }

    fun isBusy(): Boolean = synchronized(stateLock) {
        inFlightCount > 0 || activeRunKey != null
    }

    fun activeRunKey(): String? = synchronized(stateLock) { activeRunKey }

    private fun acquireRunToken(caller: PhoneCaller): Long? {
        synchronized(stateLock) {
            if (caller.runKey in cancelledRuns) {
                return null
            }
            if (activeRunKey != null && activeRunKey != caller.runKey) {
                if (inFlightCount > 0) {
                    return null
                }
                // Previous run finished without explicit endRun; clean state for new run.
                activeToken += 1L
                approvedAppsInRun.clear()
                previousFrame = null
                ticketCache.invalidateAll()
                resetRunTrackingLocked()
            }
            if (activeRunKey == null) {
                activeToken += 1L
                approvedAppsInRun.clear()
                previousFrame = null
                ticketCache.invalidateAll()
                resetRunTrackingLocked()
            }
            activeRunKey = caller.runKey
            stopReason = null
            inFlightCount += 1
            return activeToken
        }
    }

    private fun runRejectionOutput(caller: PhoneCaller): PhoneToolOutput {
        val (cancelled, reason) = synchronized(stateLock) {
            (caller.runKey in cancelledRuns) to stopReason
        }
        return if (cancelled) {
            PhoneToolOutput(
                ok = false,
                text = "Run '${caller.runId}' was cancelled: ${reason ?: "stopped"}.",
                errorCode = PhoneErrorCodes.RUN_CANCELLED,
            )
        } else {
            PhoneToolOutput(
                ok = false,
                text = "Another phone agent run is currently active.",
                errorCode = PhoneErrorCodes.RUN_CONFLICT,
            )
        }
    }

    private fun isTokenActive(caller: PhoneCaller, token: Long): Boolean = synchronized(stateLock) {
        activeToken == token && activeRunKey == caller.runKey && caller.runKey !in cancelledRuns
    }

    private fun checkPreconditions(
        caller: PhoneCaller,
        token: Long,
        requireUnlocked: Boolean,
        requireA11y: Boolean,
    ): PhoneToolOutput? {
        if (!isTokenActive(caller, token)) {
            val reason = synchronized(stateLock) { stopReason } ?: "cancelled"
            return PhoneToolOutput(
                ok = false,
                text = "Phone run was interrupted ($reason).",
                errorCode = PhoneErrorCodes.RUN_CANCELLED,
            )
        }
        if (!env.isEnabled()) {
            return PhoneToolOutput(
                ok = false,
                text = "Phone control is disabled in settings.",
                errorCode = PhoneErrorCodes.DISABLED,
            )
        }
        if (requireUnlocked && env.isScreenLocked()) {
            return PhoneToolOutput(
                ok = false,
                text = "Device screen is locked. Unlock the device before continuing.",
                errorCode = PhoneErrorCodes.SCREEN_LOCKED,
            )
        }
        if (requireA11y) {
            when (env.a11yState()) {
                A11yState.DISABLED -> return PhoneToolOutput(
                    ok = false,
                    text = "Accessibility service is disabled. Enable it in Android Accessibility settings.",
                    errorCode = PhoneErrorCodes.A11Y_DISABLED,
                )
                A11yState.ENABLED_NOT_CONNECTED -> return PhoneToolOutput(
                    ok = false,
                    text = "Accessibility service is enabled but not connected. Toggle it off and back on.",
                    errorCode = PhoneErrorCodes.A11Y_NOT_CONNECTED,
                )
                A11yState.CONNECTED -> Unit
            }
        }
        if (env.driver() == null) {
            return PhoneToolOutput(
                ok = false,
                text = "Phone driver is unavailable.",
                errorCode = PhoneErrorCodes.DRIVER_UNAVAILABLE,
            )
        }
        return null
    }

    private fun handleApps(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = false, requireA11y = false)?.let { return it }
        val driver = env.driver()!!
        val query = (args["query"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val apps = driver.listInstalledApps(query)
        val lines = apps.map { "${it.label} (${it.packageName})" }
        val text = if (lines.isEmpty()) {
            if (query != null) "No installed apps matched '$query'." else "No installed apps found."
        } else {
            "Installed apps (${lines.size}):\n" + lines.joinToString("\n")
        }
        return PhoneToolOutput(
            ok = true,
            text = text,
            data = mapOf(
                "apps" to apps.map { mapOf("label" to it.label, "packageName" to it.packageName) },
                "count" to apps.size,
            ),
        )
    }

    private fun handleOpen(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let { return it }
        val app = ((args["app"] ?: args["package"] ?: args["packageName"]) as? String)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        val url = ((args["url"] ?: args["uri"]) as? String)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        if ((app == null) == (url == null)) {
            return PhoneToolOutput(
                ok = false,
                text = "phone_open requires exactly one of 'app' or 'url'.",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }
        val outcome = performOpen(app, url, caller, token)
        return outcomeToToolOutput(outcome, successPrefix = outcome.detail ?: "Opened")
    }

    private fun handleIntent(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let { return it }
        checkReadOnlyBlocked("phone_intent")?.let { return it }
        val kind = (args["kind"] as? String)?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (kind.isEmpty()) {
            return PhoneToolOutput(
                ok = false,
                text = "phone_intent requires non-empty 'kind'.",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }
        val intentArgs: Map<String, Any?> = when (val nested = args["args"] ?: args["params"]) {
            is Map<*, *> -> nested.entries
                .filter { it.key is String }
                .associate { (it.key as String) to it.value }
            else -> args.filterKeys { it != "kind" }
        }

        val policies = env.policies()
        if (kind == "settings" && !policies.unlocks.systemPages) {
            return PhoneToolOutput(
                ok = false,
                text = withGuideHint(
                    "System settings intent is blocked unless systemPages unlock is enabled.",
                    PhoneErrorCodes.SYSTEM_PAGE_BLOCKED,
                ),
                errorCode = PhoneErrorCodes.SYSTEM_PAGE_BLOCKED,
                foregroundPackage = "com.android.settings",
            )
        }

        val targetPkg = ((intentArgs["package"] ?: intentArgs["packageName"]) as? String)?.trim().orEmpty()
        if (targetPkg.isNotEmpty()) {
            val verdict = safetyGate.checkPackageAccess(targetPkg, policies, env.ownPackageName)
            if (verdict is SafetyVerdict.DENY) {
                return PhoneToolOutput(
                    ok = false,
                    text = verdict.message,
                    errorCode = verdict.code,
                    foregroundPackage = targetPkg,
                )
            }
        }

        val rawUri = (intentArgs["uri"] ?: intentArgs["url"])?.toString()?.trim().orEmpty()
        val uriScheme = extractUriScheme(rawUri)
        val requestedAction = intentArgs["action"]?.toString()?.trim().orEmpty()
        val requiresConfirmation = kind in CONFIRM_INTENT_KINDS ||
            (kind in URI_INTENT_KINDS && isConfirmableUriIntent(requestedAction, uriScheme))

        val friendlyKind = friendlyIntentLabel(kind)
        val friendlyTargetApp = targetPkg.takeIf { it.isNotEmpty() }?.let { resolveFriendlyAppName(it) }

        if (requiresConfirmation) {
            val decision = try {
                env.highlightConfirmTarget(null, null)
                env.requestConfirmation(
                    request = ConfirmationRequest(
                        title = "请确认打开「$friendlyKind」",
                        summary = "即将拉起「$friendlyKind」功能，是否允许继续？",
                        packageName = targetPkg.ifEmpty { "android.intent" },
                        actionKind = "intent:$kind",
                        detail = friendlyKind,
                        targetBounds = null,
                        targetAppName = friendlyTargetApp,
                    ),
                    timeoutMs = confirmationTimeoutMs,
                )
            } finally {
                env.highlightConfirmTarget(null, null)
            }
            checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let { return it }
            confirmationFailure(decision, "「$friendlyKind」")?.let { return it }
        }

        env.updateIslandStatus(
            appPackage = targetPkg.ifEmpty { null },
            headline = "正在打开功能",
            detail = friendlyTargetApp ?: friendlyKind,
            stepSummary = null,
        )
        val result = env.driver()!!.launchIntent(kind, intentArgs)
        if (result.isFailure) {
            val err = result.exceptionOrNull()
            val errorCode = (err as? PhoneSafetyBlockException)?.code ?: PhoneErrorCodes.ACTION_FAILED
            return PhoneToolOutput(
                ok = false,
                text = if (err is PhoneSafetyBlockException) {
                    err.message
                } else {
                    "Failed to launch intent '$kind': ${err?.message ?: "error"}"
                },
                errorCode = errorCode,
                foregroundPackage = targetPkg.ifEmpty { null },
            )
        }
        val launched = result.getOrDefault(kind)
        return PhoneToolOutput(
            ok = true,
            text = "Launched intent '$kind': $launched",
            data = mapOf("kind" to kind, "result" to launched),
            foregroundPackage = targetPkg.ifEmpty { null },
        )
    }

    private fun handleScreen(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let { return it }
        val allowOcr = args["ocr"] as? Boolean
        val detail = (args["detail"] as? Boolean) ?: (args["full"] as? Boolean) ?: false
        val diff = args["diff"] as? Boolean ?: false
        val includeImage = args["image"] as? Boolean ?: false
        val drawSom = args["som"] as? Boolean ?: true

        val prev = synchronized(stateLock) { previousFrame }
        val cap = captureScreenCheckedInternal(allowOcr = allowOcr, includeDetails = detail, caller = caller, token = token)
        if (!cap.ok) {
            val baseOut = outcomeToToolOutput(cap, successPrefix = "")
            if (includeImage && cap.frame?.secureWindow == true) {
                return baseOut.copy(
                    text = "${baseOut.text}\n[secure_window_no_image: visual screenshot suppressed on FLAG_SECURE window]",
                    data = baseOut.data + ("imageSkippedReason" to "secure_window_no_image"),
                )
            }
            return baseOut
        }
        val frame = cap.frame!!
        val formatted = if (diff) {
            ScreenFormatter.formatDiff(prev, frame, detail)
        } else {
            ScreenFormatter.format(frame, detail)
        }
        synchronized(stateLock) { previousFrame = frame }
        val friendlyApp = resolveFriendlyAppName(frame.packageName)
        env.updateIslandStatus(
            appPackage = frame.packageName,
            headline = "正在查看屏幕",
            detail = "$friendlyApp · 识别到 ${frame.elements.size} 个界面元素",
            stepSummary = null,
        )

        val data = mutableMapOf<String, Any?>(
            "screenId" to frame.screenId,
            "packageName" to frame.packageName,
            "elementCount" to frame.elements.size,
            "ocrApplied" to frame.ocrApplied,
        )
        var finalText = formatted
        if (includeImage) {
            if (frame.secureWindow) {
                data["imageSkippedReason"] = "secure_window_no_image"
                finalText += "\n[secure_window_no_image: visual screenshot suppressed on FLAG_SECURE window]"
            } else {
                val screenshot = env.driver()!!.captureVisualScreenshot(
                    elements = frame.elements,
                    drawSomLabels = drawSom,
                )
                if (screenshot != null) {
                    data["imageBase64"] = screenshot.base64Jpeg
                    data["imageMime"] = screenshot.mimeType
                    data["imageWidth"] = screenshot.width
                    data["imageHeight"] = screenshot.height
                    data["somAnnotated"] = screenshot.somAnnotated
                    finalText += "\n[visual_screenshot attached: ${screenshot.width}x${screenshot.height}, som=${screenshot.somAnnotated}]"
                } else {
                    data["imageUnavailable"] = true
                    finalText += "\n[visual_screenshot unavailable]"
                }
            }
        }

        return PhoneToolOutput(
            ok = true,
            text = finalText,
            data = data,
            screenId = frame.screenId,
            foregroundPackage = frame.packageName,
        )
    }

    private fun handleTap(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let { return it }
        checkReadOnlyBlocked("phone_tap")?.let { return it }
        checkGuideModeMutationBlocked("phone_tap")?.let { return it }
        val longPress = (args["long"] as? Boolean)
            ?: (args["long_press"] as? Boolean)
            ?: (args["longPress"] as? Boolean)
            ?: false

        val screenArg = (args["screen"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val idArg = PhonePlanParser.asInt(args["id"])
        val xArg = PhonePlanParser.asInt(args["x"])
        val yArg = PhonePlanParser.asInt(args["y"])
        val onArg = args["on"]

        if (onArg != null) {
            val selector = PhonePlanParser.parseSelector(onArg).getOrElse { err ->
                return PhoneToolOutput(
                    ok = false,
                    text = "Invalid 'on' selector: ${err.message}",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            val cap = captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
            if (!cap.ok) return outcomeToToolOutput(cap, "")
            val resolved = SelectorMatcher.resolve(cap.frame!!, selector) { sid ->
                ticketCache.validate(sid, env.nowMs())
            }
            return when (resolved) {
                is SelectorResolution.NotFound -> PhoneToolOutput(
                    ok = false,
                    text = resolved.reason,
                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                    screenId = cap.frame.screenId,
                    foregroundPackage = cap.frame.packageName,
                )
                is SelectorResolution.Ambiguous -> PhoneToolOutput(
                    ok = false,
                    text = "Selector matched ${resolved.count} elements; disambiguate target.",
                    errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                    screenId = cap.frame.screenId,
                    foregroundPackage = cap.frame.packageName,
                )
                is SelectorResolution.StaleScreen -> PhoneToolOutput(
                    ok = false,
                    text = resolved.reason,
                    errorCode = resolved.code,
                )
                is SelectorResolution.Matched -> {
                    val consumeScreen = (selector as? PhoneSelector.ByScreenId)?.screen
                    val outcome = performTapElement(
                        sourceFrame = resolved.sourceFrame,
                        element = resolved.element,
                        longPress = longPress,
                        consumeScreenId = consumeScreen,
                        caller = caller,
                        token = token,
                    )
                    outcomeToToolOutput(outcome, successPrefix = outcome.detail ?: "Tapped")
                }
            }
        }

        if (screenArg == null && idArg != null) {
            val frameCap = resolveFrameForBareId(caller, token)
            if (!frameCap.ok) return outcomeToToolOutput(frameCap, "")
            val frame = frameCap.frame!!
            val element = frame.elements.firstOrNull { it.id == idArg }
                ?: return PhoneToolOutput(
                    ok = false,
                    text = "Element id=$idArg not found on screen '${frame.screenId}'.",
                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                    screenId = frame.screenId,
                    foregroundPackage = frame.packageName,
                )
            val outcome = performTapElement(
                sourceFrame = frame,
                element = element,
                longPress = longPress,
                consumeScreenId = frame.screenId,
                caller = caller,
                token = token,
            )
            return outcomeToToolOutput(outcome, successPrefix = outcome.detail ?: "Tapped")
        }

        if (screenArg == null) {
            return PhoneToolOutput(
                ok = false,
                text = "phone_tap requires either {screen, id}, {id}, {screen, x, y}, or {on}.",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }

        val validated = ticketCache.validate(screenArg, env.nowMs())
        if (validated is ScreenTicketResult.Invalid) {
            val code = if (validated.status == TicketConsumeStatus.EXPIRED) {
                PhoneErrorCodes.TICKET_EXPIRED
            } else {
                PhoneErrorCodes.STALE_SCREEN
            }
            return PhoneToolOutput(
                ok = false,
                text = validated.message,
                errorCode = code,
            )
        }
        val frame = (validated as ScreenTicketResult.Valid).frame

        if (idArg != null) {
            val element = frame.elements.firstOrNull { it.id == idArg }
                ?: return PhoneToolOutput(
                    ok = false,
                    text = "Element id=$idArg not found on screen '$screenArg'.",
                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                    screenId = frame.screenId,
                    foregroundPackage = frame.packageName,
                )
            val outcome = performTapElement(
                sourceFrame = frame,
                element = element,
                longPress = longPress,
                consumeScreenId = screenArg,
                caller = caller,
                token = token,
            )
            return outcomeToToolOutput(outcome, successPrefix = outcome.detail ?: "Tapped")
        }

        if (xArg != null && yArg != null) {
            if (xArg < 0 || yArg < 0 || xArg > frame.screenWidth || yArg > frame.screenHeight) {
                return PhoneToolOutput(
                    ok = false,
                    text = "Coordinate ($xArg, $yArg) is outside screen bounds (${frame.screenWidth}x${frame.screenHeight}).",
                    errorCode = PhoneErrorCodes.INVALID_BOUNDS,
                    screenId = frame.screenId,
                    foregroundPackage = frame.packageName,
                )
            }
            val outcome = performTapCoordinate(
                sourceFrame = frame,
                x = xArg,
                y = yArg,
                longPress = longPress,
                consumeScreenId = screenArg,
                caller = caller,
                token = token,
            )
            return outcomeToToolOutput(outcome, successPrefix = outcome.detail ?: "Tapped")
        }

        return PhoneToolOutput(
            ok = false,
            text = "phone_tap with 'screen' requires either 'id' or both 'x' and 'y'.",
            errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
        )
    }

    private fun handleType(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let { return it }
        checkReadOnlyBlocked("phone_type")?.let { return it }
        checkGuideModeMutationBlocked("phone_type")?.let { return it }
        val text = args["text"] as? String
            ?: return PhoneToolOutput(
                ok = false,
                text = "phone_type requires string 'text'.",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        val submit = args["submit"] as? Boolean ?: false
        val screenArg = (args["screen"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val idArg = PhonePlanParser.asInt(args["id"])
        val onArg = args["on"]

        var sourceFrame: ScreenFrame? = null
        var targetElement: ScreenElement? = null
        var consumeScreenId: String? = null

        if (onArg != null) {
            val selector = PhonePlanParser.parseSelector(onArg).getOrElse { err ->
                return PhoneToolOutput(
                    ok = false,
                    text = "Invalid 'on' selector: ${err.message}",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            val cap = captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
            if (!cap.ok) return outcomeToToolOutput(cap, "")
            when (val resolved = SelectorMatcher.resolve(cap.frame!!, selector) { ticketCache.validate(it, env.nowMs()) }) {
                is SelectorResolution.NotFound -> return PhoneToolOutput(
                    ok = false,
                    text = resolved.reason,
                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                    screenId = cap.frame.screenId,
                    foregroundPackage = cap.frame.packageName,
                )
                is SelectorResolution.Ambiguous -> return PhoneToolOutput(
                    ok = false,
                    text = "Type target matched ${resolved.count} elements; disambiguate.",
                    errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                    screenId = cap.frame.screenId,
                    foregroundPackage = cap.frame.packageName,
                )
                is SelectorResolution.StaleScreen -> return PhoneToolOutput(
                    ok = false,
                    text = resolved.reason,
                    errorCode = resolved.code,
                )
                is SelectorResolution.Matched -> {
                    sourceFrame = resolved.sourceFrame
                    targetElement = resolved.element
                    consumeScreenId = (selector as? PhoneSelector.ByScreenId)?.screen
                }
            }
        } else if (screenArg == null && idArg != null) {
            val frameCap = resolveFrameForBareId(caller, token)
            if (!frameCap.ok) return outcomeToToolOutput(frameCap, "")
            val frame = frameCap.frame!!
            val element = frame.elements.firstOrNull { it.id == idArg }
                ?: return PhoneToolOutput(
                    ok = false,
                    text = "Element id=$idArg not found on screen '${frame.screenId}'.",
                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                    screenId = frame.screenId,
                    foregroundPackage = frame.packageName,
                )
            sourceFrame = frame
            targetElement = element
            consumeScreenId = frame.screenId
        } else if (screenArg != null || idArg != null) {
            if (screenArg == null || idArg == null) {
                return PhoneToolOutput(
                    ok = false,
                    text = "phone_type requires both 'screen' and 'id' when targeting by screen reference.",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            val validated = ticketCache.validate(screenArg, env.nowMs())
            if (validated is ScreenTicketResult.Invalid) {
                val code = if (validated.status == TicketConsumeStatus.EXPIRED) {
                    PhoneErrorCodes.TICKET_EXPIRED
                } else {
                    PhoneErrorCodes.STALE_SCREEN
                }
                return PhoneToolOutput(ok = false, text = validated.message, errorCode = code)
            }
            val frame = (validated as ScreenTicketResult.Valid).frame
            val element = frame.elements.firstOrNull { it.id == idArg }
                ?: return PhoneToolOutput(
                    ok = false,
                    text = "Element id=$idArg not found on screen '$screenArg'.",
                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                    screenId = frame.screenId,
                    foregroundPackage = frame.packageName,
                )
            sourceFrame = frame
            targetElement = element
            consumeScreenId = screenArg
        } else {
            val cap = captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
            if (!cap.ok) return outcomeToToolOutput(cap, "")
            sourceFrame = cap.frame!!
        }

        val outcome = performType(
            sourceFrame = sourceFrame!!,
            targetElement = targetElement,
            text = text,
            submit = submit,
            consumeScreenId = consumeScreenId,
            caller = caller,
            token = token,
        )
        return outcomeToToolOutput(outcome, successPrefix = outcome.detail ?: "Typed")
    }

    private fun handleScroll(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let { return it }
        checkReadOnlyBlocked("phone_scroll")?.let { return it }
        checkGuideModeMutationBlocked("phone_scroll")?.let { return it }
        val direction = ((args["direction"] ?: args["dir"]) as? String)
            ?.trim()
            ?.lowercase(Locale.ROOT)
            .orEmpty()
        if (direction !in PhonePlanParser.VALID_DIRECTIONS) {
            return PhoneToolOutput(
                ok = false,
                text = "phone_scroll requires direction in ${PhonePlanParser.VALID_DIRECTIONS}.",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }

        val screenArg = (args["screen"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val idArg = PhonePlanParser.asInt(args["id"])
        val onArg = args["on"]

        var sourceFrame: ScreenFrame? = null
        var targetElement: ScreenElement? = null
        var consumeScreenId: String? = null

        if (onArg != null) {
            val selector = PhonePlanParser.parseSelector(onArg).getOrElse { err ->
                return PhoneToolOutput(
                    ok = false,
                    text = "Invalid 'on' selector: ${err.message}",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            val cap = captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
            if (!cap.ok) return outcomeToToolOutput(cap, "")
            when (val resolved = SelectorMatcher.resolve(cap.frame!!, selector) { ticketCache.validate(it, env.nowMs()) }) {
                is SelectorResolution.NotFound -> return PhoneToolOutput(
                    ok = false,
                    text = resolved.reason,
                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                    screenId = cap.frame.screenId,
                    foregroundPackage = cap.frame.packageName,
                )
                is SelectorResolution.Ambiguous -> return PhoneToolOutput(
                    ok = false,
                    text = "Scroll target matched ${resolved.count} elements; disambiguate.",
                    errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                    screenId = cap.frame.screenId,
                    foregroundPackage = cap.frame.packageName,
                )
                is SelectorResolution.StaleScreen -> return PhoneToolOutput(
                    ok = false,
                    text = resolved.reason,
                    errorCode = resolved.code,
                )
                is SelectorResolution.Matched -> {
                    sourceFrame = resolved.sourceFrame
                    targetElement = resolved.element
                    consumeScreenId = (selector as? PhoneSelector.ByScreenId)?.screen
                }
            }
        } else if (screenArg != null || idArg != null) {
            if (screenArg == null || idArg == null) {
                return PhoneToolOutput(
                    ok = false,
                    text = "phone_scroll requires both 'screen' and 'id' when targeting by screen reference.",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            val validated = ticketCache.validate(screenArg, env.nowMs())
            if (validated is ScreenTicketResult.Invalid) {
                val code = if (validated.status == TicketConsumeStatus.EXPIRED) {
                    PhoneErrorCodes.TICKET_EXPIRED
                } else {
                    PhoneErrorCodes.STALE_SCREEN
                }
                return PhoneToolOutput(ok = false, text = validated.message, errorCode = code)
            }
            val frame = (validated as ScreenTicketResult.Valid).frame
            val element = frame.elements.firstOrNull { it.id == idArg }
                ?: return PhoneToolOutput(
                    ok = false,
                    text = "Element id=$idArg not found on screen '$screenArg'.",
                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                    screenId = frame.screenId,
                    foregroundPackage = frame.packageName,
                )
            sourceFrame = frame
            targetElement = element
            consumeScreenId = screenArg
        } else {
            val cap = captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
            if (!cap.ok) return outcomeToToolOutput(cap, "")
            sourceFrame = cap.frame!!
        }

        val outcome = performScroll(
            sourceFrame = sourceFrame!!,
            targetElement = targetElement,
            direction = direction,
            consumeScreenId = consumeScreenId,
            caller = caller,
            token = token,
        )
        return outcomeToToolOutput(outcome, successPrefix = outcome.detail ?: "Scrolled $direction")
    }

    private fun handleKey(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let { return it }
        checkReadOnlyBlocked("phone_key")?.let { return it }
        checkGuideModeMutationBlocked("phone_key")?.let { return it }
        val key = (args["key"] as? String)?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (key !in PhonePlanParser.VALID_KEYS) {
            return PhoneToolOutput(
                ok = false,
                text = "phone_key requires 'key' in ${PhonePlanParser.VALID_KEYS}.",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }
        val outcome = performKey(key, caller, token)
        return outcomeToToolOutput(outcome, successPrefix = outcome.detail ?: "Pressed $key")
    }

    private fun handleCollect(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let { return it }
        checkReadOnlyBlocked("phone_collect")?.let { return it }
        val on = if (args.containsKey("on") && args["on"] != null) {
            PhonePlanParser.parseSelector(args["on"]).getOrElse { err ->
                return PhoneToolOutput(
                    ok = false,
                    text = "Invalid 'on' selector: ${err.message}",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
        } else {
            null
        }
        val rawPages = args["max_pages"] ?: args["maxPages"]
        val maxPages = if (rawPages != null) {
            val parsed = PhonePlanParser.asInt(rawPages)
            if (parsed == null || parsed <= 0) {
                return PhoneToolOutput(
                    ok = false,
                    text = "phone_collect 'max_pages' must be a positive integer.",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            parsed.coerceAtMost(PhonePlanParser.MAX_COLLECT_PAGES)
        } else {
            PhonePlanParser.DEFAULT_COLLECT_MAX_PAGES
        }
        val direction = ((args["direction"] ?: args["dir"]) as? String)
            ?.trim()
            ?.lowercase(Locale.ROOT)
            ?: "down"
        if (direction !in PhonePlanParser.VALID_DIRECTIONS) {
            return PhoneToolOutput(
                ok = false,
                text = "phone_collect 'direction' must be in ${PhonePlanParser.VALID_DIRECTIONS}.",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }
        val until = if (args.containsKey("until") && args["until"] != null) {
            PhonePlanParser.parseCondition(args["until"]).getOrElse { err ->
                return PhoneToolOutput(
                    ok = false,
                    text = "Invalid 'until' condition: ${err.message}",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
        } else {
            val stopOnText = ((args["stop_on_text"] ?: args["stopOnText"]) as? String)
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
            stopOnText?.let { PhoneCondition.Exists(PhoneSelector.ByQuery(text = it)) }
        }

        val outcome = performCollect(on, maxPages, direction, until, caller, token)
        if (!outcome.ok) return outcomeToToolOutput(outcome, "")
        val items = outcome.collectedItems
        val screenPart = outcome.frame?.let { "\n\n" + ScreenFormatter.format(it, detail = false) }.orEmpty()
        val header = "Collected ${items.size} item(s):\n" + items.joinToString("\n") { "- $it" }
        return PhoneToolOutput(
            ok = true,
            text = header + screenPart,
            data = mapOf(
                "items" to items,
                "count" to items.size,
                "screenId" to outcome.frame?.screenId,
            ),
            screenId = outcome.frame?.screenId,
            foregroundPackage = outcome.frame?.packageName,
        )
    }

    private fun handleRun(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
        collectedInterjections: MutableList<String>,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let { return it }
        checkGuideModeMutationBlocked("phone_run")?.let { return it }

        val rawSteps = args["steps"] as? List<*>
        if (rawSteps != null && hasDeclarativePlanShorthand(rawSteps)) {
            return handleDeclarativeRun(rawSteps, caller, token, collectedInterjections)
        }

        val plan = PhonePlanParser.parse(args).getOrElse { err ->
            return PhoneToolOutput(
                ok = false,
                text = "Invalid plan: ${err.message}",
                errorCode = PhoneErrorCodes.PLAN_INVALID,
            )
        }

        if (env.operationMode() == PhoneOperationMode.GUIDE_READONLY) {
            val mutatingStep = plan.steps.firstOrNull { step ->
                step is PhonePlanStep.Tap ||
                    step is PhonePlanStep.Type ||
                    step is PhonePlanStep.Scroll ||
                    step is PhonePlanStep.Key ||
                    step is PhonePlanStep.Collect
            }
            if (mutatingStep != null) {
                return checkReadOnlyBlocked("phone_run:${mutatingStep.actionName}")!!
            }
        }

        val host = buildPlanExecutionHost(caller, token, collectedInterjections)
        val interpreter = PhonePlanInterpreter(host = host, pollIntervalMs = planPollIntervalMs)
        val result = interpreter.execute(plan)
        return formatPlanExecutionOutput(plan.steps.size, result)
    }

    private fun hasDeclarativePlanShorthand(rawSteps: List<*>): Boolean {
        return rawSteps.any { step ->
            val map = step as? Map<*, *> ?: return@any false
            val action = ((map["do"] ?: map["action"] ?: map["type"] ?: map["op"]) as? String)
                ?.trim()
                ?.lowercase(Locale.ROOT)
            val isBareIdStep = action in setOf("tap", "type", "scroll") &&
                !map.containsKey("on") &&
                PhonePlanParser.asInt(map["id"]) != null
            val isDelayWaitStep = action == "wait" &&
                !map.containsKey("until") &&
                PhonePlanParser.asLong(map["ms"] ?: map["duration_ms"] ?: map["delay_ms"]) != null
            isBareIdStep || isDelayWaitStep
        }
    }

    private fun handleDeclarativeRun(
        rawSteps: List<*>,
        caller: PhoneCaller,
        token: Long,
        collectedInterjections: MutableList<String>,
    ): PhoneToolOutput {
        if (rawSteps.isEmpty() || rawSteps.size > PhonePlanParser.MAX_STEPS) {
            return PhoneToolOutput(
                ok = false,
                text = "Invalid plan: steps must contain 1..${PhonePlanParser.MAX_STEPS} items.",
                errorCode = PhoneErrorCodes.PLAN_INVALID,
            )
        }
        val host = buildPlanExecutionHost(caller, token, collectedInterjections)
        val interpreter = PhonePlanInterpreter(host = host, pollIntervalMs = planPollIntervalMs)
        val allLogs = mutableListOf<StepExecutionLog>()
        val allCollected = mutableListOf<String>()
        var lastFrame: ScreenFrame? = null
        var overallOk = true
        var overallErrorCode: String? = null
        var overallErrorMessage: String? = null
        var overallHandoff = false
        var overallInterjected = false

        for ((index, rawStep) in rawSteps.withIndex()) {
            val map = rawStep as? Map<*, *> ?: return PhoneToolOutput(
                ok = false,
                text = "Invalid plan: Step #$index must be an object.",
                errorCode = PhoneErrorCodes.PLAN_INVALID,
            )
            val action = ((map["do"] ?: map["action"] ?: map["type"] ?: map["op"]) as? String)
                ?.trim()
                ?.lowercase(Locale.ROOT)
            if (env.operationMode() == PhoneOperationMode.GUIDE_READONLY &&
                action in setOf("tap", "type", "scroll", "key", "collect")
            ) {
                return checkReadOnlyBlocked("phone_run:$action")!!
            }

            if (index > 0 && host.consumeMidPlanInterjections().isNotEmpty()) {
                overallInterjected = true
                break
            }

            val delayMs = if (action == "wait" && !map.containsKey("until")) {
                PhonePlanParser.asLong(map["ms"] ?: map["duration_ms"] ?: map["delay_ms"])
            } else {
                null
            }
            if (delayMs != null) {
                if (delayMs < 0L) {
                    return PhoneToolOutput(
                        ok = false,
                        text = "Invalid plan: Step #$index wait 'ms' must be >= 0.",
                        errorCode = PhoneErrorCodes.PLAN_INVALID,
                    )
                }
                val preFail = checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)
                if (preFail != null) {
                    overallOk = false
                    overallErrorCode = preFail.errorCode
                    overallErrorMessage = preFail.text
                    overallHandoff = preFail.handoff
                    break
                }
                host.reportStepProgress(index + 1, rawSteps.size, "wait", lastFrame?.packageName)
                val boundedMs = delayMs.coerceAtMost(PhonePlanParser.MAX_TIMEOUT_MS)
                env.sleepMs(boundedMs)
                val postFail = checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)
                if (postFail != null) {
                    overallOk = false
                    overallErrorCode = postFail.errorCode
                    overallErrorMessage = postFail.text
                    overallHandoff = postFail.handoff
                    break
                }
                allLogs.add(
                    StepExecutionLog(
                        index = index,
                        action = "wait",
                        status = "ok",
                        detail = "waited ${boundedMs}ms",
                    ),
                )
                continue
            }

            val normalizedStep: Map<*, *> = if (action in setOf("tap", "type", "scroll") &&
                !map.containsKey("on") &&
                PhonePlanParser.asInt(map["id"]) != null
            ) {
                val explicitScreen = (map["screen"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                val targetScreenId = if (explicitScreen != null) {
                    explicitScreen
                } else {
                    val frameCap = resolveFrameForBareId(caller, token)
                    if (!frameCap.ok) {
                        overallOk = false
                        overallErrorCode = frameCap.errorCode
                        overallErrorMessage = frameCap.errorMessage
                        overallHandoff = frameCap.handoff
                        lastFrame = frameCap.frame ?: lastFrame
                        break
                    }
                    frameCap.frame!!.screenId
                }
                LinkedHashMap<Any?, Any?>(map).apply {
                    put("on", mapOf("screen" to targetScreenId, "id" to PhonePlanParser.asInt(map["id"])!!))
                }
            } else {
                map
            }

            val singlePlan = PhonePlanParser.parse(mapOf("steps" to listOf(normalizedStep))).getOrElse { err ->
                return PhoneToolOutput(
                    ok = false,
                    text = "Invalid plan: ${err.message}",
                    errorCode = PhoneErrorCodes.PLAN_INVALID,
                )
            }
            val res = interpreter.execute(singlePlan)
            for (log in res.steps) {
                allLogs.add(log.copy(index = index))
            }
            allCollected.addAll(res.collectedItems)
            if (res.lastFrame != null) lastFrame = res.lastFrame
            if (res.interjected) {
                overallInterjected = true
                break
            }
            if (!res.ok) {
                overallOk = false
                overallErrorCode = res.errorCode
                overallErrorMessage = res.errorMessage
                overallHandoff = res.handoff
                break
            }
        }

        val combined = PlanExecutionResult(
            ok = overallOk,
            steps = allLogs,
            collectedItems = allCollected,
            lastFrame = lastFrame,
            errorCode = overallErrorCode,
            errorMessage = overallErrorMessage,
            handoff = overallHandoff,
            interjected = overallInterjected,
        )
        return formatPlanExecutionOutput(rawSteps.size, combined)
    }

    private fun buildPlanExecutionHost(
        caller: PhoneCaller,
        token: Long,
        collectedInterjections: MutableList<String>,
    ): PlanExecutionHost = object : PlanExecutionHost {
        override fun env(): PhoneEnv = this@PhoneCore.env
        override fun safetyGate(): PhoneSafetyGate = this@PhoneCore.safetyGate

        override fun checkActive(): HostOpOutcome? {
            val failure = checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)
                ?: return null
            return HostOpOutcome(
                ok = false,
                errorCode = failure.errorCode,
                errorMessage = failure.text,
                handoff = failure.handoff,
            )
        }

        override fun captureScreenChecked(allowOcr: Boolean?, includeDetails: Boolean): HostOpOutcome =
            captureScreenCheckedInternal(allowOcr, includeDetails, caller, token)

        override fun lookupScreen(screenId: String): ScreenTicketResult =
            ticketCache.validate(screenId, env.nowMs())

        override fun executeOpen(app: String?, url: String?): HostOpOutcome =
            performOpen(app, url, caller, token)

        override fun executeTapElement(
            sourceFrame: ScreenFrame,
            element: ScreenElement,
            longPress: Boolean,
            consumeScreenId: String?,
        ): HostOpOutcome = performTapElement(sourceFrame, element, longPress, consumeScreenId, caller, token)

        override fun executeType(
            sourceFrame: ScreenFrame,
            targetElement: ScreenElement?,
            text: String,
            submit: Boolean,
            consumeScreenId: String?,
        ): HostOpOutcome = performType(sourceFrame, targetElement, text, submit, consumeScreenId, caller, token)

        override fun executeScroll(
            sourceFrame: ScreenFrame,
            targetElement: ScreenElement?,
            direction: String,
            consumeScreenId: String?,
        ): HostOpOutcome = performScroll(sourceFrame, targetElement, direction, consumeScreenId, caller, token)

        override fun executeKey(key: String): HostOpOutcome =
            performKey(key, caller, token)

        override fun executeCollect(
            on: PhoneSelector?,
            maxPages: Int,
            direction: String,
            until: PhoneCondition?,
        ): HostOpOutcome = performCollect(on, maxPages, direction, until, caller, token)

        override fun tapBenignDismiss(element: ScreenElement): Boolean {
            if (env.operationMode() == PhoneOperationMode.GUIDE_READONLY) return false
            if (!isTokenActive(caller, token) || env.isScreenLocked()) return false
            if (env.operationMode() == PhoneOperationMode.AUTO && element.bounds.isValid) {
                env.showAiActionIndicator(
                    x = element.bounds.centerX,
                    y = element.bounds.centerY,
                    label = "跳过弹窗",
                )
            }
            return env.driver()?.tapNode(element, longPress = false)?.isSuccess == true
        }

        override fun consumeMidPlanInterjections(): List<String> {
            val pending = env.consumeInterjections()
            if (pending.isNotEmpty()) {
                collectedInterjections.addAll(pending)
            }
            return pending
        }

        override fun reportStepProgress(stepIndex: Int, totalSteps: Int, action: String, pkg: String?) {
            env.updateIslandStatus(
                appPackage = pkg,
                headline = "正在执行步骤",
                detail = "第 $stepIndex/$totalSteps 步：${friendlyActionName(action)}",
                stepSummary = "$stepIndex/$totalSteps",
            )
        }
    }

    private fun formatPlanExecutionOutput(
        totalSteps: Int,
        result: PlanExecutionResult,
    ): PhoneToolOutput {
        val stepSummaryLines = result.steps.map { log ->
            val extra = buildString {
                if (log.detail != null) append(" - ").append(log.detail)
                if (log.autoDismissCount > 0) append(" (autoDismiss=").append(log.autoDismissCount).append(')')
            }
            "  ${log.index + 1}. [${log.status}] ${log.action}$extra"
        }

        val textBuilder = StringBuilder()
        if (result.interjected) {
            textBuilder.append("Plan paused after ${result.steps.size}/$totalSteps step(s) due to user interjection.")
        } else if (result.ok) {
            textBuilder.append("Plan completed (${result.steps.size}/$totalSteps steps).")
        } else {
            textBuilder.append("Plan stopped at step ${result.steps.size}/$totalSteps: ${result.errorMessage ?: result.errorCode}")
        }
        if (stepSummaryLines.isNotEmpty()) {
            textBuilder.append("\nSteps:\n").append(stepSummaryLines.joinToString("\n"))
        }
        if (result.collectedItems.isNotEmpty()) {
            textBuilder.append("\nCollected (${result.collectedItems.size}):\n")
            textBuilder.append(result.collectedItems.joinToString("\n") { "- $it" })
        }
        if (result.lastFrame != null) {
            synchronized(stateLock) { previousFrame = result.lastFrame }
            textBuilder.append("\n\n").append(ScreenFormatter.format(result.lastFrame, detail = false))
        }

        val finalText = if (!result.ok) {
            withGuideHint(textBuilder.toString(), result.errorCode)
        } else {
            textBuilder.toString()
        }

        val performedAction = result.steps.any { stepLog ->
            stepLog.status == "ok" && stepLog.action in setOf("open", "tap", "type", "scroll", "key")
        }

        return PhoneToolOutput(
            ok = result.ok,
            text = finalText,
            data = mapOf(
                "steps" to result.steps.map { it.toMap() },
                "collectedItems" to result.collectedItems,
                "interjected" to result.interjected,
                "performedAction" to performedAction,
            ),
            errorCode = result.errorCode,
            handoff = result.handoff,
            screenId = result.lastFrame?.screenId,
            foregroundPackage = result.lastFrame?.packageName,
        )
    }

    private fun handleHandoff(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let { return it }
        val reason = (args["reason"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            ?: "需要你手动完成当前步骤"
        val pkg = ((args["package"] ?: args["packageName"]) as? String)?.trim()?.takeIf { it.isNotEmpty() }

        env.updateIslandStatus(
            appPackage = pkg,
            headline = "等待你手动操作",
            detail = reason,
            stepSummary = "请接管",
        )
        val handoffResult = env.requestHandoff(reason, pkg)

        // Re-check cancellation & lock right after handoff completes.
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let { return it }

        if (!handoffResult.resumed) {
            return PhoneToolOutput(
                ok = false,
                text = "User did not resume handoff: ${handoffResult.reason}",
                data = mapOf("resumed" to false, "reason" to handoffResult.reason),
                errorCode = PhoneErrorCodes.HANDOFF_DECLINED,
                handoff = true,
                foregroundPackage = pkg,
            )
        }

        val freshCap = if (env.a11yState() == A11yState.CONNECTED) {
            captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
        } else {
            null
        }
        val frame = freshCap?.takeIf { it.ok }?.frame
        if (frame != null) {
            synchronized(stateLock) { previousFrame = frame }
        }
        val screenPart = frame?.let { "\n\n" + ScreenFormatter.format(it, detail = false) }.orEmpty()
        return PhoneToolOutput(
            ok = true,
            text = "User completed handoff (${handoffResult.reason}).$screenPart",
            data = mapOf("resumed" to true, "reason" to handoffResult.reason),
            handoff = true,
            screenId = frame?.screenId,
            foregroundPackage = frame?.packageName ?: pkg,
        )
    }

    private fun handleGuide(
        args: Map<String, Any?>,
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let { return it }

        val instruction = (args["instruction"] as? String)?.trim().orEmpty()
        if (instruction.isEmpty()) {
            return PhoneToolOutput(
                ok = false,
                text = "phone_guide requires a non-empty 'instruction'.",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }

        val style = if (args.containsKey("style") && args["style"] != null) {
            val rawStyle = (args["style"] as? String)?.trim().orEmpty()
            if (rawStyle.isEmpty()) {
                return PhoneToolOutput(
                    ok = false,
                    text = "phone_guide 'style' must be 'highlight' or 'spotlight'.",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            GuideStyle.fromWire(rawStyle)
        } else {
            env.guideStyle()
        }

        val speakText = if (args.containsKey("speak")) {
            (args["speak"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        } else if (env.ttsEnabled()) {
            instruction
        } else {
            null
        }

        val stepLabel = ((args["step_label"] ?: args["stepLabel"]) as? String)?.trim()?.takeIf { it.isNotEmpty() }

        val scrollHint = ((args["scroll_hint"] ?: args["scrollHint"]) as? String)
            ?.trim()
            ?.lowercase(Locale.ROOT)
            ?.takeIf { it.isNotEmpty() }
        if (scrollHint != null && scrollHint !in PhonePlanParser.VALID_DIRECTIONS) {
            return PhoneToolOutput(
                ok = false,
                text = "phone_guide 'scroll_hint' must be in ${PhonePlanParser.VALID_DIRECTIONS}.",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }

        val scrollTargetKeywords = parseStringList(
            args["scroll_target_keywords"] ?: args["scrollTargetKeywords"],
        ).getOrElse { err ->
            return PhoneToolOutput(
                ok = false,
                text = "Invalid 'scroll_target_keywords': ${err.message}",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }

        val waitForUser = (args["wait_for_user"] as? Boolean)
            ?: (args["waitForUser"] as? Boolean)
            ?: true

        val rawTimeout = args["timeout_ms"] ?: args["timeoutMs"]
        val timeoutMs = if (rawTimeout != null) {
            val parsed = PhonePlanParser.asLong(rawTimeout)
            if (parsed == null || parsed <= 0L) {
                return PhoneToolOutput(
                    ok = false,
                    text = "phone_guide 'timeout_ms' must be a positive integer.",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            parsed.coerceAtMost(MAX_GUIDE_TIMEOUT_MS)
        } else {
            DEFAULT_GUIDE_TIMEOUT_MS
        }

        val screenArg = (args["screen"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val idArg = PhonePlanParser.asInt(args["id"] ?: args["target_id"] ?: args["targetId"])
        val onArg = args["on"]

        var sourceFrame: ScreenFrame? = null
        var targetElement: ScreenElement? = null
        var consumeScreenId: String? = null
        var secureWindowDetected = false

        if (onArg != null) {
            val selector = PhonePlanParser.parseSelector(onArg).getOrElse { err ->
                return PhoneToolOutput(
                    ok = false,
                    text = "Invalid 'on' selector: ${err.message}",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            val cap = captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
            if (!cap.ok) return outcomeToToolOutput(cap, "")
            when (val resolved = SelectorMatcher.resolve(cap.frame!!, selector) { ticketCache.validate(it, env.nowMs()) }) {
                is SelectorResolution.NotFound -> return PhoneToolOutput(
                    ok = false,
                    text = resolved.reason,
                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                    screenId = cap.frame.screenId,
                    foregroundPackage = cap.frame.packageName,
                )
                is SelectorResolution.Ambiguous -> return PhoneToolOutput(
                    ok = false,
                    text = "Guide target matched ${resolved.count} elements; disambiguate target.",
                    errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                    screenId = cap.frame.screenId,
                    foregroundPackage = cap.frame.packageName,
                )
                is SelectorResolution.StaleScreen -> return PhoneToolOutput(
                    ok = false,
                    text = resolved.reason,
                    errorCode = resolved.code,
                )
                is SelectorResolution.Matched -> {
                    sourceFrame = resolved.sourceFrame
                    targetElement = resolved.element
                    consumeScreenId = (selector as? PhoneSelector.ByScreenId)?.screen
                }
            }
        } else if (screenArg == null && idArg != null) {
            if (env.a11yState() == A11yState.CONNECTED) {
                val frameCap = resolveFrameForBareId(caller, token)
                if (frameCap.ok && frameCap.frame != null) {
                    sourceFrame = frameCap.frame
                    targetElement = frameCap.frame.elements.firstOrNull { it.id == idArg }
                    if (targetElement != null) {
                        consumeScreenId = frameCap.frame.screenId
                    }
                } else if (frameCap.errorCode == PhoneErrorCodes.DENIED_PACKAGE ||
                    frameCap.errorCode == PhoneErrorCodes.RUN_CANCELLED
                ) {
                    return outcomeToToolOutput(frameCap, "")
                } else if (frameCap.errorCode == PhoneErrorCodes.SECURE_WINDOW_HANDOFF) {
                    secureWindowDetected = true
                }
            }
        } else if (screenArg != null || idArg != null) {
            if (screenArg == null) {
                return PhoneToolOutput(
                    ok = false,
                    text = "phone_guide requires 'screen' when specifying 'id'.",
                    errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
                )
            }
            val validated = ticketCache.validate(screenArg, env.nowMs())
            if (validated is ScreenTicketResult.Invalid) {
                val code = if (validated.status == TicketConsumeStatus.EXPIRED) {
                    PhoneErrorCodes.TICKET_EXPIRED
                } else {
                    PhoneErrorCodes.STALE_SCREEN
                }
                return PhoneToolOutput(ok = false, text = validated.message, errorCode = code)
            }
            val frame = (validated as ScreenTicketResult.Valid).frame
            sourceFrame = frame
            if (idArg != null) {
                val element = frame.elements.firstOrNull { it.id == idArg }
                    ?: return PhoneToolOutput(
                        ok = false,
                        text = "Element id=$idArg not found on screen '$screenArg'.",
                        errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                        screenId = frame.screenId,
                        foregroundPackage = frame.packageName,
                    )
                targetElement = element
                consumeScreenId = screenArg
            }
        } else if (env.a11yState() == A11yState.CONNECTED) {
            val cap = captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
            if (cap.ok) {
                sourceFrame = cap.frame
            } else if (cap.errorCode == PhoneErrorCodes.DENIED_PACKAGE || cap.errorCode == PhoneErrorCodes.RUN_CANCELLED) {
                return outcomeToToolOutput(cap, "")
            } else if (cap.errorCode == PhoneErrorCodes.SECURE_WINDOW_HANDOFF) {
                secureWindowDetected = true
            }
        }

        val annotations = parseGuideAnnotations(args["annotations"], sourceFrame).getOrElse { err ->
            return PhoneToolOutput(
                ok = false,
                text = "Invalid 'annotations': ${err.message}",
                errorCode = PhoneErrorCodes.INVALID_ARGUMENT,
            )
        }

        val mode = env.operationMode()
        val allowDelegateStep = mode != PhoneOperationMode.GUIDE_READONLY &&
            !secureWindowDetected &&
            (sourceFrame == null || !safetyGate.isHighRiskForDelegation(
                frame = sourceFrame,
                targetElement = targetElement,
                policies = env.policies(),
                ownPackage = env.ownPackageName,
            ))

        val spec = GuideStepSpec(
            instruction = instruction,
            speakText = speakText,
            stepLabel = stepLabel,
            style = style,
            targetElement = targetElement,
            annotations = annotations,
            scrollHint = scrollHint,
            scrollTargetKeywords = scrollTargetKeywords,
            waitForUser = waitForUser,
            timeoutMs = timeoutMs,
            allowDelegateStep = allowDelegateStep,
        )

        val startedAtMs = env.nowMs()
        env.updateIslandStatus(
            appPackage = sourceFrame?.packageName,
            headline = if (stepLabel != null) "领航指引 $stepLabel" else "领航指引",
            detail = instruction,
            stepSummary = stepLabel ?: "指引",
        )

        val waitResult = env.showGuideStep(spec, sourceFrame)

        if (!isTokenActive(caller, token)) {
            recordGuideTrace(
                startedAtMs = startedAtMs,
                frame = sourceFrame,
                targetElement = targetElement,
                mode = mode,
                instruction = instruction,
                outcome = "CANCELLED",
            )
            val reason = synchronized(stateLock) { stopReason } ?: "cancelled"
            return PhoneToolOutput(
                ok = false,
                text = "Phone run was interrupted ($reason).",
                data = mapOf("guideStatus" to GuideWaitStatus.CANCELLED.name),
                errorCode = PhoneErrorCodes.RUN_CANCELLED,
            )
        }

        return when (waitResult.status) {
            GuideWaitStatus.USER_ACTED,
            GuideWaitStatus.TARGET_REVEALED,
            -> {
                env.showThinkingStatus("已操作，正在分析下一步…")
                val freshCap = if (env.a11yState() == A11yState.CONNECTED) {
                    captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
                } else {
                    null
                }
                val freshFrame = freshCap?.takeIf { it.ok }?.frame
                val prev = synchronized(stateLock) { previousFrame }
                val screenPart = if (freshFrame != null) {
                    synchronized(stateLock) { previousFrame = freshFrame }
                    "\n\n" + ScreenFormatter.formatDiff(prev, freshFrame, detail = false)
                } else {
                    ""
                }
                recordGuideTrace(
                    startedAtMs = startedAtMs,
                    frame = freshFrame ?: sourceFrame,
                    targetElement = waitResult.matchedElement ?: targetElement,
                    mode = mode,
                    instruction = instruction,
                    outcome = waitResult.status.name,
                )
                val summary = if (waitResult.status == GuideWaitStatus.TARGET_REVEALED) {
                    val matchedDesc = waitResult.matchedElement?.let {
                        " [${it.id}] ${ScreenFormatter.safeDisplayText(it)}"
                    }.orEmpty()
                    val detailPart = waitResult.detail.takeIf { it.isNotBlank() }?.let { " ($it)" }.orEmpty()
                    "Scroll target revealed$matchedDesc$detailPart."
                } else {
                    val detailPart = waitResult.detail.takeIf { it.isNotBlank() }?.let { " ($it)" }.orEmpty()
                    "User completed guided step$detailPart."
                }
                PhoneToolOutput(
                    ok = true,
                    text = summary + screenPart,
                    data = buildMap {
                        put("guideStatus", waitResult.status.name)
                        if (waitResult.detail.isNotBlank()) put("detail", waitResult.detail)
                        if (waitResult.matchedElement != null) {
                            put("matchedElementId", waitResult.matchedElement.id)
                            put("matchedElementText", ScreenFormatter.safeDisplayText(waitResult.matchedElement))
                        }
                        if (freshFrame != null) {
                            put("screenId", freshFrame.screenId)
                            put("packageName", freshFrame.packageName)
                        }
                    },
                    screenId = freshFrame?.screenId ?: sourceFrame?.screenId,
                    foregroundPackage = freshFrame?.packageName ?: sourceFrame?.packageName,
                )
            }

            GuideWaitStatus.DELEGATE_STEP -> {
                if (env.operationMode() == PhoneOperationMode.GUIDE_READONLY) {
                    recordGuideTrace(
                        startedAtMs = startedAtMs,
                        frame = sourceFrame,
                        targetElement = targetElement,
                        mode = env.operationMode(),
                        instruction = instruction,
                        outcome = "DELEGATE_BLOCKED_READONLY",
                    )
                    return PhoneToolOutput(
                        ok = false,
                        text = "Delegated tap is blocked in read-only guide mode (${PhoneOperationMode.GUIDE_READONLY.wire}). " +
                            "The user must perform this action manually.",
                        data = mapOf("guideStatus" to GuideWaitStatus.DELEGATE_STEP.name),
                        errorCode = PhoneErrorCodes.READONLY_MODE_BLOCKED,
                        screenId = sourceFrame?.screenId,
                        foregroundPackage = sourceFrame?.packageName,
                    )
                }
                if (!allowDelegateStep) {
                    recordGuideTrace(
                        startedAtMs = startedAtMs,
                        frame = sourceFrame,
                        targetElement = targetElement,
                        mode = env.operationMode(),
                        instruction = instruction,
                        outcome = "DELEGATE_BLOCKED_SAFETY",
                    )
                    return PhoneToolOutput(
                        ok = false,
                        text = "Delegated step is not allowed on a high-risk, secret, or system page. Please complete this step manually.",
                        data = mapOf("guideStatus" to GuideWaitStatus.DELEGATE_STEP.name),
                        errorCode = PhoneErrorCodes.ACTION_FAILED,
                        screenId = sourceFrame?.screenId,
                        foregroundPackage = sourceFrame?.packageName,
                    )
                }
                if (targetElement != null && sourceFrame != null) {
                    val tapOutcome = performTapElement(
                        sourceFrame = sourceFrame,
                        element = targetElement,
                        longPress = false,
                        consumeScreenId = consumeScreenId,
                        caller = caller,
                        token = token,
                    )
                    if (tapOutcome.ok) {
                        env.showThinkingStatus("已代点，正在分析下一步…")
                    }
                    recordGuideTrace(
                        startedAtMs = startedAtMs,
                        frame = tapOutcome.frame ?: sourceFrame,
                        targetElement = targetElement,
                        mode = env.operationMode(),
                        instruction = instruction,
                        outcome = if (tapOutcome.ok) "DELEGATE_TAPPED" else "DELEGATE_FAILED_${tapOutcome.errorCode ?: "ERR"}",
                    )
                    val out = outcomeToToolOutput(
                        tapOutcome,
                        successPrefix = "User delegated step; ${tapOutcome.detail ?: "tapped target"}",
                    )
                    return out.copy(
                        data = out.data + mapOf(
                            "guideStatus" to GuideWaitStatus.DELEGATE_STEP.name,
                            "delegated" to tapOutcome.ok,
                        ),
                    )
                }
                val freshCap = if (env.a11yState() == A11yState.CONNECTED) {
                    captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
                } else {
                    null
                }
                val freshFrame = freshCap?.takeIf { it.ok }?.frame
                val screenPart = freshFrame?.let { "\n\n" + ScreenFormatter.format(it, detail = false) }.orEmpty()
                recordGuideTrace(
                    startedAtMs = startedAtMs,
                    frame = freshFrame ?: sourceFrame,
                    targetElement = null,
                    mode = env.operationMode(),
                    instruction = instruction,
                    outcome = "DELEGATE_REQUESTED",
                )
                PhoneToolOutput(
                    ok = true,
                    text = "User requested agent to perform this step (delegate_requested).$screenPart",
                    data = buildMap {
                        put("guideStatus", GuideWaitStatus.DELEGATE_STEP.name)
                        put("delegateRequested", true)
                        if (waitResult.detail.isNotBlank()) put("detail", waitResult.detail)
                        if (freshFrame != null) put("screenId", freshFrame.screenId)
                    },
                    screenId = freshFrame?.screenId ?: sourceFrame?.screenId,
                    foregroundPackage = freshFrame?.packageName ?: sourceFrame?.packageName,
                )
            }

            GuideWaitStatus.NON_BLOCKING -> {
                recordGuideTrace(
                    startedAtMs = startedAtMs,
                    frame = sourceFrame,
                    targetElement = targetElement,
                    mode = mode,
                    instruction = instruction,
                    outcome = GuideWaitStatus.NON_BLOCKING.name,
                )
                PhoneToolOutput(
                    ok = true,
                    text = "Guide overlay displayed (non-blocking): $instruction",
                    data = buildMap {
                        put("guideStatus", GuideWaitStatus.NON_BLOCKING.name)
                        if (waitResult.detail.isNotBlank()) put("detail", waitResult.detail)
                    },
                    screenId = sourceFrame?.screenId,
                    foregroundPackage = sourceFrame?.packageName,
                )
            }

            GuideWaitStatus.NEED_CLARIFICATION,
            GuideWaitStatus.SWITCH_TO_AUTO,
            GuideWaitStatus.SWITCH_TO_GUIDE,
            GuideWaitStatus.TIMEOUT,
            -> {
                if (waitResult.status != GuideWaitStatus.TIMEOUT) {
                    env.showThinkingStatus("已收到指令，正在调整…")
                }
                val freshFrame = if (waitResult.status == GuideWaitStatus.TIMEOUT && env.a11yState() == A11yState.CONNECTED) {
                    captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
                        .takeIf { it.ok }
                        ?.frame
                } else {
                    null
                }
                val screenPart = freshFrame?.let { "\n\n" + ScreenFormatter.format(it, detail = false) }.orEmpty()
                recordGuideTrace(
                    startedAtMs = startedAtMs,
                    frame = freshFrame ?: sourceFrame,
                    targetElement = targetElement,
                    mode = mode,
                    instruction = instruction,
                    outcome = waitResult.status.name,
                )
                val statusMessage = when (waitResult.status) {
                    GuideWaitStatus.NEED_CLARIFICATION ->
                        "User requested clarification on this guided step"
                    GuideWaitStatus.SWITCH_TO_AUTO ->
                        "User requested switching to automatic mode (auto)"
                    GuideWaitStatus.SWITCH_TO_GUIDE ->
                        "User requested switching to guided mode (guide)"
                    GuideWaitStatus.TIMEOUT ->
                        "Timed out waiting for user action on guided step"
                    else -> waitResult.status.name
                }
                val detailSuffix = waitResult.detail.takeIf { it.isNotBlank() }?.let { ": $it" }.orEmpty()
                PhoneToolOutput(
                    ok = true,
                    text = "$statusMessage$detailSuffix.$screenPart",
                    data = buildMap {
                        put("guideStatus", waitResult.status.name)
                        if (waitResult.detail.isNotBlank()) put("detail", waitResult.detail)
                        if (freshFrame != null) put("screenId", freshFrame.screenId)
                    },
                    screenId = freshFrame?.screenId ?: sourceFrame?.screenId,
                    foregroundPackage = freshFrame?.packageName ?: sourceFrame?.packageName,
                )
            }

            GuideWaitStatus.CANCELLED -> {
                recordGuideTrace(
                    startedAtMs = startedAtMs,
                    frame = sourceFrame,
                    targetElement = targetElement,
                    mode = mode,
                    instruction = instruction,
                    outcome = GuideWaitStatus.CANCELLED.name,
                )
                PhoneToolOutput(
                    ok = false,
                    text = "Guided step was cancelled${waitResult.detail.takeIf { it.isNotBlank() }?.let { ": $it" }.orEmpty()}.",
                    data = buildMap {
                        put("guideStatus", GuideWaitStatus.CANCELLED.name)
                        if (waitResult.detail.isNotBlank()) put("detail", waitResult.detail)
                    },
                    errorCode = PhoneErrorCodes.RUN_CANCELLED,
                    screenId = sourceFrame?.screenId,
                    foregroundPackage = sourceFrame?.packageName,
                )
            }

            GuideWaitStatus.SCREEN_OFF -> {
                recordGuideTrace(
                    startedAtMs = startedAtMs,
                    frame = sourceFrame,
                    targetElement = targetElement,
                    mode = mode,
                    instruction = instruction,
                    outcome = GuideWaitStatus.SCREEN_OFF.name,
                )
                PhoneToolOutput(
                    ok = false,
                    text = "Device screen turned off during guided step${waitResult.detail.takeIf { it.isNotBlank() }?.let { ": $it" }.orEmpty()}.",
                    data = buildMap {
                        put("guideStatus", GuideWaitStatus.SCREEN_OFF.name)
                        if (waitResult.detail.isNotBlank()) put("detail", waitResult.detail)
                    },
                    errorCode = PhoneErrorCodes.SCREEN_LOCKED,
                    screenId = sourceFrame?.screenId,
                    foregroundPackage = sourceFrame?.packageName,
                )
            }
        }
    }

    private fun handleGuideClear(
        caller: PhoneCaller,
        token: Long,
    ): PhoneToolOutput {
        checkPreconditions(caller, token, requireUnlocked = false, requireA11y = false)?.let { return it }
        env.clearGuideOverlay()
        return PhoneToolOutput(
            ok = true,
            text = "Cleared guide overlay.",
            data = mapOf("cleared" to true),
        )
    }

    private fun parseGuideAnnotations(
        raw: Any?,
        sourceFrame: ScreenFrame?,
    ): Result<List<GuideAnnotation>> {
        if (raw == null) return Result.success(emptyList())
        val list = raw as? List<*>
            ?: return Result.failure(IllegalArgumentException("'annotations' must be a list of objects."))
        if (list.size > MAX_GUIDE_ANNOTATIONS) {
            return Result.failure(
                IllegalArgumentException("Too many annotations (max $MAX_GUIDE_ANNOTATIONS, got ${list.size})."),
            )
        }
        val parsed = ArrayList<GuideAnnotation>(list.size)
        for ((index, item) in list.withIndex()) {
            val map = item as? Map<*, *>
                ?: return Result.failure(IllegalArgumentException("Annotation #$index must be an object."))
            val kind = (map["kind"] as? String)?.trim()?.lowercase(Locale.ROOT).orEmpty()
            if (kind.isEmpty()) {
                return Result.failure(IllegalArgumentException("Annotation #$index requires 'kind'."))
            }
            val brush = GuideBrush.fromWire(map["brush"] as? String)
            val color = GuideColor.fromWire(map["color"] as? String)
            val badge = (map["badge"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val label = (map["label"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val spotlight = map["spotlight"] as? Boolean ?: false
            val ttlMs = (map["ttl_ms"] ?: map["ttlMs"])?.let { rawTtl ->
                val v = PhonePlanParser.asLong(rawTtl)
                    ?: return Result.failure(IllegalArgumentException("Annotation #$index 'ttl_ms' must be an integer."))
                if (v <= 0L) {
                    return Result.failure(IllegalArgumentException("Annotation #$index 'ttl_ms' must be > 0."))
                }
                v
            }
            val elementId = (map["element_id"] ?: map["elementId"])?.let { rawId ->
                PhonePlanParser.asInt(rawId)
                    ?: return Result.failure(IllegalArgumentException("Annotation #$index 'element_id' must be an integer."))
            }
            val resolvedBounds = elementId?.let { id ->
                sourceFrame?.elements?.firstOrNull { it.id == id }?.bounds
            }

            when (kind) {
                "rect" -> {
                    val normBounds = map["bounds"]?.let { rawBounds ->
                        parseNormBounds(rawBounds, fieldName = "Annotation #$index 'bounds'")
                            .getOrElse { return Result.failure(it) }
                    }
                    if (resolvedBounds == null && normBounds == null && elementId == null) {
                        return Result.failure(
                            IllegalArgumentException("Annotation #$index 'rect' requires 'element_id' or 'bounds' [l,t,r,b]."),
                        )
                    }
                    parsed.add(
                        GuideAnnotation.Rect(
                            bounds = resolvedBounds,
                            normBounds = normBounds,
                            elementId = elementId,
                            brush = brush,
                            color = color,
                            badge = badge,
                            label = label,
                            spotlight = spotlight,
                            ttlMs = ttlMs,
                        ),
                    )
                }

                "circle" -> {
                    val center = map["center"]?.let { rawCenter ->
                        parseNormPoint(rawCenter, "Annotation #$index 'center'")
                            .getOrElse { return Result.failure(it) }
                    }
                    val radius = map["radius"]?.let { rawRadius ->
                        asFiniteFloat(rawRadius)?.takeIf { it > 0f }
                            ?: return Result.failure(IllegalArgumentException("Annotation #$index 'radius' must be a positive number."))
                    }
                    if (resolvedBounds == null && elementId == null && (center == null || radius == null)) {
                        return Result.failure(
                            IllegalArgumentException("Annotation #$index 'circle' requires 'element_id' or both 'center' and 'radius'."),
                        )
                    }
                    parsed.add(
                        GuideAnnotation.Circle(
                            bounds = resolvedBounds,
                            normCenter = center,
                            normRadius = radius,
                            elementId = elementId,
                            brush = brush,
                            color = color,
                            badge = badge,
                            label = label,
                            spotlight = spotlight,
                            ttlMs = ttlMs,
                        ),
                    )
                }

                "arrow" -> {
                    val from = parseNormPoint(map["from"], "Annotation #$index 'from'")
                        .getOrElse { return Result.failure(it) }
                    val to = parseNormPoint(map["to"], "Annotation #$index 'to'")
                        .getOrElse { return Result.failure(it) }
                    parsed.add(
                        GuideAnnotation.Arrow(
                            from = from,
                            to = to,
                            brush = brush,
                            color = color,
                            label = label,
                            ttlMs = ttlMs,
                        ),
                    )
                }

                "polyline" -> {
                    val rawPoints = map["points"] as? List<*>
                        ?: return Result.failure(IllegalArgumentException("Annotation #$index 'polyline' requires 'points' list."))
                    if (rawPoints.size < 2) {
                        return Result.failure(IllegalArgumentException("Annotation #$index 'polyline' requires at least 2 points."))
                    }
                    val points = ArrayList<NormPoint>(rawPoints.size)
                    for ((pIdx, rawPt) in rawPoints.withIndex()) {
                        points.add(
                            parseNormPoint(rawPt, "Annotation #$index 'points[$pIdx]'")
                                .getOrElse { return Result.failure(it) },
                        )
                    }
                    val closed = map["closed"] as? Boolean ?: false
                    parsed.add(
                        GuideAnnotation.Polyline(
                            points = points,
                            brush = brush,
                            color = color,
                            closed = closed,
                            label = label,
                            ttlMs = ttlMs,
                        ),
                    )
                }

                "label" -> {
                    val text = ((map["text"] ?: map["label"]) as? String)?.trim().orEmpty()
                    if (text.isEmpty()) {
                        return Result.failure(IllegalArgumentException("Annotation #$index 'label' requires non-empty 'text'."))
                    }
                    val rawAnchor = map["anchor"] ?: map["at"] ?: map["point"]
                    val anchor = rawAnchor?.let {
                        parseNormPoint(it, "Annotation #$index 'anchor'")
                            .getOrElse { err -> return Result.failure(err) }
                    }
                    val typography = GuideTypography.fromWire(map["typography"] as? String)
                    parsed.add(
                        GuideAnnotation.Label(
                            text = text,
                            anchor = anchor,
                            elementId = elementId,
                            typography = typography,
                            color = color,
                            ttlMs = ttlMs,
                        ),
                    )
                }

                "swipe" -> {
                    val dir = ((map["direction"] ?: map["dir"]) as? String)
                        ?.trim()
                        ?.lowercase(Locale.ROOT)
                        .orEmpty()
                    if (dir !in PhonePlanParser.VALID_DIRECTIONS) {
                        return Result.failure(
                            IllegalArgumentException("Annotation #$index 'swipe' requires direction in ${PhonePlanParser.VALID_DIRECTIONS}."),
                        )
                    }
                    val from = map["from"]?.let {
                        parseNormPoint(it, "Annotation #$index 'from'").getOrElse { err -> return Result.failure(err) }
                    }
                    val to = map["to"]?.let {
                        parseNormPoint(it, "Annotation #$index 'to'").getOrElse { err -> return Result.failure(err) }
                    }
                    val keywords = parseStringList(
                        map["scroll_target_keywords"] ?: map["scrollTargetKeywords"],
                    ).getOrElse { return Result.failure(it) }
                    parsed.add(
                        GuideAnnotation.SwipeHint(
                            direction = dir,
                            from = from,
                            to = to,
                            label = label,
                            scrollTargetKeywords = keywords,
                            color = color,
                        ),
                    )
                }

                else -> return Result.failure(
                    IllegalArgumentException(
                        "Annotation #$index has unknown kind '$kind'. Supported: rect, circle, arrow, polyline, label, swipe.",
                    ),
                )
            }
        }
        return Result.success(parsed)
    }

    private fun parseNormBounds(raw: Any?, fieldName: String): Result<List<Float>> {
        if (raw is Map<*, *>) {
            val l = asFiniteFloat(raw["left"] ?: raw["l"])
            val t = asFiniteFloat(raw["top"] ?: raw["t"])
            val r = asFiniteFloat(raw["right"] ?: raw["r"])
            val b = asFiniteFloat(raw["bottom"] ?: raw["b"])
            if (l != null && t != null && r != null && b != null) {
                return Result.success(
                    listOf(
                        l.coerceIn(0f, NormPoint.NORMALIZED_MAX),
                        t.coerceIn(0f, NormPoint.NORMALIZED_MAX),
                        r.coerceIn(0f, NormPoint.NORMALIZED_MAX),
                        b.coerceIn(0f, NormPoint.NORMALIZED_MAX),
                    ),
                )
            }
            val x = asFiniteFloat(raw["x"])
            val y = asFiniteFloat(raw["y"])
            val w = asFiniteFloat(raw["width"] ?: raw["w"])
            val h = asFiniteFloat(raw["height"] ?: raw["h"])
            if (x != null && y != null && w != null && h != null) {
                return Result.success(
                    listOf(
                        x.coerceIn(0f, NormPoint.NORMALIZED_MAX),
                        y.coerceIn(0f, NormPoint.NORMALIZED_MAX),
                        (x + w).coerceIn(0f, NormPoint.NORMALIZED_MAX),
                        (y + h).coerceIn(0f, NormPoint.NORMALIZED_MAX),
                    ),
                )
            }
            return Result.failure(
                IllegalArgumentException("$fieldName object must contain {left, top, right, bottom} or {x, y, width, height} finite numbers."),
            )
        }
        return parseFloatList(raw, expectedSize = 4, fieldName = fieldName)
    }

    private fun parseNormPoint(raw: Any?, fieldName: String): Result<NormPoint> {
        if (raw is Map<*, *>) {
            val x = asFiniteFloat(raw["x"])
                ?: return Result.failure(IllegalArgumentException("$fieldName object requires finite number 'x'."))
            val y = asFiniteFloat(raw["y"])
                ?: return Result.failure(IllegalArgumentException("$fieldName object requires finite number 'y'."))
            return Result.success(
                NormPoint(
                    x = x.coerceIn(0f, NormPoint.NORMALIZED_MAX),
                    y = y.coerceIn(0f, NormPoint.NORMALIZED_MAX),
                ),
            )
        }
        val coords = parseFloatList(raw, expectedSize = 2, fieldName = fieldName)
            .getOrElse { return Result.failure(it) }
        return Result.success(
            NormPoint(
                x = coords[0].coerceIn(0f, NormPoint.NORMALIZED_MAX),
                y = coords[1].coerceIn(0f, NormPoint.NORMALIZED_MAX),
            ),
        )
    }

    private fun parseFloatList(raw: Any?, expectedSize: Int, fieldName: String): Result<List<Float>> {
        val list = raw as? List<*>
            ?: return Result.failure(IllegalArgumentException("$fieldName must be a list of $expectedSize numbers."))
        if (list.size != expectedSize) {
            return Result.failure(IllegalArgumentException("$fieldName must have exactly $expectedSize numbers."))
        }
        val out = ArrayList<Float>(expectedSize)
        for (item in list) {
            val value = asFiniteFloat(item)
                ?: return Result.failure(IllegalArgumentException("$fieldName must contain only finite numbers."))
            out.add(value.coerceIn(0f, NormPoint.NORMALIZED_MAX))
        }
        return Result.success(out)
    }

    private fun parseStringList(raw: Any?): Result<List<String>> {
        if (raw == null) return Result.success(emptyList())
        val list = raw as? List<*>
            ?: return Result.failure(IllegalArgumentException("Expected a list of strings."))
        val out = ArrayList<String>(list.size)
        for (item in list) {
            val str = (item as? String)?.trim()
                ?: return Result.failure(IllegalArgumentException("Expected only strings in list."))
            if (str.isNotEmpty()) out.add(str)
        }
        return Result.success(out)
    }

    private fun asFiniteFloat(raw: Any?): Float? {
        val num = raw as? Number ?: return null
        val f = num.toFloat()
        return if (f.isFinite()) f else null
    }

    private fun recordGuideTrace(
        startedAtMs: Long,
        frame: ScreenFrame?,
        targetElement: ScreenElement?,
        mode: PhoneOperationMode,
        instruction: String,
        outcome: String,
    ) {
        val labelHint = targetElement?.let { el ->
            if (safetyGate.isSecretElement(el)) {
                ScreenFormatter.PROTECTED_INPUT_PLACEHOLDER
            } else {
                ScreenFormatter.safeDisplayText(el).take(MAX_TRACE_LABEL_LENGTH).ifEmpty { null }
            }
        }
        val redactedInstruction = redactTraceText(
            raw = instruction,
            isSecretTarget = targetElement != null && safetyGate.isSecretElement(targetElement),
        )
        val trace = GuideStepTrace(
            timestampMs = startedAtMs,
            packageName = frame?.packageName.orEmpty(),
            mode = mode,
            role = targetElement?.role?.trim()?.takeIf { it.isNotEmpty() },
            viewId = targetElement?.viewId?.trim()?.takeIf { it.isNotEmpty() },
            labelHint = labelHint,
            instruction = redactedInstruction,
            outcome = outcome,
            elapsedMs = (env.nowMs() - startedAtMs).coerceAtLeast(0L),
        )
        synchronized(stateLock) {
            guideTraces.addLast(trace)
            while (guideTraces.size > MAX_GUIDE_TRACES) {
                guideTraces.removeFirst()
            }
        }
    }

    private fun redactTraceText(raw: String, isSecretTarget: Boolean): String {
        val trimmed = raw.trim().take(MAX_TRACE_INSTRUCTION_LENGTH)
        if (isSecretTarget || PhoneSafetyGate.matchesSecretPattern(trimmed)) {
            return SECRET_DIGITS_REGEX.replace(trimmed, "****")
        }
        return trimmed
    }

    private fun checkReadOnlyBlocked(actionLabel: String): PhoneToolOutput? {
        if (env.operationMode() != PhoneOperationMode.GUIDE_READONLY) return null
        return PhoneToolOutput(
            ok = false,
            text = "当前处于「只读仅指引」模式（${PhoneOperationMode.GUIDE_READONLY.wire}），已拦截操控操作 '$actionLabel'。" +
                "请改用 phone_guide 在屏幕上高亮并引导用户自行完成。",
            errorCode = PhoneErrorCodes.READONLY_MODE_BLOCKED,
        )
    }

    private fun checkGuideModeMutationBlocked(actionLabel: String): PhoneToolOutput? {
        if (env.operationMode() != PhoneOperationMode.GUIDE) return null
        return PhoneToolOutput(
            ok = false,
            text = "当前处于「领航指引」模式（${PhoneOperationMode.GUIDE.wire}），禁止直接执行 '$actionLabel'。" +
                "请改用 phone_guide(...) 在屏幕上标注并给出步骤说明，由用户亲自点击、点击「帮我点」或切换全自动模式后继续。",
            errorCode = PhoneErrorCodes.GUIDE_MODE_REQUIRES_GUIDE_TOOL,
        )
    }

    private fun resolveFrameForBareId(
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        val prev = synchronized(stateLock) { previousFrame }
        if (prev != null) {
            val validated = ticketCache.validate(prev.screenId, env.nowMs())
            if (validated is ScreenTicketResult.Valid) {
                return HostOpOutcome(ok = true, frame = validated.frame)
            }
        }
        return captureScreenCheckedInternal(
            allowOcr = null,
            includeDetails = false,
            caller = caller,
            token = token,
        )
    }

    private fun resolveFriendlyAppName(packageName: String): String {
        val trimmed = packageName.trim()
        if (trimmed.isEmpty()) return "当前应用"
        env.resolveAppDisplayName(trimmed)?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        KNOWN_APP_NAMES[trimmed]?.let { return it }
        if (!trimmed.contains('.')) return trimmed
        val segments = trimmed.split('.').filter { it.isNotBlank() }
        val genericSegments = setOf("com", "cn", "net", "org", "android", "google", "app", "apps", "mobile", "client", "main", "v1")
        val meaningful = segments.lastOrNull { it.lowercase(Locale.ROOT) !in genericSegments }
            ?: segments.lastOrNull()
            ?: trimmed
        return meaningful.replaceFirstChar { ch ->
            if (ch.isLowerCase()) ch.titlecase(Locale.ROOT) else ch.toString()
        }
    }

    private fun friendlyIntentLabel(kind: String): String = when (kind) {
        "call", "dial" -> "拨打电话"
        "sms", "sms_draft", "send_sms" -> "发送短信"
        "email" -> "发送邮件"
        "share" -> "分享内容"
        "payment", "pay" -> "支付功能"
        "uninstall" -> "卸载应用"
        "install" -> "安装应用"
        "settings" -> "系统设置"
        "map" -> "地图导航"
        "alarm" -> "设置闹钟"
        "timer" -> "设置倒计时"
        "open_url", "view", "uri", "deep_link", "deeplink" -> "打开链接"
        else -> kind
    }

    private fun friendlySchemeLabel(scheme: String): String = when (scheme) {
        "tel" -> "拨打电话"
        "sms", "smsto", "mms", "mmsto" -> "发送短信"
        else -> scheme
    }

    private fun friendlyActionName(action: String): String = when (action) {
        "open" -> "打开应用"
        "tap" -> "点击目标"
        "type" -> "输入文字"
        "scroll" -> "滑动屏幕"
        "key" -> "执行按键"
        "wait" -> "等待页面就绪"
        "collect" -> "采集内容"
        "read" -> "查看屏幕"
        else -> action
    }

    private fun friendlyDirection(direction: String): String = when (direction) {
        "up" -> "上"
        "down" -> "下"
        "left" -> "左"
        "right" -> "右"
        else -> direction
    }

    private fun friendlyKeyName(key: String): String = when (key) {
        "back" -> "返回"
        "home" -> "主屏幕"
        "enter" -> "回车"
        "recent" -> "最近任务"
        "delete" -> "删除"
        "tab" -> "切换焦点"
        else -> key
    }

    private fun emitScrollIndicator(
        frame: ScreenFrame,
        targetElement: ScreenElement?,
        direction: String,
    ) {
        val bounds = targetElement?.bounds?.takeIf { it.isValid }
            ?: RectBounds(0, 0, frame.screenWidth.coerceAtLeast(100), frame.screenHeight.coerceAtLeast(100))
        val cx = bounds.centerX
        val cy = bounds.centerY
        val dx = (bounds.width * 0.3f).toInt().coerceAtLeast(1)
        val dy = (bounds.height * 0.3f).toInt().coerceAtLeast(1)
        val (startX, startY, endX, endY) = when (direction) {
            "down" -> intArrayOf(cx, (cy + dy).coerceAtMost(bounds.bottom), cx, (cy - dy).coerceAtLeast(bounds.top))
            "up" -> intArrayOf(cx, (cy - dy).coerceAtLeast(bounds.top), cx, (cy + dy).coerceAtMost(bounds.bottom))
            "right" -> intArrayOf((cx + dx).coerceAtMost(bounds.right), cy, (cx - dx).coerceAtLeast(bounds.left), cy)
            "left" -> intArrayOf((cx - dx).coerceAtLeast(bounds.left), cy, (cx + dx).coerceAtMost(bounds.right), cy)
            else -> intArrayOf(cx, cy + dy, cx, cy - dy)
        }
        env.showAiActionIndicator(
            x = startX,
            y = startY,
            endX = endX,
            endY = endY,
            label = "向${friendlyDirection(direction)}滑动",
        )
    }

    private fun checkReadOnlyOutcome(actionLabel: String): HostOpOutcome? {
        val blocked = checkReadOnlyBlocked(actionLabel) ?: return null
        return HostOpOutcome(
            ok = false,
            errorCode = blocked.errorCode,
            errorMessage = blocked.text,
        )
    }

    private fun withGuideHint(message: String, errorCode: String?): String {
        if (errorCode == null || errorCode !in GUIDE_FALLBACK_HINT_CODES) return message
        if (message.contains("phone_guide")) return message
        return "$message\n$GUIDE_FALLBACK_HINT"
    }

    private fun performOpen(
        app: String?,
        url: String?,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let {
            return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
        }
        val driver = env.driver()!!
        val policies = env.policies()

        if (app != null) {
            val directVerdict = safetyGate.checkPackageAccess(app, policies, env.ownPackageName)
            if (directVerdict is SafetyVerdict.DENY) {
                return HostOpOutcome(ok = false, errorCode = directVerdict.code, errorMessage = directVerdict.message)
            }
            val matchedApps = driver.listInstalledApps(app)
            if (matchedApps.isNotEmpty()) {
                val resolvedVerdict = safetyGate.checkPackageAccess(
                    matchedApps.first().packageName,
                    policies,
                    env.ownPackageName,
                )
                if (resolvedVerdict is SafetyVerdict.DENY) {
                    return HostOpOutcome(
                        ok = false,
                        errorCode = resolvedVerdict.code,
                        errorMessage = resolvedVerdict.message,
                    )
                }
            }

            val matchedLabel = matchedApps.firstOrNull()?.label?.trim()?.takeIf { it.isNotEmpty() }
            val friendlyName = matchedLabel ?: resolveFriendlyAppName(app)
            env.updateIslandStatus(
                appPackage = matchedApps.firstOrNull()?.packageName ?: app,
                headline = "正在打开应用",
                detail = friendlyName,
                stepSummary = null,
            )
            val launchResult = driver.launchApp(app)
            if (launchResult.isFailure) {
                val err = launchResult.exceptionOrNull()
                val errorCode = (err as? PhoneSafetyBlockException)?.code ?: PhoneErrorCodes.ACTION_FAILED
                return HostOpOutcome(
                    ok = false,
                    errorCode = errorCode,
                    errorMessage = if (err is PhoneSafetyBlockException) {
                        err.message
                    } else {
                        "Failed to launch app '$app': ${err?.message ?: "error"}"
                    },
                )
            }
            val launchedPkg = launchResult.getOrDefault(app)
            val postVerdict = safetyGate.checkPackageAccess(launchedPkg, policies, env.ownPackageName)
            if (postVerdict is SafetyVerdict.DENY) {
                return HostOpOutcome(ok = false, errorCode = postVerdict.code, errorMessage = postVerdict.message)
            }

            val postCap = waitForPostLaunchCapture(
                expectedPackage = launchedPkg,
                caller = caller,
                token = token,
            )
            if (postCap != null && !postCap.ok) {
                return postCap
            }
            return HostOpOutcome(
                ok = true,
                detail = if (postCap?.frame != null) {
                    "Opened $launchedPkg"
                } else {
                    "Launched $launchedPkg (still loading; call phone_screen shortly to inspect)"
                },
                frame = postCap?.frame,
            )
        } else {
            val targetUrl = url!!
            val scheme = extractUriScheme(targetUrl)
            if (scheme in CONFIRM_URI_SCHEMES) {
                val friendlyScheme = friendlySchemeLabel(scheme)
                val decision = try {
                    env.highlightConfirmTarget(null, null)
                    env.requestConfirmation(
                        request = ConfirmationRequest(
                            title = "请确认打开「$friendlyScheme」链接",
                            summary = "即将打开链接 $targetUrl，是否允许继续？",
                            packageName = "android.intent",
                            actionKind = "open_url:$scheme",
                            detail = "$friendlyScheme：$targetUrl",
                            targetBounds = null,
                            targetAppName = friendlyScheme,
                        ),
                        timeoutMs = confirmationTimeoutMs,
                    )
                } finally {
                    env.highlightConfirmTarget(null, null)
                }
                checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let {
                    return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
                }
                confirmationFailure(decision, "链接 $targetUrl")?.let {
                    return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
                }
            }
            env.updateIslandStatus(
                appPackage = null,
                headline = "正在打开链接",
                detail = targetUrl,
                stepSummary = null,
            )
            val openResult = driver.openUrl(targetUrl)
            if (openResult.isFailure) {
                val err = openResult.exceptionOrNull()
                val errorCode = (err as? PhoneSafetyBlockException)?.code ?: PhoneErrorCodes.ACTION_FAILED
                return HostOpOutcome(
                    ok = false,
                    errorCode = errorCode,
                    errorMessage = if (err is PhoneSafetyBlockException) {
                        err.message
                    } else {
                        "Failed to open URL '$targetUrl': ${err?.message ?: "error"}"
                    },
                )
            }
            val postCap = waitForPostLaunchCapture(
                expectedPackage = null,
                caller = caller,
                token = token,
            )
            if (postCap != null && !postCap.ok) {
                return postCap
            }
            return HostOpOutcome(
                ok = true,
                detail = if (postCap?.frame != null) {
                    "Opened $targetUrl"
                } else {
                    "Launched $targetUrl (still loading; call phone_screen shortly to inspect)"
                },
                frame = postCap?.frame,
            )
        }
    }

    /**
     * Waits briefly after an asynchronous Android activity launch so cold-starting apps
     * leave [PhoneEnv.ownPackageName] and render initial UI before safety-checked capture.
     */
    private fun waitForPostLaunchCapture(
        expectedPackage: String?,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome? {
        if (env.a11yState() != A11yState.CONNECTED) {
            return null
        }
        val driver = env.driver() ?: return null
        val deadline = env.nowMs() + launchWaitTimeoutMs.coerceAtLeast(0L)
        while (true) {
            checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
                return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
            }
            val probe = driver.captureScreen(allowOcr = false, includeDetails = false)
            val leftOwnApp = probe != null &&
                probe.packageName.isNotEmpty() &&
                probe.packageName != env.ownPackageName
            val matchesTarget = expectedPackage.isNullOrBlank() ||
                probe?.packageName == expectedPackage
            val hasContent = probe != null && (probe.elements.isNotEmpty() || probe.secureWindow)
            if (leftOwnApp && matchesTarget && hasContent) {
                // Give newly-launched activities a brief settle beat so fragments/bottom bars finish layout.
                if (launchWaitTimeoutMs > 0L && !probe.secureWindow && env.nowMs() + LAUNCH_SETTLE_DELAY_MS <= deadline) {
                    env.sleepMs(LAUNCH_SETTLE_DELAY_MS)
                    checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
                        return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
                    }
                }
                return captureScreenCheckedInternal(
                    allowOcr = null,
                    includeDetails = false,
                    caller = caller,
                    token = token,
                )
            }
            if (env.nowMs() >= deadline) {
                // If we at least left ownApp (e.g., redirected to a browser/chooser or empty canvas),
                // capture and return that frame (OCR fallback will handle sparse/empty views).
                if (leftOwnApp) {
                    return captureScreenCheckedInternal(
                        allowOcr = null,
                        includeDetails = false,
                        caller = caller,
                        token = token,
                    )
                }
                return null
            }
            env.sleepMs(LAUNCH_POLL_INTERVAL_MS)
        }
    }

    private fun performTapElement(
        sourceFrame: ScreenFrame,
        element: ScreenElement,
        longPress: Boolean,
        consumeScreenId: String?,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        checkReadOnlyOutcome("tap")?.let { return it }
        val targetLabel = ScreenFormatter.safeDisplayText(element).ifEmpty { "目标按钮" }
        when (
            val safety = enforceWriteSafety(
                frame = sourceFrame,
                targetElement = element,
                textToType = null,
                actionKind = if (longPress) "long_tap" else "tap",
                detail = if (longPress) "长按「$targetLabel」" else "点击「$targetLabel」",
                caller = caller,
                token = token,
                verifyLiveForeground = true,
            )
        ) {
            is WriteSafetyResolution.Blocked -> return safety.outcome
            is WriteSafetyResolution.CompletedViaUserGuide -> {
                if (consumeScreenId != null) {
                    ticketCache.consume(consumeScreenId, env.nowMs(), enforceTtl = false)
                }
                return safety.outcome
            }
            WriteSafetyResolution.Proceed -> Unit
        }

        if (consumeScreenId != null) {
            val consumed = ticketCache.consume(consumeScreenId, env.nowMs(), enforceTtl = false)
            if (consumed is ScreenTicketResult.Invalid) {
                val code = if (consumed.status == TicketConsumeStatus.EXPIRED) {
                    PhoneErrorCodes.TICKET_EXPIRED
                } else {
                    PhoneErrorCodes.STALE_SCREEN
                }
                return HostOpOutcome(ok = false, errorCode = code, errorMessage = consumed.message)
            }
        }

        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
            return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
        }

        env.updateIslandStatus(
            appPackage = sourceFrame.packageName,
            headline = if (longPress) "正在长按" else "正在点击",
            detail = targetLabel,
            stepSummary = null,
        )
        if (env.operationMode() == PhoneOperationMode.AUTO && element.bounds.isValid) {
            val indicatorLabel = targetLabel.take(12)
            env.showAiActionIndicator(
                x = element.bounds.centerX,
                y = element.bounds.centerY,
                label = if (longPress) "长按 $indicatorLabel" else indicatorLabel,
            )
        }
        val res = env.driver()!!.tapNode(element, longPress)
        if (res.isFailure) {
            return HostOpOutcome(
                ok = false,
                errorCode = PhoneErrorCodes.ACTION_FAILED,
                errorMessage = "Tap failed: ${res.exceptionOrNull()?.message ?: "error"}",
            )
        }
        return capturePostActionFrame("Tapped [${element.id}]", caller, token)
    }

    private fun performTapCoordinate(
        sourceFrame: ScreenFrame,
        x: Int,
        y: Int,
        longPress: Boolean,
        consumeScreenId: String,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        checkReadOnlyOutcome("tap_coord")?.let { return it }
        val overlappingElement = safetyGate.findElementAtCoordinate(sourceFrame, x, y)
        val coordBounds = overlappingElement?.bounds?.takeIf { it.isValid }
            ?: RectBounds(
                left = (x - 40).coerceAtLeast(0),
                top = (y - 40).coerceAtLeast(0),
                right = (x + 40).coerceAtMost(sourceFrame.screenWidth.coerceAtLeast(x + 1)),
                bottom = (y + 40).coerceAtMost(sourceFrame.screenHeight.coerceAtLeast(y + 1)),
            )
        val targetLabel = overlappingElement?.let { ScreenFormatter.safeDisplayText(it).takeIf { s -> s.isNotEmpty() } }
            ?: "指定位置"
        when (
            val safety = enforceWriteSafety(
                frame = sourceFrame,
                targetElement = overlappingElement,
                textToType = null,
                actionKind = if (longPress) "long_tap_coord" else "tap_coord",
                detail = if (longPress) "长按「$targetLabel」" else "点击「$targetLabel」",
                caller = caller,
                token = token,
                verifyLiveForeground = true,
                overrideTargetBounds = coordBounds,
            )
        ) {
            is WriteSafetyResolution.Blocked -> return safety.outcome
            is WriteSafetyResolution.CompletedViaUserGuide -> {
                ticketCache.consume(consumeScreenId, env.nowMs(), enforceTtl = false)
                return safety.outcome
            }
            WriteSafetyResolution.Proceed -> Unit
        }

        val consumed = ticketCache.consume(consumeScreenId, env.nowMs(), enforceTtl = false)
        if (consumed is ScreenTicketResult.Invalid) {
            val code = if (consumed.status == TicketConsumeStatus.EXPIRED) {
                PhoneErrorCodes.TICKET_EXPIRED
            } else {
                PhoneErrorCodes.STALE_SCREEN
            }
            return HostOpOutcome(ok = false, errorCode = code, errorMessage = consumed.message)
        }

        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
            return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
        }

        env.updateIslandStatus(
            appPackage = sourceFrame.packageName,
            headline = if (longPress) "正在长按屏幕" else "正在点击屏幕",
            detail = targetLabel,
            stepSummary = null,
        )
        if (env.operationMode() == PhoneOperationMode.AUTO) {
            val indicatorLabel = targetLabel.take(12)
            env.showAiActionIndicator(
                x = x,
                y = y,
                label = if (longPress) "长按 $indicatorLabel" else indicatorLabel,
            )
        }
        val res = env.driver()!!.tapCoordinate(x, y, longPress)
        if (res.isFailure) {
            return HostOpOutcome(
                ok = false,
                errorCode = PhoneErrorCodes.ACTION_FAILED,
                errorMessage = "Coordinate tap failed: ${res.exceptionOrNull()?.message ?: "error"}",
            )
        }
        return capturePostActionFrame("Tapped ($x, $y)", caller, token)
    }

    private fun performType(
        sourceFrame: ScreenFrame,
        targetElement: ScreenElement?,
        text: String,
        submit: Boolean,
        consumeScreenId: String?,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        checkReadOnlyOutcome("type")?.let { return it }
        val fieldLabel = targetElement?.let { ScreenFormatter.safeDisplayText(it).takeIf { s -> s.isNotEmpty() } }
            ?: "输入框"
        when (
            val safety = enforceWriteSafety(
                frame = sourceFrame,
                targetElement = targetElement,
                textToType = text,
                actionKind = "type",
                detail = "在「$fieldLabel」中输入文字",
                caller = caller,
                token = token,
                verifyLiveForeground = true,
            )
        ) {
            is WriteSafetyResolution.Blocked -> return safety.outcome
            is WriteSafetyResolution.CompletedViaUserGuide -> {
                if (consumeScreenId != null) {
                    ticketCache.consume(consumeScreenId, env.nowMs(), enforceTtl = false)
                }
                return safety.outcome
            }
            WriteSafetyResolution.Proceed -> Unit
        }

        if (consumeScreenId != null) {
            val consumed = ticketCache.consume(consumeScreenId, env.nowMs(), enforceTtl = false)
            if (consumed is ScreenTicketResult.Invalid) {
                val code = if (consumed.status == TicketConsumeStatus.EXPIRED) {
                    PhoneErrorCodes.TICKET_EXPIRED
                } else {
                    PhoneErrorCodes.STALE_SCREEN
                }
                return HostOpOutcome(ok = false, errorCode = code, errorMessage = consumed.message)
            }
        }

        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
            return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
        }

        env.updateIslandStatus(
            appPackage = sourceFrame.packageName,
            headline = "正在输入内容",
            detail = if (submit) "输入并提交" else "正在填入文字",
            stepSummary = null,
        )
        val res = env.driver()!!.typeText(targetElement, text, submit)
        if (res.isFailure) {
            val err = res.exceptionOrNull()
            val errorCode = (err as? PhoneSafetyBlockException)?.code ?: PhoneErrorCodes.ACTION_FAILED
            return HostOpOutcome(
                ok = false,
                errorCode = errorCode,
                errorMessage = if (err is PhoneSafetyBlockException) {
                    err.message
                } else {
                    "Type failed: ${err?.message ?: "error"}"
                },
            )
        }
        val readback = if (targetElement != null && safetyGate.isSecretElement(targetElement)) {
            ScreenFormatter.PROTECTED_INPUT_PLACEHOLDER
        } else {
            res.getOrDefault("ok")
        }
        return capturePostActionFrame("Typed ($readback)", caller, token)
    }

    private fun performScroll(
        sourceFrame: ScreenFrame,
        targetElement: ScreenElement?,
        direction: String,
        consumeScreenId: String?,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        checkReadOnlyOutcome("scroll")?.let { return it }
        val readVerdict = safetyGate.checkRead(sourceFrame, env.policies(), env.ownPackageName)
        verdictToFailureOutcome(readVerdict)?.let { return it }

        if (consumeScreenId != null) {
            val consumed = ticketCache.consume(consumeScreenId, env.nowMs(), enforceTtl = false)
            if (consumed is ScreenTicketResult.Invalid) {
                val code = if (consumed.status == TicketConsumeStatus.EXPIRED) {
                    PhoneErrorCodes.TICKET_EXPIRED
                } else {
                    PhoneErrorCodes.STALE_SCREEN
                }
                return HostOpOutcome(ok = false, errorCode = code, errorMessage = consumed.message)
            }
        }

        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
            return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
        }

        env.updateIslandStatus(
            appPackage = sourceFrame.packageName,
            headline = "正在滑动屏幕",
            detail = "向${friendlyDirection(direction)}滑动",
            stepSummary = null,
        )
        if (env.operationMode() == PhoneOperationMode.AUTO) {
            emitScrollIndicator(sourceFrame, targetElement, direction)
        }
        val res = env.driver()!!.scroll(targetElement, direction)
        if (res.isFailure) {
            return HostOpOutcome(
                ok = false,
                errorCode = PhoneErrorCodes.ACTION_FAILED,
                errorMessage = "Scroll failed: ${res.exceptionOrNull()?.message ?: "error"}",
            )
        }
        val scrolled = res.getOrDefault(false)
        return capturePostActionFrame("Scrolled $direction (moved=$scrolled)", caller, token)
    }

    private fun performKey(
        key: String,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        checkReadOnlyOutcome("key")?.let { return it }
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
            return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
        }

        val currentCap = captureScreenCheckedInternal(allowOcr = false, includeDetails = false, caller = caller, token = token)
        if (!currentCap.ok && currentCap.errorCode != PhoneErrorCodes.CAPTURE_FAILED) {
            return currentCap
        }
        val frame = currentCap.frame
        val keyLabel = friendlyKeyName(key)
        if (key in WRITE_KEYS) {
            if (frame == null) {
                return HostOpOutcome(
                    ok = false,
                    errorCode = PhoneErrorCodes.CAPTURE_FAILED,
                    errorMessage = "Cannot press write key '$key' because the current screen could not be verified.",
                )
            }
            when (
                val safety = enforceWriteSafety(
                    frame = frame,
                    targetElement = null,
                    textToType = null,
                    actionKind = "key:$key",
                    detail = "按下「$keyLabel」键",
                    caller = caller,
                    token = token,
                    verifyLiveForeground = false,
                )
            ) {
                is WriteSafetyResolution.Blocked -> return safety.outcome
                is WriteSafetyResolution.CompletedViaUserGuide -> return safety.outcome
                WriteSafetyResolution.Proceed -> Unit
            }
        }

        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
            return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
        }

        env.updateIslandStatus(
            appPackage = frame?.packageName,
            headline = "正在执行按键",
            detail = keyLabel,
            stepSummary = null,
        )
        val res = env.driver()!!.pressKey(key)
        if (res.isFailure) {
            return HostOpOutcome(
                ok = false,
                errorCode = PhoneErrorCodes.ACTION_FAILED,
                errorMessage = "Press key '$key' failed: ${res.exceptionOrNull()?.message ?: "error"}",
            )
        }
        return capturePostActionFrame("Pressed key '$key'", caller, token)
    }

    private fun performCollect(
        on: PhoneSelector?,
        maxPages: Int,
        direction: String,
        until: PhoneCondition?,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        checkReadOnlyOutcome("collect")?.let { return it }
        val seen = LinkedHashSet<String>()
        var lastFrame: ScreenFrame? = null
        var previousDigest: String? = null

        for (page in 0 until maxPages) {
            checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
                return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text, frame = lastFrame)
            }

            val cap = captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
            if (!cap.ok) return cap
            val frame = cap.frame!!
            lastFrame = frame

            val matched = SelectorMatcher.matchAll(frame, on)
            for (el in matched) {
                val itemText = ScreenFormatter.safeDisplayText(el)
                if (itemText.isNotEmpty()) {
                    seen.add(itemText)
                }
            }

            val currentDigest = ScreenFormatter.digest(frame)
            if (until != null && ConditionEvaluator.evaluate(until, frame, previousDigest) { ticketCache.validate(it, env.nowMs()) }) {
                break
            }
            if (previousDigest != null && currentDigest == previousDigest) {
                // Stuck-loop / end-of-list detection.
                break
            }
            previousDigest = currentDigest

            if (page + 1 < maxPages) {
                if (env.operationMode() == PhoneOperationMode.AUTO) {
                    emitScrollIndicator(frame, null, direction)
                }
                val scrollRes = env.driver()!!.scroll(null, direction)
                if (scrollRes.isFailure || scrollRes.getOrDefault(false) == false) {
                    break
                }
            }
        }

        return HostOpOutcome(
            ok = true,
            detail = "Collected ${seen.size} item(s)",
            frame = lastFrame,
            collectedItems = seen.toList(),
        )
    }

    private sealed class WriteSafetyResolution {
        data object Proceed : WriteSafetyResolution()
        data class CompletedViaUserGuide(val outcome: HostOpOutcome) : WriteSafetyResolution()
        data class Blocked(val outcome: HostOpOutcome) : WriteSafetyResolution()
    }

    private fun enforceWriteSafety(
        frame: ScreenFrame,
        targetElement: ScreenElement?,
        textToType: String?,
        actionKind: String,
        detail: String,
        caller: PhoneCaller,
        token: Long,
        verifyLiveForeground: Boolean = false,
        overrideTargetBounds: RectBounds? = null,
    ): WriteSafetyResolution {
        val approved = synchronized(stateLock) { approvedAppsInRun.toSet() }
        val verdict = safetyGate.checkWrite(
            frame = frame,
            targetElement = targetElement,
            textToType = textToType,
            policies = env.policies(),
            ownPackage = env.ownPackageName,
            approvedAppsInRun = approved,
        )
        return when (verdict) {
            is SafetyVerdict.ALLOW -> {
                if (verifyLiveForeground) {
                    val stale = verifyLiveForegroundUnchanged(frame)
                    if (stale != null) WriteSafetyResolution.Blocked(stale) else WriteSafetyResolution.Proceed
                } else {
                    WriteSafetyResolution.Proceed
                }
            }
            is SafetyVerdict.DENY -> WriteSafetyResolution.Blocked(
                HostOpOutcome(
                    ok = false,
                    errorCode = verdict.code,
                    errorMessage = verdict.message,
                    frame = frame,
                ),
            )
            is SafetyVerdict.HANDOFF_REQUIRED -> WriteSafetyResolution.Blocked(
                HostOpOutcome(
                    ok = false,
                    errorCode = verdict.code,
                    errorMessage = verdict.message,
                    handoff = true,
                    frame = frame,
                ),
            )
            is SafetyVerdict.NEED_CONFIRMATION -> {
                val friendlyAppName = resolveFriendlyAppName(frame.packageName)
                val targetBounds = (targetElement?.bounds ?: overrideTargetBounds)?.takeIf { it.isValid }
                val targetLabel = targetElement?.let { ScreenFormatter.safeDisplayText(it).takeIf { s -> s.isNotEmpty() } }
                    ?: detail

                // P0-7: When autoDegradeOnHighRisk is enabled in AUTO mode, degrade into a real
                // Guide spotlight so the user takes control safely instead of auto-clicking.
                if (env.autoDegradeOnHighRisk() && env.operationMode() == PhoneOperationMode.AUTO) {
                    val guidePrompt = if (targetLabel.isNotBlank() && targetLabel != detail) {
                        "检测到高风险操作「$targetLabel」，请亲自确认或点击"
                    } else {
                        "检测到高风险操作，请亲自确认或点击"
                    }
                    val annotations = if (targetBounds != null) {
                        listOf(
                            GuideAnnotation.Rect(
                                bounds = targetBounds,
                                elementId = targetElement?.id,
                                brush = GuideBrush.PEN,
                                color = GuideColor.DANGER,
                                label = "高风险操作",
                                spotlight = true,
                            ),
                        )
                    } else {
                        emptyList()
                    }
                    val spec = GuideStepSpec(
                        instruction = guidePrompt,
                        speakText = if (env.ttsEnabled()) guidePrompt else null,
                        stepLabel = "高风险确认",
                        style = GuideStyle.SPOTLIGHT,
                        targetElement = targetElement,
                        annotations = annotations,
                        waitForUser = true,
                        timeoutMs = confirmationTimeoutMs,
                        allowDelegateStep = false,
                    )
                    env.updateIslandStatus(
                        appPackage = frame.packageName,
                        headline = "高风险已转领航",
                        detail = guidePrompt,
                        stepSummary = "请亲自操作",
                    )
                    val guideResult = env.showGuideStep(spec, frame)
                    checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
                        return WriteSafetyResolution.Blocked(
                            HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text),
                        )
                    }
                    return when (guideResult.status) {
                        GuideWaitStatus.USER_ACTED,
                        GuideWaitStatus.TARGET_REVEALED,
                        -> {
                            env.showThinkingStatus("已操作，正在分析下一步…")
                            val postOutcome = capturePostActionFrame(
                                detail = "高风险操作已自动降级为领航指引，用户已亲自完成（$detail）",
                                caller = caller,
                                token = token,
                            )
                            WriteSafetyResolution.CompletedViaUserGuide(postOutcome)
                        }
                        GuideWaitStatus.CANCELLED -> WriteSafetyResolution.Blocked(
                            HostOpOutcome(
                                ok = false,
                                errorCode = PhoneErrorCodes.CONFIRMATION_CANCELLED,
                                errorMessage = "用户已取消高风险操作指引。",
                                frame = frame,
                            ),
                        )
                        GuideWaitStatus.TIMEOUT -> WriteSafetyResolution.Blocked(
                            HostOpOutcome(
                                ok = false,
                                errorCode = PhoneErrorCodes.CONFIRMATION_TIMEOUT,
                                errorMessage = "等待用户亲自操作高风险目标超时。",
                                frame = frame,
                            ),
                        )
                        GuideWaitStatus.SCREEN_OFF -> WriteSafetyResolution.Blocked(
                            HostOpOutcome(
                                ok = false,
                                errorCode = PhoneErrorCodes.SCREEN_LOCKED,
                                errorMessage = "设备已锁屏，已中止高风险操作。",
                                frame = frame,
                            ),
                        )
                        else -> WriteSafetyResolution.Blocked(
                            HostOpOutcome(
                                ok = false,
                                errorCode = PhoneErrorCodes.CONFIRMATION_DENIED,
                                errorMessage = "$guidePrompt（未自动执行，请由用户亲自确认或点击）。",
                                handoff = true,
                                frame = frame,
                            ),
                        )
                    }
                }

                env.updateIslandStatus(
                    appPackage = frame.packageName,
                    headline = "需要你确认",
                    detail = detail,
                    stepSummary = "待确认",
                )
                val sensitiveKeyword = targetElement?.let { safetyGate.matchedSensitiveKeyword(it) }
                val confirmSummary = when {
                    sensitiveKeyword != null ->
                        "即将在「$friendlyAppName」执行高风险操作「$sensitiveKeyword」（$detail），确认继续吗？"
                    else ->
                        "即将在「$friendlyAppName」中执行「$detail」，请确认是否允许继续？"
                }
                env.highlightConfirmTarget(targetBounds, targetLabel)
                val decision = try {
                    env.requestConfirmation(
                        request = ConfirmationRequest(
                            title = "请确认在「$friendlyAppName」中的操作",
                            summary = confirmSummary,
                            packageName = frame.packageName,
                            actionKind = actionKind,
                            detail = detail,
                            targetBounds = targetBounds,
                            targetAppName = friendlyAppName,
                        ),
                        timeoutMs = confirmationTimeoutMs,
                    )
                } finally {
                    env.highlightConfirmTarget(null, null)
                }
                // Always re-verify active run & screen lock after confirmation returns!
                checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
                    return WriteSafetyResolution.Blocked(
                        HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text),
                    )
                }
                if (decision == ConfirmationDecision.ALLOWED) {
                    // Re-verify live foreground package hasn't switched during the blocking modal.
                    verifyLiveForegroundUnchanged(frame)?.let {
                        return WriteSafetyResolution.Blocked(it)
                    }
                    synchronized(stateLock) {
                        approvedAppsInRun.add(frame.packageName)
                    }
                    WriteSafetyResolution.Proceed
                } else {
                    val failure = confirmationFailure(decision, detail)!!
                    WriteSafetyResolution.Blocked(
                        HostOpOutcome(
                            ok = false,
                            errorCode = failure.errorCode,
                            errorMessage = failure.text,
                            frame = frame,
                        ),
                    )
                }
            }
        }
    }

    private fun verifyLiveForegroundUnchanged(expectedFrame: ScreenFrame): HostOpOutcome? {
        val liveFrame = env.driver()?.captureScreen(allowOcr = false, includeDetails = false)
            ?: return HostOpOutcome(
                ok = false,
                errorCode = PhoneErrorCodes.STALE_SCREEN,
                errorMessage = "Could not verify live foreground screen before action. Capture a fresh screen first.",
            )
        if (liveFrame.packageName != expectedFrame.packageName) {
            return HostOpOutcome(
                ok = false,
                errorCode = PhoneErrorCodes.STALE_SCREEN,
                errorMessage = "Foreground app changed from '${expectedFrame.packageName}' to '${liveFrame.packageName}'. Capture a fresh screen first.",
                frame = liveFrame,
            )
        }
        val liveReadVerdict = safetyGate.checkRead(liveFrame, env.policies(), env.ownPackageName)
        verdictToFailureOutcome(liveReadVerdict, liveFrame)?.let { return it }
        return null
    }

    private fun confirmationFailure(
        decision: ConfirmationDecision,
        actionDescription: String,
    ): PhoneToolOutput? = when (decision) {
        ConfirmationDecision.ALLOWED -> null
        ConfirmationDecision.DENIED -> PhoneToolOutput(
            ok = false,
            text = withGuideHint(
                "User denied confirmation for $actionDescription.",
                PhoneErrorCodes.CONFIRMATION_DENIED,
            ),
            errorCode = PhoneErrorCodes.CONFIRMATION_DENIED,
        )
        ConfirmationDecision.CANCELLED -> PhoneToolOutput(
            ok = false,
            text = withGuideHint(
                "Confirmation cancelled for $actionDescription.",
                PhoneErrorCodes.CONFIRMATION_CANCELLED,
            ),
            errorCode = PhoneErrorCodes.CONFIRMATION_CANCELLED,
        )
        ConfirmationDecision.TIMEOUT -> PhoneToolOutput(
            ok = false,
            text = withGuideHint(
                "Confirmation timed out for $actionDescription.",
                PhoneErrorCodes.CONFIRMATION_TIMEOUT,
            ),
            errorCode = PhoneErrorCodes.CONFIRMATION_TIMEOUT,
        )
    }

    private fun capturePostActionFrame(
        detail: String,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        if (!isTokenActive(caller, token) || env.isScreenLocked()) {
            val failure = checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)
            if (failure != null) {
                return HostOpOutcome(ok = false, errorCode = failure.errorCode, errorMessage = failure.text)
            }
        }
        val cap = captureScreenCheckedInternal(allowOcr = null, includeDetails = false, caller = caller, token = token)
        if (!cap.ok) {
            // If post-action landed on a secure window or blocked page, surface that verdict!
            if (cap.handoff || cap.errorCode in SAFETY_BLOCK_CODES) {
                return cap
            }
            return HostOpOutcome(ok = true, detail = detail, frame = null)
        }
        return HostOpOutcome(ok = true, detail = detail, frame = cap.frame)
    }

    private fun captureScreenCheckedInternal(
        allowOcr: Boolean?,
        includeDetails: Boolean,
        caller: PhoneCaller,
        token: Long,
    ): HostOpOutcome {
        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
            return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
        }
        val driver = env.driver()!!

        val rawFrame: ScreenFrame? = when (allowOcr) {
            false -> driver.captureScreen(allowOcr = false, includeDetails = includeDetails)
            true -> driver.captureScreen(allowOcr = true, includeDetails = includeDetails)
            null -> {
                val a11yOnly = driver.captureScreen(allowOcr = false, includeDetails = includeDetails)
                if (a11yOnly != null &&
                    !a11yOnly.secureWindow &&
                    ScreenFormatter.countVisibleLabeledNodes(a11yOnly) < AUTO_OCR_SPARSE_THRESHOLD
                ) {
                    driver.captureScreen(allowOcr = true, includeDetails = includeDetails) ?: a11yOnly
                } else {
                    a11yOnly
                }
            }
        }

        if (rawFrame == null) {
            return HostOpOutcome(
                ok = false,
                errorCode = PhoneErrorCodes.CAPTURE_FAILED,
                errorMessage = "Failed to capture current screen.",
            )
        }

        val now = env.nowMs()
        val assignedId = "s${screenCounter.incrementAndGet()}"
        val stampedFrame = rawFrame.copy(screenId = assignedId, capturedAtMs = now)

        val readVerdict = safetyGate.checkRead(stampedFrame, env.policies(), env.ownPackageName)
        verdictToFailureOutcome(readVerdict, stampedFrame)?.let { return it }

        ticketCache.register(stampedFrame, now)
        return HostOpOutcome(ok = true, frame = stampedFrame)
    }

    private fun verdictToFailureOutcome(
        verdict: SafetyVerdict,
        frame: ScreenFrame? = null,
    ): HostOpOutcome? = when (verdict) {
        is SafetyVerdict.ALLOW -> null
        is SafetyVerdict.DENY -> HostOpOutcome(
            ok = false,
            errorCode = verdict.code,
            errorMessage = verdict.message,
            frame = frame,
        )
        is SafetyVerdict.HANDOFF_REQUIRED -> HostOpOutcome(
            ok = false,
            errorCode = verdict.code,
            errorMessage = verdict.message,
            handoff = true,
            frame = frame,
        )
        is SafetyVerdict.NEED_CONFIRMATION -> HostOpOutcome(
            ok = false,
            errorCode = PhoneErrorCodes.CONFIRMATION_DENIED,
            errorMessage = verdict.reason,
            frame = frame,
        )
    }

    private fun outcomeToToolOutput(
        outcome: HostOpOutcome,
        successPrefix: String,
    ): PhoneToolOutput {
        if (!outcome.ok) {
            val baseMessage = outcome.errorMessage ?: "Phone operation failed (${outcome.errorCode})."
            return PhoneToolOutput(
                ok = false,
                text = withGuideHint(baseMessage, outcome.errorCode),
                errorCode = outcome.errorCode,
                handoff = outcome.handoff,
                screenId = outcome.frame?.screenId,
                foregroundPackage = outcome.frame?.packageName,
            )
        }
        val frame = outcome.frame
        val prev = synchronized(stateLock) { previousFrame }
        val screenText = if (frame != null) {
            synchronized(stateLock) { previousFrame = frame }
            ScreenFormatter.formatDiff(prev, frame, detail = false)
        } else {
            ""
        }
        val body = buildString {
            if (successPrefix.isNotBlank()) {
                append(successPrefix)
                if (screenText.isNotBlank()) append("\n\n")
            }
            append(screenText)
        }
        return PhoneToolOutput(
            ok = true,
            text = body,
            data = buildMap {
                if (frame != null) {
                    put("screenId", frame.screenId)
                    put("packageName", frame.packageName)
                }
                if (outcome.detail != null) {
                    put("detail", outcome.detail)
                }
            },
            screenId = frame?.screenId,
            foregroundPackage = frame?.packageName,
        )
    }

    private fun withInterjections(
        output: PhoneToolOutput,
        alreadyConsumed: List<String> = emptyList(),
    ): PhoneToolOutput {
        val pending = env.consumeInterjections()
        val all = buildList {
            addAll(alreadyConsumed)
            addAll(pending)
        }.map { it.trim() }.filter { it.isNotEmpty() }

        if (all.isEmpty()) return output

        env.showThinkingStatus("已收到指令，正在调整…")

        val banner = buildString {
            append("[USER_INTERJECTION]\n")
            for (msg in all) {
                append("- ").append(msg).append('\n')
            }
            append("[/USER_INTERJECTION]")
        }
        val updatedText = if (output.text.isBlank()) banner else "${output.text}\n\n$banner"
        val updatedData = output.data.toMutableMap().apply {
            put("interjections", all)
        }
        return output.copy(text = updatedText, data = updatedData)
    }

    private fun rememberCancelledRun(runKey: String) {
        cancelledRuns.add(runKey)
        while (cancelledRuns.size > MAX_CANCELLED_HISTORY) {
            val oldest = cancelledRuns.firstOrNull() ?: break
            cancelledRuns.remove(oldest)
        }
    }

    companion object {
        const val DEFAULT_CONFIRMATION_TIMEOUT_MS = 30_000L
        const val DEFAULT_GUIDE_TIMEOUT_MS = 30_000L
        const val MAX_GUIDE_TIMEOUT_MS = 90_000L
        const val MAX_GUIDE_TRACES = 64
        const val MAX_GUIDE_ANNOTATIONS = 24
        const val DEFAULT_LAUNCH_WAIT_TIMEOUT_MS = 6_000L
        const val LAUNCH_POLL_INTERVAL_MS = 250L
        const val LAUNCH_SETTLE_DELAY_MS = 400L
        const val AUTO_OCR_SPARSE_THRESHOLD = 4
        private const val MAX_CANCELLED_HISTORY = 64
        private const val MAX_TRACE_LABEL_LENGTH = 64
        private const val MAX_TRACE_INSTRUCTION_LENGTH = 160
        private val SECRET_DIGITS_REGEX = Regex("\\d{4,}")

        private const val GUIDE_FALLBACK_HINT =
            "Hint: You can use phone_guide to visually highlight the target on screen and guide the user safely."

        private val GUIDE_FALLBACK_HINT_CODES: Set<String> = setOf(
            PhoneErrorCodes.SECRET_FIELD_BLOCKED,
            PhoneErrorCodes.SYSTEM_PAGE_BLOCKED,
            PhoneErrorCodes.OWN_APP_BLOCKED,
            PhoneErrorCodes.SECURE_WINDOW_HANDOFF,
            PhoneErrorCodes.CONFIRMATION_DENIED,
            PhoneErrorCodes.CONFIRMATION_CANCELLED,
            PhoneErrorCodes.CONFIRMATION_TIMEOUT,
        )

        val TOOL_NAMES: Set<String> = setOf(
            "phone_apps",
            "phone_open",
            "phone_intent",
            "phone_screen",
            "phone_tap",
            "phone_type",
            "phone_scroll",
            "phone_key",
            "phone_collect",
            "phone_run",
            "phone_handoff",
            "phone_guide",
            "phone_guide_clear",
        )

        private val CONFIRM_INTENT_KINDS: Set<String> = setOf(
            "call",
            "dial",
            "sms",
            "sms_draft",
            "send_sms",
            "email",
            "share",
            "payment",
            "pay",
            "uninstall",
            "install",
        )

        private val URI_INTENT_KINDS: Set<String> = setOf(
            "uri",
            "view",
            "open_url",
            "deep_link",
            "deeplink",
        )

        private val CONFIRM_URI_ACTIONS: Set<String> = setOf(
            "android.intent.action.DIAL",
            "android.intent.action.SENDTO",
            "android.intent.action.CALL",
        )

        private val CONFIRM_URI_SCHEMES: Set<String> = setOf(
            "tel",
            "sms",
            "smsto",
            "mms",
            "mmsto",
        )

        internal fun extractUriScheme(rawUri: String): String {
            val idx = rawUri.indexOf(':')
            if (idx <= 0) return ""
            val candidate = rawUri.substring(0, idx).trim().lowercase(Locale.ROOT)
            if (candidate.isEmpty() || !candidate.first().isLetter()) return ""
            if (!candidate.all { it.isLetterOrDigit() || it == '+' || it == '-' || it == '.' }) {
                return ""
            }
            return candidate
        }

        internal fun isConfirmableUriIntent(requestedAction: String, uriScheme: String): Boolean {
            if (uriScheme in CONFIRM_URI_SCHEMES) return true
            return CONFIRM_URI_ACTIONS.any { it.equals(requestedAction, ignoreCase = true) }
        }

        private val WRITE_KEYS: Set<String> = setOf("enter", "delete")

        private val SAFETY_BLOCK_CODES: Set<String> = setOf(
            PhoneErrorCodes.DENIED_PACKAGE,
            PhoneErrorCodes.OWN_APP_BLOCKED,
            PhoneErrorCodes.SYSTEM_PAGE_BLOCKED,
            PhoneErrorCodes.SECRET_FIELD_BLOCKED,
            PhoneErrorCodes.SECURE_WINDOW_HANDOFF,
        )

        private val HANDOFF_OR_BLOCK_ERROR_CODES: Set<String> = setOf(
            PhoneErrorCodes.DENIED_PACKAGE,
            PhoneErrorCodes.OWN_APP_BLOCKED,
            PhoneErrorCodes.SYSTEM_PAGE_BLOCKED,
            PhoneErrorCodes.SECRET_FIELD_BLOCKED,
            PhoneErrorCodes.SECURE_WINDOW_HANDOFF,
            PhoneErrorCodes.HANDOFF_DECLINED,
            PhoneErrorCodes.CONFIRMATION_DENIED,
            PhoneErrorCodes.CONFIRMATION_TIMEOUT,
            PhoneErrorCodes.CONFIRMATION_CANCELLED,
            PhoneErrorCodes.READONLY_MODE_BLOCKED,
            PhoneErrorCodes.GUIDE_MODE_REQUIRES_GUIDE_TOOL,
            PhoneErrorCodes.SCREEN_LOCKED,
            PhoneErrorCodes.A11Y_DISABLED,
            PhoneErrorCodes.A11Y_NOT_CONNECTED,
        )

        private val KNOWN_APP_NAMES: Map<String, String> = mapOf(
            "com.tencent.mm" to "微信",
            "com.eg.android.AlipayGphone" to "支付宝",
            "com.sankuai.meituan" to "美团",
            "me.ele" to "饿了么",
            "com.taobao.taobao" to "淘宝",
            "com.jingdong.app.mall" to "京东",
            "com.xunmeng.pinduoduo" to "拼多多",
            "com.ss.android.ugc.aweme" to "抖音",
            "com.xingin.xhs" to "小红书",
            "com.sina.weibo" to "微博",
            "tv.danmaku.bili" to "哔哩哔哩",
            "com.autonavi.minimap" to "高德地图",
            "com.baidu.BaiduMap" to "百度地图",
            "com.google.android.deskclock" to "时钟",
            "com.android.deskclock" to "时钟",
            "com.android.settings" to "系统设置",
            "com.android.chrome" to "Chrome 浏览器",
            "com.unionpay" to "云闪付",
            "com.google.android.apps.walletnfcrel" to "Google 钱包",
            "com.netease.cloudmusic" to "网易云音乐",
            "com.tencent.qqmusic" to "QQ音乐",
            "com.tencent.mobileqq" to "QQ",
            "com.dianping.v1" to "大众点评",
            "com.sdu.didi.psnger" to "滴滴出行",
            "com.ctrip.ct" to "携程旅行",
            "com.MobileTicket" to "铁路12306",
            "com.icbc" to "中国工商银行",
            "com.chinamworld.main" to "中国建设银行",
            "com.chinamworld.bocmbci" to "中国银行",
            "com.android.bankabc" to "中国农业银行",
            "cmb.pb" to "招商银行",
        )
    }
}
