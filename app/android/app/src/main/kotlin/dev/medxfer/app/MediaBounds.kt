package dev.medxfer.app

import kotlin.math.sqrt

const val MAX_PDF_RENDER_SIDE = 4096
const val MAX_PDF_RENDER_PIXELS = 16_777_216L
const val MAX_OPEN_PDF_DOCS = 8
const val MAX_DECODE_SIDE = 4096
const val MAX_DECODE_PIXELS = 16_777_216L

data class PdfRenderPlan(val outW: Int, val outH: Int, val scale: Float, val region: Boolean)

/**
 * Computes bounded bitmap dimensions for rendering a PDF page or region without Int overflow.
 */
fun computePdfRenderPlan(
    pageW: Int,
    pageH: Int,
    width: Int,
    w: Int,
    h: Int,
): Pair<PdfRenderPlan?, String?> {
    if (pageW <= 0 || pageH <= 0 || width <= 0) return null to "invalid_dimensions"
    val baseScale = width.toDouble() / pageW.toDouble()
    if (!baseScale.isFinite() || baseScale <= 0.0) return null to "invalid_dimensions"
    val region = w > 0 && h > 0
    if (region) {
        if (w > MAX_PDF_RENDER_SIDE || h > MAX_PDF_RENDER_SIDE || w.toLong() * h > MAX_PDF_RENDER_PIXELS) {
            return null to "render_too_large"
        }
        return PdfRenderPlan(w, h, baseScale.toFloat(), true) to null
    }
    val rawH = Math.round(pageH.toDouble() * baseScale).toDouble().coerceAtLeast(1.0)
    val sideK = MAX_PDF_RENDER_SIDE / maxOf(width.toDouble(), rawH, MAX_PDF_RENDER_SIDE.toDouble())
    val px = width.toDouble() * rawH
    val pxK = if (px > MAX_PDF_RENDER_PIXELS) sqrt(MAX_PDF_RENDER_PIXELS.toDouble() / px) else 1.0
    val k = minOf(sideK, pxK)
    val scale = (baseScale * k).toFloat()
    var outW = Math.round(width.toDouble() * k).toInt().coerceIn(1, MAX_PDF_RENDER_SIDE)
    var outH = Math.round(pageH.toDouble() * baseScale * k).toInt().coerceIn(1, MAX_PDF_RENDER_SIDE)
    while (outW.toLong() * outH > MAX_PDF_RENDER_PIXELS) {
        if (outH >= outW && outH > 1) outH-- else if (outW > 1) outW-- else break
    }
    return PdfRenderPlan(outW, outH, scale, false) to null
}

/**
 * Fixed-capacity LRU table for open PDF documents with generation tracking against closeAll().
 */
class PdfDocLru<T>(private val maxEntries: Int = MAX_OPEN_PDF_DOCS) {
    private val map = LinkedHashMap<Int, T>(maxEntries + 1, 0.75f, true)
    var generation: Int = 0
        private set

    fun get(id: Int): T? = map[id]

    fun put(id: Int, doc: T, openGen: Int): List<T> {
        if (openGen != generation) return listOf(doc)
        map[id] = doc
        val evicted = mutableListOf<T>()
        while (map.size > maxEntries) {
            val it = map.entries.iterator()
            if (!it.hasNext()) break
            evicted.add(it.next().value)
            it.remove()
        }
        return evicted
    }

    fun remove(id: Int): T? = map.remove(id)

    fun clearAll(): List<T> {
        generation++
        val all = map.values.toList()
        map.clear()
        return all
    }
}

/** Width over height, within what the mosaic shows (GridLayout's minAspect, maxAspect). */
fun shownAspect(w: Int, h: Int): Double = (w.toDouble() / h).coerceIn(0.5, 3.0)

/** Height needed for an image in the mosaic row. */
fun neededThumbHeight(w: Int, h: Int, height: Int, width: Int): Double = minOf(height.toDouble(), width / shownAspect(w, h))

/** Height of the cropped portion shown in the mosaic row. */
fun croppedThumbHeight(w: Int, h: Int): Double {
    val a = w.toDouble() / h
    val s = shownAspect(w, h)
    return if (a < s) w / s else h.toDouble()
}

/** Computes bounded ImageDecoder target dimensions so panoramas cannot allocate oversized bitmaps. */
fun computeDecodeTargetSize(srcW: Int, srcH: Int, height: Int, width: Int): Pair<Int, Int> {
    if (srcW <= 0 || srcH <= 0 || height <= 0 || width <= 0) return 1 to 1
    val scale = minOf(1.0, neededThumbHeight(srcW, srcH, height, width) / croppedThumbHeight(srcW, srcH))
    val tw = Math.round(srcW * scale).toDouble().coerceAtLeast(1.0)
    val th = Math.round(srcH * scale).toDouble().coerceAtLeast(1.0)
    val sideK = MAX_DECODE_SIDE / maxOf(tw, th, MAX_DECODE_SIDE.toDouble())
    val px = tw * th
    val pxK = if (px > MAX_DECODE_PIXELS) sqrt(MAX_DECODE_PIXELS.toDouble() / px) else 1.0
    val k = minOf(sideK, pxK)
    var outW = maxOf(1, Math.round(tw * k).toInt()).coerceAtMost(MAX_DECODE_SIDE)
    var outH = maxOf(1, Math.round(th * k).toInt()).coerceAtMost(MAX_DECODE_SIDE)
    while (outW.toLong() * outH > MAX_DECODE_PIXELS) {
        if (outW >= outH && outW > 1) outW-- else if (outH > 1) outH-- else break
    }
    return outW to outH
}

/** Computes a power-of-two sample size bounded by both viewport target and safe decode limits. */
fun computePhotoSampleSize(srcW: Int, srcH: Int, width: Int, height: Int): Int {
    if (srcW <= 0 || srcH <= 0) return 1
    val long = maxOf(srcW, srcH).toDouble()
    val short = minOf(srcW, srcH).toDouble()
    val wantLong = maxOf(width, height).coerceAtLeast(1)
    val wantShort = minOf(width, height).coerceAtLeast(1)
    var sample = 1
    while (long / (sample * 2) >= wantLong && short / (sample * 2) >= wantShort) sample *= 2
    while (long / sample > MAX_DECODE_SIDE || (srcW.toDouble() / sample) * (srcH.toDouble() / sample) > MAX_DECODE_PIXELS) {
        sample *= 2
    }
    return sample
}
