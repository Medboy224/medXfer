package dev.medxfer.app

import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger

private var failures = 0

private fun check(cond: Boolean, name: String, detail: String) {
    if (!cond) {
        System.err.println("FAIL $name: $detail")
        failures++
    }
}

// kotlinc AppCache.kt AppCacheTest.kt -include-runtime -d appcache.jar && java -cp appcache.jar dev.medxfer.app.AppCacheTestKt
fun main() {
    val root = Files.createTempDirectory("medxfer-appcache").toFile()
    try {
        val cache = File(root, "apps-v1.tsv")
        check(readAppCache(cache) == null, "TestMissingCache", "missing cache returns null")

        val sample = listOf(
            CachedApp("com.example.a", "App\tOne\nLine\\x", "/data/app/a/base.apk", 123456L, false, 1700000001000L),
            CachedApp("com.example.b", "Éditeur ✨", "/data/app/b/base.apk", 987654321L, true, 1700000002000L),
        )
        writeAppCache(cache, sample)
        val loaded = readAppCache(cache)
        check(loaded == sample, "TestRoundTrip", "loaded=$loaded")
        check(sameAppCache(loaded!!, sample), "TestSameTrue", "identical lists compare equal")
        check(
            !sameAppCache(loaded, listOf(sample[0].copy(size = 999L), sample[1])),
            "TestSameDetectsSizeChange",
            "size change must trigger refresh",
        )
        check(
            loaded[1].toChannelMap() == mapOf(
                "package" to "com.example.b",
                "label" to "Éditeur ✨",
                "path" to "/data/app/b/base.apk",
                "size" to 987654321L,
                "split" to true,
            ),
            "TestChannelMap",
            "map=${loaded[1].toChannelMap()}",
        )

        // Wrong version or truncated line is rejected safely.
        val bad = File(root, "bad.tsv")
        bad.writeText("v99\ncom.a\tA\t/a\t1\t0\t1\n", Charsets.UTF_8)
        check(readAppCache(bad) == null, "TestWrongVersion", "unknown version rejected")
        bad.writeText("v1\ncom.a\ttruncated\n", Charsets.UTF_8)
        check(readAppCache(bad) == null, "TestTruncated", "truncated line rejected")

        // Icon cache: read/write, stale stamp cleanup, safe filename, and LRU eviction.
        val icons = File(root, "app-icons")
        val writes = AtomicInteger(0)
        val p1 = byteArrayOf(1, 2, 3, 4)
        val p2 = byteArrayOf(5, 6, 7, 8, 9)
        writeAppIconCache(icons, "com.foo/bar", 100L, 128, p1, writes, 1024L)
        check(readAppIconCache(icons, "com.foo/bar", 100L, 128)?.contentEquals(p1) == true, "TestIconHit", "cached bytes read back")
        check(readAppIconCache(icons, "com.foo/bar", 200L, 128) == null, "TestIconStampMiss", "new stamp misses old cache")

        writeAppIconCache(icons, "com.foo/bar", 200L, 128, p2, writes, 1024L)
        check(!appIconCacheFile(icons, "com.foo/bar", 100L, 128).exists(), "TestOldStampRemoved", "old stamp deleted on update")
        check(readAppIconCache(icons, "com.foo/bar", 200L, 128)?.contentEquals(p2) == true, "TestNewStampHit", "new stamp read back")

        // LRU pruning keeps newest icons under maxBytes.
        val lruDir = File(root, "lru-icons")
        val blob = ByteArray(100) { it.toByte() }
        val w2 = AtomicInteger(0)
        for (i in 1..10) {
            val f = appIconCacheFile(lruDir, "pkg.$i", 1L, 96)
            writeAppIconCache(lruDir, "pkg.$i", 1L, 96, blob, w2, 5000L)
            f.setLastModified(1000L + i * 1000L)
        }
        pruneAppIconCache(lruDir, 500L)
        val left = lruDir.listFiles()?.map { it.name }?.sorted() ?: emptyList()
        check(left.size <= 4 && left.contains("pkg.10-1-96.webp") && !left.contains("pkg.1-1-96.webp"), "TestLruPrune", "left=$left")
    } finally {
        root.deleteRecursively()
    }

    if (failures > 0) {
        System.err.println("$failures failure(s)")
        kotlin.system.exitProcess(1)
    }
    println("PASS")
}
