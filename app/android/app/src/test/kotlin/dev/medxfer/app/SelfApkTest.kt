package dev.medxfer.app

import java.io.File
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

// JVM tests for SelfApk.kt (#457): verifies ABI detection from APK zip entries and nativeLibraryDir.
// Run with: kotlinc SelfApk.kt SelfApkTest.kt -include-runtime -d selfapk-test.jar && java -cp selfapk-test.jar dev.medxfer.app.SelfApkTestKt

private fun check(condition: Boolean, message: String) {
    if (!condition) throw AssertionError(message)
}

private fun makeApk(dir: File, name: String, entries: List<String>): File {
    val file = File(dir, name)
    ZipOutputStream(file.outputStream()).use { z ->
        for (e in entries) {
            z.putNextEntry(ZipEntry(e))
            z.write(byteArrayOf(1, 2, 3))
            z.closeEntry()
        }
    }
    return file
}

fun main() {
    val tmp = Files.createTempDirectory("medxfer-selfapk-test").toFile()
    try {
        val arm64 = makeApk(tmp, "arm64.apk", listOf("AndroidManifest.xml", "lib/arm64-v8a/libmedxfer.so", "lib/arm64-v8a/libflutter.so"))
        check(apkAbisFromZip(arm64) == listOf("arm64-v8a"), "single arm64 ABI expected")

        val universal = makeApk(tmp, "universal.apk", listOf("lib/armeabi-v7a/libmedxfer.so", "lib/arm64-v8a/libmedxfer.so", "lib/"))
        check(apkAbisFromZip(universal) == listOf("arm64-v8a", "armeabi-v7a"), "sorted unique ABIs expected")

        val noNative = makeApk(tmp, "pure.apk", listOf("AndroidManifest.xml", "classes.dex"))
        check(apkAbisFromZip(noNative).isEmpty(), "APK without lib/ should return empty")

        val corrupt = File(tmp, "corrupt.apk").apply { writeText("not a zip") }
        check(apkAbisFromZip(corrupt).isEmpty(), "corrupt APK should return empty")
        check(apkAbisFromZip(File(tmp, "missing.apk")).isEmpty(), "missing APK should return empty")

        check(abiFromNativeDir("/data/app/~~abc/dev.medxfer.app/lib/arm64") == "arm64-v8a", "arm64 dir")
        check(abiFromNativeDir("/data/app/~~abc/dev.medxfer.app/lib/arm/") == "armeabi-v7a", "arm dir with trailing slash")
        check(abiFromNativeDir("/data/app/lib/x86_64") == "x86_64", "x86_64 dir")
        check(abiFromNativeDir("/data/app/lib/x86") == "x86", "x86 dir")
        check(abiFromNativeDir(null) == null, "null dir")
        check(abiFromNativeDir("/data/app/lib/mips") == null, "unknown dir")

        println("PASS")
    } finally {
        tmp.deleteRecursively()
    }
}
