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
            return withInterjections(output, collectedInterjections)
        } finally {
            synchronized(stateLock) {
                inFlightCount = (inFlightCount - 1).coerceAtLeast(0)
            }
        }
    }

    fun endRun(sessionId: String, runId: String) {
        val key = "$sessionId::$runId"
        val shouldCancelPrompts = synchronized(stateLock) {
            if (activeRunKey == key) {
                val hadInFlight = inFlightCount > 0
                if (hadInFlight) {
                    rememberCancelledRun(key)
                    stopReason = "Run ended"
                } else {
                    stopReason = null
                }
                activeToken += 1L
                activeRunKey = null
                approvedAppsInRun.clear()
                previousFrame = null
                ticketCache.invalidateAll()
                true
            } else {
                false
            }
        }
        if (shouldCancelPrompts) {
            onCancelPrompts("run_ended")
            env.clearGuideOverlay()
        }
    }

    fun stopActiveTask(
        reason: String = "Stopped by user",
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
            headline = "Phone agent stopped",
            detail = reason,
            stepSummary = null,
        )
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
            }
            if (activeRunKey == null) {
                activeToken += 1L
                approvedAppsInRun.clear()
                previousFrame = null
                ticketCache.invalidateAll()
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
        val app = (args["app"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val url = (args["url"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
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
        val intentArgs: Map<String, Any?> = when (val nested = args["args"]) {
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

        if (requiresConfirmation) {
            val decision = env.requestConfirmation(
                request = ConfirmationRequest(
                    title = "Confirm intent '$kind'",
                    summary = "Allow phone agent to launch intent '$kind'?",
                    packageName = targetPkg.ifEmpty { "android.intent" },
                    actionKind = "intent:$kind",
                    detail = "kind=$kind args=${intentArgs.keys.sorted().joinToString(",")}",
                ),
                timeoutMs = confirmationTimeoutMs,
            )
            checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let { return it }
            confirmationFailure(decision, "intent '$kind'")?.let { return it }
        }

        env.updateIslandStatus(
            appPackage = targetPkg.ifEmpty { null },
            headline = "Launching intent",
            detail = kind,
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
        val detail = args["detail"] as? Boolean ?: false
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
        env.updateIslandStatus(
            appPackage = frame.packageName,
            headline = "Reading screen",
            detail = "${frame.screenId} (${frame.elements.size} elements)",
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

        if (screenArg == null) {
            return PhoneToolOutput(
                ok = false,
                text = "phone_tap requires either {screen, id}, {screen, x, y}, or {on}.",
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
            null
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

        val host = object : PlanExecutionHost {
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
                    headline = "Running phone plan",
                    detail = "Step $stepIndex/$totalSteps: $action",
                    stepSummary = "$stepIndex/$totalSteps $action",
                )
            }
        }

        val interpreter = PhonePlanInterpreter(host = host, pollIntervalMs = planPollIntervalMs)
        val result = interpreter.execute(plan)

        val stepSummaryLines = result.steps.map { log ->
            val extra = buildString {
                if (log.detail != null) append(" - ").append(log.detail)
                if (log.autoDismissCount > 0) append(" (autoDismiss=").append(log.autoDismissCount).append(')')
            }
            "  ${log.index + 1}. [${log.status}] ${log.action}$extra"
        }

        val textBuilder = StringBuilder()
        if (result.interjected) {
            textBuilder.append("Plan paused after ${result.steps.size}/${plan.steps.size} step(s) due to user interjection.")
        } else if (result.ok) {
            textBuilder.append("Plan completed (${result.steps.size}/${plan.steps.size} steps).")
        } else {
            textBuilder.append("Plan stopped at step ${result.steps.size}/${plan.steps.size}: ${result.errorMessage ?: result.errorCode}")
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

        return PhoneToolOutput(
            ok = result.ok,
            text = finalText,
            data = mapOf(
                "steps" to result.steps.map { it.toMap() },
                "collectedItems" to result.collectedItems,
                "interjected" to result.interjected,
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
            ?: "User manual action required."
        val pkg = ((args["package"] ?: args["packageName"]) as? String)?.trim()?.takeIf { it.isNotEmpty() }

        env.updateIslandStatus(
            appPackage = pkg,
            headline = "Waiting for user",
            detail = reason,
            stepSummary = "Handoff",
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
        val idArg = PhonePlanParser.asInt(args["id"])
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
            headline = if (stepLabel != null) "Guide $stepLabel" else "Guided step",
            detail = instruction,
            stepSummary = stepLabel ?: "Guide",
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
                        parseFloatList(rawBounds, expectedSize = 4, fieldName = "Annotation #$index 'bounds'")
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

    private fun parseNormPoint(raw: Any?, fieldName: String): Result<NormPoint> {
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
            text = "Action '$actionLabel' is blocked in read-only guide mode (${PhoneOperationMode.GUIDE_READONLY.wire}). " +
                "Use phone_guide to visually highlight and instruct the user instead.",
            errorCode = PhoneErrorCodes.READONLY_MODE_BLOCKED,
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

            env.updateIslandStatus(
                appPackage = app,
                headline = "Opening app",
                detail = app,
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
                val decision = env.requestConfirmation(
                    request = ConfirmationRequest(
                        title = "Confirm opening '$scheme:' link",
                        summary = "Allow phone agent to open '$targetUrl'?",
                        packageName = "android.intent",
                        actionKind = "open_url:$scheme",
                        detail = targetUrl,
                    ),
                    timeoutMs = confirmationTimeoutMs,
                )
                checkPreconditions(caller, token, requireUnlocked = true, requireA11y = false)?.let {
                    return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
                }
                confirmationFailure(decision, "URL '$targetUrl'")?.let {
                    return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
                }
            }
            env.updateIslandStatus(
                appPackage = null,
                headline = "Opening URL",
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
        val writeGuard = enforceWriteSafety(
            frame = sourceFrame,
            targetElement = element,
            textToType = null,
            actionKind = if (longPress) "long_tap" else "tap",
            detail = "Tap ${ScreenFormatter.safeDisplayText(element).ifEmpty { "id=${element.id}" }}",
            caller = caller,
            token = token,
            verifyLiveForeground = true,
        )
        if (writeGuard != null) return writeGuard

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
            headline = if (longPress) "Long-pressing element" else "Tapping element",
            detail = ScreenFormatter.safeDisplayText(element).ifEmpty { "id=${element.id}" },
            stepSummary = null,
        )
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
        val writeGuard = enforceWriteSafety(
            frame = sourceFrame,
            targetElement = overlappingElement,
            textToType = null,
            actionKind = if (longPress) "long_tap_coord" else "tap_coord",
            detail = "Tap ($x, $y)" + (overlappingElement?.let { " [${ScreenFormatter.safeDisplayText(it)}]" }.orEmpty()),
            caller = caller,
            token = token,
            verifyLiveForeground = true,
        )
        if (writeGuard != null) return writeGuard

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
            headline = if (longPress) "Long-pressing screen" else "Tapping screen",
            detail = "($x, $y)",
            stepSummary = null,
        )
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
        val writeGuard = enforceWriteSafety(
            frame = sourceFrame,
            targetElement = targetElement,
            textToType = text,
            actionKind = "type",
            detail = "Type into ${targetElement?.let { ScreenFormatter.safeDisplayText(it).ifEmpty { "id=${it.id}" } } ?: "focused field"}",
            caller = caller,
            token = token,
            verifyLiveForeground = true,
        )
        if (writeGuard != null) return writeGuard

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
            headline = "Typing text",
            detail = if (submit) "Input and submit" else "Input text",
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
            headline = "Scrolling",
            detail = "Direction: $direction",
            stepSummary = null,
        )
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
        if (key in WRITE_KEYS) {
            if (frame == null) {
                return HostOpOutcome(
                    ok = false,
                    errorCode = PhoneErrorCodes.CAPTURE_FAILED,
                    errorMessage = "Cannot press write key '$key' because the current screen could not be verified.",
                )
            }
            val writeGuard = enforceWriteSafety(
                frame = frame,
                targetElement = null,
                textToType = null,
                actionKind = "key:$key",
                detail = "Press key '$key'",
                caller = caller,
                token = token,
                verifyLiveForeground = false,
            )
            if (writeGuard != null) return writeGuard
        }

        checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
            return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
        }

        env.updateIslandStatus(
            appPackage = frame?.packageName,
            headline = "Pressing key",
            detail = key,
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

    private fun enforceWriteSafety(
        frame: ScreenFrame,
        targetElement: ScreenElement?,
        textToType: String?,
        actionKind: String,
        detail: String,
        caller: PhoneCaller,
        token: Long,
        verifyLiveForeground: Boolean = false,
    ): HostOpOutcome? {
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
                    verifyLiveForegroundUnchanged(frame)
                } else {
                    null
                }
            }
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
            is SafetyVerdict.NEED_CONFIRMATION -> {
                env.updateIslandStatus(
                    appPackage = frame.packageName,
                    headline = "Confirmation required",
                    detail = detail,
                    stepSummary = "Confirm",
                )
                val decision = env.requestConfirmation(
                    request = ConfirmationRequest(
                        title = "Confirm phone action",
                        summary = verdict.reason,
                        packageName = frame.packageName,
                        actionKind = actionKind,
                        detail = detail,
                    ),
                    timeoutMs = confirmationTimeoutMs,
                )
                // Always re-verify active run & screen lock after confirmation returns!
                checkPreconditions(caller, token, requireUnlocked = true, requireA11y = true)?.let {
                    return HostOpOutcome(ok = false, errorCode = it.errorCode, errorMessage = it.text)
                }
                if (decision == ConfirmationDecision.ALLOWED) {
                    // Re-verify live foreground package hasn't switched during the blocking modal.
                    verifyLiveForegroundUnchanged(frame)?.let { return it }
                    synchronized(stateLock) {
                        approvedAppsInRun.add(frame.packageName)
                    }
                    null
                } else {
                    val failure = confirmationFailure(decision, detail)!!
                    HostOpOutcome(
                        ok = false,
                        errorCode = failure.errorCode,
                        errorMessage = failure.text,
                        frame = frame,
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
    }
}
