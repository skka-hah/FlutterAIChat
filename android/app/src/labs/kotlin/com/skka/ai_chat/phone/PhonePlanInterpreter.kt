package com.skka.ai_chat.phone

sealed class SelectorResolution {
    data class Matched(val element: ScreenElement, val sourceFrame: ScreenFrame) : SelectorResolution()
    data class NotFound(val reason: String) : SelectorResolution()
    data class Ambiguous(val count: Int, val candidates: List<ScreenElement>) : SelectorResolution()
    data class StaleScreen(val code: String, val reason: String) : SelectorResolution()
}

object SelectorMatcher {
    fun resolve(
        currentFrame: ScreenFrame,
        selector: PhoneSelector,
        screenLookup: (String) -> ScreenTicketResult,
    ): SelectorResolution {
        return when (selector) {
            is PhoneSelector.ByScreenId -> {
                when (val lookup = screenLookup(selector.screen)) {
                    is ScreenTicketResult.Invalid -> {
                        val code = if (lookup.status == TicketConsumeStatus.EXPIRED) {
                            PhoneErrorCodes.TICKET_EXPIRED
                        } else {
                            PhoneErrorCodes.STALE_SCREEN
                        }
                        SelectorResolution.StaleScreen(code, lookup.message)
                    }
                    is ScreenTicketResult.Valid -> {
                        val element = lookup.frame.elements.firstOrNull { it.id == selector.id }
                            ?: return SelectorResolution.NotFound(
                                "Element id=${selector.id} not found on screen '${selector.screen}'.",
                            )
                        SelectorResolution.Matched(element, lookup.frame)
                    }
                }
            }

            is PhoneSelector.ByQuery -> {
                val matches = matchQuery(currentFrame.elements, selector)
                if (matches.isEmpty()) {
                    return SelectorResolution.NotFound("No element matched selector $selector.")
                }

                if (selector.index != null) {
                    val chosen = matches.getOrNull(selector.index)
                        ?: return SelectorResolution.NotFound(
                            "Selector index=${selector.index} out of range (${matches.size} match(es)).",
                        )
                    return SelectorResolution.Matched(chosen, currentFrame)
                }

                if (matches.size == 1) {
                    return SelectorResolution.Matched(matches.first(), currentFrame)
                }

                // Exact text/desc tie-breaker when substring matches multiple elements.
                val narrowed = narrowExactMatches(matches, selector)
                if (narrowed.size == 1) {
                    return SelectorResolution.Matched(narrowed.first(), currentFrame)
                }

                SelectorResolution.Ambiguous(matches.size, matches)
            }
        }
    }

    fun matchAll(frame: ScreenFrame, selector: PhoneSelector?): List<ScreenElement> {
        if (selector == null) {
            return frame.elements.filter {
                it.bounds.isValid && (it.text.isNotBlank() || it.contentDesc.isNotBlank())
            }
        }
        return when (selector) {
            is PhoneSelector.ByScreenId -> frame.elements.filter { it.id == selector.id }
            is PhoneSelector.ByQuery -> {
                val matches = matchQuery(frame.elements, selector)
                if (selector.index != null) {
                    listOfNotNull(matches.getOrNull(selector.index))
                } else {
                    matches
                }
            }
        }
    }

    private fun matchQuery(
        elements: List<ScreenElement>,
        query: PhoneSelector.ByQuery,
    ): List<ScreenElement> {
        return elements.filter { el ->
            val textOk = when {
                query.text == null -> true
                // Many Android icon buttons expose their label via contentDescription with empty text.
                query.desc == null ->
                    el.text.contains(query.text, ignoreCase = true) ||
                        el.contentDesc.contains(query.text, ignoreCase = true)
                else -> el.text.contains(query.text, ignoreCase = true)
            }
            val descOk = query.desc == null || el.contentDesc.contains(query.desc, ignoreCase = true)
            val viewIdOk = query.viewId == null || matchesViewId(el.viewId, query.viewId)
            val roleOk = query.role == null || matchesRole(el.role, query.role)
            textOk && descOk && viewIdOk && roleOk
        }
    }

    private fun narrowExactMatches(
        matches: List<ScreenElement>,
        query: PhoneSelector.ByQuery,
    ): List<ScreenElement> {
        if (query.text != null) {
            val exactText = matches.filter { it.text.trim().equals(query.text.trim(), ignoreCase = true) }
            if (exactText.size == 1) return exactText
            if (query.desc == null) {
                val exactDesc = matches.filter { it.contentDesc.trim().equals(query.text.trim(), ignoreCase = true) }
                if (exactDesc.size == 1) return exactDesc
            }
        }
        if (query.desc != null) {
            val exact = matches.filter { it.contentDesc.trim().equals(query.desc.trim(), ignoreCase = true) }
            if (exact.size == 1) return exact
        }
        return matches
    }

    private fun matchesViewId(actual: String, expected: String): Boolean {
        if (actual.isBlank()) return false
        val normalizedActual = actual.trim()
        val normalizedExpected = expected.trim()
        if (normalizedActual.equals(normalizedExpected, ignoreCase = true)) return true
        val suffix = normalizedActual.substringAfter(":id/", "")
        return suffix.isNotEmpty() && suffix.equals(normalizedExpected, ignoreCase = true)
    }

    private fun matchesRole(actual: String, expected: String): Boolean {
        if (actual.isBlank()) return false
        val normalizedActual = actual.trim()
        val normalizedExpected = expected.trim()
        if (normalizedActual.equals(normalizedExpected, ignoreCase = true)) return true
        val short = normalizedActual.substringAfterLast('.')
        return short.equals(normalizedExpected, ignoreCase = true)
    }
}

object ConditionEvaluator {
    fun evaluate(
        condition: PhoneCondition,
        frame: ScreenFrame,
        beforeDigest: String?,
        screenLookup: (String) -> ScreenTicketResult,
    ): Boolean {
        return when (condition) {
            is PhoneCondition.Exists -> {
                when (SelectorMatcher.resolve(frame, condition.on, screenLookup)) {
                    is SelectorResolution.Matched,
                    is SelectorResolution.Ambiguous,
                    -> true
                    is SelectorResolution.NotFound,
                    is SelectorResolution.StaleScreen,
                    -> false
                }
            }

            is PhoneCondition.Gone -> {
                when (SelectorMatcher.resolve(frame, condition.on, screenLookup)) {
                    is SelectorResolution.NotFound -> true
                    is SelectorResolution.Matched,
                    is SelectorResolution.Ambiguous,
                    is SelectorResolution.StaleScreen,
                    -> false
                }
            }

            is PhoneCondition.App -> frame.packageName == condition.packageName

            is PhoneCondition.Changed -> {
                beforeDigest != null && ScreenFormatter.digest(frame) != beforeDigest
            }

            is PhoneCondition.TextEquals -> {
                val matches = SelectorMatcher.matchAll(frame, condition.on)
                matches.any { el ->
                    val actual = if (PhoneSafetyGate().isSecretElement(el)) {
                        ScreenFormatter.PROTECTED_INPUT_PLACEHOLDER
                    } else {
                        el.text.trim()
                    }
                    actual == condition.text.trim()
                }
            }

            is PhoneCondition.AnyOf -> condition.conditions.any {
                evaluate(it, frame, beforeDigest, screenLookup)
            }

            is PhoneCondition.AllOf -> condition.conditions.all {
                evaluate(it, frame, beforeDigest, screenLookup)
            }
        }
    }
}

internal data class HostOpOutcome(
    val ok: Boolean,
    val detail: String? = null,
    val errorCode: String? = null,
    val errorMessage: String? = null,
    val handoff: Boolean = false,
    val frame: ScreenFrame? = null,
    val collectedItems: List<String> = emptyList(),
)

internal interface PlanExecutionHost {
    fun env(): PhoneEnv
    fun safetyGate(): PhoneSafetyGate
    fun checkActive(): HostOpOutcome?
    fun captureScreenChecked(allowOcr: Boolean?, includeDetails: Boolean): HostOpOutcome
    fun lookupScreen(screenId: String): ScreenTicketResult
    fun executeOpen(app: String?, url: String?): HostOpOutcome
    fun executeTapElement(
        sourceFrame: ScreenFrame,
        element: ScreenElement,
        longPress: Boolean,
        consumeScreenId: String?,
    ): HostOpOutcome
    fun executeType(
        sourceFrame: ScreenFrame,
        targetElement: ScreenElement?,
        text: String,
        submit: Boolean,
        consumeScreenId: String?,
    ): HostOpOutcome
    fun executeScroll(
        sourceFrame: ScreenFrame,
        targetElement: ScreenElement?,
        direction: String,
        consumeScreenId: String?,
    ): HostOpOutcome
    fun executeKey(key: String): HostOpOutcome
    fun executeCollect(
        on: PhoneSelector?,
        maxPages: Int,
        direction: String,
        until: PhoneCondition?,
    ): HostOpOutcome
    fun tapBenignDismiss(element: ScreenElement): Boolean
    fun consumeMidPlanInterjections(): List<String>
    fun reportStepProgress(stepIndex: Int, totalSteps: Int, action: String, pkg: String?)
}

internal class PhonePlanInterpreter(
    private val host: PlanExecutionHost,
    private val pollIntervalMs: Long = DEFAULT_POLL_INTERVAL_MS,
) {
    fun execute(plan: PhonePlan): PlanExecutionResult {
        val logs = mutableListOf<StepExecutionLog>()
        val collected = mutableListOf<String>()
        var lastFrame: ScreenFrame? = null

        for ((index, step) in plan.steps.withIndex()) {
            host.checkActive()?.let { inactive ->
                return PlanExecutionResult(
                    ok = false,
                    steps = logs,
                    collectedItems = collected,
                    lastFrame = lastFrame,
                    errorCode = inactive.errorCode,
                    errorMessage = inactive.errorMessage,
                    handoff = inactive.handoff,
                )
            }

            // If the user sent an interjection mid-plan, stop cleanly so the LLM can adapt.
            if (index > 0 && host.consumeMidPlanInterjections().isNotEmpty()) {
                return PlanExecutionResult(
                    ok = true,
                    steps = logs,
                    collectedItems = collected,
                    lastFrame = lastFrame,
                    interjected = true,
                )
            }

            host.reportStepProgress(index + 1, plan.steps.size, step.actionName, lastFrame?.packageName)

            val needsPreCapture = step.expect != null ||
                step is PhonePlanStep.Tap ||
                step is PhonePlanStep.Type ||
                step is PhonePlanStep.Scroll ||
                step is PhonePlanStep.Wait

            var beforeFrame: ScreenFrame? = lastFrame
            if (needsPreCapture && step !is PhonePlanStep.Open) {
                val cap = host.captureScreenChecked(allowOcr = null, includeDetails = false)
                if (!cap.ok) {
                    logs.add(
                        StepExecutionLog(
                            index = index,
                            action = step.actionName,
                            status = "failed",
                            errorCode = cap.errorCode,
                            detail = cap.errorMessage,
                        ),
                    )
                    return PlanExecutionResult(
                        ok = false,
                        steps = logs,
                        collectedItems = collected,
                        lastFrame = lastFrame,
                        errorCode = cap.errorCode,
                        errorMessage = cap.errorMessage,
                        handoff = cap.handoff,
                    )
                }
                beforeFrame = cap.frame
                lastFrame = cap.frame
            } else if (step is PhonePlanStep.Open && step.expect != null && beforeFrame == null) {
                val cap = host.captureScreenChecked(allowOcr = false, includeDetails = false)
                if (cap.ok) {
                    beforeFrame = cap.frame
                }
            }

            val beforeDigest = beforeFrame?.let { ScreenFormatter.digest(it) }

            val stepResult = runStep(index, step, beforeFrame, beforeDigest)
            if (stepResult.frame != null) {
                lastFrame = stepResult.frame
            }
            if (stepResult.collectedItems.isNotEmpty()) {
                collected.addAll(stepResult.collectedItems)
            }
            logs.add(stepResult.log)

            if (!stepResult.proceed) {
                return PlanExecutionResult(
                    ok = false,
                    steps = logs,
                    collectedItems = collected,
                    lastFrame = lastFrame,
                    errorCode = stepResult.errorCode,
                    errorMessage = stepResult.errorMessage,
                    handoff = stepResult.handoff,
                )
            }

            // Evaluate `expect` unless the step was skipped as optional missing target.
            if (step.expect != null && stepResult.log.status != "skipped") {
                val timeoutMs = (step.timeoutMs ?: PhonePlanParser.DEFAULT_WAIT_TIMEOUT_MS)
                    .coerceAtMost(PhonePlanParser.MAX_TIMEOUT_MS)
                val waitOutcome = waitForCondition(
                    condition = step.expect!!,
                    beforeDigest = beforeDigest,
                    timeoutMs = timeoutMs,
                    timeoutErrorCode = PhoneErrorCodes.EXPECTATION_FAILED,
                )
                if (waitOutcome.frame != null) {
                    lastFrame = waitOutcome.frame
                }
                if (waitOutcome.autoDismissCount > 0 || waitOutcome.frame != null) {
                    val lastLog = logs.removeAt(logs.lastIndex)
                    logs.add(
                        lastLog.copy(
                            autoDismissCount = lastLog.autoDismissCount + waitOutcome.autoDismissCount,
                            screenId = waitOutcome.frame?.screenId ?: lastLog.screenId,
                            status = if (waitOutcome.ok) lastLog.status else "failed",
                            errorCode = if (waitOutcome.ok) lastLog.errorCode else waitOutcome.errorCode,
                            detail = if (waitOutcome.ok) lastLog.detail else waitOutcome.errorMessage,
                        ),
                    )
                }
                if (!waitOutcome.ok) {
                    return PlanExecutionResult(
                        ok = false,
                        steps = logs,
                        collectedItems = collected,
                        lastFrame = lastFrame,
                        errorCode = waitOutcome.errorCode,
                        errorMessage = waitOutcome.errorMessage,
                        handoff = waitOutcome.handoff,
                    )
                }
            }
        }

        // Ensure final screen is captured if none captured yet.
        if (lastFrame == null) {
            val finalCap = host.captureScreenChecked(allowOcr = null, includeDetails = false)
            if (finalCap.ok) {
                lastFrame = finalCap.frame
            }
        }

        return PlanExecutionResult(
            ok = true,
            steps = logs,
            collectedItems = collected,
            lastFrame = lastFrame,
        )
    }

    private data class SingleStepOutcome(
        val proceed: Boolean,
        val log: StepExecutionLog,
        val frame: ScreenFrame? = null,
        val collectedItems: List<String> = emptyList(),
        val errorCode: String? = null,
        val errorMessage: String? = null,
        val handoff: Boolean = false,
    )

    private fun runStep(
        index: Int,
        step: PhonePlanStep,
        currentFrame: ScreenFrame?,
        beforeDigest: String?,
    ): SingleStepOutcome {
        return when (step) {
            is PhonePlanStep.Open -> {
                val res = host.executeOpen(step.app, step.url)
                toSingleStepOutcome(index, step.actionName, res)
            }

            is PhonePlanStep.Tap -> {
                val frame = currentFrame!!
                when (val resolved = SelectorMatcher.resolve(frame, step.on, host::lookupScreen)) {
                    is SelectorResolution.NotFound -> {
                        if (step.optional) {
                            SingleStepOutcome(
                                proceed = true,
                                log = StepExecutionLog(
                                    index = index,
                                    action = step.actionName,
                                    status = "skipped",
                                    detail = "Optional target missing: ${resolved.reason}",
                                    screenId = frame.screenId,
                                ),
                                frame = frame,
                            )
                        } else {
                            SingleStepOutcome(
                                proceed = false,
                                log = StepExecutionLog(
                                    index = index,
                                    action = step.actionName,
                                    status = "failed",
                                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                                    detail = resolved.reason,
                                    screenId = frame.screenId,
                                ),
                                frame = frame,
                                errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                                errorMessage = resolved.reason,
                            )
                        }
                    }

                    is SelectorResolution.Ambiguous -> {
                        val msg = "Target selector matched ${resolved.count} elements; disambiguate with index or more attributes."
                        SingleStepOutcome(
                            proceed = false,
                            log = StepExecutionLog(
                                index = index,
                                action = step.actionName,
                                status = "failed",
                                errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                                detail = msg,
                                screenId = frame.screenId,
                            ),
                            frame = frame,
                            errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                            errorMessage = msg,
                        )
                    }

                    is SelectorResolution.StaleScreen -> {
                        SingleStepOutcome(
                            proceed = false,
                            log = StepExecutionLog(
                                index = index,
                                action = step.actionName,
                                status = "failed",
                                errorCode = resolved.code,
                                detail = resolved.reason,
                                screenId = frame.screenId,
                            ),
                            frame = frame,
                            errorCode = resolved.code,
                            errorMessage = resolved.reason,
                        )
                    }

                    is SelectorResolution.Matched -> {
                        val consumeScreen = (step.on as? PhoneSelector.ByScreenId)?.screen
                        val res = host.executeTapElement(
                            sourceFrame = resolved.sourceFrame,
                            element = resolved.element,
                            longPress = step.longPress,
                            consumeScreenId = consumeScreen,
                        )
                        toSingleStepOutcome(index, step.actionName, res)
                    }
                }
            }

            is PhonePlanStep.Type -> {
                val frame = currentFrame!!
                var targetFrame = frame
                var targetElement: ScreenElement? = null
                var consumeScreen: String? = null

                if (step.on != null) {
                    when (val resolved = SelectorMatcher.resolve(frame, step.on, host::lookupScreen)) {
                        is SelectorResolution.NotFound -> {
                            return if (step.optional) {
                                SingleStepOutcome(
                                    proceed = true,
                                    log = StepExecutionLog(
                                        index = index,
                                        action = step.actionName,
                                        status = "skipped",
                                        detail = "Optional input target missing: ${resolved.reason}",
                                        screenId = frame.screenId,
                                    ),
                                    frame = frame,
                                )
                            } else {
                                SingleStepOutcome(
                                    proceed = false,
                                    log = StepExecutionLog(
                                        index = index,
                                        action = step.actionName,
                                        status = "failed",
                                        errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                                        detail = resolved.reason,
                                        screenId = frame.screenId,
                                    ),
                                    frame = frame,
                                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                                    errorMessage = resolved.reason,
                                )
                            }
                        }

                        is SelectorResolution.Ambiguous -> {
                            val msg = "Type target matched ${resolved.count} elements; disambiguate."
                            return SingleStepOutcome(
                                proceed = false,
                                log = StepExecutionLog(
                                    index = index,
                                    action = step.actionName,
                                    status = "failed",
                                    errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                                    detail = msg,
                                    screenId = frame.screenId,
                                ),
                                frame = frame,
                                errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                                errorMessage = msg,
                            )
                        }

                        is SelectorResolution.StaleScreen -> {
                            return SingleStepOutcome(
                                proceed = false,
                                log = StepExecutionLog(
                                    index = index,
                                    action = step.actionName,
                                    status = "failed",
                                    errorCode = resolved.code,
                                    detail = resolved.reason,
                                    screenId = frame.screenId,
                                ),
                                frame = frame,
                                errorCode = resolved.code,
                                errorMessage = resolved.reason,
                            )
                        }

                        is SelectorResolution.Matched -> {
                            targetFrame = resolved.sourceFrame
                            targetElement = resolved.element
                            consumeScreen = (step.on as? PhoneSelector.ByScreenId)?.screen
                        }
                    }
                }

                val res = host.executeType(
                    sourceFrame = targetFrame,
                    targetElement = targetElement,
                    text = step.text,
                    submit = step.submit,
                    consumeScreenId = consumeScreen,
                )
                toSingleStepOutcome(index, step.actionName, res)
            }

            is PhonePlanStep.Scroll -> {
                val frame = currentFrame!!
                var targetFrame = frame
                var targetElement: ScreenElement? = null
                var consumeScreen: String? = null

                if (step.on != null) {
                    when (val resolved = SelectorMatcher.resolve(frame, step.on, host::lookupScreen)) {
                        is SelectorResolution.NotFound -> {
                            return if (step.optional) {
                                SingleStepOutcome(
                                    proceed = true,
                                    log = StepExecutionLog(
                                        index = index,
                                        action = step.actionName,
                                        status = "skipped",
                                        detail = "Optional scroll container missing: ${resolved.reason}",
                                        screenId = frame.screenId,
                                    ),
                                    frame = frame,
                                )
                            } else {
                                SingleStepOutcome(
                                    proceed = false,
                                    log = StepExecutionLog(
                                        index = index,
                                        action = step.actionName,
                                        status = "failed",
                                        errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                                        detail = resolved.reason,
                                        screenId = frame.screenId,
                                    ),
                                    frame = frame,
                                    errorCode = PhoneErrorCodes.ELEMENT_NOT_FOUND,
                                    errorMessage = resolved.reason,
                                )
                            }
                        }

                        is SelectorResolution.Ambiguous -> {
                            val msg = "Scroll target matched ${resolved.count} elements; disambiguate."
                            return SingleStepOutcome(
                                proceed = false,
                                log = StepExecutionLog(
                                    index = index,
                                    action = step.actionName,
                                    status = "failed",
                                    errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                                    detail = msg,
                                    screenId = frame.screenId,
                                ),
                                frame = frame,
                                errorCode = PhoneErrorCodes.AMBIGUOUS_TARGET,
                                errorMessage = msg,
                            )
                        }

                        is SelectorResolution.StaleScreen -> {
                            return SingleStepOutcome(
                                proceed = false,
                                log = StepExecutionLog(
                                    index = index,
                                    action = step.actionName,
                                    status = "failed",
                                    errorCode = resolved.code,
                                    detail = resolved.reason,
                                    screenId = frame.screenId,
                                ),
                                frame = frame,
                                errorCode = resolved.code,
                                errorMessage = resolved.reason,
                            )
                        }

                        is SelectorResolution.Matched -> {
                            targetFrame = resolved.sourceFrame
                            targetElement = resolved.element
                            consumeScreen = (step.on as? PhoneSelector.ByScreenId)?.screen
                        }
                    }
                }

                val res = host.executeScroll(
                    sourceFrame = targetFrame,
                    targetElement = targetElement,
                    direction = step.direction,
                    consumeScreenId = consumeScreen,
                )
                toSingleStepOutcome(index, step.actionName, res)
            }

            is PhonePlanStep.Key -> {
                val res = host.executeKey(step.key)
                toSingleStepOutcome(index, step.actionName, res)
            }

            is PhonePlanStep.Wait -> {
                val timeoutMs = (step.timeoutMs ?: PhonePlanParser.DEFAULT_WAIT_TIMEOUT_MS)
                    .coerceAtMost(PhonePlanParser.MAX_TIMEOUT_MS)
                val waitOutcome = waitForCondition(
                    condition = step.until,
                    beforeDigest = beforeDigest,
                    timeoutMs = timeoutMs,
                    timeoutErrorCode = PhoneErrorCodes.WAIT_TIMEOUT,
                )
                SingleStepOutcome(
                    proceed = waitOutcome.ok,
                    log = StepExecutionLog(
                        index = index,
                        action = step.actionName,
                        status = if (waitOutcome.ok) "ok" else "failed",
                        detail = if (waitOutcome.ok) "condition satisfied" else waitOutcome.errorMessage,
                        errorCode = waitOutcome.errorCode,
                        autoDismissCount = waitOutcome.autoDismissCount,
                        screenId = waitOutcome.frame?.screenId,
                    ),
                    frame = waitOutcome.frame,
                    errorCode = waitOutcome.errorCode,
                    errorMessage = waitOutcome.errorMessage,
                    handoff = waitOutcome.handoff,
                )
            }

            is PhonePlanStep.Collect -> {
                val res = host.executeCollect(
                    on = step.on,
                    maxPages = step.maxPages,
                    direction = step.direction,
                    until = step.until,
                )
                toSingleStepOutcome(index, step.actionName, res)
            }

            is PhonePlanStep.Read -> {
                val res = host.captureScreenChecked(allowOcr = null, includeDetails = false)
                toSingleStepOutcome(index, step.actionName, res)
            }
        }
    }

    private data class WaitOutcome(
        val ok: Boolean,
        val frame: ScreenFrame?,
        val autoDismissCount: Int,
        val errorCode: String? = null,
        val errorMessage: String? = null,
        val handoff: Boolean = false,
    )

    private fun waitForCondition(
        condition: PhoneCondition,
        beforeDigest: String?,
        timeoutMs: Long,
        timeoutErrorCode: String,
    ): WaitOutcome {
        val env = host.env()
        val safetyGate = host.safetyGate()
        val deadlineMs = env.nowMs() + timeoutMs
        var autoDismissCount = 0
        var lastFrame: ScreenFrame? = null

        while (true) {
            host.checkActive()?.let { inactive ->
                return WaitOutcome(
                    ok = false,
                    frame = lastFrame,
                    autoDismissCount = autoDismissCount,
                    errorCode = inactive.errorCode,
                    errorMessage = inactive.errorMessage,
                    handoff = inactive.handoff,
                )
            }

            val cap = host.captureScreenChecked(allowOcr = null, includeDetails = false)
            if (!cap.ok) {
                return WaitOutcome(
                    ok = false,
                    frame = lastFrame,
                    autoDismissCount = autoDismissCount,
                    errorCode = cap.errorCode,
                    errorMessage = cap.errorMessage,
                    handoff = cap.handoff,
                )
            }

            val frame = cap.frame!!
            lastFrame = frame

            if (ConditionEvaluator.evaluate(condition, frame, beforeDigest, host::lookupScreen)) {
                return WaitOutcome(
                    ok = true,
                    frame = frame,
                    autoDismissCount = autoDismissCount,
                )
            }

            if (env.policies().autoDismissEnabled && autoDismissCount < MAX_AUTO_DISMISS_PER_STEP) {
                val benignCandidate = frame.elements.firstOrNull { el ->
                    el.bounds.isValid && safetyGate.isBenignDismissElement(el)
                }
                if (benignCandidate != null && host.tapBenignDismiss(benignCandidate)) {
                    autoDismissCount += 1
                    val remainingAfterDismiss = deadlineMs - env.nowMs()
                    if (remainingAfterDismiss > 0L) {
                        env.sleepMs(minOf(pollIntervalMs, remainingAfterDismiss))
                        continue
                    }
                    // Even if clock hit deadline, check one more time on next capture if desired;
                    // otherwise fall through to timeout check below.
                }
            }

            val remaining = deadlineMs - env.nowMs()
            if (remaining <= 0L) {
                return WaitOutcome(
                    ok = false,
                    frame = lastFrame,
                    autoDismissCount = autoDismissCount,
                    errorCode = timeoutErrorCode,
                    errorMessage = "Condition $condition not met within ${timeoutMs}ms.",
                )
            }

            env.sleepMs(minOf(pollIntervalMs, remaining))
        }
    }

    private fun toSingleStepOutcome(
        index: Int,
        action: String,
        res: HostOpOutcome,
    ): SingleStepOutcome {
        return SingleStepOutcome(
            proceed = res.ok,
            log = StepExecutionLog(
                index = index,
                action = action,
                status = if (res.ok) "ok" else "failed",
                detail = if (res.ok) res.detail else res.errorMessage,
                errorCode = res.errorCode,
                screenId = res.frame?.screenId,
            ),
            frame = res.frame,
            collectedItems = res.collectedItems,
            errorCode = res.errorCode,
            errorMessage = res.errorMessage,
            handoff = res.handoff,
        )
    }

    companion object {
        const val MAX_AUTO_DISMISS_PER_STEP = 3
        const val DEFAULT_POLL_INTERVAL_MS = 400L
    }
}
