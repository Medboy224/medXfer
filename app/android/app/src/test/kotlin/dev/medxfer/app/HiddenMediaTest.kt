package dev.medxfer.app

import java.io.File
import java.nio.file.Files

private var failures = 0

private fun check(cond: Boolean, name: String, detail: String) {
    if (!cond) {
        System.err.println("FAIL $name: $detail")
        failures++
    }
}

private fun row(name: String, size: Long, modified: Long) = mapOf<String, Any?>("name" to name, "album" to "WhatsApp Business Images", "size" to size, "modified" to modified)

// kotlinc HiddenMedia.kt HiddenMediaTest.kt -include-runtime -d hidden.jar && java -cp hidden.jar dev.medxfer.app.HiddenMediaTestKt
fun main() {
    val root = Files.createTempDirectory("medxfer-hidden").toFile()
    try {
        // #448: the received images of WhatsApp Business, under a .nomedia at the root of Media.
        val media = File(root, "Android/media/com.whatsapp.w4b/WhatsApp Business/Media")
        val images = File(media, "WhatsApp Business Images").apply { mkdirs() }
        check(!hiddenFromMediaStore(images, root), "TestShownWithoutNomedia", "no .nomedia: MediaStore indexes it")
        File(media, ".nomedia").createNewFile()
        check(hiddenFromMediaStore(images, root), "TestHiddenByParent", "a .nomedia in Media hides the folder below")
        check(!hiddenFromMediaStore(File(root, "DCIM/Camera").apply { mkdirs() }, root), "TestOthersShown", "another folder stays shown")
        check(whatsappFolders(root, "images").any { it == images }, "TestFolderKnown", "WhatsApp Business Images is one of the folders read")
        check(whatsappFolders(root, "video").all { it.name.endsWith("Video") }, "TestVideoFolders", "videos come from the Video folders")

        // Received only: neither Sent nor Private, nor hidden files, nor other kinds.
        for (n in listOf("IMG-1.jpg", "IMG-2.JPEG", ".thumb.jpg", "note.opus")) File(images, n).writeText("x")
        File(images, "Sent").mkdirs()
        File(images, "Sent/IMG-3.jpg").writeText("x")
        File(images, "Private").mkdirs()
        File(images, "Private/IMG-4.jpg").writeText("x")
        val got = receivedFiles(images, setOf("jpg", "jpeg")).map { it.name }.sorted()
        check(got == listOf("IMG-1.jpg", "IMG-2.JPEG"), "TestReceivedOnly", "got $got")
    } finally {
        root.deleteRecursively()
    }

    // An id per path: below zero, the same each time, different for another path.
    val a = outsideId("/storage/emulated/0/a.jpg")
    check(a < 0 && a == outsideId("/storage/emulated/0/a.jpg"), "TestIdStable", "id $a")
    check(a != outsideId("/storage/emulated/0/b.jpg"), "TestIdDistinct", "two paths, two ids")
    check((1..2000).map { outsideId("/w/IMG-$it.jpg") }.toSet().size == 2000, "TestIdNoClash", "2000 paths, 2000 ids")

    // Pages as MediaStore gives them: sorted, searched, cut.
    val rows = listOf(row("b.jpg", 30, 100), row("A.jpg", 10, 300), row("c.jpg", 20, 200))
    check(pageOf(rows, 0, 10, "date", true, "").map { it["name"] } == listOf("A.jpg", "c.jpg", "b.jpg"), "TestByDate", "newest first")
    check(pageOf(rows, 0, 10, "name", false, "").map { it["name"] } == listOf("A.jpg", "b.jpg", "c.jpg"), "TestByName", "A, b, c whatever the case")
    check(pageOf(rows, 0, 10, "size", true, "").map { it["name"] } == listOf("b.jpg", "c.jpg", "A.jpg"), "TestBySize", "largest first")
    check(pageOf(rows, 1, 1, "date", true, "").map { it["name"] } == listOf("c.jpg"), "TestPage", "offset 1, limit 1")
    check(pageOf(rows, 0, 10, "date", true, " C. ").map { it["name"] } == listOf("c.jpg"), "TestSearchName", "the name holds the search")
    check(pageOf(rows, 0, 10, "date", true, "business").size == 3, "TestSearchAlbum", "the album holds the search")

    // Each media of a page with its size as shown (the viewer flies to it: without, to the whole
    // screen), read once per path and date.
    check(shownSize(4000, 3000, 6) == (3000 to 4000) && shownSize(4000, 3000, 8) == (3000 to 4000), "TestTurned", "a quarter turn swaps them")
    check(shownSize(4000, 3000, 1) == (4000 to 3000) && shownSize(4000, 3000, 3) == (4000 to 3000), "TestUpright", "upright or upside down: as stored")
    val reads = java.util.Collections.synchronizedList(mutableListOf<String>())
    val known = java.util.concurrent.ConcurrentHashMap<String, LongArray>()
    fun read(path: String): LongArray? {
        reads.add(path)
        return if (path.endsWith("broken.jpg")) null else longArrayOf(1600, 900, 0)
    }
    val unknown = mapOf<String, Any?>("width" to 0, "height" to 0, "duration" to 0L) // as the disk's rows come
    val page = listOf(row("A.jpg", 10, 300) + unknown + ("path" to "/w/A.jpg"), row("broken.jpg", 10, 300) + unknown + ("path" to "/w/broken.jpg"))
    val sized = withSizes(page, known, ::read)
    check(sized[0]["width"] == 1600 && sized[0]["height"] == 900 && sized[0]["duration"] == 0L, "TestSized", "got ${sized[0]}")
    check(sized[1]["width"] == 0 && sized[1]["height"] == 0, "TestUnreadable", "unknown stays 0: got ${sized[1]}")
    withSizes(page, known, ::read)
    check(reads.sorted() == listOf("/w/A.jpg", "/w/broken.jpg", "/w/broken.jpg"), "TestReadOnce", "read again only what failed: $reads")
    withSizes(listOf(row("A.jpg", 10, 301) + ("path" to "/w/A.jpg")), known, ::read)
    check(reads.last() == "/w/A.jpg" && reads.size == 4, "TestChangedReadAgain", "a newer date reads it again: $reads")

    // Read side by side, the page's order kept: each file mostly waits on the storage.
    val busy = java.util.concurrent.atomic.AtomicInteger()
    val most = java.util.concurrent.atomic.AtomicInteger()
    val many = (1..40).map { row("IMG-$it.jpg", 10, 300) + unknown + ("path" to "/w/IMG-$it.jpg") }
    val got = withSizes(many, java.util.concurrent.ConcurrentHashMap()) { path ->
        most.accumulateAndGet(busy.incrementAndGet()) { a, b -> maxOf(a, b) }
        Thread.sleep(5)
        busy.decrementAndGet()
        longArrayOf(path.length.toLong(), 1, 0)
    }
    check(most.get() >= 2, "TestSideBySide", "at most ${most.get()} read at once")
    check(got.map { it["path"] } == many.map { it["path"] } && got.all { it["width"] == "${it["path"]}".length }, "TestOrderKept", "each row keeps its place and its own size")

    if (failures > 0) {
        System.err.println("$failures failure(s)")
        kotlin.system.exitProcess(1)
    }
    println("PASS")
}
