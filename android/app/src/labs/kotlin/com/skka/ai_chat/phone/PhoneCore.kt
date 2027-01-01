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
        env.updateIslandStatus(
            appPackage = null,
            headline = "Phone agent stopped",
            detail = reason,
            stepSummary = null,
        )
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
                text = "System settings intent is blocked unless systemPages unlock is enabled.",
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

        val prev = synchronized(stateLock) { previousFrame }
        val cap = captureScreenCheckedInternal(allowOcr = allowOcr, includeDetails = detail, caller = caller, token = token)
        if (!cap.ok) {
            return outcomeToToolOutput(cap, successPrefix = "")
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
        return PhoneToolOutput(
            ok = true,
            text = formatted,
            data = mapOf(
                "screenId" to frame.screenId,
                "packageName" to frame.packageName,
                "elementCount" to frame.elements.size,
                "ocrApplied" to frame.ocrApplied,
            ),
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

        return PhoneToolOutput(
            ok = result.ok,
            text = textBuilder.toString(),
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
            text = "User denied confirmation for $actionDescription.",
            errorCode = PhoneErrorCodes.CONFIRMATION_DENIED,
        )
        ConfirmationDecision.CANCELLED -> PhoneToolOutput(
            ok = false,
            text = "Confirmation cancelled for $actionDescription.",
            errorCode = PhoneErrorCodes.CONFIRMATION_CANCELLED,
        )
        ConfirmationDecision.TIMEOUT -> PhoneToolOutput(
            ok = false,
            text = "Confirmation timed out for $actionDescription.",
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
            return PhoneToolOutput(
                ok = false,
                text = outcome.errorMessage ?: "Phone operation failed (${outcome.errorCode}).",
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
        const val DEFAULT_LAUNCH_WAIT_TIMEOUT_MS = 6_000L
        const val LAUNCH_POLL_INTERVAL_MS = 250L
        const val LAUNCH_SETTLE_DELAY_MS = 400L
        const val AUTO_OCR_SPARSE_THRESHOLD = 4
        private const val MAX_CANCELLED_HISTORY = 64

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
