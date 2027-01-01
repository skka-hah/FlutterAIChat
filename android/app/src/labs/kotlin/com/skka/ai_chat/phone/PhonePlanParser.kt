package com.skka.ai_chat.phone

import java.util.Locale

object PhonePlanParser {
    const val MAX_STEPS = 30
    const val DEFAULT_WAIT_TIMEOUT_MS = 8_000L
    const val MAX_TIMEOUT_MS = 60_000L
    const val DEFAULT_COLLECT_MAX_PAGES = 5
    const val MAX_COLLECT_PAGES = 20

    val VALID_DIRECTIONS: Set<String> = setOf("up", "down", "left", "right")
    val VALID_KEYS: Set<String> = setOf("back", "home", "enter", "recent", "delete", "tab")

    private val SHORTHAND_STEP_KEYS: Set<String> = setOf(
        "open",
        "tap",
        "type",
        "scroll",
        "key",
        "wait",
        "collect",
        "read",
    )

    fun parse(raw: Any?): Result<PhonePlan> {
        val rawSteps = when (raw) {
            is List<*> -> raw
            is Map<*, *> -> raw["steps"] as? List<*>
                ?: return Result.failure(IllegalArgumentException("Plan must contain a 'steps' list."))
            else -> return Result.failure(IllegalArgumentException("Plan must be a map with 'steps' or a list of steps."))
        }

        if (rawSteps.isEmpty()) {
            return Result.failure(IllegalArgumentException("Plan 'steps' cannot be empty."))
        }
        if (rawSteps.size > MAX_STEPS) {
            return Result.failure(
                IllegalArgumentException("Plan exceeds maximum step limit of $MAX_STEPS (got ${rawSteps.size})."),
            )
        }

        val parsedSteps = ArrayList<PhonePlanStep>(rawSteps.size)
        for ((index, rawStep) in rawSteps.withIndex()) {
            val stepResult = parseStep(rawStep, index)
            if (stepResult.isFailure) {
                return Result.failure(stepResult.exceptionOrNull()!!)
            }
            parsedSteps.add(stepResult.getOrThrow())
        }
        return Result.success(PhonePlan(parsedSteps))
    }

    fun parseSelector(raw: Any?): Result<PhoneSelector> {
        val map = raw as? Map<*, *>
            ?: return Result.failure(IllegalArgumentException("Selector 'on' must be an object."))

        val hasScreen = map.containsKey("screen")
        val hasId = map.containsKey("id")
        if (hasScreen || hasId) {
            val screen = (map["screen"] as? String)?.trim().orEmpty()
            val id = asInt(map["id"])
            if (screen.isEmpty() || id == null) {
                return Result.failure(
                    IllegalArgumentException("Screen-based selector requires both non-empty 'screen' and integer 'id'."),
                )
            }
            return Result.success(PhoneSelector.ByScreenId(screen = screen, id = id))
        }

        val text = (map["text"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val desc = (map["desc"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val viewId = ((map["view_id"] ?: map["viewId"]) as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val role = (map["role"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val rawIndex = map["index"]
        val index = if (rawIndex != null) {
            val parsed = asInt(rawIndex)
                ?: return Result.failure(IllegalArgumentException("Selector 'index' must be an integer."))
            if (parsed < 0) {
                return Result.failure(IllegalArgumentException("Selector 'index' must be >= 0."))
            }
            parsed
        } else {
            null
        }

        if (text == null && desc == null && viewId == null && role == null) {
            return Result.failure(
                IllegalArgumentException(
                    "Selector 'on' must specify {screen, id} or at least one of text, desc, view_id, role.",
                ),
            )
        }
        return Result.success(
            PhoneSelector.ByQuery(
                text = text,
                desc = desc,
                viewId = viewId,
                role = role,
                index = index,
            ),
        )
    }

    fun parseCondition(raw: Any?): Result<PhoneCondition> {
        val map = raw as? Map<*, *>
            ?: return Result.failure(IllegalArgumentException("Condition must be an object."))
        if (map.isEmpty()) {
            return Result.failure(IllegalArgumentException("Condition cannot be empty."))
        }

        if (map.containsKey("exists")) {
            val selector = parseSelector(map["exists"]).getOrElse { return Result.failure(it) }
            return Result.success(PhoneCondition.Exists(selector))
        }
        if (map.containsKey("gone")) {
            val selector = parseSelector(map["gone"]).getOrElse { return Result.failure(it) }
            return Result.success(PhoneCondition.Gone(selector))
        }
        if (map.containsKey("app")) {
            val pkg = (map["app"] as? String)?.trim().orEmpty()
            if (pkg.isEmpty()) {
                return Result.failure(IllegalArgumentException("Condition 'app' must be a non-empty package name."))
            }
            return Result.success(PhoneCondition.App(pkg))
        }
        if (map.containsKey("changed")) {
            val changed = map["changed"] as? Boolean
            if (changed != true) {
                return Result.failure(IllegalArgumentException("Condition 'changed' must be true."))
            }
            return Result.success(PhoneCondition.Changed)
        }
        if (map.containsKey("text_equals") || map.containsKey("textEquals")) {
            val rawEq = (map["text_equals"] ?: map["textEquals"]) as? Map<*, *>
                ?: return Result.failure(IllegalArgumentException("Condition 'text_equals' must be an object with 'on' and 'text'."))
            val on = parseSelector(rawEq["on"]).getOrElse { return Result.failure(it) }
            val text = rawEq["text"] as? String
                ?: return Result.failure(IllegalArgumentException("Condition 'text_equals' requires string 'text'."))
            return Result.success(PhoneCondition.TextEquals(on = on, text = text))
        }
        if (map.containsKey("any")) {
            val list = map["any"] as? List<*>
                ?: return Result.failure(IllegalArgumentException("Condition 'any' must be a non-empty list."))
            if (list.isEmpty()) {
                return Result.failure(IllegalArgumentException("Condition 'any' cannot be empty."))
            }
            val children = list.map { parseCondition(it).getOrElse { err -> return Result.failure(err) } }
            return Result.success(PhoneCondition.AnyOf(children))
        }
        if (map.containsKey("all")) {
            val list = map["all"] as? List<*>
                ?: return Result.failure(IllegalArgumentException("Condition 'all' must be a non-empty list."))
            if (list.isEmpty()) {
                return Result.failure(IllegalArgumentException("Condition 'all' cannot be empty."))
            }
            val children = list.map { parseCondition(it).getOrElse { err -> return Result.failure(err) } }
            return Result.success(PhoneCondition.AllOf(children))
        }

        return Result.failure(
            IllegalArgumentException(
                "Unknown condition keys: ${map.keys.joinToString(", ")}. Supported: exists, gone, app, changed, text_equals, any, all.",
            ),
        )
    }

    private fun parseStep(rawStep: Any?, index: Int): Result<PhonePlanStep> {
        val outer = rawStep as? Map<*, *>
            ?: return Result.failure(IllegalArgumentException("Step #$index must be an object."))

        val explicitAction = ((outer["do"] ?: outer["action"] ?: outer["type"] ?: outer["op"]) as? String)
            ?.trim()
            ?.lowercase(Locale.ROOT)

        val action: String
        val body: Map<*, *>
        if (!explicitAction.isNullOrEmpty()) {
            action = explicitAction
            body = outer
        } else {
            val shorthandKey = SHORTHAND_STEP_KEYS.firstOrNull { outer.containsKey(it) }
                ?: return Result.failure(
                    IllegalArgumentException("Step #$index must specify 'action' (or a shorthand key like tap/open/type)."),
                )
            action = shorthandKey
            val nested = outer[shorthandKey]
            body = when (nested) {
                is Map<*, *> -> nested
                null -> emptyMap<String, Any?>()
                else -> return Result.failure(
                    IllegalArgumentException("Step #$index shorthand '$shorthandKey' must map to an object."),
                )
            }
        }

        val optional = (outer["optional"] as? Boolean) ?: (body["optional"] as? Boolean) ?: false
        val rawExpect = outer["expect"] ?: body["expect"]
        val expect = if (rawExpect != null) {
            parseCondition(rawExpect).getOrElse {
                return Result.failure(IllegalArgumentException("Step #$index invalid 'expect': ${it.message}"))
            }
        } else {
            null
        }

        val rawTimeout = outer["timeout_ms"] ?: outer["timeoutMs"] ?: body["timeout_ms"] ?: body["timeoutMs"]
        val timeoutMs = if (rawTimeout != null) {
            val parsed = asLong(rawTimeout)
                ?: return Result.failure(IllegalArgumentException("Step #$index 'timeout_ms' must be an integer."))
            if (parsed <= 0L) {
                return Result.failure(IllegalArgumentException("Step #$index 'timeout_ms' must be > 0."))
            }
            parsed.coerceAtMost(MAX_TIMEOUT_MS)
        } else {
            null
        }

        return when (action) {
            "open" -> {
                val app = (body["app"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                val url = (body["url"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                if ((app == null) == (url == null)) {
                    Result.failure(
                        IllegalArgumentException("Step #$index 'open' requires exactly one of 'app' or 'url'."),
                    )
                } else {
                    Result.success(
                        PhonePlanStep.Open(
                            app = app,
                            url = url,
                            optional = optional,
                            expect = expect,
                            timeoutMs = timeoutMs,
                        ),
                    )
                }
            }

            "tap" -> {
                val on = parseSelector(body["on"]).getOrElse {
                    return Result.failure(IllegalArgumentException("Step #$index 'tap' invalid 'on': ${it.message}"))
                }
                val longPress = (body["long"] as? Boolean)
                    ?: (body["long_press"] as? Boolean)
                    ?: (body["longPress"] as? Boolean)
                    ?: false
                Result.success(
                    PhonePlanStep.Tap(
                        on = on,
                        longPress = longPress,
                        optional = optional,
                        expect = expect,
                        timeoutMs = timeoutMs,
                    ),
                )
            }

            "type" -> {
                val text = body["text"] as? String
                    ?: return Result.failure(IllegalArgumentException("Step #$index 'type' requires string 'text'."))
                val on = if (body.containsKey("on") && body["on"] != null) {
                    parseSelector(body["on"]).getOrElse {
                        return Result.failure(IllegalArgumentException("Step #$index 'type' invalid 'on': ${it.message}"))
                    }
                } else {
                    null
                }
                val submit = (body["submit"] as? Boolean) ?: false
                Result.success(
                    PhonePlanStep.Type(
                        text = text,
                        on = on,
                        submit = submit,
                        optional = optional,
                        expect = expect,
                        timeoutMs = timeoutMs,
                    ),
                )
            }

            "scroll" -> {
                val dir = ((body["dir"] ?: body["direction"]) as? String)
                    ?.trim()
                    ?.lowercase(Locale.ROOT)
                    ?: return Result.failure(IllegalArgumentException("Step #$index 'scroll' requires 'dir'."))
                if (dir !in VALID_DIRECTIONS) {
                    return Result.failure(
                        IllegalArgumentException("Step #$index 'scroll' dir '$dir' must be one of $VALID_DIRECTIONS."),
                    )
                }
                val on = if (body.containsKey("on") && body["on"] != null) {
                    parseSelector(body["on"]).getOrElse {
                        return Result.failure(IllegalArgumentException("Step #$index 'scroll' invalid 'on': ${it.message}"))
                    }
                } else {
                    null
                }
                Result.success(
                    PhonePlanStep.Scroll(
                        direction = dir,
                        on = on,
                        optional = optional,
                        expect = expect,
                        timeoutMs = timeoutMs,
                    ),
                )
            }

            "key" -> {
                val key = (body["key"] as? String)?.trim()?.lowercase(Locale.ROOT)
                    ?: return Result.failure(IllegalArgumentException("Step #$index 'key' requires 'key'."))
                if (key !in VALID_KEYS) {
                    return Result.failure(
                        IllegalArgumentException("Step #$index 'key' '$key' must be one of $VALID_KEYS."),
                    )
                }
                Result.success(
                    PhonePlanStep.Key(
                        key = key,
                        optional = optional,
                        expect = expect,
                        timeoutMs = timeoutMs,
                    ),
                )
            }

            "wait" -> {
                val until = parseCondition(body["until"]).getOrElse {
                    return Result.failure(IllegalArgumentException("Step #$index 'wait' invalid 'until': ${it.message}"))
                }
                Result.success(
                    PhonePlanStep.Wait(
                        until = until,
                        optional = optional,
                        expect = expect,
                        timeoutMs = timeoutMs,
                    ),
                )
            }

            "collect" -> {
                val on = if (body.containsKey("on") && body["on"] != null) {
                    parseSelector(body["on"]).getOrElse {
                        return Result.failure(IllegalArgumentException("Step #$index 'collect' invalid 'on': ${it.message}"))
                    }
                } else {
                    null
                }
                val rawPages = body["max_pages"] ?: body["maxPages"]
                val maxPages = if (rawPages != null) {
                    val parsed = asInt(rawPages)
                        ?: return Result.failure(IllegalArgumentException("Step #$index 'collect' max_pages must be an integer."))
                    if (parsed <= 0) {
                        return Result.failure(IllegalArgumentException("Step #$index 'collect' max_pages must be > 0."))
                    }
                    parsed.coerceAtMost(MAX_COLLECT_PAGES)
                } else {
                    DEFAULT_COLLECT_MAX_PAGES
                }
                val dir = ((body["dir"] ?: body["direction"]) as? String)
                    ?.trim()
                    ?.lowercase(Locale.ROOT)
                    ?: "down"
                if (dir !in VALID_DIRECTIONS) {
                    return Result.failure(
                        IllegalArgumentException("Step #$index 'collect' dir '$dir' must be one of $VALID_DIRECTIONS."),
                    )
                }
                val until = if (body.containsKey("until") && body["until"] != null) {
                    parseCondition(body["until"]).getOrElse {
                        return Result.failure(IllegalArgumentException("Step #$index 'collect' invalid 'until': ${it.message}"))
                    }
                } else {
                    null
                }
                Result.success(
                    PhonePlanStep.Collect(
                        on = on,
                        maxPages = maxPages,
                        direction = dir,
                        until = until,
                        optional = optional,
                        expect = expect,
                        timeoutMs = timeoutMs,
                    ),
                )
            }

            "read" -> Result.success(
                PhonePlanStep.Read(
                    optional = optional,
                    expect = expect,
                    timeoutMs = timeoutMs,
                ),
            )

            else -> Result.failure(
                IllegalArgumentException(
                    "Step #$index has unknown action '$action'. Supported: open, tap, type, scroll, key, wait, collect, read.",
                ),
            )
        }
    }

    internal fun asInt(raw: Any?): Int? = when (raw) {
        is Int -> raw
        is Long -> if (raw in Int.MIN_VALUE..Int.MAX_VALUE) raw.toInt() else null
        is Number -> {
            val d = raw.toDouble()
            if (d % 1.0 == 0.0 && d >= Int.MIN_VALUE && d <= Int.MAX_VALUE) raw.toInt() else null
        }
        else -> null
    }

    internal fun asLong(raw: Any?): Long? = when (raw) {
        is Long -> raw
        is Int -> raw.toLong()
        is Number -> {
            val d = raw.toDouble()
            if (d % 1.0 == 0.0) raw.toLong() else null
        }
        else -> null
    }
}
