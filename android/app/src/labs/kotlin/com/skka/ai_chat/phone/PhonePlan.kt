package com.skka.ai_chat.phone

sealed class PhoneSelector {
    data class ByScreenId(
        val screen: String,
        val id: Int,
    ) : PhoneSelector()

    data class ByQuery(
        val text: String? = null,
        val desc: String? = null,
        val viewId: String? = null,
        val role: String? = null,
        val index: Int? = null,
    ) : PhoneSelector()
}

sealed class PhoneCondition {
    data class Exists(val on: PhoneSelector) : PhoneCondition()
    data class Gone(val on: PhoneSelector) : PhoneCondition()
    data class App(val packageName: String) : PhoneCondition()
    data object Changed : PhoneCondition()
    data class TextEquals(val on: PhoneSelector, val text: String) : PhoneCondition()
    data class AnyOf(val conditions: List<PhoneCondition>) : PhoneCondition()
    data class AllOf(val conditions: List<PhoneCondition>) : PhoneCondition()
}

sealed class PhonePlanStep {
    abstract val actionName: String
    abstract val optional: Boolean
    abstract val expect: PhoneCondition?
    abstract val timeoutMs: Long?

    data class Open(
        val app: String? = null,
        val url: String? = null,
        override val optional: Boolean = false,
        override val expect: PhoneCondition? = null,
        override val timeoutMs: Long? = null,
    ) : PhonePlanStep() {
        override val actionName: String = "open"
    }

    data class Tap(
        val on: PhoneSelector,
        val longPress: Boolean = false,
        override val optional: Boolean = false,
        override val expect: PhoneCondition? = null,
        override val timeoutMs: Long? = null,
    ) : PhonePlanStep() {
        override val actionName: String = "tap"
    }

    data class Type(
        val text: String,
        val on: PhoneSelector? = null,
        val submit: Boolean = false,
        override val optional: Boolean = false,
        override val expect: PhoneCondition? = null,
        override val timeoutMs: Long? = null,
    ) : PhonePlanStep() {
        override val actionName: String = "type"
    }

    data class Scroll(
        val direction: String,
        val on: PhoneSelector? = null,
        override val optional: Boolean = false,
        override val expect: PhoneCondition? = null,
        override val timeoutMs: Long? = null,
    ) : PhonePlanStep() {
        override val actionName: String = "scroll"
    }

    data class Key(
        val key: String,
        override val optional: Boolean = false,
        override val expect: PhoneCondition? = null,
        override val timeoutMs: Long? = null,
    ) : PhonePlanStep() {
        override val actionName: String = "key"
    }

    data class Wait(
        val until: PhoneCondition,
        override val optional: Boolean = false,
        override val expect: PhoneCondition? = null,
        override val timeoutMs: Long? = null,
    ) : PhonePlanStep() {
        override val actionName: String = "wait"
    }

    data class Collect(
        val on: PhoneSelector? = null,
        val maxPages: Int = PhonePlanParser.DEFAULT_COLLECT_MAX_PAGES,
        val direction: String = "down",
        val until: PhoneCondition? = null,
        override val optional: Boolean = false,
        override val expect: PhoneCondition? = null,
        override val timeoutMs: Long? = null,
    ) : PhonePlanStep() {
        override val actionName: String = "collect"
    }

    data class Read(
        override val optional: Boolean = false,
        override val expect: PhoneCondition? = null,
        override val timeoutMs: Long? = null,
    ) : PhonePlanStep() {
        override val actionName: String = "read"
    }
}

data class PhonePlan(
    val steps: List<PhonePlanStep>,
)

data class StepExecutionLog(
    val index: Int,
    val action: String,
    val status: String,
    val detail: String? = null,
    val errorCode: String? = null,
    val autoDismissCount: Int = 0,
    val screenId: String? = null,
) {
    fun toMap(): Map<String, Any?> = buildMap {
        put("index", index)
        put("action", action)
        put("status", status)
        if (detail != null) put("detail", detail)
        if (errorCode != null) put("errorCode", errorCode)
        if (autoDismissCount > 0) put("autoDismissCount", autoDismissCount)
        if (screenId != null) put("screenId", screenId)
    }
}

data class PlanExecutionResult(
    val ok: Boolean,
    val steps: List<StepExecutionLog>,
    val collectedItems: List<String>,
    val lastFrame: ScreenFrame?,
    val errorCode: String? = null,
    val errorMessage: String? = null,
    val handoff: Boolean = false,
    val interjected: Boolean = false,
)
