package dev.medxfer.app

import java.io.File

private var failures = 0

private fun check(cond: Boolean, name: String, detail: String) {
    if (!cond) {
        System.err.println("FAIL $name: $detail")
        failures++
    }
}

private fun kotlinMainDir(args: Array<String>): File {
    val candidates = buildList {
        if (args.isNotEmpty()) add(File(args[0]))
        add(File("app/android/app/src/main/kotlin/dev/medxfer/app"))
        add(File("android/app/src/main/kotlin/dev/medxfer/app"))
        add(File("app/src/main/kotlin/dev/medxfer/app"))
    }
    return candidates.firstOrNull { File(it, "PdfDocs.kt").isFile }
        ?: throw IllegalStateException("Cannot locate PdfDocs.kt directory")
}

fun main(args: Array<String>) {
    // 1. H-18: PdfDocs dimensions must avoid Int overflow and bound extreme renders.
    val (normalPdf, normalErr) = computePdfRenderPlan(595, 842, 1080, 0, 0)
    check(
        normalErr == null && normalPdf != null && normalPdf.outW == 1080 && normalPdf.outH == 1528 &&
            kotlin.math.abs(normalPdf.scale - (1080f / 595f)) < 0.001f,
        "TestPdfNormalA4",
        "expected 1080x1528, got $normalPdf / $normalErr",
    )

    val (tallPdf, tallErr) = computePdfRenderPlan(10, 100000, 2000, 0, 0)
    check(
        tallErr == null && tallPdf != null && tallPdf.outW >= 1 &&
            tallPdf.outH in 1..MAX_PDF_RENDER_SIDE &&
            tallPdf.outW.toLong() * tallPdf.outH <= MAX_PDF_RENDER_PIXELS,
        "TestPdfExtremeTallClamp",
        "tall narrow page must clamp cleanly, got $tallPdf / $tallErr",
    )

    val (badPdf, badErr) = computePdfRenderPlan(0, 842, 1080, 0, 0)
    check(badPdf == null && badErr == "invalid_dimensions", "TestPdfInvalidDims", "expected invalid_dimensions, got $badErr")

    val (bigRegion, bigErr) = computePdfRenderPlan(595, 842, 1080, 5000, 5000)
    check(bigRegion == null && bigErr == "render_too_large", "TestPdfOversizedRegion", "expected render_too_large, got $bigErr")

    // 2. H-18: PdfDocLru caps open PdfRenderer count, touches on read, and handles closeAll generations.
    val lru = PdfDocLru<String>(maxEntries = 8)
    val openGen = lru.generation
    for (id in 1..8) {
        val evicted = lru.put(id, "doc-$id", openGen)
        check(evicted.isEmpty(), "TestPdfLruWarmup", "no eviction expected at id=$id")
    }
    check(lru.get(1) == "doc-1", "TestPdfLruTouch", "doc 1 must be readable")
    val ev1 = lru.put(9, "doc-9", openGen)
    val ev2 = lru.put(10, "doc-10", openGen)
    check(ev1 == listOf("doc-2") && ev2 == listOf("doc-3"), "TestPdfLruEvictsOldest", "expected doc-2 and doc-3 evicted, got $ev1 / $ev2")
    val closed = lru.clearAll()
    val late = lru.put(11, "doc-11", openGen)
    check(closed.size == 8 && late == listOf("doc-11") && lru.get(11) == null, "TestPdfLruGeneration", "stale open must not stay in LRU")

    // 3. H-18: Panoramic & high-MP decode bounds.
    val (thumbW, thumbH) = computeDecodeTargetSize(4000, 3000, 400, 1080)
    check(thumbW == 533 && thumbH == 400, "TestDecodeNormalPhoto", "expected 533x400, got ${thumbW}x$thumbH")
    val (panoW, panoH) = computeDecodeTargetSize(24000, 1000, 400, 1080)
    check(panoW in 1..MAX_DECODE_SIDE && panoH in 1..MAX_DECODE_SIDE && panoW.toLong() * panoH <= MAX_DECODE_PIXELS, "TestDecodePanorama", "got ${panoW}x$panoH")
    val (tallImgW, tallImgH) = computeDecodeTargetSize(1080, 40000, 400, 1080)
    check(tallImgW in 1..MAX_DECODE_SIDE && tallImgH in 1..MAX_DECODE_SIDE && tallImgW.toLong() * tallImgH <= MAX_DECODE_PIXELS, "TestDecodeTall", "got ${tallImgW}x$tallImgH")
    check(computeDecodeTargetSize(0, 0, 400, 1080) == (1 to 1), "TestDecodeZero", "zero dimensions must return 1x1")

    check(computePhotoSampleSize(4000, 3000, 1080, 2400) == 1, "TestPhotoSampleNormal", "4000x3000 expects sample 1")
    val panoSample = computePhotoSampleSize(24000, 1200, 1080, 2400)
    check(panoSample >= 8 && 24000 / panoSample <= MAX_DECODE_SIDE, "TestPhotoSamplePano", "got sample=$panoSample")
    val mpSample = computePhotoSampleSize(12000, 9000, 1080, 2400)
    check(mpSample >= 4 && (12000 / mpSample).toLong() * (9000 / mpSample) <= MAX_DECODE_PIXELS, "TestPhotoSample108MP", "got sample=$mpSample")

    // 4. H-18 / H-19 regression checks in PdfDocs.kt and Library.kt.
    val dir = kotlinMainDir(args)
    val pdfDocs = File(dir, "PdfDocs.kt").readText()
    val library = File(dir, "Library.kt").readText()
    check(pdfDocs.contains("OutOfMemoryError"), "TestPdfDocsOom", "PdfDocs must catch OutOfMemoryError")
    check(pdfDocs.contains("computePdfRenderPlan"), "TestPdfDocsUsesBounds", "PdfDocs must use computePdfRenderPlan")
    check(pdfDocs.contains("PdfDocLru"), "TestPdfDocsUsesLru", "PdfDocs must use PdfDocLru")
    check(library.contains("OutOfMemoryError"), "TestLibraryOom", "Library must catch OutOfMemoryError")
    check(library.contains("computeDecodeTargetSize") && library.contains("computePhotoSampleSize"), "TestLibraryUsesBounds", "Library must use MediaBounds")
    val prepIdx = library.indexOf("private fun prepare(")
    check(prepIdx > 0 && library.substring(prepIdx, minOf(library.length, prepIdx + 220)).contains("try {"), "TestLibraryPrepareTry", "prepare() must guard whole body in try")

    if (failures == 0) {
        println("ALL PASSED (MediaBoundsTest)")
    } else {
        System.err.println("$failures failure(s)")
        kotlin.system.exitProcess(1)
    }
}
