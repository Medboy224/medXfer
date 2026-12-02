package dev.medxfer.app

const val MAX_BLE_SEEN_ADDRESSES = 256
const val MAX_BLE_CLIENTS = 64
const val MAX_BLE_SERVER_CONNS = 64

/**
 * Tracks active advertise/scan callbacks so stale failures never reset a newer start (M-16).
 */
class BleAsyncTokens<Adv : Any, Scan : Any> {
    var advertising: Adv? = null
    var scanning: Scan? = null

    fun onAdvertiseFailed(cb: Adv): Boolean {
        if (advertising !== cb) return false
        advertising = null
        return true
    }

    fun onScanFailed(cb: Scan): Boolean {
        if (scanning !== cb) return false
        scanning = null
        return true
    }

    fun isActiveScan(cb: Scan): Boolean = scanning === cb

    fun clearAll() {
        advertising = null
        scanning = null
    }
}

/**
 * Bounded LRU seen-device throttle table for BLE advertisements.
 */
class BleSeenTracker(private val maxEntries: Int = MAX_BLE_SEEN_ADDRESSES) {
    private val seenAt = LinkedHashMap<String, Long>(maxEntries + 1, 0.75f, true)

    fun shouldEmit(address: String, nowMs: Long, minIntervalMs: Long): Boolean {
        val last = seenAt[address]
        if (last != null && nowMs - last < minIntervalMs) return false
        seenAt[address] = nowMs
        while (seenAt.size > maxEntries) {
            val oldest = seenAt.entries.iterator()
            if (!oldest.hasNext()) break
            oldest.next()
            oldest.remove()
        }
        return true
    }

    fun size(): Int = seenAt.size

    fun contains(address: String): Boolean = seenAt.containsKey(address)

    fun clear() {
        seenAt.clear()
    }
}

/** Copies nullable Bluetooth callback payloads immediately so later reuse or null never corrupts data. */
fun safeReadValue(value: ByteArray?): ByteArray = value?.copyOf() ?: ByteArray(0)

/** Validates an uppercase colon-separated 48-bit MAC expected by BluetoothAdapter.getRemoteDevice. */
fun isValidBleAddress(address: String): Boolean {
    if (address.length != 17) return false
    for (i in 0 until 17) {
        val c = address[i]
        if (i % 3 == 2) {
            if (c != ':') return false
        } else if (c !in '0'..'9' && c !in 'A'..'F') {
            return false
        }
    }
    return true
}
