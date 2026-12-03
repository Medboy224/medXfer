package dev.medxfer.app

import kotlin.math.abs

private var failures = 0

private fun check(cond: Boolean, name: String, detail: String) {
    if (!cond) {
        System.err.println("FAIL $name: $detail")
        failures++
    }
}

private fun near(a: Float, b: Float) = abs(a - b) < 0.001f

// kotlinc ScanZoom.kt ScanZoomTest.kt -include-runtime -d scanzoom.jar && java -cp scanzoom.jar dev.medxfer.app.ScanZoomTestKt
fun main() {
    // #442: a button's move starts and ends where asked, never jumps, and goes geometrically.
    check(near(zoomAlong(1f, 3f, 0f), 1f) && near(zoomAlong(1f, 3f, 1f), 3f), "TestZoomEnds", "the move starts at 1 and ends at 3")
    check(near(zoomAlong(1f, 4f, 0.5f), 2f), "TestZoomGeometric", "halfway from 1 to 4 is 2, not 2.5")
    check(near(zoomAlong(3f, 1f, 0.5f), zoomAlong(1f, 3f, 0.5f)), "TestZoomBack", "back from 3 to 1 passes the same middle")
    check(near(zoomAlong(1f, 3f, -1f), 1f) && near(zoomAlong(1f, 3f, 2f), 3f), "TestZoomClamped", "t outside 0..1 stays at the ends")
    var last = 1f
    var steady = true
    for (i in 1..60) {
        val z = zoomAlong(1f, 3f, i / 60f)
        if (z < last || z - last > 0.1f) steady = false
        last = z
    }
    check(steady, "TestZoomNoJump", "60 frames from 1 to 3 rise by less than 0.1 each")

    check(zoomMillis(1f, 3f) == 380L, "TestZoomMillis13", "1 to 3 lasts 380 ms, got ${zoomMillis(1f, 3f)}")
    check(zoomMillis(3f, 1f) == zoomMillis(1f, 3f), "TestZoomMillisBack", "back takes as long")
    check(zoomMillis(2f, 2f) == 220L, "TestZoomMillisSame", "no move still settles in 220 ms")

    val presets = listOf(1f, 2f, 3f)
    check(zoomButtonFor(1.6f, presets, 3f) == 3f, "TestZoomButtonMoving", "the button pressed shows the move")
    check(zoomButtonFor(2.5f, presets, null) == 2f, "TestZoomButtonPinch", "a pinch at 2.5 shows on 2x")
    check(zoomButtonFor(0.6f, presets, null) == 1f, "TestZoomButtonWide", "below 1x, 1x shows it")
    check(zoomButtonFor(1f, emptyList(), null) == null, "TestZoomButtonNone", "no button, none shown")

    check(zoomLabel(2f, 2f, ',') == "2×", "TestZoomLabelPreset", "at its ratio, a button says 2×")
    check(zoomLabel(1.84f, 3f, ',') == "1,8×", "TestZoomLabelLive", "on the way, 1,8× with the locale's comma")
    check(zoomLabel(1.84f, 3f, '.') == "1.8×", "TestZoomLabelDot", "or its dot")
    check(zoomLabel(2.97f, 3f, ',') == "3×", "TestZoomLabelRound", "2.97 reads 3×")

    if (failures == 0) {
        println("PASS ScanZoomTest")
    } else {
        System.err.println("$failures failure(s)")
        kotlin.system.exitProcess(1)
    }
}
