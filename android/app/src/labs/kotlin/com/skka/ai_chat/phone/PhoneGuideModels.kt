package com.skka.ai_chat.phone

import java.util.Locale

enum class PhoneOperationMode(val wire: String) {
    AUTO("auto"),
    GUIDE("guide"),
    GUIDE_READONLY("guide_readonly"),
    ;

    companion object {
        fun fromWire(raw: String?): PhoneOperationMode {
            val normalized = raw?.trim()?.lowercase(Locale.ROOT) ?: return AUTO
            return entries.firstOrNull {
                it.wire == normalized || it.name.lowercase(Locale.ROOT) == normalized
            } ?: AUTO
        }
    }
}

enum class GuideStyle(val wire: String) {
    HIGHLIGHT("highlight"),
    SPOTLIGHT("spotlight"),
    ;

    companion object {
        fun fromWire(raw: String?): GuideStyle {
            val normalized = raw?.trim()?.lowercase(Locale.ROOT) ?: return HIGHLIGHT
            return entries.firstOrNull {
                it.wire == normalized || it.name.lowercase(Locale.ROOT) == normalized
            } ?: HIGHLIGHT
        }
    }
}

enum class GuideBrush(val wire: String) {
    PEN("pen"),
    HIGHLIGHTER("highlighter"),
    DASHED("dashed"),
    LASER("laser"),
    ;

    companion object {
        fun fromWire(raw: String?): GuideBrush {
            val normalized = raw?.trim()?.lowercase(Locale.ROOT) ?: return PEN
            return entries.firstOrNull {
                it.wire == normalized || it.name.lowercase(Locale.ROOT) == normalized
            } ?: PEN
        }
    }
}

enum class GuideColor(val wire: String) {
    PRIMARY("primary"),
    SUCCESS("success"),
    WARNING("warning"),
    DANGER("danger"),
    INFO("info"),
    ;

    companion object {
        fun fromWire(raw: String?): GuideColor {
            val normalized = raw?.trim()?.lowercase(Locale.ROOT) ?: return PRIMARY
            return entries.firstOrNull {
                it.wire == normalized || it.name.lowercase(Locale.ROOT) == normalized
            } ?: PRIMARY
        }
    }
}

enum class GuideTypography(val wire: String) {
    DEFAULT("default"),
    TITLE("title"),
    MONO("mono"),
    CAPTION("caption"),
    ;

    companion object {
        fun fromWire(raw: String?): GuideTypography {
            val normalized = raw?.trim()?.lowercase(Locale.ROOT) ?: return DEFAULT
            return entries.firstOrNull {
                it.wire == normalized || it.name.lowercase(Locale.ROOT) == normalized
            } ?: DEFAULT
        }
    }
}

/**
 * Point in normalized `[0..1000]` screen space (independent of device pixel density).
 */
data class NormPoint(
    val x: Float,
    val y: Float,
) {
    fun clamped(): NormPoint = NormPoint(
        x = x.coerceIn(0f, NORMALIZED_MAX),
        y = y.coerceIn(0f, NORMALIZED_MAX),
    )

    fun toPixelX(screenWidth: Int): Float =
        (x.coerceIn(0f, NORMALIZED_MAX) / NORMALIZED_MAX) * screenWidth.coerceAtLeast(0)

    fun toPixelY(screenHeight: Int): Float =
        (y.coerceIn(0f, NORMALIZED_MAX) / NORMALIZED_MAX) * screenHeight.coerceAtLeast(0)

    companion object {
        const val NORMALIZED_MAX = 1000f
    }
}

sealed class GuideAnnotation {
    data class Rect(
        val bounds: RectBounds? = null,
        val normBounds: List<Float>? = null,
        val elementId: Int? = null,
        val brush: GuideBrush = GuideBrush.PEN,
        val color: GuideColor = GuideColor.PRIMARY,
        val badge: String? = null,
        val label: String? = null,
        val spotlight: Boolean = false,
        val ttlMs: Long? = null,
    ) : GuideAnnotation()

    data class Circle(
        val bounds: RectBounds? = null,
        val normCenter: NormPoint? = null,
        val normRadius: Float? = null,
        val elementId: Int? = null,
        val brush: GuideBrush = GuideBrush.PEN,
        val color: GuideColor = GuideColor.PRIMARY,
        val badge: String? = null,
        val label: String? = null,
        val spotlight: Boolean = false,
        val ttlMs: Long? = null,
    ) : GuideAnnotation()

    data class Arrow(
        val from: NormPoint,
        val to: NormPoint,
        val brush: GuideBrush = GuideBrush.PEN,
        val color: GuideColor = GuideColor.PRIMARY,
        val label: String? = null,
        val ttlMs: Long? = null,
    ) : GuideAnnotation()

    data class Polyline(
        val points: List<NormPoint>,
        val brush: GuideBrush = GuideBrush.PEN,
        val color: GuideColor = GuideColor.PRIMARY,
        val closed: Boolean = false,
        val label: String? = null,
        val ttlMs: Long? = null,
    ) : GuideAnnotation()

    data class Label(
        val text: String,
        val anchor: NormPoint? = null,
        val elementId: Int? = null,
        val typography: GuideTypography = GuideTypography.DEFAULT,
        val color: GuideColor = GuideColor.PRIMARY,
        val ttlMs: Long? = null,
    ) : GuideAnnotation()

    data class SwipeHint(
        val direction: String,
        val from: NormPoint? = null,
        val to: NormPoint? = null,
        val label: String? = null,
        val scrollTargetKeywords: List<String> = emptyList(),
        val color: GuideColor = GuideColor.PRIMARY,
    ) : GuideAnnotation()
}

data class GuideStepSpec(
    val instruction: String,
    val speakText: String? = null,
    val stepLabel: String? = null,
    val style: GuideStyle = GuideStyle.HIGHLIGHT,
    val targetElement: ScreenElement? = null,
    val annotations: List<GuideAnnotation> = emptyList(),
    val scrollHint: String? = null,
    val scrollTargetKeywords: List<String> = emptyList(),
    val waitForUser: Boolean = true,
    val timeoutMs: Long = 30_000L,
    val allowDelegateStep: Boolean = false,
)

enum class GuideWaitStatus {
    USER_ACTED,
    TARGET_REVEALED,
    DELEGATE_STEP,
    NEED_CLARIFICATION,
    SWITCH_TO_AUTO,
    SWITCH_TO_GUIDE,
    TIMEOUT,
    CANCELLED,
    SCREEN_OFF,
    NON_BLOCKING,
}

data class GuideWaitResult(
    val status: GuideWaitStatus,
    val detail: String = "",
    val matchedElement: ScreenElement? = null,
)

data class ScreenshotImage(
    val base64Jpeg: String,
    val mimeType: String = "image/jpeg",
    val width: Int,
    val height: Int,
    val somAnnotated: Boolean = false,
)

data class GuideStepTrace(
    val timestampMs: Long,
    val packageName: String,
    val mode: PhoneOperationMode,
    val role: String?,
    val viewId: String?,
    val labelHint: String?,
    val instruction: String,
    val outcome: String,
    val elapsedMs: Long,
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "timestampMs" to timestampMs,
        "packageName" to packageName,
        "mode" to mode.wire,
        "role" to role,
        "viewId" to viewId,
        "labelHint" to labelHint,
        "instruction" to instruction,
        "outcome" to outcome,
        "elapsedMs" to elapsedMs,
    )
}
