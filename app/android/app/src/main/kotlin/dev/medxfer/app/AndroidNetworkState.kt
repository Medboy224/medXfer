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

/** Ordered Wi-Fi Direct bands to attempt before falling back to LocalOnlyHotspot (#500). */
fun p2pBandSequence(requestedBand: String, supports5Ghz: Boolean): List<String> = when (requestedBand) {
    "5" -> if (supports5Ghz) listOf("5", "2", "auto") else listOf("2", "auto")
    "2" -> listOf("2", "auto")
    else -> listOf("auto")
}

/** Whether a Wi-Fi Direct group error may succeed on a lower/auto band (#500). */
fun shouldFallbackP2pBand(error: String): Boolean = when (error) {
    "failed:error", "failed:busy", "failed:no_group", "failed:invalid_config", "failed:no_address" -> true
    else -> false
}

/** Pre-Android 13 LocalOnlyHotspot requires system location; fail fast instead of retrying 20 s (#500). */
fun shouldFailFastLocationOff(incompatibleMode: Boolean, sdkInt: Int, locationEnabled: Boolean): Boolean =
    incompatibleMode && sdkInt < 33 && !locationEnabled

/** Structured MethodChannel error code for LocalHotspot failures so the UI shows the real cause (#500). */
fun localHotspotErrorCode(error: String): String = when (error) {
    "failed:location_off" -> "location_off"
    "failed:tethering_disallowed" -> "tethering_disallowed"
    "failed:incompatible_mode" -> "incompatible_mode"
    else -> "hotspot"
}
