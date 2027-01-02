package dev.medxfer.app

// Pure helpers for validating and sanitizing incoming ACTION_SEND URIs (#489).
// Kept free of Android framework types so JVM unit tests run without an Android SDK.

private const val DEFAULT_SHARED_NAME = "shared_file"

/**
 * Only accept external content:// URIs from other apps; reject file:// and our own
 * package authorities so a crafted Intent cannot read medXfer's private files (ID-06).
 */
fun isSafeSharedUri(uri: String, ownPackage: String): Boolean {
    val trimmed = uri.trim()
    if (!trimmed.startsWith("content://", ignoreCase = true)) return false
    val rest = trimmed.substring("content://".length)
    val end = rest.indexOfAny(charArrayOf('/', '?', '#')).let { if (it < 0) rest.length else it }
    if (end <= 0) return false
    val authority = rest.substring(0, end)
    if (authority.any { it.isWhitespace() || it.code < 0x20 }) return false
    if (ownPackage.isNotEmpty() &&
        (authority.equals(ownPackage, ignoreCase = true) ||
            authority.startsWith("$ownPackage.", ignoreCase = true))
    ) {
        return false
    }
    return true
}

/** Strips path separators and control characters from a shared provider's display name. */
fun sanitizeSharedName(raw: String?, fallback: String = DEFAULT_SHARED_NAME): String {
    if (raw.isNullOrBlank()) return fallback
    val leaf = raw.trim().substringAfterLast('/').substringAfterLast('\\')
    val clean = buildString(leaf.length) {
        for (ch in leaf) {
            if (ch.code >= 0x20 && ch.code != 0x7F) append(ch)
        }
    }.trim()
    if (clean.isEmpty() || clean == "." || clean == "..") return fallback
    return clean
}

/** Filters to safe external content:// URIs and deduplicates while preserving order. */
fun dedupeSharedUris(uris: List<String>, ownPackage: String): List<String> {
    val seen = LinkedHashSet<String>()
    for (u in uris) {
        val trimmed = u.trim()
        if (isSafeSharedUri(trimmed, ownPackage)) seen.add(trimmed)
    }
    return seen.toList()
}
