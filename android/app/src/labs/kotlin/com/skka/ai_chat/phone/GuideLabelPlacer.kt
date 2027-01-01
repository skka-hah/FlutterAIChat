package com.skka.ai_chat.phone

import kotlin.math.abs

data class PlacementRect(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float,
) {
    val width: Float
        get() = (right - left).coerceAtLeast(0f)

    val height: Float
        get() = (bottom - top).coerceAtLeast(0f)

    val centerX: Float
        get() = (left + right) / 2f

    val centerY: Float
        get() = (top + bottom) / 2f

    fun overlapArea(other: PlacementRect, clearance: Float = 0f): Float {
        val c = clearance.coerceAtLeast(0f)
        val oLeft = maxOf(left - c, other.left)
        val oTop = maxOf(top - c, other.top)
        val oRight = minOf(right + c, other.right)
        val oBottom = minOf(bottom + c, other.bottom)
        val w = (oRight - oLeft).coerceAtLeast(0f)
        val h = (oBottom - oTop).coerceAtLeast(0f)
        return w * h
    }
}

enum class CalloutSide {
    ABOVE,
    BELOW,
    RIGHT,
    LEFT,
}

data class PlacedCallout(
    val rect: PlacementRect,
    val side: CalloutSide,
)

/**
 * Pure JVM geometry engine for non-overlapping visual callout placement.
 *
 * Evaluates candidate positions in deterministic `ABOVE -> BELOW -> RIGHT -> LEFT`
 * priority order, clamped within [safeArea], minimizing overlap with [target] and
 * all [occupied] rects (e.g., floating island and previously placed callouts).
 */
object GuideLabelPlacer {
    private val SIDE_ORDER = listOf(
        CalloutSide.ABOVE,
        CalloutSide.BELOW,
        CalloutSide.RIGHT,
        CalloutSide.LEFT,
    )

    private data class Candidate(
        val rect: PlacementRect,
        val side: CalloutSide,
        val sidePriority: Int,
        val nudged: Boolean,
        val hardPenalty: Float,
        val softPenalty: Float,
        val displacement: Float,
    )

    fun placeCallout(
        safeArea: PlacementRect,
        target: PlacementRect,
        calloutWidth: Float,
        calloutHeight: Float,
        occupied: List<PlacementRect> = emptyList(),
        margin: Float = 16f,
    ): PlacedCallout {
        val safeW = safeArea.width
        val safeH = safeArea.height
        val w = calloutWidth.coerceIn(0f, safeW)
        val h = calloutHeight.coerceIn(0f, safeH)
        val m = margin.coerceAtLeast(0f)

        val candidates = ArrayList<Candidate>(16)

        // 1. Primary center-aligned candidates in ABOVE -> BELOW -> RIGHT -> LEFT order.
        for ((priority, side) in SIDE_ORDER.withIndex()) {
            val rect = primaryRectForSide(safeArea, target, w, h, m, side)
            val candidate = scoreCandidate(
                rect = rect,
                side = side,
                sidePriority = priority,
                nudged = false,
                target = target,
                occupied = occupied,
                margin = m,
            )
            // Fast path: if ABOVE/BELOW/RIGHT/LEFT has zero hard & zero soft overlap, pick immediately.
            if (candidate.hardPenalty == 0f && candidate.softPenalty == 0f) {
                return PlacedCallout(rect = candidate.rect, side = candidate.side)
            }
            candidates.add(candidate)
        }

        // 2. Secondary nudged candidates when all primary positions collide with target or occupied rects.
        for ((priority, side) in SIDE_ORDER.withIndex()) {
            val nudgedRects = buildNudgedRectsForSide(safeArea, target, w, h, m, side, occupied)
            for (rect in nudgedRects) {
                candidates.add(
                    scoreCandidate(
                        rect = rect,
                        side = side,
                        sidePriority = priority,
                        nudged = true,
                        target = target,
                        occupied = occupied,
                        margin = m,
                    ),
                )
            }
        }

        val best = candidates.minWith(
            compareBy<Candidate>(
                { it.hardPenalty },
                { it.softPenalty },
                { if (it.nudged) 1 else 0 },
                { it.sidePriority },
                { it.displacement },
            ),
        )
        return PlacedCallout(rect = best.rect, side = best.side)
    }

    private fun primaryRectForSide(
        safeArea: PlacementRect,
        target: PlacementRect,
        w: Float,
        h: Float,
        margin: Float,
        side: CalloutSide,
    ): PlacementRect {
        val rawLeft: Float
        val rawTop: Float
        when (side) {
            CalloutSide.ABOVE -> {
                rawLeft = target.centerX - w / 2f
                rawTop = target.top - margin - h
            }
            CalloutSide.BELOW -> {
                rawLeft = target.centerX - w / 2f
                rawTop = target.bottom + margin
            }
            CalloutSide.RIGHT -> {
                rawLeft = target.right + margin
                rawTop = target.centerY - h / 2f
            }
            CalloutSide.LEFT -> {
                rawLeft = target.left - margin - w
                rawTop = target.centerY - h / 2f
            }
        }
        return clampRect(safeArea, rawLeft, rawTop, w, h)
    }

    private fun buildNudgedRectsForSide(
        safeArea: PlacementRect,
        target: PlacementRect,
        w: Float,
        h: Float,
        margin: Float,
        side: CalloutSide,
        occupied: List<PlacementRect>,
    ): List<PlacementRect> {
        val results = ArrayList<PlacementRect>()
        val base = primaryRectForSide(safeArea, target, w, h, margin, side)

        when (side) {
            CalloutSide.ABOVE, CalloutSide.BELOW -> {
                val baseY = if (side == CalloutSide.ABOVE) {
                    target.top - margin - h
                } else {
                    target.bottom + margin
                }
                // Try left/right edge alignments within safeArea.
                results.add(clampRect(safeArea, safeArea.left, baseY, w, h))
                results.add(clampRect(safeArea, safeArea.right - w, baseY, w, h))
                for (occ in occupied) {
                    if (base.overlapArea(occ, clearance = margin * 0.5f) > 0f) {
                        // Slide horizontally past occupied rect.
                        results.add(clampRect(safeArea, occ.left - margin - w, baseY, w, h))
                        results.add(clampRect(safeArea, occ.right + margin, baseY, w, h))
                        // Stack further vertically past occupied rect on the same side.
                        val stackedY = if (side == CalloutSide.ABOVE) {
                            occ.top - margin - h
                        } else {
                            occ.bottom + margin
                        }
                        results.add(clampRect(safeArea, target.centerX - w / 2f, stackedY, w, h))
                    }
                }
            }
            CalloutSide.RIGHT, CalloutSide.LEFT -> {
                val baseX = if (side == CalloutSide.RIGHT) {
                    target.right + margin
                } else {
                    target.left - margin - w
                }
                results.add(clampRect(safeArea, baseX, safeArea.top, w, h))
                results.add(clampRect(safeArea, baseX, safeArea.bottom - h, w, h))
                for (occ in occupied) {
                    if (base.overlapArea(occ, clearance = margin * 0.5f) > 0f) {
                        // Slide vertically past occupied rect.
                        results.add(clampRect(safeArea, baseX, occ.top - margin - h, w, h))
                        results.add(clampRect(safeArea, baseX, occ.bottom + margin, w, h))
                        // Push further horizontally past occupied rect on the same side.
                        val stackedX = if (side == CalloutSide.RIGHT) {
                            occ.right + margin
                        } else {
                            occ.left - margin - w
                        }
                        results.add(clampRect(safeArea, stackedX, target.centerY - h / 2f, w, h))
                    }
                }
            }
        }

        return results.distinct()
    }

    private fun clampRect(
        safeArea: PlacementRect,
        rawLeft: Float,
        rawTop: Float,
        w: Float,
        h: Float,
    ): PlacementRect {
        val maxLeft = (safeArea.right - w).coerceAtLeast(safeArea.left)
        val maxTop = (safeArea.bottom - h).coerceAtLeast(safeArea.top)
        val clampedLeft = rawLeft.coerceIn(safeArea.left, maxLeft)
        val clampedTop = rawTop.coerceIn(safeArea.top, maxTop)
        return PlacementRect(
            left = clampedLeft,
            top = clampedTop,
            right = clampedLeft + w,
            bottom = clampedTop + h,
        )
    }

    private fun scoreCandidate(
        rect: PlacementRect,
        side: CalloutSide,
        sidePriority: Int,
        nudged: Boolean,
        target: PlacementRect,
        occupied: List<PlacementRect>,
        margin: Float,
    ): Candidate {
        val targetHard = rect.overlapArea(target, clearance = 0f)
        var occupiedHard = 0f
        var occupiedSoft = 0f
        val softClearance = margin * 0.5f
        for (occ in occupied) {
            occupiedHard += rect.overlapArea(occ, clearance = 0f)
            occupiedSoft += rect.overlapArea(occ, clearance = softClearance)
        }
        val targetSoft = rect.overlapArea(target, clearance = softClearance)

        // Covering the target button itself is penalized most strongly, followed by overlapping other callouts.
        val hardPenalty = targetHard * 4f + occupiedHard * 2f
        val softPenalty = targetSoft * 0.25f + occupiedSoft * 0.1f
        val displacement = abs(rect.centerX - target.centerX) + abs(rect.centerY - target.centerY)

        return Candidate(
            rect = rect,
            side = side,
            sidePriority = sidePriority,
            nudged = nudged,
            hardPenalty = hardPenalty,
            softPenalty = softPenalty,
            displacement = displacement,
        )
    }
}
