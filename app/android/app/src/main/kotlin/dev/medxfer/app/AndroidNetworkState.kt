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

private val NON_WIFI_PREFIXES = listOf(
    "rmnet", "seth", "ccmni", "usb", "rndis", "ncm", "lo", "dummy", "tun", "ppp", "v4-", "clat", "ipsec", "wg", "tailscale",
)

/** Common Android OEM SoftAP interface names, including bridged AP interfaces (#500). */
fun isHotspotInterfaceName(name: String): Boolean {
    val n = name.lowercase()
    return n.startsWith("swlan") || n.startsWith("ap") || n.startsWith("softap") ||
        n.startsWith("sap") || n.startsWith("uap") || n.startsWith("wl0.") ||
        n.startsWith("br") || n.startsWith("tether") ||
        n == "wlan1" || n.startsWith("wlan2") || n.startsWith("wlan3")
}

private fun isNonWifiInterface(name: String): Boolean {
    val n = name.lowercase()
    return NON_WIFI_PREFIXES.any { n.startsWith(it) }
}

/**
 * Picks the LocalOnlyHotspot IPv4 from observed interfaces, tolerating OEM interface names,
 * reused IPs when Wi-Fi STA is off, and SELinux-restricted enumeration via [canBind] (#500).
 */
fun pickHotspotAddress(
    current: Map<String, String>,
    before: Set<String>,
    wifiEnabled: Boolean,
    canBind: (String) -> Boolean = { false },
): String? {
    val wifiLike = current.filterValues { !isNonWifiInterface(it) }
    val fresh = wifiLike.filterKeys { it !in before }
    val freshNonP2p = fresh.filterValues { !it.lowercase().startsWith("p2p") }
    freshNonP2p.entries.firstOrNull { isHotspotInterfaceName(it.value) }?.key?.let { return it }
    freshNonP2p.keys.firstOrNull()?.let { return it }
    wifiLike.entries.firstOrNull { isHotspotInterfaceName(it.value) }?.key?.let { return it }
    fresh.entries.firstOrNull { it.value.lowercase().startsWith("p2p") }?.key?.let { return it }
    if (!wifiEnabled) {
        wifiLike.entries.firstOrNull { it.value.equals("wlan0", ignoreCase = true) }?.key?.let { return it }
    }
    if ("192.168.43.1" !in before && canBind("192.168.43.1")) return "192.168.43.1"
    return null
}

/**
 * Picks the Wi-Fi Direct Group Owner IPv4 even when WifiP2pGroup.interface is null or aliased (#500).
 */
fun pickP2pAddress(
    groupInterface: String?,
    current: Map<String, String>,
    canBind: (String) -> Boolean = { false },
): String? {
    if (!groupInterface.isNullOrEmpty()) {
        current.entries.firstOrNull { it.value == groupInterface }?.key?.let { return it }
    }
    current.entries.firstOrNull { it.value.lowercase().startsWith("p2p") }?.key?.let { return it }
    if (canBind("192.168.49.1")) return "192.168.49.1"
    return null
}
