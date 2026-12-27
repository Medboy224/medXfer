package dev.medxfer.app

import java.io.File
import java.util.concurrent.atomic.AtomicInteger

// Disk cache for the launcher apps list and their rendered icons (#458): lets cold launch render
// the Apps tab immediately from cacheDir while a background PackageManager scan reconciles changes.
// Plain JVM, tested without Android (AppCacheTest.kt).

data class CachedApp(
    val pkg: String,
    val label: String,
    val path: String,
    val size: Long,
    val split: Boolean,
    val modifiedMs: Long,
) {
    fun toChannelMap(): Map<String, Any> = mapOf(
        "package" to pkg,
        "label" to label,
        "path" to path,
        "size" to size,
        "split" to split,
    )
}

private const val APP_CACHE_VERSION = "v1"
private const val ICON_TOUCH_INTERVAL_MS = 60L * 60L * 1000L

private fun escapeField(s: String): String = buildString(s.length) {
    for (c in s) {
        when (c) {
            '\\' -> append("\\\\")
            '\t' -> append("\\t")
            '\n' -> append("\\n")
            '\r' -> append("\\r")
            else -> append(c)
        }
    }
}

private fun unescapeField(s: String): String = buildString(s.length) {
    var i = 0
    while (i < s.length) {
        val c = s[i]
        if (c == '\\' && i + 1 < s.length) {
            when (s[i + 1]) {
                '\\' -> append('\\')
                't' -> append('\t')
                'n' -> append('\n')
                'r' -> append('\r')
                else -> append(s[i + 1])
            }
            i += 2
        } else {
            append(c)
            i++
        }
    }
}

/** Reads the cached apps list; returns null when missing, empty, corrupt, or another version. */
fun readAppCache(file: File): List<CachedApp>? {
    if (!file.isFile) return null
    return try {
        val lines = file.readLines(Charsets.UTF_8)
        if (lines.isEmpty() || lines.first() != APP_CACHE_VERSION) return null
        val out = ArrayList<CachedApp>(lines.size - 1)
        for (i in 1 until lines.size) {
            val line = lines[i]
            if (line.isEmpty()) continue
            val parts = line.split('\t')
            if (parts.size != 6) return null
            val size = parts[3].toLongOrNull() ?: return null
            val modifiedMs = parts[5].toLongOrNull() ?: return null
            val split = when (parts[4]) {
                "1" -> true
                "0" -> false
                else -> return null
            }
            out.add(
                CachedApp(
                    pkg = unescapeField(parts[0]),
                    label = unescapeField(parts[1]),
                    path = unescapeField(parts[2]),
                    size = size,
                    split = split,
                    modifiedMs = modifiedMs,
                ),
            )
        }
        out
    } catch (_: Exception) {
        null
    }
}

/** Atomically writes [apps] to [file] via a temporary .part file; ignores full-disk failures. */
fun writeAppCache(file: File, apps: List<CachedApp>) {
    try {
        file.parentFile?.mkdirs()
        val body = buildString(apps.size * 96 + 8) {
            append(APP_CACHE_VERSION).append('\n')
            for (a in apps) {
                append(escapeField(a.pkg)).append('\t')
                append(escapeField(a.label)).append('\t')
                append(escapeField(a.path)).append('\t')
                append(a.size).append('\t')
                append(if (a.split) '1' else '0').append('\t')
                append(a.modifiedMs).append('\n')
            }
        }
        val part = File(file.parentFile, "${file.name}.${Thread.currentThread().id}.part")
        part.writeText(body, Charsets.UTF_8)
        if (!part.renameTo(file)) {
            file.delete()
            if (!part.renameTo(file)) part.delete()
        }
    } catch (_: Exception) {
        // Cache is best-effort: a full or read-only cacheDir must never break app listing.
    }
}

fun sameAppCache(a: List<CachedApp>, b: List<CachedApp>): Boolean = a == b

private fun safePackageName(pkg: String): String = buildString(pkg.length) {
    for (c in pkg) {
        if (c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c == '.' || c == '_' || c == '-') {
            append(c)
        } else {
            append('_')
        }
    }
}

fun appIconCacheFile(dir: File, pkg: String, stampMs: Long, size: Int): File =
    File(dir, "${safePackageName(pkg)}-$stampMs-$size.webp")

/** Reads a cached app icon if present; refreshes mtime infrequently for LRU eviction. */
fun readAppIconCache(dir: File, pkg: String, stampMs: Long, size: Int, nowMs: Long = System.currentTimeMillis()): ByteArray? {
    val file = appIconCacheFile(dir, pkg, stampMs, size)
    if (!file.isFile) return null
    return try {
        if (nowMs - file.lastModified() > ICON_TOUCH_INTERVAL_MS) file.setLastModified(nowMs)
        file.readBytes()
    } catch (_: Exception) {
        null
    }
}

/** Writes an app icon atomically, removes stale stamps for the same package, and enforces [maxBytes]. */
fun writeAppIconCache(
    dir: File,
    pkg: String,
    stampMs: Long,
    size: Int,
    bytes: ByteArray,
    writes: AtomicInteger,
    maxBytes: Long,
) {
    val target = appIconCacheFile(dir, pkg, stampMs, size)
    val prefix = "${safePackageName(pkg)}-"
    try {
        dir.mkdirs()
        val part = File(dir, "${target.name}.${Thread.currentThread().id}.part")
        part.writeBytes(bytes)
        if (!part.renameTo(target)) {
            target.delete()
            if (!part.renameTo(target)) {
                part.delete()
                return
            }
        }
        dir.listFiles()?.forEach { f ->
            if (f.name.startsWith(prefix) && f.name.endsWith(".webp") && f.name != target.name) f.delete()
        }
    } catch (_: Exception) {
        return
    }
    if (writes.incrementAndGet() % 40 != 0) return
    pruneAppIconCache(dir, maxBytes)
}

fun pruneAppIconCache(dir: File, maxBytes: Long) {
    val files = dir.listFiles()?.filter { it.isFile && it.name.endsWith(".webp") }?.sortedBy { it.lastModified() } ?: return
    var total = files.sumOf { it.length() }
    if (total <= maxBytes) return
    val goal = maxBytes * 3 / 4
    for (f in files) {
        if (total <= goal) break
        total -= f.length()
        f.delete()
    }
}
