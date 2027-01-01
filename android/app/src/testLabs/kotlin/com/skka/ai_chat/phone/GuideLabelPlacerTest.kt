package com.skka.ai_chat.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GuideLabelPlacerTest {
    private val safeArea = PlacementRect(left = 20f, top = 80f, right = 1060f, bottom = 2280f)

    @Test
    fun placesAboveTargetByDefaultWhenSpaceIsAvailable() {
        val target = PlacementRect(left = 400f, top = 1000f, right = 680f, bottom = 1120f)
        val placed = GuideLabelPlacer.placeCallout(
            safeArea = safeArea,
            target = target,
            calloutWidth = 300f,
            calloutHeight = 90f,
            occupied = emptyList(),
            margin = 16f,
        )

        assertEquals(CalloutSide.ABOVE, placed.side)
        assertEquals(target.top - 16f, placed.rect.bottom, 0.01f)
        assertEquals(target.centerX, placed.rect.centerX, 0.01f)
        assertInsideSafeArea(placed.rect, safeArea)
        assertEquals(0f, placed.rect.overlapArea(target), 0.01f)
    }

    @Test
    fun fallsBackToBelowWhenNearTopEdge() {
        val target = PlacementRect(left = 400f, top = 100f, right = 680f, bottom = 200f)
        val placed = GuideLabelPlacer.placeCallout(
            safeArea = safeArea,
            target = target,
            calloutWidth = 300f,
            calloutHeight = 90f,
            occupied = emptyList(),
            margin = 16f,
        )

        assertEquals(CalloutSide.BELOW, placed.side)
        assertEquals(target.bottom + 16f, placed.rect.top, 0.01f)
        assertInsideSafeArea(placed.rect, safeArea)
        assertEquals(0f, placed.rect.overlapArea(target), 0.01f)
    }

    @Test
    fun fallsBackToRightWhenAboveAndBelowAreBlocked() {
        val target = PlacementRect(left = 200f, top = 100f, right = 420f, bottom = 220f)
        // Occupied floating card directly below target.
        val blockerBelow = PlacementRect(left = 100f, top = 220f, right = 560f, bottom = 460f)

        val placed = GuideLabelPlacer.placeCallout(
            safeArea = safeArea,
            target = target,
            calloutWidth = 260f,
            calloutHeight = 90f,
            occupied = listOf(blockerBelow),
            margin = 16f,
        )

        assertEquals(CalloutSide.RIGHT, placed.side)
        assertEquals(target.right + 16f, placed.rect.left, 0.01f)
        assertInsideSafeArea(placed.rect, safeArea)
        assertEquals(0f, placed.rect.overlapArea(target), 0.01f)
        assertEquals(0f, placed.rect.overlapArea(blockerBelow), 0.01f)
    }

    @Test
    fun fallsBackToLeftWhenAboveBelowAndRightAreBlocked() {
        val target = PlacementRect(left = 820f, top = 100f, right = 1040f, bottom = 220f)
        val blockerBelow = PlacementRect(left = 720f, top = 220f, right = 1060f, bottom = 460f)

        val placed = GuideLabelPlacer.placeCallout(
            safeArea = safeArea,
            target = target,
            calloutWidth = 260f,
            calloutHeight = 90f,
            occupied = listOf(blockerBelow),
            margin = 16f,
        )

        assertEquals(CalloutSide.LEFT, placed.side)
        assertEquals(target.left - 16f, placed.rect.right, 0.01f)
        assertInsideSafeArea(placed.rect, safeArea)
        assertEquals(0f, placed.rect.overlapArea(target), 0.01f)
        assertEquals(0f, placed.rect.overlapArea(blockerBelow), 0.01f)
    }

    @Test
    fun clampsHorizontalPositionInsideSafeAreaNearEdges() {
        val leftCornerTarget = PlacementRect(left = 20f, top = 1000f, right = 100f, bottom = 1080f)
        val leftPlaced = GuideLabelPlacer.placeCallout(
            safeArea = safeArea,
            target = leftCornerTarget,
            calloutWidth = 320f,
            calloutHeight = 80f,
            occupied = emptyList(),
            margin = 16f,
        )
        assertEquals(CalloutSide.ABOVE, leftPlaced.side)
        assertEquals(safeArea.left, leftPlaced.rect.left, 0.01f)
        assertInsideSafeArea(leftPlaced.rect, safeArea)

        val rightCornerTarget = PlacementRect(left = 980f, top = 1000f, right = 1060f, bottom = 1080f)
        val rightPlaced = GuideLabelPlacer.placeCallout(
            safeArea = safeArea,
            target = rightCornerTarget,
            calloutWidth = 320f,
            calloutHeight = 80f,
            occupied = emptyList(),
            margin = 16f,
        )
        assertEquals(CalloutSide.ABOVE, rightPlaced.side)
        assertEquals(safeArea.right, rightPlaced.rect.right, 0.01f)
        assertInsideSafeArea(rightPlaced.rect, safeArea)
    }

    @Test
    fun multiCalloutPlacementAvoidsCollisionsDeterministically() {
        val island = PlacementRect(left = 240f, top = 2120f, right = 840f, bottom = 2260f)
        val targets = listOf(
            PlacementRect(left = 360f, top = 700f, right = 660f, bottom = 780f),
            PlacementRect(left = 380f, top = 790f, right = 680f, bottom = 870f),
            PlacementRect(left = 360f, top = 880f, right = 660f, bottom = 960f),
            PlacementRect(left = 380f, top = 1990f, right = 680f, bottom = 2090f),
        )

        val occupied = mutableListOf(island)
        val placedCallouts = mutableListOf<PlacedCallout>()

        for (target in targets) {
            val placed = GuideLabelPlacer.placeCallout(
                safeArea = safeArea,
                target = target,
                calloutWidth = 260f,
                calloutHeight = 76f,
                occupied = occupied,
                margin = 14f,
            )
            assertInsideSafeArea(placed.rect, safeArea)
            assertEquals(0f, placed.rect.overlapArea(target), 0.01f)
            for (occ in occupied) {
                assertEquals(0f, placed.rect.overlapArea(occ), 0.01f)
            }
            occupied.add(placed.rect)
            placedCallouts.add(placed)
        }

        // Re-running with the same inputs produces identical deterministic coordinates.
        val occupiedRepeat = mutableListOf(island)
        for ((index, target) in targets.withIndex()) {
            val placed = GuideLabelPlacer.placeCallout(
                safeArea = safeArea,
                target = target,
                calloutWidth = 260f,
                calloutHeight = 76f,
                occupied = occupiedRepeat,
                margin = 14f,
            )
            assertEquals(placedCallouts[index], placed)
            occupiedRepeat.add(placed.rect)
        }
    }

    @Test
    fun crowdedScreenFallbackStaysInSafeAreaAndPrefersNotCoveringTarget() {
        val tightSafe = PlacementRect(left = 0f, top = 0f, right = 400f, bottom = 220f)
        val target = PlacementRect(left = 140f, top = 70f, right = 260f, bottom = 150f)
        // Occupy almost everywhere around target except a tight strip below.
        val occupied = listOf(
            PlacementRect(left = 0f, top = 0f, right = 400f, bottom = 65f),
            PlacementRect(left = 0f, top = 65f, right = 135f, bottom = 220f),
            PlacementRect(left = 265f, top = 65f, right = 400f, bottom = 220f),
            PlacementRect(left = 135f, top = 160f, right = 265f, bottom = 220f),
        )

        val placed = GuideLabelPlacer.placeCallout(
            safeArea = tightSafe,
            target = target,
            calloutWidth = 180f,
            calloutHeight = 60f,
            occupied = occupied,
            margin = 8f,
        )

        assertInsideSafeArea(placed.rect, tightSafe)
        // Should avoid overlapping the target itself even though occupied rects surround it.
        assertEquals(0f, placed.rect.overlapArea(target), 0.01f)
    }

    @Test
    fun overlapAreaSupportsClearancePadding() {
        val a = PlacementRect(100f, 100f, 200f, 200f)
        val b = PlacementRect(205f, 100f, 305f, 200f)

        assertEquals(0f, a.overlapArea(b, clearance = 0f), 0.01f)
        assertTrue(a.overlapArea(b, clearance = 10f) > 0f)
    }

    private fun assertInsideSafeArea(rect: PlacementRect, area: PlacementRect) {
        assertTrue("left ${rect.left} < ${area.left}", rect.left >= area.left - 0.01f)
        assertTrue("top ${rect.top} < ${area.top}", rect.top >= area.top - 0.01f)
        assertTrue("right ${rect.right} > ${area.right}", rect.right <= area.right + 0.01f)
        assertTrue("bottom ${rect.bottom} > ${area.bottom}", rect.bottom <= area.bottom + 0.01f)
    }
}
