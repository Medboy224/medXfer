package dev.medxfer.app

// JVM tests for IncomingShare.kt (#489).
// Run with: kotlinc IncomingShare.kt IncomingShareTest.kt -include-runtime -d share-test.jar && java -cp share-test.jar dev.medxfer.app.IncomingShareTestKt

private fun check(condition: Boolean, message: String) {
    if (!condition) throw AssertionError(message)
}

fun main() {
    val pkg = "com.exansial.medxfer"

    check(isSafeSharedUri("content://media/external/images/media/42", pkg), "media URI should be accepted")
    check(isSafeSharedUri("content://com.whatsapp.provider.media/item/123", pkg), "external provider URI should be accepted")
    check(!isSafeSharedUri("file:///data/data/$pkg/files/identity.key", pkg), "file:// URI must be rejected")
    check(!isSafeSharedUri("content://$pkg/files/identity.key", pkg), "own package authority must be rejected")
    check(!isSafeSharedUri("content://$pkg.fileprovider/root/identity.key", pkg), "own fileprovider authority must be rejected")
    check(!isSafeSharedUri("content:///missing-authority", pkg), "empty authority must be rejected")
    check(!isSafeSharedUri("https://example.com/a.pdf", pkg), "https URI must be rejected")
    check(!isSafeSharedUri("", pkg), "empty URI must be rejected")

    check(sanitizeSharedName("photo.jpg") == "photo.jpg", "plain name unchanged")
    check(sanitizeSharedName("../../etc/passwd") == "passwd", "path traversal stripped to leaf")
    check(sanitizeSharedName("folder\\doc\u0000.pdf") == "doc.pdf", "backslash and NUL stripped")
    check(sanitizeSharedName("   ") == "shared_file", "blank falls back")
    check(sanitizeSharedName("..") == "shared_file", "dotdot falls back")
    check(sanitizeSharedName(".") == "shared_file", "dot falls back")
    check(sanitizeSharedName(null) == "shared_file", "null falls back")

    val deduped = dedupeSharedUris(
        listOf(
            "content://media/1",
            "file:///tmp/secret",
            "content://media/2",
            "content://media/1",
            "content://$pkg.provider/x",
        ),
        pkg,
    )
    check(deduped == listOf("content://media/1", "content://media/2"), "expected ordered safe unique URIs, got $deduped")

    println("PASS")
}
