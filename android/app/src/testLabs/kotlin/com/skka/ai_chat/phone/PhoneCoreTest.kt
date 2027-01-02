package com.skka.ai_chat.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PhoneCoreTest {
    private val caller = PhoneCaller(sessionId = "s1", runId = "r1", callId = "c1")

    @Test
    fun allThirteenToolsDispatchCleanly() {
        val env = FakePhoneEnv()
        env.currentPolicies = PhonePolicies.default().copy(
            alwaysAllowEnabled = true,
            alwaysAllowPackages = listOf("com.example.shop"),
        )
        val core = PhoneCore(env = env, planPollIntervalMs = 50L)

        assertEquals(13, PhoneCore.TOOL_NAMES.size)

        // 1. phone_apps
        val appsOut = core.dispatch("phone_apps", mapOf("query" to "Shop"), caller)
        assertTrue(appsOut.ok)
        assertTrue(appsOut.text.contains("com.example.shop"))

        // 2. phone_open
        val openOut = core.dispatch("phone_open", mapOf("app" to "Shop Demo"), caller)
        assertTrue(openOut.ok)
        assertEquals("com.example.shop", openOut.foregroundPackage)

        // 3. phone_intent (view intent without confirmation + confirmable call intent)
        val viewIntent = core.dispatch("phone_intent", mapOf("kind" to "view", "uri" to "https://example.com"), caller)
        assertTrue(viewIntent.ok)
        val callIntent = core.dispatch("phone_intent", mapOf("kind" to "dial", "number" to "10086"), caller)
        assertTrue(callIntent.ok)
        assertEquals(1, env.confirmationRequests.size)

        // 4. phone_screen
        val screenOut = core.dispatch("phone_screen", mapOf("detail" to true), caller)
        assertTrue(screenOut.ok)
        val sId = screenOut.screenId!!
        assertTrue(screenOut.text.contains(ScreenFormatter.UNTRUSTED_DATA_REMINDER))
        assertTrue(screenOut.text.contains("@("))

        // 5. phone_tap
        val tapOut = core.dispatch("phone_tap", mapOf("screen" to sId, "id" to 2), caller)
        assertTrue(tapOut.ok)
        assertNotEquals(sId, tapOut.screenId)

        // 6. phone_type
        val typeOut = core.dispatch(
            "phone_type",
            mapOf("screen" to tapOut.screenId!!, "id" to 1, "text" to "latte", "submit" to true),
            caller,
        )
        assertTrue(typeOut.ok)

        // 7. phone_scroll
        val scrollOut = core.dispatch("phone_scroll", mapOf("direction" to "down"), caller)
        assertTrue(scrollOut.ok)

        // 8. phone_key
        val keyOut = core.dispatch("phone_key", mapOf("key" to "back"), caller)
        assertTrue(keyOut.ok)

        // 9. phone_collect
        val collectOut = core.dispatch("phone_collect", mapOf("max_pages" to 2), caller)
        assertTrue(collectOut.ok)
        @Suppress("UNCHECKED_CAST")
        val collected = collectOut.data["items"] as List<String>
        assertTrue(collected.contains("Coffee Beans"))

        // 10. phone_run
        val runOut = core.dispatch("phone_run", mapOf("steps" to listOf(mapOf("action" to "read"))), caller)
        assertTrue(runOut.ok)

        // 11. phone_handoff
        val handoffOut = core.dispatch("phone_handoff", mapOf("reason" to "Complete captcha"), caller)
        assertTrue(handoffOut.ok)
        assertTrue(handoffOut.handoff)

        // 12. phone_guide
        val guideOut = core.dispatch(
            "phone_guide",
            mapOf("instruction" to "Tap Go", "on" to mapOf("text" to "Go")),
            caller,
        )
        assertTrue(guideOut.ok)
        assertEquals("NON_BLOCKING", guideOut.data["guideStatus"])

        // 13. phone_guide_clear
        val clearOut = core.dispatch("phone_guide_clear", emptyMap(), caller)
        assertTrue(clearOut.ok)
        assertEquals(1, env.clearGuideOverlayCount)

        // Unknown tool rejected
        val unknownOut = core.dispatch("phone_reboot", emptyMap(), caller)
        assertFalse(unknownOut.ok)
        assertEquals(PhoneErrorCodes.UNKNOWN_TOOL, unknownOut.errorCode)

        core.endRun(caller.sessionId, caller.runId)
        assertFalse(core.isBusy())
        assertEquals(2, env.clearGuideOverlayCount)
    }

    @Test
    fun staleExpiredAndReplayedScreenTicketsRejected() {
        val env = FakePhoneEnv()
        env.currentPolicies = PhonePolicies.default().copy(
            alwaysAllowEnabled = true,
            alwaysAllowPackages = listOf("com.example.shop"),
        )
        val core = PhoneCore(env = env, ticketTtlMs = 15_000L)

        // Unknown screenId rejected.
        val unknown = core.dispatch("phone_tap", mapOf("screen" to "s999", "id" to 1), caller)
        assertFalse(unknown.ok)
        assertEquals(PhoneErrorCodes.STALE_SCREEN, unknown.errorCode)

        // Capture s1 and consume via tap -> replay of s1 rejected.
        val s1 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        val firstTap = core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 2), caller)
        assertTrue(firstTap.ok)
        val replayTap = core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 2), caller)
        assertFalse(replayTap.ok)
        assertEquals(PhoneErrorCodes.STALE_SCREEN, replayTap.errorCode)

        // Capture sN, advance clock past 15s TTL -> coordinate tap rejected as expired.
        val freshId = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        env.clockMs += 15_001L
        val expiredTap = core.dispatch("phone_tap", mapOf("screen" to freshId, "x" to 100, "y" to 240), caller)
        assertFalse(expiredTap.ok)
        assertEquals(PhoneErrorCodes.TICKET_EXPIRED, expiredTap.errorCode)
    }

    @Test
    fun coordinateTapCannotBypassSecretFieldOrSensitiveKeyword() {
        val env = FakePhoneEnv()
        env.currentPolicies = PhonePolicies.default().copy(
            alwaysAllowEnabled = true,
            alwaysAllowPackages = listOf("com.example.shop"),
        )
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            elements = listOf(
                FakePhoneDriver.elem(
                    id = 1,
                    text = "mySecret999",
                    password = true,
                    editable = true,
                    bounds = RectBounds(100, 100, 400, 200),
                ),
                FakePhoneDriver.elem(
                    id = 2,
                    text = "立即支付",
                    bounds = RectBounds(100, 300, 400, 400),
                ),
            ),
        )
        env.confirmationHandler = { _, _ -> ConfirmationDecision.DENIED }

        val core = PhoneCore(env = env)
        val s1 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!

        // Coordinate tap inside password field is hard-blocked.
        val secretTap = core.dispatch("phone_tap", mapOf("screen" to s1, "x" to 250, "y" to 150), caller)
        assertFalse(secretTap.ok)
        assertEquals(PhoneErrorCodes.SECRET_FIELD_BLOCKED, secretTap.errorCode)

        // Coordinate tap inside sensitive button triggers confirmation (and fails when denied).
        val s2 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        val payTap = core.dispatch("phone_tap", mapOf("screen" to s2, "x" to 250, "y" to 350), caller)
        assertFalse(payTap.ok)
        assertEquals(PhoneErrorCodes.CONFIRMATION_DENIED, payTap.errorCode)
        assertEquals(1, env.confirmationRequests.size)
    }

    @Test
    fun automaticOcrTriggersOnSparseTreeOnly() {
        val env = FakePhoneEnv()
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            elements = listOf(
                FakePhoneDriver.elem(1, text = "Canvas Only"),
            ),
        )
        env.fakeDriver.ocrFrameProvider = { base ->
            base.copy(
                ocrApplied = true,
                elements = base.elements + FakePhoneDriver.elem(
                    id = 2,
                    text = "OCR Checkout",
                    role = "Text",
                    source = ElementSource.OCR,
                ),
            )
        }

        val core = PhoneCore(env = env)
        // Omitted ocr with < 4 labeled nodes -> automatically triggers OCR merge!
        val autoOut = core.dispatch("phone_screen", emptyMap(), caller)
        assertTrue(autoOut.ok)
        assertTrue(autoOut.text.contains("ocr=applied"))
        assertTrue(autoOut.text.contains("[OCR]"))
        assertEquals(listOf(false, true), env.fakeDriver.captureOcrFlags)

        // Explicit ocr=false -> never calls OCR.
        env.fakeDriver.captureOcrFlags.clear()
        val noOcrOut = core.dispatch("phone_screen", mapOf("ocr" to false), caller)
        assertTrue(noOcrOut.ok)
        assertFalse(noOcrOut.text.contains("ocr=applied"))
        assertEquals(listOf(false), env.fakeDriver.captureOcrFlags)

        // Dense tree (>= 4 labeled nodes) -> skips OCR automatically.
        env.fakeDriver.captureOcrFlags.clear()
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame() // 4 labeled nodes
        val denseOut = core.dispatch("phone_screen", emptyMap(), caller)
        assertTrue(denseOut.ok)
        assertEquals(listOf(false), env.fakeDriver.captureOcrFlags)
    }

    @Test
    fun cancellationScreenOffAndA11yStatesInterruptProperly() {
        val env = FakePhoneEnv()
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            packageName = "com.eg.android.AlipayGphone",
        )
        val core = PhoneCore(env = env)

        // Stop during confirmation invalidates action before driver tap executes.
        val s1 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        env.confirmationHandler = { _, _ ->
            core.stopActiveTask(reason = "用户主动停止")
            ConfirmationDecision.ALLOWED
        }
        val cancelledTap = core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 2), caller)
        assertFalse(cancelledTap.ok)
        assertEquals(PhoneErrorCodes.RUN_CANCELLED, cancelledTap.errorCode)
        assertFalse(env.fakeDriver.recordedCalls.any { it.startsWith("tapNode") })

        // Subsequent call from same cancelled run stays rejected.
        val afterCancel = core.dispatch("phone_screen", emptyMap(), caller)
        assertFalse(afterCancel.ok)
        assertEquals(PhoneErrorCodes.RUN_CANCELLED, afterCancel.errorCode)

        // New run checks screen lock & A11y states.
        val caller2 = PhoneCaller("s1", "r2", "c2")
        env.screenLocked = true
        assertEquals(PhoneErrorCodes.SCREEN_LOCKED, core.dispatch("phone_screen", emptyMap(), caller2).errorCode)

        env.screenLocked = false
        env.currentA11yState = A11yState.DISABLED
        assertEquals(PhoneErrorCodes.A11Y_DISABLED, core.dispatch("phone_screen", emptyMap(), caller2).errorCode)

        env.currentA11yState = A11yState.ENABLED_NOT_CONNECTED
        assertEquals(PhoneErrorCodes.A11Y_NOT_CONNECTED, core.dispatch("phone_screen", emptyMap(), caller2).errorCode)

        env.currentA11yState = A11yState.CONNECTED
        env.enabled = false
        assertEquals(PhoneErrorCodes.DISABLED, core.dispatch("phone_screen", emptyMap(), caller2).errorCode)
    }

    @Test
    fun interjectionsAppendedToToolOutputAndPauseMidPlan() {
        val env = FakePhoneEnv()
        env.currentPolicies = PhonePolicies.default().copy(
            alwaysAllowEnabled = true,
            alwaysAllowPackages = listOf("com.example.shop"),
        )
        val core = PhoneCore(env = env)

        // Single tool call appends queued interjection prominently.
        env.pendingInterjections.add("Pick iced instead of hot")
        val out = core.dispatch("phone_screen", emptyMap(), caller)
        assertTrue(out.ok)
        assertTrue(out.text.contains("[USER_INTERJECTION]"))
        assertTrue(out.text.contains("Pick iced instead of hot"))
        @Suppress("UNCHECKED_CAST")
        assertEquals(listOf("Pick iced instead of hot"), out.data["interjections"] as List<String>)

        // Mid-plan interjection stops remaining steps cleanly.
        env.fakeDriver.onTapNode = { _, _ ->
            env.pendingInterjections.add("Stop, change destination")
            Result.success(Unit)
        }
        val runOut = core.dispatch(
            "phone_run",
            mapOf(
                "steps" to listOf(
                    mapOf("action" to "tap", "on" to mapOf("text" to "Go")),
                    mapOf("action" to "tap", "on" to mapOf("text" to "Add to Cart")),
                ),
            ),
            caller,
        )
        assertTrue(runOut.ok)
        assertEquals(true, runOut.data["interjected"])
        assertTrue(runOut.text.contains("Stop, change destination"))
        @Suppress("UNCHECKED_CAST")
        val steps = runOut.data["steps"] as List<Map<String, Any?>>
        assertEquals(1, steps.size)
    }

    @Test
    fun screenFormatterMasksSecretsAndFormatsCompactDiff() {
        val secretEl = FakePhoneDriver.elem(
            id = 1,
            text = "SuperSecret1234",
            contentDesc = "password field",
            password = true,
            editable = true,
        )
        val otpEl = FakePhoneDriver.elem(
            id = 2,
            text = "验证码 482910",
            contentDesc = "短信验证码",
            editable = true,
        )
        val items = (3..12).map { i -> FakePhoneDriver.elem(i, text = "Product Row #$i") }

        val frame1 = ScreenFrame(
            screenId = "s1",
            packageName = "com.example.shop",
            elements = listOf(secretEl, otpEl) + items,
            capturedAtMs = 1_000L,
        )
        val formatted = ScreenFormatter.format(frame1, detail = true)
        assertTrue(formatted.contains(ScreenFormatter.UNTRUSTED_DATA_REMINDER))
        assertTrue(formatted.contains(ScreenFormatter.PROTECTED_INPUT_PLACEHOLDER))
        assertFalse(formatted.contains("SuperSecret1234"))
        assertFalse(formatted.contains("482910"))

        // Digest ignores screenId and capturedAtMs.
        val sameVisual = frame1.copy(screenId = "s99", capturedAtMs = 99_999L)
        assertEquals(ScreenFormatter.digest(frame1), ScreenFormatter.digest(sameVisual))

        // Compact diff on 1-element change is smaller than full frame.
        val frame2 = frame1.copy(
            screenId = "s2",
            elements = listOf(secretEl, otpEl) + items.dropLast(1) + FakePhoneDriver.elem(12, text = "Product Row #12 (Selected)"),
        )
        val diff = ScreenFormatter.formatDiff(frame1, frame2, detail = false)
        assertNotNull(diff)
        assertTrue(diff.contains("screen=s2 (diff from s1)"))
        assertTrue(diff.contains("- [12]"))
        assertTrue(diff.contains("+ [12]"))
        assertTrue(diff.length < ScreenFormatter.format(frame2, detail = false).length)

        // Different package or OCR applied falls back to full frame.
        val ocrFrame = frame2.copy(screenId = "s3", ocrApplied = true)
        val ocrOut = ScreenFormatter.formatDiff(frame1, ocrFrame, detail = false)
        assertFalse(ocrOut.contains("diff from"))
        assertTrue(ocrOut.contains("ocr=applied"))

        // 3-digit CVV or alphanumeric secret in contentDesc must NEVER leak when element is secret.
        val cvvEl = FakePhoneDriver.elem(
            id = 20,
            text = "",
            contentDesc = "CVV 842",
            viewId = "com.example.shop:id/cvv_input",
            editable = true,
        )
        val formattedCvv = ScreenFormatter.formatElement(cvvEl, detail = true)
        assertFalse(formattedCvv.contains("842"))
        assertFalse(formattedCvv.contains("desc="))
    }

    @Test
    fun intentSafetyGatesSettingsSmsDraftAndSensitiveUriSchemes() {
        val env = FakePhoneEnv()
        val core = PhoneCore(env = env)

        // 1. phone_intent(kind="settings") blocked when systemPages == false.
        val blockedSettings = core.dispatch("phone_intent", mapOf("kind" to "settings", "page" to "wifi"), caller)
        assertFalse(blockedSettings.ok)
        assertEquals(PhoneErrorCodes.SYSTEM_PAGE_BLOCKED, blockedSettings.errorCode)

        // Allowed when systemPages == true.
        env.currentPolicies = env.currentPolicies.copy(unlocks = PhoneUnlocks(systemPages = true))
        val allowedSettings = core.dispatch("phone_intent", mapOf("kind" to "settings", "page" to "wifi"), caller)
        assertTrue(allowedSettings.ok)

        // 2. sms_draft requires confirmation just like sms.
        val smsDraft = core.dispatch("phone_intent", mapOf("kind" to "sms_draft", "number" to "10086"), caller)
        assertTrue(smsDraft.ok)
        assertEquals(1, env.confirmationRequests.size)

        // 3. Generic uri/view intent with tel:, smsto:, ACTION_DIAL, ACTION_SENDTO requires confirmation.
        val telView = core.dispatch("phone_intent", mapOf("kind" to "view", "uri" to "tel:10086"), caller)
        assertTrue(telView.ok)
        assertEquals(2, env.confirmationRequests.size)

        val smsToUri = core.dispatch("phone_intent", mapOf("kind" to "uri", "uri" to "smsto:10086"), caller)
        assertTrue(smsToUri.ok)
        assertEquals(3, env.confirmationRequests.size)

        val actionDial = core.dispatch(
            "phone_intent",
            mapOf("kind" to "deeplink", "uri" to "https://example.com", "action" to "android.intent.action.DIAL"),
            caller,
        )
        assertTrue(actionDial.ok)
        assertEquals(4, env.confirmationRequests.size)

        // Normal https view intent remains smooth without confirmation.
        val normalHttps = core.dispatch("phone_intent", mapOf("kind" to "view", "uri" to "https://example.com"), caller)
        assertTrue(normalHttps.ok)
        assertEquals(4, env.confirmationRequests.size)

        // phone_open(url="tel:...") requires confirmation; phone_open(url="https://...") does not.
        val openTel = core.dispatch("phone_open", mapOf("url" to "tel:10086"), caller)
        assertTrue(openTel.ok)
        assertEquals(5, env.confirmationRequests.size)
        val openHttps = core.dispatch("phone_open", mapOf("url" to "https://example.com"), caller)
        assertTrue(openHttps.ok)
        assertEquals(5, env.confirmationRequests.size)
    }

    @Test
    fun performOpenChecksFirstMatchedAppEvenWhenMultipleAppsMatch() {
        val env = FakePhoneEnv()
        env.fakeDriver.installedApps = listOf(
            InstalledApp("1Password", "com.agilebits.onepassword"),
            InstalledApp("1Password Helper", "com.example.helper"),
        )
        val core = PhoneCore(env = env)

        val out = core.dispatch("phone_open", mapOf("app" to "1Password"), caller)
        assertFalse(out.ok)
        assertEquals(PhoneErrorCodes.DENIED_PACKAGE, out.errorCode)
        assertFalse(env.fakeDriver.recordedCalls.any { it.startsWith("launchApp") })
    }

    @Test
    fun postConfirmationToctouAbortsWithStaleScreenWhenForegroundChanges() {
        val env = FakePhoneEnv()
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(packageName = "com.eg.android.AlipayGphone")
        val core = PhoneCore(env = env)

        // Tap element: foreground switches to denied package while confirmation modal is open.
        val s1 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        env.confirmationHandler = { _, _ ->
            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(packageName = "com.agilebits.onepassword")
            ConfirmationDecision.ALLOWED
        }
        val tapOut = core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 2), caller)
        assertFalse(tapOut.ok)
        assertEquals(PhoneErrorCodes.STALE_SCREEN, tapOut.errorCode)
        assertFalse(env.fakeDriver.recordedCalls.any { it.startsWith("tapNode") })

        // Reset foreground and test typeText TOCTOU.
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(packageName = "com.eg.android.AlipayGphone")
        val s2 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        env.confirmationHandler = { _, _ ->
            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(packageName = "com.other.app")
            ConfirmationDecision.ALLOWED
        }
        val typeOut = core.dispatch("phone_type", mapOf("screen" to s2, "id" to 1, "text" to "hello"), caller)
        assertFalse(typeOut.ok)
        assertEquals(PhoneErrorCodes.STALE_SCREEN, typeOut.errorCode)
        assertFalse(env.fakeDriver.recordedCalls.any { it.startsWith("typeText") })
    }

    @Test
    fun performKeyWriteKeysFailClosedWhenCaptureFailsAndEndRunCancelsPrompts() {
        val env = FakePhoneEnv()
        val cancelledReasons = mutableListOf<String>()
        val core = PhoneCore(env = env, onCancelPrompts = { cancelledReasons.add(it) })

        // Capture returns null -> write keys ("enter", "delete") must fail closed.
        env.fakeDriver.onCapture = { _, _ -> null }
        val enterOut = core.dispatch("phone_key", mapOf("key" to "enter"), caller)
        assertFalse(enterOut.ok)
        assertEquals(PhoneErrorCodes.CAPTURE_FAILED, enterOut.errorCode)
        assertFalse(env.fakeDriver.recordedCalls.any { it == "pressKey(enter)" })

        // Navigation key ("back") still works when capture fails.
        val backOut = core.dispatch("phone_key", mapOf("key" to "back"), caller)
        assertTrue(backOut.ok)
        assertTrue(env.fakeDriver.recordedCalls.any { it == "pressKey(back)" })

        // endRun during an active confirmation cancels prompts and aborts the in-flight action.
        env.fakeDriver.onCapture = null
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(packageName = "com.eg.android.AlipayGphone")
        val s1 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        env.confirmationHandler = { _, _ ->
            core.endRun(caller.sessionId, caller.runId)
            ConfirmationDecision.CANCELLED
        }
        val endedTap = core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 2), caller)
        assertFalse(endedTap.ok)
        assertEquals(PhoneErrorCodes.RUN_CANCELLED, endedTap.errorCode)
        assertTrue(cancelledReasons.contains("run_ended"))
        assertFalse(env.fakeDriver.recordedCalls.any { it.startsWith("tapNode") })
    }

    @Test
    fun intentPackageResolutionAndSecureWindowProbeHeuristics() {
        val gate = PhoneSafetyGate()
        val policies = PhonePolicies.default()
        val ownPkg = "com.skka.ai_chat.labs"

        // Resolved to deny package -> DENY.
        val deniedResolved = com.skka.ai_chat.phone.android.LabsIntentLauncher.checkCandidatePackagesSafety(
            resolvedPackage = "com.agilebits.onepassword",
            candidatePackages = emptyList(),
            explicitPackage = null,
            safetyGate = gate,
            policies = policies,
            ownPackage = ownPkg,
        )
        assertTrue(deniedResolved is SafetyVerdict.DENY)
        assertEquals(PhoneErrorCodes.DENIED_PACKAGE, (deniedResolved as SafetyVerdict.DENY).code)

        // Resolved to own app without unlock -> DENY.
        val ownResolved = com.skka.ai_chat.phone.android.LabsIntentLauncher.checkCandidatePackagesSafety(
            resolvedPackage = ownPkg,
            candidatePackages = emptyList(),
            explicitPackage = null,
            safetyGate = gate,
            policies = policies,
            ownPackage = ownPkg,
        )
        assertTrue(ownResolved is SafetyVerdict.DENY)
        assertEquals(PhoneErrorCodes.OWN_APP_BLOCKED, (ownResolved as SafetyVerdict.DENY).code)

        // Normal browser URL remains smooth and allowed.
        val browserResolved = com.skka.ai_chat.phone.android.LabsIntentLauncher.checkCandidatePackagesSafety(
            resolvedPackage = "com.android.chrome",
            candidatePackages = emptyList(),
            explicitPackage = null,
            safetyGate = gate,
            policies = policies,
            ownPackage = ownPkg,
        )
        assertEquals(SafetyVerdict.ALLOW, browserResolved)

        // Chooser with only denied candidates is blocked; chooser with normal browsers is allowed.
        val deniedChooser = com.skka.ai_chat.phone.android.LabsIntentLauncher.checkCandidatePackagesSafety(
            resolvedPackage = "android",
            candidatePackages = listOf("com.agilebits.onepassword"),
            explicitPackage = null,
            safetyGate = gate,
            policies = policies,
            ownPackage = ownPkg,
        )
        assertTrue(deniedChooser is SafetyVerdict.DENY)

        val browserChooser = com.skka.ai_chat.phone.android.LabsIntentLauncher.checkCandidatePackagesSafety(
            resolvedPackage = "android",
            candidatePackages = listOf("com.android.chrome", "org.mozilla.firefox"),
            explicitPackage = null,
            safetyGate = gate,
            policies = policies,
            ownPackage = ownPkg,
        )
        assertEquals(SafetyVerdict.ALLOW, browserChooser)

        // FLAG_SECURE probe heuristic: probes financial/high-stakes apps & secret/payment screens, skips benign apps.
        val benignElements = listOf(
            FakePhoneDriver.elem(1, text = "Notes"),
            FakePhoneDriver.elem(2, text = "Grocery list"),
            FakePhoneDriver.elem(3, text = "Milk"),
            FakePhoneDriver.elem(4, text = "Bread"),
        )
        assertFalse(
            com.skka.ai_chat.phone.android.LabsPhoneA11yService.shouldProbeSecureWindow(
                "com.example.notes",
                benignElements,
                policies,
            ),
        )
        assertTrue(
            com.skka.ai_chat.phone.android.LabsPhoneA11yService.shouldProbeSecureWindow(
                "com.eg.android.AlipayGphone",
                benignElements,
                policies,
            ),
        )
        assertTrue(
            com.skka.ai_chat.phone.android.LabsPhoneA11yService.shouldProbeSecureWindow(
                "com.example.bankapp",
                benignElements,
                policies,
            ),
        )
        assertTrue(
            com.skka.ai_chat.phone.android.LabsPhoneA11yService.shouldProbeSecureWindow(
                "com.example.shop",
                benignElements + FakePhoneDriver.elem(5, text = "立即支付"),
                policies,
            ),
        )
    }

    @Test
    fun guideReadOnlyModeBlocksAllMutatingToolsWhileAllowingReadAndGuide() {
        val env = FakePhoneEnv()
        env.currentOperationMode = PhoneOperationMode.GUIDE_READONLY
        env.currentPolicies = PhonePolicies.default().copy(
            alwaysAllowEnabled = true,
            alwaysAllowPackages = listOf("com.example.shop"),
        )
        val core = PhoneCore(env = env)

        // Read & guide & app launch tools stay allowed.
        assertTrue(core.dispatch("phone_apps", mapOf("query" to "Shop"), caller).ok)
        assertTrue(core.dispatch("phone_open", mapOf("app" to "Shop Demo"), caller).ok)
        val screenOut = core.dispatch("phone_screen", emptyMap(), caller)
        assertTrue(screenOut.ok)
        val screenId = screenOut.screenId!!
        assertTrue(
            core.dispatch(
                "phone_guide",
                mapOf("instruction" to "Tap Go", "screen" to screenId, "id" to 2),
                caller,
            ).ok,
        )
        assertTrue(core.dispatch("phone_guide_clear", emptyMap(), caller).ok)
        assertTrue(core.dispatch("phone_handoff", mapOf("reason" to "Complete manually"), caller).ok)
        assertTrue(
            core.dispatch(
                "phone_run",
                mapOf("steps" to listOf(mapOf("action" to "read"))),
                caller,
            ).ok,
        )

        env.fakeDriver.recordedCalls.clear()

        // All mutating tools & mutating phone_run plans are hard-blocked with READONLY_MODE_BLOCKED.
        val blockedCalls = listOf(
            core.dispatch("phone_tap", mapOf("screen" to screenId, "id" to 2), caller),
            core.dispatch("phone_type", mapOf("screen" to screenId, "id" to 1, "text" to "abc"), caller),
            core.dispatch("phone_scroll", mapOf("direction" to "down"), caller),
            core.dispatch("phone_key", mapOf("key" to "back"), caller),
            core.dispatch("phone_collect", mapOf("max_pages" to 2), caller),
            core.dispatch("phone_intent", mapOf("kind" to "view", "uri" to "https://example.com"), caller),
            core.dispatch(
                "phone_run",
                mapOf(
                    "steps" to listOf(
                        mapOf("action" to "read"),
                        mapOf("action" to "tap", "on" to mapOf("text" to "Go")),
                    ),
                ),
                caller,
            ),
            core.dispatch(
                "phone_run",
                mapOf("steps" to listOf(mapOf("action" to "scroll", "dir" to "down"))),
                caller,
            ),
        )

        for (out in blockedCalls) {
            assertFalse("Expected read-only block for: ${out.text}", out.ok)
            assertEquals(PhoneErrorCodes.READONLY_MODE_BLOCKED, out.errorCode)
            assertTrue("Expected hint to use phone_guide: ${out.text}", out.text.contains("phone_guide"))
        }

        // Zero mutating driver operations executed.
        assertFalse(
            env.fakeDriver.recordedCalls.any { call ->
                call.startsWith("tap") ||
                    call.startsWith("type") ||
                    call.startsWith("scroll") ||
                    call.startsWith("pressKey") ||
                    call.startsWith("launchIntent")
            },
        )
    }

    @Test
    fun phoneGuideSemanticTargetAndUserActedReturnsFreshPostActionScreen() {
        val env = FakePhoneEnv()
        env.currentOperationMode = PhoneOperationMode.GUIDE
        env.currentGuideStyle = GuideStyle.SPOTLIGHT
        env.currentTtsEnabled = true
        val core = PhoneCore(env = env)

        env.guideHandler = { spec, frame ->
            assertEquals("点击搜索按钮", spec.instruction)
            assertEquals("点击搜索按钮", spec.speakText)
            assertEquals(GuideStyle.SPOTLIGHT, spec.style)
            assertEquals("1/3", spec.stepLabel)
            assertEquals(2, spec.targetElement?.id)
            assertTrue(spec.allowDelegateStep)
            assertNotNull(frame)

            // Simulate user tapping the target and UI advancing to search results.
            env.clockMs += 1_500L
            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
                elements = listOf(
                    FakePhoneDriver.elem(10, text = "Search Results"),
                    FakePhoneDriver.elem(11, text = "Ethiopian Roast"),
                ),
            )
            GuideWaitResult(GuideWaitStatus.USER_ACTED, detail = "target_tapped")
        }

        val out = core.dispatch(
            "phone_guide",
            mapOf(
                "instruction" to "点击搜索按钮",
                "on" to mapOf("text" to "Go"),
                "step_label" to "1/3",
            ),
            caller,
        )

        assertTrue(out.ok)
        assertEquals("USER_ACTED", out.data["guideStatus"])
        assertTrue(out.text.contains("Ethiopian Roast"))
        assertNotNull(out.screenId)
        val traces = core.recentGuideTraces()
        assertEquals(1, traces.size)
        assertEquals("USER_ACTED", traces.first().outcome)
        assertEquals(1_500L, traces.first().elapsedMs)
        assertEquals("Go", traces.first().labelHint)
    }

    @Test
    fun phoneGuideFreeformSkydiveAnnotationsAndTargetRevealed() {
        val env = FakePhoneEnv()
        env.currentOperationMode = PhoneOperationMode.GUIDE
        val core = PhoneCore(env = env)

        val revealedElement = FakePhoneDriver.elem(99, text = "免密支付")
        env.guideHandler = { spec, _ ->
            assertEquals("down", spec.scrollHint)
            assertEquals(listOf("免密支付", "自动扣款"), spec.scrollTargetKeywords)
            assertEquals(6, spec.annotations.size)

            val rect = spec.annotations[0] as GuideAnnotation.Rect
            assertEquals(2, rect.elementId)
            assertEquals(RectBounds(10, 200, 300, 280), rect.bounds)
            assertEquals(GuideBrush.HIGHLIGHTER, rect.brush)
            assertEquals(GuideColor.WARNING, rect.color)
            assertEquals("1", rect.badge)
            assertTrue(rect.spotlight)

            val circle = spec.annotations[1] as GuideAnnotation.Circle
            assertEquals(NormPoint(500f, 300f), circle.normCenter)
            assertEquals(80f, circle.normRadius)
            assertEquals(GuideBrush.LASER, circle.brush)

            val arrow = spec.annotations[2] as GuideAnnotation.Arrow
            assertEquals(NormPoint(200f, 200f), arrow.from)
            assertEquals(NormPoint(500f, 300f), arrow.to)
            assertEquals(GuideBrush.DASHED, arrow.brush)

            val polyline = spec.annotations[3] as GuideAnnotation.Polyline
            assertEquals(3, polyline.points.size)
            assertTrue(polyline.closed)

            val label = spec.annotations[4] as GuideAnnotation.Label
            assertEquals("先看这里", label.text)
            assertEquals(GuideTypography.TITLE, label.typography)
            assertEquals(GuideColor.INFO, label.color)

            val swipe = spec.annotations[5] as GuideAnnotation.SwipeHint
            assertEquals("down", swipe.direction)
            assertEquals(listOf("免密支付"), swipe.scrollTargetKeywords)

            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
                elements = listOf(revealedElement),
            )
            GuideWaitResult(
                status = GuideWaitStatus.TARGET_REVEALED,
                detail = "keyword=免密支付",
                matchedElement = revealedElement,
            )
        }

        val out = core.dispatch(
            "phone_guide",
            mapOf(
                "instruction" to "向下滑动找到免密支付",
                "scroll_hint" to "down",
                "scroll_target_keywords" to listOf("免密支付", "自动扣款"),
                "annotations" to listOf(
                    mapOf(
                        "kind" to "rect",
                        "element_id" to 2,
                        "brush" to "highlighter",
                        "color" to "warning",
                        "badge" to "1",
                        "label" to "入口",
                        "spotlight" to true,
                    ),
                    mapOf(
                        "kind" to "circle",
                        "center" to listOf(500, 300),
                        "radius" to 80,
                        "brush" to "laser",
                        "color" to "danger",
                    ),
                    mapOf(
                        "kind" to "arrow",
                        "from" to listOf(200, 200),
                        "to" to listOf(500, 300),
                        "brush" to "dashed",
                        "color" to "primary",
                        "label" to "指向目标",
                    ),
                    mapOf(
                        "kind" to "polyline",
                        "points" to listOf(listOf(100, 100), listOf(300, 100), listOf(200, 250)),
                        "closed" to true,
                        "color" to "success",
                    ),
                    mapOf(
                        "kind" to "label",
                        "text" to "先看这里",
                        "anchor" to listOf(400, 150),
                        "typography" to "title",
                        "color" to "info",
                    ),
                    mapOf(
                        "kind" to "swipe",
                        "direction" to "down",
                        "from" to listOf(500, 750),
                        "to" to listOf(500, 250),
                        "scroll_target_keywords" to listOf("免密支付"),
                    ),
                ),
            ),
            caller,
        )

        assertTrue(out.ok)
        assertEquals("TARGET_REVEALED", out.data["guideStatus"])
        assertEquals(99, out.data["matchedElementId"])
        assertEquals("免密支付", out.data["matchedElementText"])
        assertTrue(out.text.contains("免密支付"))
    }

    @Test
    fun phoneGuideDelegateStepTapsInGuideModeAndIsRejectedInReadOnlyAndHighRisk() {
        // 1. GUIDE mode on normal app -> taps target and returns next screen.
        val env = FakePhoneEnv()
        env.currentOperationMode = PhoneOperationMode.GUIDE
        env.currentPolicies = PhonePolicies.default().copy(
            alwaysAllowEnabled = true,
            alwaysAllowPackages = listOf("com.example.shop"),
        )
        env.guideHandler = { spec, _ ->
            assertTrue(spec.allowDelegateStep)
            GuideWaitResult(GuideWaitStatus.DELEGATE_STEP)
        }
        env.fakeDriver.onTapNode = { el, _ ->
            assertEquals(2, el.id)
            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
                elements = listOf(FakePhoneDriver.elem(5, text = "Delegated Next Page")),
            )
            Result.success(Unit)
        }
        val core = PhoneCore(env = env)
        val delegatedOut = core.dispatch(
            "phone_guide",
            mapOf("instruction" to "点击 Go", "on" to mapOf("text" to "Go")),
            caller,
        )
        assertTrue(delegatedOut.ok)
        assertEquals("DELEGATE_STEP", delegatedOut.data["guideStatus"])
        assertEquals(true, delegatedOut.data["delegated"])
        assertTrue(delegatedOut.text.contains("Delegated Next Page"))
        assertTrue(env.fakeDriver.recordedCalls.any { it.startsWith("tapNode(id=2") })

        // 2. GUIDE_READONLY mode -> allowDelegateStep is false & DELEGATE_STEP rejected with READONLY_MODE_BLOCKED.
        val readOnlyEnv = FakePhoneEnv()
        readOnlyEnv.currentOperationMode = PhoneOperationMode.GUIDE_READONLY
        readOnlyEnv.guideHandler = { spec, _ ->
            assertFalse(spec.allowDelegateStep)
            GuideWaitResult(GuideWaitStatus.DELEGATE_STEP)
        }
        val readOnlyCore = PhoneCore(env = readOnlyEnv)
        val roOut = readOnlyCore.dispatch(
            "phone_guide",
            mapOf("instruction" to "点击 Go", "on" to mapOf("text" to "Go")),
            caller,
        )
        assertFalse(roOut.ok)
        assertEquals(PhoneErrorCodes.READONLY_MODE_BLOCKED, roOut.errorCode)
        assertEquals("DELEGATE_STEP", roOut.data["guideStatus"])
        assertFalse(readOnlyEnv.fakeDriver.recordedCalls.any { it.startsWith("tapNode") })

        // 3. High-risk payment app (Alipay) -> allowDelegateStep is false & DELEGATE_STEP rejected.
        val highRiskEnv = FakePhoneEnv()
        highRiskEnv.currentOperationMode = PhoneOperationMode.GUIDE
        highRiskEnv.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(packageName = "com.eg.android.AlipayGphone")
        highRiskEnv.guideHandler = { spec, _ ->
            assertFalse(spec.allowDelegateStep)
            GuideWaitResult(GuideWaitStatus.DELEGATE_STEP)
        }
        val highRiskCore = PhoneCore(env = highRiskEnv)
        val hrOut = highRiskCore.dispatch(
            "phone_guide",
            mapOf("instruction" to "点击 Go", "on" to mapOf("text" to "Go")),
            caller,
        )
        assertFalse(hrOut.ok)
        assertEquals("DELEGATE_STEP", hrOut.data["guideStatus"])
        assertFalse(highRiskEnv.fakeDriver.recordedCalls.any { it.startsWith("tapNode") })
    }

    @Test
    fun phoneScreenImageAttachesScreenshotNormallyAndSuppressesOnSecureWindow() {
        val env = FakePhoneEnv()
        env.fakeDriver.visualScreenshotProvider = { elements, drawSom ->
            ScreenshotImage(
                base64Jpeg = "FAKE_JPEG_BASE64_${elements.size}",
                mimeType = "image/jpeg",
                width = 720,
                height = 1600,
                somAnnotated = drawSom,
            )
        }
        val core = PhoneCore(env = env)

        // Normal screen with image=true -> attaches base64 JPEG & SoM flag.
        val normalOut = core.dispatch("phone_screen", mapOf("image" to true, "som" to true), caller)
        assertTrue(normalOut.ok)
        assertEquals("FAKE_JPEG_BASE64_4", normalOut.data["imageBase64"])
        assertEquals("image/jpeg", normalOut.data["imageMime"])
        assertEquals(720, normalOut.data["imageWidth"])
        assertEquals(1600, normalOut.data["imageHeight"])
        assertEquals(true, normalOut.data["somAnnotated"])

        // Secure window (FLAG_SECURE) -> NEVER calls captureVisualScreenshot, NEVER attaches imageBase64.
        env.fakeDriver.recordedCalls.clear()
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(secureWindow = true)
        val secureOut = core.dispatch("phone_screen", mapOf("image" to true), caller)
        assertFalse(secureOut.ok)
        assertEquals(PhoneErrorCodes.SECURE_WINDOW_HANDOFF, secureOut.errorCode)
        assertTrue(secureOut.handoff)
        assertFalse(secureOut.data.containsKey("imageBase64"))
        assertEquals("secure_window_no_image", secureOut.data["imageSkippedReason"])
        assertTrue(secureOut.text.contains("secure_window_no_image"))
        assertFalse(env.fakeDriver.recordedCalls.any { it.startsWith("captureVisualScreenshot") })
    }

    @Test
    fun recentGuideTracesRedactsSecretsAndRespectsRingBufferCapacity() {
        val env = FakePhoneEnv()
        env.currentOperationMode = PhoneOperationMode.GUIDE_READONLY
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            elements = listOf(
                FakePhoneDriver.elem(
                    id = 1,
                    text = "TopSecretPass999",
                    password = true,
                    editable = true,
                    viewId = "com.example.shop:id/password_input",
                    role = "EditText",
                ),
            ),
        )
        val core = PhoneCore(env = env)

        val out = core.dispatch(
            "phone_guide",
            mapOf(
                "instruction" to "请输入短信验证码 482910 完成校验",
                "on" to mapOf("view_id" to "password_input"),
            ),
            caller,
        )
        assertTrue(out.ok)

        val traces = core.recentGuideTraces()
        assertEquals(1, traces.size)
        val trace = traces.first()
        assertEquals(ScreenFormatter.PROTECTED_INPUT_PLACEHOLDER, trace.labelHint)
        assertFalse(trace.labelHint.orEmpty().contains("TopSecretPass999"))
        assertFalse(trace.instruction.contains("482910"))
        assertTrue(trace.instruction.contains("****"))
        assertEquals(PhoneOperationMode.GUIDE_READONLY, trace.mode)

        // Verify ring buffer caps at MAX_GUIDE_TRACES (64).
        for (i in 1..70) {
            core.dispatch(
                "phone_guide",
                mapOf("instruction" to "Step #$i"),
                caller,
            )
        }
        val capped = core.recentGuideTraces()
        assertEquals(PhoneCore.MAX_GUIDE_TRACES, capped.size)
        assertEquals("Step #70", capped.last().instruction)
    }

    @Test
    fun autoToGuideHintIncludedOnWriteBlocksExceptDeniedPackages() {
        val env = FakePhoneEnv()
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            elements = listOf(
                FakePhoneDriver.elem(1, text = "1234", password = true, editable = true),
                FakePhoneDriver.elem(2, text = "立即支付"),
            ),
        )
        env.confirmationHandler = { _, _ -> ConfirmationDecision.DENIED }
        val core = PhoneCore(env = env)

        val s1 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        val secretTap = core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 1), caller)
        assertFalse(secretTap.ok)
        assertEquals(PhoneErrorCodes.SECRET_FIELD_BLOCKED, secretTap.errorCode)
        assertTrue(secretTap.text.contains("phone_guide"))

        val s2 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        val deniedConfirm = core.dispatch("phone_tap", mapOf("screen" to s2, "id" to 2), caller)
        assertFalse(deniedConfirm.ok)
        assertEquals(PhoneErrorCodes.CONFIRMATION_DENIED, deniedConfirm.errorCode)
        assertTrue(deniedConfirm.text.contains("phone_guide"))

        // Hard-denied package (password manager) must NOT suggest phone_guide.
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(packageName = "com.agilebits.onepassword")
        val deniedPkg = core.dispatch("phone_screen", emptyMap(), caller)
        assertFalse(deniedPkg.ok)
        assertEquals(PhoneErrorCodes.DENIED_PACKAGE, deniedPkg.errorCode)
        assertFalse(deniedPkg.text.contains("phone_guide"))
    }

    @Test
    fun tieredConfirmationAllowsMeituanWechatSearchAndHighlightsIrreversibleTargets() {
        val env = FakePhoneEnv()
        val payBounds = RectBounds(120, 1800, 960, 1940)
        val deleteBounds = RectBounds(200, 900, 880, 1020)
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            packageName = "com.sankuai.meituan",
            elements = listOf(
                FakePhoneDriver.elem(1, text = "搜索美食"),
                FakePhoneDriver.elem(2, text = "立即支付", bounds = payBounds),
            ),
        )
        val core = PhoneCore(env = env)

        // Normal search tap in Meituan executes directly without confirmation fatigue.
        val s1 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        val searchTap = core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 1), caller)
        assertTrue(searchTap.ok)
        assertEquals(0, env.confirmationRequests.size)

        // Payment tap in Meituan requires confirmation with targetBounds + friendly app name + highlight lifecycle.
        val payTap = core.dispatch("phone_tap", mapOf("screen" to searchTap.screenId!!, "id" to 2), caller)
        assertTrue(payTap.ok)
        assertEquals(1, env.confirmationRequests.size)
        val payReq = env.confirmationRequests.single()
        assertEquals(payBounds, payReq.targetBounds)
        assertEquals("美团", payReq.targetAppName)
        assertTrue(payReq.title.contains("美团"))
        assertFalse(payReq.title.contains("com.sankuai.meituan"))
        assertEquals(2, env.confirmHighlights.size)
        assertEquals(payBounds, env.confirmHighlights[0].first)
        assertEquals(null, env.confirmHighlights[1].first)

        // Normal search tap in WeChat executes directly, while Delete tap requires confirmation with targetBounds.
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            packageName = "com.tencent.mm",
            elements = listOf(
                FakePhoneDriver.elem(1, text = "搜索聊天记录"),
                FakePhoneDriver.elem(2, text = "删除", bounds = deleteBounds),
            ),
        )
        val s2 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        val wechatSearch = core.dispatch("phone_tap", mapOf("screen" to s2, "id" to 1), caller)
        assertTrue(wechatSearch.ok)
        assertEquals(1, env.confirmationRequests.size)

        val wechatDelete = core.dispatch("phone_tap", mapOf("screen" to wechatSearch.screenId!!, "id" to 2), caller)
        assertTrue(wechatDelete.ok)
        assertEquals(2, env.confirmationRequests.size)
        val delReq = env.confirmationRequests.last()
        assertEquals(deleteBounds, delReq.targetBounds)
        assertEquals("微信", delReq.targetAppName)
        assertEquals(null, env.confirmHighlights.last().first)
    }

    @Test
    fun guideModeBlocksDirectMutationsWhileAllowingOpenIntentReadAndGuide() {
        val env = FakePhoneEnv()
        env.currentOperationMode = PhoneOperationMode.GUIDE
        val core = PhoneCore(env = env)

        // Allowed in GUIDE mode: apps, open, intent, screen, collect, guide, guide_clear, handoff.
        assertTrue(core.dispatch("phone_apps", mapOf("query" to "Shop"), caller).ok)
        assertTrue(core.dispatch("phone_open", mapOf("app" to "Shop Demo"), caller).ok)
        assertTrue(core.dispatch("phone_intent", mapOf("kind" to "view", "uri" to "https://example.com"), caller).ok)
        val screenOut = core.dispatch("phone_screen", emptyMap(), caller)
        assertTrue(screenOut.ok)
        val screenId = screenOut.screenId!!
        assertTrue(core.dispatch("phone_collect", mapOf("max_pages" to 1), caller).ok)
        assertTrue(
            core.dispatch("phone_guide", mapOf("instruction" to "点击 Go", "on" to mapOf("text" to "Go")), caller).ok,
        )
        assertTrue(core.dispatch("phone_guide_clear", emptyMap(), caller).ok)
        assertTrue(core.dispatch("phone_handoff", mapOf("reason" to "请完成验证"), caller).ok)

        env.fakeDriver.recordedCalls.clear()

        // Direct UI mutation tools MUST be hard-blocked with GUIDE_MODE_REQUIRES_GUIDE_TOOL.
        val blocked = listOf(
            core.dispatch("phone_tap", mapOf("screen" to screenId, "id" to 2), caller),
            core.dispatch("phone_type", mapOf("screen" to screenId, "id" to 1, "text" to "abc"), caller),
            core.dispatch("phone_scroll", mapOf("direction" to "down"), caller),
            core.dispatch("phone_key", mapOf("key" to "back"), caller),
            core.dispatch("phone_run", mapOf("steps" to listOf(mapOf("action" to "tap", "on" to mapOf("text" to "Go")))), caller),
        )
        for (out in blocked) {
            assertFalse("Expected GUIDE mode block for: ${out.text}", out.ok)
            assertEquals(PhoneErrorCodes.GUIDE_MODE_REQUIRES_GUIDE_TOOL, out.errorCode)
            assertTrue("Expected phone_guide instruction in: ${out.text}", out.text.contains("phone_guide"))
        }
        assertFalse(
            env.fakeDriver.recordedCalls.any {
                it.startsWith("tap") || it.startsWith("type") || it.startsWith("scroll") || it.startsWith("pressKey")
            },
        )
    }

    @Test
    fun autoDegradeOnHighRiskUsesGuideSpotlightInsteadOfAutoClicking() {
        val env = FakePhoneEnv()
        env.currentOperationMode = PhoneOperationMode.AUTO
        env.currentPolicies = PhonePolicies.default().copy(autoDegradeOnHighRisk = true)
        val payBounds = RectBounds(100, 1600, 980, 1740)
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            packageName = "com.sankuai.meituan",
            elements = listOf(
                FakePhoneDriver.elem(1, text = "立即支付", bounds = payBounds),
            ),
        )
        env.guideHandler = { spec, _ ->
            assertEquals(GuideStyle.SPOTLIGHT, spec.style)
            assertFalse(spec.allowDelegateStep)
            assertTrue(spec.instruction.contains("检测到高风险操作"))
            assertTrue(spec.annotations.isNotEmpty())
            GuideWaitResult(GuideWaitStatus.USER_ACTED, detail = "user_confirmed_tap")
        }
        val core = PhoneCore(env = env)

        val s1 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        val out = core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 1), caller)
        assertTrue(out.ok)
        assertEquals(0, env.confirmationRequests.size)
        assertEquals(1, env.guideRequests.size)
        assertFalse(env.fakeDriver.recordedCalls.any { it.startsWith("tapNode") })
        assertTrue(env.thinkingStatuses.contains("已操作，正在分析下一步…"))

        // If user cancels the degraded guide spotlight, return CONFIRMATION_CANCELLED.
        env.guideHandler = { _, _ -> GuideWaitResult(GuideWaitStatus.CANCELLED) }
        val s2 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        val cancelled = core.dispatch("phone_tap", mapOf("screen" to s2, "id" to 1), caller)
        assertFalse(cancelled.ok)
        assertEquals(PhoneErrorCodes.CONFIRMATION_CANCELLED, cancelled.errorCode)
        assertFalse(env.fakeDriver.recordedCalls.any { it.startsWith("tapNode") })
    }

    @Test
    fun endRunClassifiesAllFiveRunCompletionKindsCorrectly() {
        // 1. IDLE_NO_PHONE_USE when no phone tool ran.
        run {
            val env = FakePhoneEnv()
            val core = PhoneCore(env = env)
            core.endRun("s1", "idle-run")
            val completion = env.runCompletions.single()
            assertEquals(PhoneRunCompletionKind.IDLE_NO_PHONE_USE, completion.kind)
            assertEquals("", completion.title)
            assertEquals("", completion.summary)
            assertFalse(completion.autoReturnRecommended)
        }

        // 2. INFO_QUERY for read-only / collect tasks, honoring autoReturnAfterQuery.
        run {
            val env = FakePhoneEnv()
            env.currentPolicies = PhonePolicies.default().copy(autoReturnAfterQuery = true)
            val core = PhoneCore(env = env)
            val c = PhoneCaller("s1", "query-run", "c1")
            assertTrue(core.dispatch("phone_screen", emptyMap(), c).ok)
            assertTrue(core.dispatch("phone_collect", mapOf("max_pages" to 1), c).ok)
            core.endRun(c.sessionId, c.runId)
            val completion = env.runCompletions.single()
            assertEquals(PhoneRunCompletionKind.INFO_QUERY, completion.kind)
            assertEquals("已完成，点此查看结果", completion.title)
            assertTrue(completion.autoReturnRecommended)
        }

        // 3. ACTION_IN_APP for in-app write/tap actions, NEVER auto-returning even if autoReturnAfterQuery is true.
        run {
            val env = FakePhoneEnv()
            env.currentPolicies = PhonePolicies.default().copy(autoReturnAfterQuery = true)
            val core = PhoneCore(env = env)
            val c = PhoneCaller("s1", "action-run", "c1")
            val s1 = core.dispatch("phone_screen", emptyMap(), c).screenId!!
            assertTrue(core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 2), c).ok)
            core.endRun(c.sessionId, c.runId)
            val completion = env.runCompletions.single()
            assertEquals(PhoneRunCompletionKind.ACTION_IN_APP, completion.kind)
            assertEquals("已完成", completion.title)
            assertFalse(completion.autoReturnRecommended)
        }

        // 4. HANDOFF_OR_BLOCKED when run ends in handoff or security block.
        run {
            val env = FakePhoneEnv()
            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(secureWindow = true)
            val core = PhoneCore(env = env)
            val c = PhoneCaller("s1", "handoff-run", "c1")
            assertFalse(core.dispatch("phone_screen", emptyMap(), c).ok)
            core.endRun(c.sessionId, c.runId)
            val completion = env.runCompletions.single()
            assertEquals(PhoneRunCompletionKind.HANDOFF_OR_BLOCKED, completion.kind)
            assertEquals("需要你继续操作", completion.title)
            assertFalse(completion.autoReturnRecommended)
        }

        // 5. CANCELLED when run ends cancelled.
        run {
            val env = FakePhoneEnv()
            val core = PhoneCore(env = env)
            val c = PhoneCaller("s1", "cancel-run", "c1")
            assertTrue(core.dispatch("phone_screen", emptyMap(), c).ok)
            core.endRun(c.sessionId, c.runId, cancelled = true, summary = "用户已手动停止")
            val completion = env.runCompletions.single()
            assertEquals(PhoneRunCompletionKind.CANCELLED, completion.kind)
            assertEquals("已停止操作", completion.title)
            assertEquals("用户已手动停止", completion.summary)
            assertFalse(completion.autoReturnRecommended)
        }
    }

    @Test
    fun actionIndicatorsThinkingStatusAndChineseCopyWithFriendlyAppNamesWork() {
        val env = FakePhoneEnv()
        env.appDisplayNames["com.custom.notes"] = "随手记"
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            packageName = "com.google.android.deskclock",
            elements = listOf(
                FakePhoneDriver.elem(1, text = "新建闹钟", bounds = RectBounds(100, 200, 300, 280)),
                FakePhoneDriver.elem(2, text = "删除闹钟", bounds = RectBounds(100, 400, 300, 480)),
            ),
        )
        val core = PhoneCore(env = env)

        // Screen read shows friendly Chinese app name ("时钟"), never raw package name in detail.
        val s1 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        assertTrue(env.islandUpdates.last().contains("正在查看屏幕"))
        assertTrue(env.islandUpdates.last().contains("时钟"))
        assertFalse(env.islandUpdates.last().substringAfter("|").contains("com.google.android.deskclock"))

        // Tap emits virtual AI action indicator at target center.
        val tapOut = core.dispatch("phone_tap", mapOf("screen" to s1, "id" to 1), caller)
        assertTrue(tapOut.ok)
        assertEquals(1, env.actionIndicators.size)
        assertEquals(200, env.actionIndicators[0].x)
        assertEquals(240, env.actionIndicators[0].y)

        // Scroll emits swipe start & end coordinates.
        assertTrue(core.dispatch("phone_scroll", mapOf("direction" to "down"), caller).ok)
        assertEquals(2, env.actionIndicators.size)
        assertNotNull(env.actionIndicators[1].endX)
        assertNotNull(env.actionIndicators[1].endY)

        // Custom app display name via env.resolveAppDisplayName used on confirmation title.
        env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
            packageName = "com.custom.notes",
            elements = listOf(
                FakePhoneDriver.elem(1, text = "删除全部", bounds = RectBounds(50, 50, 250, 130)),
            ),
        )
        val s2 = core.dispatch("phone_screen", emptyMap(), caller).screenId!!
        assertTrue(core.dispatch("phone_tap", mapOf("screen" to s2, "id" to 1), caller).ok)
        assertEquals("随手记", env.confirmationRequests.last().targetAppName)
        assertTrue(env.confirmationRequests.last().title.contains("随手记"))

        // Guide completion triggers thinking status immediately; interjection triggers adjustment thinking status.
        env.currentOperationMode = PhoneOperationMode.GUIDE
        env.guideHandler = { _, _ -> GuideWaitResult(GuideWaitStatus.USER_ACTED) }
        env.pendingInterjections.add("换一个闹钟时间")
        val guideOut = core.dispatch("phone_guide", mapOf("instruction" to "请点击保存"), caller)
        assertTrue(guideOut.ok)
        assertTrue(env.thinkingStatuses.contains("已操作，正在分析下一步…"))
        assertTrue(env.thinkingStatuses.contains("已收到指令，正在调整…"))
    }
}
