package dev.medxfer.app

/**
 * Generation-guarded state for LocalOnlyHotspot so delayed description stops on onStopped (M-19).
 */
class HotspotState<R : Any> {
    var generation: Int = 0
        private set
    var reservation: R? = null
        private set

    fun nextGeneration(): Int = ++generation

    fun onStarted(gen: Int, r: R): Boolean {
        if (gen != generation) return false
        reservation = r
        return true
    }

    fun onStopped(gen: Int): Boolean {
        if (gen != generation) return false
        reservation = null
        generation++
        return true
    }

    fun shouldDeliver(gen: Int, r: R): Boolean = gen == generation && reservation === r

    fun clearOnStop(): R? {
        generation++
        val prev = reservation
        reservation = null
        return prev
    }
}

/** Ignores stale ConnectivityManager.onLost callbacks once a newer network is joined (M-19). */
fun shouldHandleNetworkLoss(joined: Any?, lost: Any?): Boolean = joined == null || joined == lost

/** Whether a Wi-Fi Direct group belongs to medXfer and may be torn down by it. */
fun isMedxferP2pGroup(isGroupOwner: Boolean, networkName: String?): Boolean =
    isGroupOwner && networkName?.endsWith("-medXfer") == true
