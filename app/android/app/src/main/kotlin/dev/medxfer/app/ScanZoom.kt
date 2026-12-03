package dev.medxfer.app

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.roundToInt

// The zoom of the QR screen (QrScanActivity.kt): its 1x, 2x and 3x buttons move the camera's ratio
// there over a few hundred milliseconds instead of jumping; a pinch shows its ratio on a button.

/** The ratio at [t] (0 to 1) of a move from [from] to [to]: geometric, so 1x to 2x looks as fast
 *  as 2x to 4x. */
fun zoomAlong(from: Float, to: Float, t: Float): Float {
    if (from <= 0f || to <= 0f) return to
    val f = t.coerceIn(0f, 1f)
    return exp(ln(from) + (ln(to) - ln(from)) * f)
}

/** How long a move lasts: 220 ms, plus 160 ms per tripling of the picture. */
fun zoomMillis(from: Float, to: Float): Long {
    if (from <= 0f || to <= 0f) return 0
    return (220f + 160f * abs(ln(to / from)) / ln(3f)).roundToInt().toLong()
}

/** The button that shows the ratio: the one whose move runs, else the highest at or below it. */
fun zoomButtonFor(ratio: Float, presets: List<Float>, moving: Float?): Float? =
    moving ?: presets.filter { it <= ratio + 0.05f }.maxOrNull() ?: presets.minOrNull()

/** A button's label: its own ratio when the camera is there, else the camera's, to one decimal. */
fun zoomLabel(ratio: Float, preset: Float, decimal: Char): String {
    if (abs(ratio - preset) < 0.05f) return "${preset.roundToInt()}×"
    val tenths = (ratio * 10f).roundToInt()
    return if (tenths % 10 == 0) "${tenths / 10}×" else "${tenths / 10}$decimal${tenths % 10}×"
}
