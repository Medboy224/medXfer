package dev.medxfer.app

import java.io.File
import java.util.zip.ZipFile

// Inspects an installed APK's native lib/<abi>/ directories so Dart can name the shared
// medXfer APK accurately (e.g. medXfer-0.9.0-arm64-v8a.apk or -universal.apk, #457).
// Plain JVM, tested without Android (SelfApkTest.kt).

fun apkAbisFromZip(apk: File): List<String> {
    if (!apk.isFile) return emptyList()
    return try {
        ZipFile(apk).use { zip ->
            val found = linkedSetOf<String>()
            val entries = zip.entries()
            while (entries.hasMoreElements()) {
                val name = entries.nextElement().name
                if (!name.startsWith("lib/")) continue
                val slash = name.indexOf('/', 4)
                if (slash > 4) {
                    val abi = name.substring(4, slash)
                    if (abi.isNotEmpty()) found.add(abi)
                }
            }
            found.sorted()
        }
    } catch (_: Exception) {
        emptyList()
    }
}

fun abiFromNativeDir(nativeLibraryDir: String?): String? = when (nativeLibraryDir?.trimEnd('/')?.substringAfterLast('/')) {
    "arm64" -> "arm64-v8a"
    "arm" -> "armeabi-v7a"
    "x86_64" -> "x86_64"
    "x86" -> "x86"
    else -> null
}
