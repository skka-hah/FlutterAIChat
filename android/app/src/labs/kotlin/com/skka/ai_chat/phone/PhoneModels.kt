package com.skka.ai_chat.phone

enum class A11yState {
    CONNECTED,
    ENABLED_NOT_CONNECTED,
    DISABLED,
}

enum class ElementSource {
    A11Y,
    OCR,
}

data class RectBounds(
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
) {
    val width: Int
        get() = (right - left).coerceAtLeast(0)

    val height: Int
        get() = (bottom - top).coerceAtLeast(0)

    val centerX: Int
        get() = left + (right - left) / 2

    val centerY: Int
        get() = top + (bottom - top) / 2

    val isValid: Boolean
        get() = right > left && bottom > top

    fun contains(x: Int, y: Int): Boolean =
        isValid && x >= left && x <= right && y >= top && y <= bottom

    fun area(): Long = if (!isValid) 0L else width.toLong() * height.toLong()
}

data class ScreenElement(
    val id: Int,
    val text: String,
    val contentDesc: String = "",
    val viewId: String = "",
    val role: String = "",
    val clickable: Boolean = false,
    val editable: Boolean = false,
    val scrollable: Boolean = false,
    val checkable: Boolean = false,
    val checked: Boolean = false,
    val password: Boolean = false,
    val bounds: RectBounds,
    val source: ElementSource = ElementSource.A11Y,
    val parentId: Int? = null,
)

data class ScreenFrame(
    val screenId: String,
    val packageName: String,
    val activityName: String = "",
    val elements: List<ScreenElement>,
    val capturedAtMs: Long,
    val secureWindow: Boolean = false,
    val ocrApplied: Boolean = false,
    val ocrSkippedReason: String? = null,
    val screenWidth: Int = 1080,
    val screenHeight: Int = 2400,
)

data class PhoneCaller(
    val sessionId: String,
    val runId: String,
    val callId: String,
) {
    internal val runKey: String
        get() = "$sessionId::$runId"
}

data class InstalledApp(
    val label: String,
    val packageName: String,
)

data class PhoneToolOutput(
    val ok: Boolean,
    val text: String,
    val data: Map<String, Any?> = emptyMap(),
    val errorCode: String? = null,
    val handoff: Boolean = false,
    val screenId: String? = null,
    val foregroundPackage: String? = null,
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "ok" to ok,
        "text" to text,
        "data" to data,
        "errorCode" to errorCode,
        "handoff" to handoff,
        "screenId" to screenId,
        "foregroundPackage" to foregroundPackage,
    )
}

enum class ConfirmationDecision {
    ALLOWED,
    DENIED,
    CANCELLED,
    TIMEOUT,
}

data class ConfirmationRequest(
    val title: String,
    val summary: String,
    val packageName: String,
    val actionKind: String,
    val detail: String,
    val targetBounds: RectBounds? = null,
    val targetAppName: String? = null,
)

typealias PhoneConfirmRequest = ConfirmationRequest

enum class PhoneRunCompletionKind {
    IDLE_NO_PHONE_USE,
    INFO_QUERY,
    ACTION_IN_APP,
    HANDOFF_OR_BLOCKED,
    CANCELLED,
}

data class PhoneRunCompletion(
    val kind: PhoneRunCompletionKind,
    val title: String,
    val summary: String,
    val autoReturnRecommended: Boolean = false,
)

data class HandoffResult(
    val resumed: Boolean,
    val reason: String,
)

interface PhoneDriver {
    fun captureScreen(allowOcr: Boolean, includeDetails: Boolean): ScreenFrame?
    fun captureVisualScreenshot(
        elements: List<ScreenElement>,
        drawSomLabels: Boolean,
    ): ScreenshotImage? = null
    fun listInstalledApps(query: String?): List<InstalledApp>
    fun launchApp(appQuery: String): Result<String>
    fun openUrl(url: String): Result<Unit>
    fun launchIntent(kind: String, args: Map<String, Any?>): Result<String>
    fun tapNode(element: ScreenElement, longPress: Boolean): Result<Unit>
    fun tapCoordinate(x: Int, y: Int, longPress: Boolean): Result<Unit>
    fun typeText(element: ScreenElement?, text: String, submit: Boolean): Result<String>
    fun scroll(element: ScreenElement?, direction: String): Result<Boolean>
    fun pressKey(key: String): Result<Unit>
}

interface PhoneEnv {
    val ownPackageName: String
    fun isEnabled(): Boolean
    fun policies(): PhonePolicies
    fun isScreenLocked(): Boolean
    fun a11yState(): A11yState
    fun driver(): PhoneDriver?
    fun requestConfirmation(request: ConfirmationRequest, timeoutMs: Long): ConfirmationDecision
    fun requestHandoff(reason: String, packageName: String?): HandoffResult
    fun updateIslandStatus(
        appPackage: String?,
        headline: String,
        detail: String,
        stepSummary: String?,
    )
    fun consumeInterjections(): List<String>
    fun nowMs(): Long
    fun sleepMs(ms: Long)
    fun operationMode(): PhoneOperationMode = PhoneOperationMode.AUTO
    fun guideStyle(): GuideStyle = GuideStyle.HIGHLIGHT
    fun ttsEnabled(): Boolean = false
    fun showGuideStep(spec: GuideStepSpec, frame: ScreenFrame?): GuideWaitResult =
        GuideWaitResult(GuideWaitStatus.NON_BLOCKING)
    fun clearGuideOverlay() {}
    fun showAiActionIndicator(
        x: Int,
        y: Int,
        endX: Int? = null,
        endY: Int? = null,
        label: String? = null,
    ) {}
    fun showThinkingStatus(statusText: String) {}
    fun showRunCompletion(completion: PhoneRunCompletion) {}
    fun resolveAppDisplayName(packageName: String): String? = null
    fun highlightConfirmTarget(bounds: RectBounds?, label: String?) {}
    fun autoReturnAfterQuery(): Boolean = policies().autoReturnAfterQuery
    fun autoDegradeOnHighRisk(): Boolean = policies().autoDegradeOnHighRisk
}

object PhoneErrorCodes {
    const val DISABLED = "PHONE_DISABLED"
    const val SCREEN_LOCKED = "SCREEN_LOCKED"
    const val A11Y_DISABLED = "A11Y_DISABLED"
    const val A11Y_NOT_CONNECTED = "A11Y_NOT_CONNECTED"
    const val DRIVER_UNAVAILABLE = "DRIVER_UNAVAILABLE"

    const val UNKNOWN_TOOL = "UNKNOWN_TOOL"
    const val INVALID_ARGUMENT = "INVALID_ARGUMENT"
    const val PLAN_INVALID = "PLAN_INVALID"

    const val RUN_CANCELLED = "RUN_CANCELLED"
    const val RUN_CONFLICT = "RUN_CONFLICT"

    const val STALE_SCREEN = "STALE_SCREEN"
    const val TICKET_EXPIRED = "TICKET_EXPIRED"
    const val ELEMENT_NOT_FOUND = "ELEMENT_NOT_FOUND"
    const val AMBIGUOUS_TARGET = "AMBIGUOUS_TARGET"
    const val INVALID_BOUNDS = "INVALID_BOUNDS"

    const val DENIED_PACKAGE = "DENIED_PACKAGE"
    const val OWN_APP_BLOCKED = "OWN_APP_BLOCKED"
    const val SYSTEM_PAGE_BLOCKED = "SYSTEM_PAGE_BLOCKED"
    const val SECRET_FIELD_BLOCKED = "SECRET_FIELD_BLOCKED"

    const val CONFIRMATION_DENIED = "CONFIRMATION_DENIED"
    const val CONFIRMATION_CANCELLED = "CONFIRMATION_CANCELLED"
    const val CONFIRMATION_TIMEOUT = "CONFIRMATION_TIMEOUT"

    const val SECURE_WINDOW_HANDOFF = "SECURE_WINDOW_HANDOFF"
    const val HANDOFF_DECLINED = "HANDOFF_DECLINED"

    const val CAPTURE_FAILED = "CAPTURE_FAILED"
    const val ACTION_FAILED = "ACTION_FAILED"
    const val EXPECTATION_FAILED = "EXPECTATION_FAILED"
    const val WAIT_TIMEOUT = "WAIT_TIMEOUT"

    const val READONLY_MODE_BLOCKED = "READONLY_MODE_BLOCKED"
    const val GUIDE_MODE_REQUIRES_GUIDE_TOOL = "GUIDE_MODE_REQUIRES_GUIDE_TOOL"
    const val GUIDE_UNAVAILABLE = "GUIDE_UNAVAILABLE"
}
