package dev.medxfer.app

import java.io.File
import java.text.Collator
import java.util.concurrent.ConcurrentMap

// The media WhatsApp keeps out of MediaStore with a .nomedia (its « media visibility » off, #448),
// read from the disk as albums of their own: which folders, and their pages as MediaStore gives
// the others. Plain JVM, tested without Android (HiddenMediaTest.kt).

/**
 * Where WhatsApp and WhatsApp Business keep the images or the videos they receive, under [root]:
 * Android/media since Android 11, the storage's root before. Received only: their subfolders
 * (Sent, Private) are not read ([receivedFiles]).
 */
fun whatsappFolders(root: File, kind: String): List<File> {
    val what = if (kind == "video") "Video" else "Images"
    return listOf(
        "Android/media/com.whatsapp/WhatsApp/Media/WhatsApp $what",
        "Android/media/com.whatsapp.w4b/WhatsApp Business/Media/WhatsApp Business $what",
        "WhatsApp/Media/WhatsApp $what",
        "WhatsApp Business/Media/WhatsApp Business $what",
    ).map { File(root, it) }
}

/** Whether a .nomedia in [dir], or in a folder above it up to [root], keeps it out of MediaStore. */
fun hiddenFromMediaStore(dir: File, root: File): Boolean {
    var d: File? = dir
    while (d != null && d != root) {
        if (File(d, ".nomedia").exists()) return true
        d = d.parentFile
    }
    return false
}

/** The files of [dir] itself whose extension is one of [exts]; neither its subfolders nor hidden files. */
fun receivedFiles(dir: File, exts: Set<String>): List<File> =
    dir.listFiles()?.filter { it.isFile && !it.name.startsWith(".") && it.extension.lowercase() in exts } ?: emptyList()

/**
 * An id below zero, the same for a path each time: the media outside MediaStore, opened and
 * shared by their path (open_with.dart, image_viewer.dart). 64-bit FNV-1a of the path.
 */
fun outsideId(path: String): Long {
    var h = -0x340d631b7bdddcdbL // 0xcbf29ce484222325
    for (c in path) h = (h xor c.code.toLong()) * 0x100000001b3L
    return -1L - (h ushr 1)
}

/** Width and height as shown: swapped when the EXIF orientation turns the picture a quarter (5 to 8). */
fun shownSize(width: Int, height: Int, exifOrientation: Int): Pair<Int, Int> =
    if (exifOrientation in 5..8) height to width else width to height

/**
 * [rows] (with path and modified) with their width, height and duration from [read] (width,
 * height, duration in ms; null when unreadable, left at 0): the viewer flies to the photo's
 * shape, the whole screen without it. [known] keeps them per path and date: read once each.
 * Read side by side: each file mostly waits on the shared storage.
 */
fun withSizes(rows: List<Map<String, Any?>>, known: ConcurrentMap<String, LongArray>, read: (String) -> LongArray?): List<Map<String, Any?>> {
    fun keyOf(r: Map<String, Any?>) = "${r["path"]}@${r["modified"]}"
    rows.filter { !known.containsKey(keyOf(it)) }.parallelStream().forEach { r ->
        read("${r["path"]}")?.let { known[keyOf(r)] = it }
    }
    return rows.map { r ->
        val s = known[keyOf(r)] ?: return@map r
        r + mapOf("width" to s[0].toInt(), "height" to s[1].toInt(), "duration" to s[2])
    }
}

/**
 * One page of [rows] (name, album, size, modified), as MediaStore gives the others: those whose
 * name or album holds [search], sorted by [sort] (date, name in the user's order of letters,
 * size), then [offset] and [limit].
 */
fun pageOf(rows: List<Map<String, Any?>>, offset: Int, limit: Int, sort: String, descending: Boolean, search: String): List<Map<String, Any?>> {
    val q = search.trim()
    val kept = if (q.isEmpty()) rows else rows.filter { "${it["name"]}".contains(q, ignoreCase = true) || "${it["album"]}".contains(q, ignoreCase = true) }
    val letters = Collator.getInstance().apply { strength = Collator.SECONDARY }
    val by: Comparator<Map<String, Any?>> = when (sort) {
        "name" -> compareBy(letters) { "${it["name"]}" }
        "size" -> compareBy { it["size"] as Long }
        else -> compareBy { it["modified"] as Long }
    }
    return kept.sortedWith(if (descending) by.reversed() else by).drop(offset).take(limit)
}
