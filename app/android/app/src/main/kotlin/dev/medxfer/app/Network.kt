package dev.medxfer.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network as AndroidNetwork
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import java.net.Inet4Address
import java.net.NetworkInterface

// What the core cannot see by itself on Android (DISC-10, G2A-09): the interfaces and their
// IPv4 addresses with prefix, for discovery and for the address it announces. And the
// multicast lock (DISC-03): without it, the Wi-Fi drops the mDNS answers.
class Network(context: Context) {
    private val cm = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val main = Handler(Looper.getMainLooper())
    private var watching: ConnectivityManager.NetworkCallback? = null
    private var settleRunnable: Runnable? = null
    private val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val lock: WifiManager.MulticastLock = wifi.createMulticastLock("medxfer-discovery").apply { setReferenceCounted(false) }

    /** The interfaces that are up, as set_network_info takes them: name, index, "ip/prefix". */
    fun interfaces(): List<Map<String, Any>> = try {
        (NetworkInterface.getNetworkInterfaces()?.toList() ?: emptyList())
            .mapNotNull { ni ->
                runCatching {
                    if (runCatching { ni.isLoopback }.getOrDefault(false)) return@mapNotNull null
                    val up = runCatching { ni.isUp }.getOrDefault(true)
                    val name = ni.name ?: return@mapNotNull null
                    if (!up && !isHotspotInterfaceName(name) && !name.startsWith("p2p") && !name.startsWith("wlan")) return@mapNotNull null
                    val addrs = ni.interfaceAddresses
                        .filter { it.address is Inet4Address && !it.address.isLoopbackAddress }
                        .mapNotNull { ia -> ia.address.hostAddress?.let { "$it/${ia.networkPrefixLength}" } }
                    if (addrs.isEmpty()) null else mapOf("name" to name, "index" to ni.index, "addrs" to addrs)
                }.getOrNull()
            }
    } catch (_: Exception) {
        emptyList()
    }

    /**
     * Calls changed once things settle after a network comes, goes, or changes its addresses:
     * the interfaces given to the core are then given again (DISC-10). A burst of callbacks
     * (Wi-Fi switching) makes one call.
     */
    fun watch(changed: () -> Unit) {
        if (watching != null) return
        val settle = Runnable { changed() }
        settleRunnable = settle
        val cb = object : ConnectivityManager.NetworkCallback() {
            private fun later() {
                main.removeCallbacks(settle)
                main.postDelayed(settle, 700)
            }

            override fun onAvailable(network: AndroidNetwork) = later()
            override fun onLost(network: AndroidNetwork) = later()
            override fun onLinkPropertiesChanged(network: AndroidNetwork, lp: LinkProperties) = later()
        }
        watching = cb
        try {
            cm.registerNetworkCallback(NetworkRequest.Builder().build(), cb)
        } catch (_: Exception) {
            watching = null
            settleRunnable = null
        }
    }

    fun unwatch() {
        settleRunnable?.let { main.removeCallbacks(it) }
        settleRunnable = null
        val cb = watching ?: return
        watching = null
        runCatching { cm.unregisterNetworkCallback(cb) }
    }

    fun multicast(on: Boolean) {
        runCatching {
            if (on && !lock.isHeld) lock.acquire()
            if (!on && lock.isHeld) lock.release()
        }
    }

    fun close() {
        unwatch()
        multicast(false)
    }
}
