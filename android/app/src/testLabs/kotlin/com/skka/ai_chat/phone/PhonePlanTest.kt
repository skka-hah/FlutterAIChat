package com.skka.ai_chat.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PhonePlanTest {
    private val caller = PhoneCaller(sessionId = "sess1", runId = "run1", callId = "call1")

    @Test
    fun parserValidatesLimitsSelectorsAndConditions() {
        // Empty plan rejected.
        assertTrue(PhonePlanParser.parse(mapOf("steps" to emptyList<Any>())).isFailure)

        // > 30 steps rejected.
        val tooMany = (1..31).map { mapOf("action" to "read") }
        assertTrue(PhonePlanParser.parse(mapOf("steps" to tooMany)).isFailure)

        // Exactly 30 steps accepted.
        val maxSteps = (1..30).map { mapOf("action" to "read") }
        assertTrue(PhonePlanParser.parse(mapOf("steps" to maxSteps)).isSuccess)

        // Invalid direction rejected.
        assertTrue(
            PhonePlanParser.parse(mapOf("steps" to listOf(mapOf("action" to "scroll", "dir" to "diagonal")))).isFailure,
        )

        // Timeout capped at 60_000ms.
        val parsed = PhonePlanParser.parse(
            mapOf(
                "steps" to listOf(
                    mapOf(
                        "wait" to mapOf("until" to mapOf("app" to "com.example.shop")),
                        "timeout_ms" to 120_000,
                    ),
                ),
            ),
        ).getOrThrow()
        assertEquals(60_000L, parsed.steps.single().timeoutMs)

        // Complex nested condition parses cleanly.
        val cond = PhonePlanParser.parseCondition(
            mapOf(
                "all" to listOf(
                    mapOf("app" to "com.example.shop"),
                    mapOf(
                        "any" to listOf(
                            mapOf("exists" to mapOf("text" to "Results")),
                            mapOf("gone" to mapOf("text" to "Loading")),
                        ),
                    ),
                    mapOf("changed" to true),
                    mapOf("text_equals" to mapOf("on" to mapOf("view_id" to "title"), "text" to "Coffee")),
                ),
            ),
        )
        assertTrue(cond.isSuccess)
    }

    @Test
    fun planExecutesOpenTapTypeOptionalAndCollect() {
        val env = FakePhoneEnv()
        env.currentPolicies = PhonePolicies.default().copy(
            alwaysAllowEnabled = true,
            alwaysAllowPackages = listOf("com.example.shop"),
        )
        val driver = env.fakeDriver
        var page = 0
        driver.currentFrame = FakePhoneDriver.sampleFrame(
            packageName = "com.example.home",
            elements = listOf(FakePhoneDriver.elem(1, text = "Launcher")),
        )
        driver.onLaunchApp = {
            driver.currentFrame = FakePhoneDriver.sampleFrame(
                packageName = "com.example.shop",
                elements = listOf(
                    FakePhoneDriver.elem(1, text = "Search Box", viewId = "com.example.shop:id/search", role = "EditText", editable = true),
                    FakePhoneDriver.elem(2, text = "Search", role = "Button"),
                ),
            )
            Result.success("com.example.shop")
        }
        driver.onTypeText = { _, text, _ ->
            driver.currentFrame = FakePhoneDriver.sampleFrame(
                packageName = "com.example.shop",
                elements = listOf(
                    FakePhoneDriver.elem(1, text = text, viewId = "com.example.shop:id/search", editable = true),
                    FakePhoneDriver.elem(2, text = "Item A", role = "TextView"),
                    FakePhoneDriver.elem(3, text = "Item B", role = "TextView"),
                ),
            )
            Result.success(text)
        }
        driver.onScroll = { _, _ ->
            page += 1
            if (page == 1) {
                driver.currentFrame = FakePhoneDriver.sampleFrame(
                    packageName = "com.example.shop",
                    elements = listOf(
                        FakePhoneDriver.elem(2, text = "Item B", role = "TextView"),
                        FakePhoneDriver.elem(4, text = "Item C", role = "TextView"),
                        FakePhoneDriver.elem(5, text = "End of List", role = "TextView"),
                    ),
                )
                Result.success(true)
            } else {
                Result.success(false)
            }
        }

        val core = PhoneCore(env = env, planPollIntervalMs = 100L)
        val planArgs = mapOf(
            "steps" to listOf(
                mapOf(
                    "action" to "open",
                    "app" to "com.example.shop",
                    "expect" to mapOf("app" to "com.example.shop"),
                ),
                mapOf(
                    "action" to "tap",
                    "on" to mapOf("text" to "Close Promo"),
                    "optional" to true,
                ),
                mapOf(
                    "action" to "tap",
                    "on" to mapOf("view_id" to "search"),
                ),
                mapOf(
                    "action" to "type",
                    "text" to "coffee",
                    "on" to mapOf("view_id" to "search"),
                    "submit" to true,
                    "expect" to mapOf(
                        "all" to listOf(
                            mapOf("changed" to true),
                            mapOf("exists" to mapOf("text" to "Item A")),
                        ),
                    ),
                ),
                mapOf(
                    "action" to "collect",
                    "on" to mapOf("role" to "TextView"),
                    "max_pages" to 4,
                    "until" to mapOf("exists" to mapOf("text" to "End of List")),
                ),
            ),
        )

        val out = core.dispatch("phone_run", planArgs, caller)
        assertTrue("Expected plan success, got: ${out.text}", out.ok)
        @Suppress("UNCHECKED_CAST")
        val collected = out.data["collectedItems"] as List<String>
        assertEquals(listOf("Item A", "Item B", "Item C", "End of List"), collected)
        @Suppress("UNCHECKED_CAST")
        val steps = out.data["steps"] as List<Map<String, Any?>>
        assertEquals("skipped", steps[1]["status"])
        assertEquals(5, steps.size)
    }

    @Test
    fun optionalNeverSkipsAmbiguousDeniedOrFailedExpect() {
        // 1. Ambiguous target must FAIL even with optional=true.
        run {
            val env = FakePhoneEnv()
            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
                elements = listOf(
                    FakePhoneDriver.elem(1, text = "Buy Item 1"),
                    FakePhoneDriver.elem(2, text = "Buy Item 2"),
                ),
            )
            val core = PhoneCore(env = env, planPollIntervalMs = 100L)
            val out = core.dispatch(
                "phone_run",
                mapOf(
                    "steps" to listOf(
                        mapOf("action" to "tap", "on" to mapOf("text" to "Buy"), "optional" to true),
                    ),
                ),
                caller,
            )
            assertFalse(out.ok)
            assertEquals(PhoneErrorCodes.AMBIGUOUS_TARGET, out.errorCode)
        }

        // 2. Safety denial (secret field) must FAIL even with optional=true.
        run {
            val env = FakePhoneEnv()
            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
                elements = listOf(
                    FakePhoneDriver.elem(1, text = "Password", password = true, editable = true),
                ),
            )
            val core = PhoneCore(env = env, planPollIntervalMs = 100L)
            val out = core.dispatch(
                "phone_run",
                mapOf(
                    "steps" to listOf(
                        mapOf(
                            "action" to "type",
                            "text" to "s3cr3t",
                            "on" to mapOf("text" to "Password"),
                            "optional" to true,
                        ),
                    ),
                ),
                caller,
            )
            assertFalse(out.ok)
            assertEquals(PhoneErrorCodes.SECRET_FIELD_BLOCKED, out.errorCode)
        }

        // 3. User denial on confirmation must FAIL even with optional=true.
        run {
            val env = FakePhoneEnv()
            env.confirmationHandler = { _, _ -> ConfirmationDecision.DENIED }
            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
                elements = listOf(FakePhoneDriver.elem(1, text = "Place order")),
            )
            val core = PhoneCore(env = env, planPollIntervalMs = 100L)
            val out = core.dispatch(
                "phone_run",
                mapOf(
                    "steps" to listOf(
                        mapOf("action" to "tap", "on" to mapOf("text" to "Place order"), "optional" to true),
                    ),
                ),
                caller,
            )
            assertFalse(out.ok)
            assertEquals(PhoneErrorCodes.CONFIRMATION_DENIED, out.errorCode)
        }

        // 4. Failed expect must FAIL even with optional=true.
        run {
            val env = FakePhoneEnv()
            env.currentPolicies = PhonePolicies.default().copy(
                alwaysAllowEnabled = true,
                alwaysAllowPackages = listOf("com.example.shop"),
            )
            env.fakeDriver.currentFrame = FakePhoneDriver.sampleFrame(
                elements = listOf(FakePhoneDriver.elem(1, text = "Next")),
            )
            val core = PhoneCore(env = env, planPollIntervalMs = 100L)
            val out = core.dispatch(
                "phone_run",
                mapOf(
                    "steps" to listOf(
                        mapOf(
                            "action" to "tap",
                            "on" to mapOf("text" to "Next"),
                            "optional" to true,
                            "timeout_ms" to 300,
                            "expect" to mapOf("exists" to mapOf("text" to "Never Appears")),
                        ),
                    ),
                ),
                caller,
            )
            assertFalse(out.ok)
            assertEquals(PhoneErrorCodes.EXPECTATION_FAILED, out.errorCode)
        }
    }

    @Test
    fun waitAutoDismissesBenignOverlaysWithBoundOfThree() {
        // Dismisses 2 benign overlays then satisfies condition.
        run {
            val env = FakePhoneEnv()
            var stage = 0
            env.fakeDriver.onCapture = { _, _ ->
                when (stage) {
                    0 -> FakePhoneDriver.sampleFrame(elements = listOf(FakePhoneDriver.elem(1, text = "跳过广告")))
                    1 -> FakePhoneDriver.sampleFrame(elements = listOf(FakePhoneDriver.elem(2, text = "以后再说")))
                    else -> FakePhoneDriver.sampleFrame(elements = listOf(FakePhoneDriver.elem(3, text = "Home Feed")))
                }
            }
            env.fakeDriver.onTapNode = { _, _ ->
                stage += 1
                Result.success(Unit)
            }

            val core = PhoneCore(env = env, planPollIntervalMs = 100L)
            val out = core.dispatch(
                "phone_run",
                mapOf(
                    "steps" to listOf(
                        mapOf(
                            "action" to "wait",
                            "until" to mapOf("exists" to mapOf("text" to "Home Feed")),
                            "timeout_ms" to 2_000,
                        ),
                    ),
                ),
                caller,
            )
            assertTrue(out.ok)
            assertEquals(2, stage)
            @Suppress("UNCHECKED_CAST")
            val steps = out.data["steps"] as List<Map<String, Any?>>
            assertEquals(2, steps.single()["autoDismissCount"])
        }

        // Caps auto-dismiss at 3 even if overlays keep returning.
        run {
            val env = FakePhoneEnv()
            var dismissTaps = 0
            env.fakeDriver.onCapture = { _, _ ->
                FakePhoneDriver.sampleFrame(elements = listOf(FakePhoneDriver.elem(1, text = "Skip")))
            }
            env.fakeDriver.onTapNode = { _, _ ->
                dismissTaps += 1
                Result.success(Unit)
            }
            val core = PhoneCore(env = env, planPollIntervalMs = 100L)
            val out = core.dispatch(
                "phone_run",
                mapOf(
                    "steps" to listOf(
                        mapOf(
                            "action" to "wait",
                            "until" to mapOf("gone" to mapOf("text" to "Skip")),
                            "timeout_ms" to 800,
                        ),
                    ),
                ),
                caller,
            )
            assertFalse(out.ok)
            assertEquals(PhoneErrorCodes.WAIT_TIMEOUT, out.errorCode)
            assertEquals(3, dismissTaps)
        }

        // Disabled autoDismissEnabled never taps overlays.
        run {
            val env = FakePhoneEnv()
            env.currentPolicies = PhonePolicies.default().copy(autoDismissEnabled = false)
            var dismissTaps = 0
            env.fakeDriver.onCapture = { _, _ ->
                FakePhoneDriver.sampleFrame(elements = listOf(FakePhoneDriver.elem(1, text = "跳过")))
            }
            env.fakeDriver.onTapNode = { _, _ ->
                dismissTaps += 1
                Result.success(Unit)
            }
            val core = PhoneCore(env = env, planPollIntervalMs = 100L)
            val out = core.dispatch(
                "phone_run",
                mapOf(
                    "steps" to listOf(
                        mapOf(
                            "action" to "wait",
                            "until" to mapOf("exists" to mapOf("text" to "Target")),
                            "timeout_ms" to 300,
                        ),
                    ),
                ),
                caller,
            )
            assertFalse(out.ok)
            assertEquals(0, dismissTaps)
        }
    }
}
