package dev.medxfer.app

/**
 * Holds at most one pending reply callback so duplicates or cancellations invoke once (M-18).
 */
class OneShotSlot<T> {
    private var callback: ((T) -> Unit)? = null

    fun replace(next: (T) -> Unit, fallback: T) {
        val prev = callback
        callback = next
        prev?.invoke(fallback)
    }

    fun complete(value: T): Boolean {
        val cb = callback ?: return false
        callback = null
        cb(value)
        return true
    }

    fun take(): ((T) -> Unit)? {
        val cb = callback
        callback = null
        return cb
    }

    fun cancel() {
        callback = null
    }
}

/** Collects non-null URIs from ClipData items, falling back to single Intent data URI (M-18). */
fun <T : Any> extractClipUris(clipItems: List<T?>, fallback: T?): List<T> {
    val out = clipItems.filterNotNull()
    return if (out.isNotEmpty()) out else listOfNotNull(fallback)
}

enum class CameraChoice { BACK, FRONT, NONE }

/** Selects the back camera first, then front, or NONE when no camera exists (M-20). */
fun selectQrCamera(hasBack: Boolean, hasFront: Boolean): CameraChoice = when {
    hasBack -> CameraChoice.BACK
    hasFront -> CameraChoice.FRONT
    else -> CameraChoice.NONE
}
