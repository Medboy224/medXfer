package dev.medxfer.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Handler
import android.os.Looper

// Joining another device's access point from the app (WP-B.7): Android binds the process to the
// joined network, and the core receives its handle via set_network_info (pkg/netbind).
// On loss, this adapter unregisters the callback and notifies Dart (changed) without retrying on
// its own; Dart drives the retry cadence and give-up via rejoin() and leave() (#346).
class WifiJoin(context: Context, private val changed: () -> Unit) {
    private val cm = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager

    /** Whether Wi-Fi is on: a network is joined only then, and an app cannot turn it on (Android 10 on). */
    val wifiOn: Boolean get() = runCatching { wifi.isWifiEnabled }.getOrDefault(false)
    private val main = Handler(Looper.getMainLooper())
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var request: NetworkRequest? = null
    private var joined: Network? = null
    private var generation = 0
    private var pending: ((Map<String, Any?>?, String?) -> Unit)? = null
    private var rejoinPending: ((Boolean) -> Unit)? = null

    private fun resolve(gen: Int, data: Map<String, Any?>?, error: String?) {
        if (gen != generation) return
        val cb = pending ?: return
        pending = null
        cb(data, error)
    }

    private fun resolveRejoin(gen: Int, ok: Boolean) {
        if (gen != generation) return
        val cb = rejoinPending ?: return
        rejoinPending = null
        cb(ok)
    }

    /** The joined network's handle, for the core's sockets; 0 when none. */
    val network: Long get() = joined?.networkHandle ?: 0L

    /**
     * Joins ssid; done gets the network's local address, or an error ("wifi_off", "no_band",
     * "unavailable", "lost"). security follows SoftApConfiguration; band is "2", "5" or "6".
     */
    fun join(ssid: String, passphrase: String, security: Int, band: String?, done: (Map<String, Any?>?, String?) -> Unit) {
        leave()
        if (!wifiOn) return done(null, WIFI_OFF)
        val bandUnsupported = runCatching {
            band == "5" && !wifi.is5GHzBandSupported || band == "6" && !wifi.is6GHzBandSupported
        }.getOrDefault(false)
        if (bandUnsupported) return done(null, NO_BAND)
        val r = try {
            val spec = WifiNetworkSpecifier.Builder().setSsid(ssid).apply {
                if (security == 3) setWpa3Passphrase(passphrase) else setWpa2Passphrase(passphrase)
            }.build()
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) // a local network
                .setNetworkSpecifier(spec)
                .build()
        } catch (_: IllegalArgumentException) {
            return done(null, "invalid_config")
        } catch (_: Exception) {
            return done(null, "failed")
        }
        request = r
        pending = done
        ask(r, isInitial = true, gen = generation, timeoutMs = INITIAL_TIMEOUT_MS)
    }

    /**
     * Runs a single reconnect attempt for the last joined network (#346).
     * Reports false when already connected, left, Wi-Fi off, busy, or if this attempt times out.
     */
    fun rejoin(done: (Boolean) -> Unit) {
        val r = request
        if (joined != null || r == null || !wifiOn || pending != null || rejoinPending != null) {
            return done(false)
        }
        callback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
        callback = null
        val gen = ++generation
        rejoinPending = done
        ask(r, isInitial = false, gen = gen, timeoutMs = REJOIN_TIMEOUT_MS)
    }

    private fun ask(r: NetworkRequest, isInitial: Boolean, gen: Int, timeoutMs: Int) {
        if (gen != generation) return
        var fallbackAddress: Runnable? = null
        fun cancelFallback() {
            fallbackAddress?.let { main.removeCallbacks(it) }
            fallbackAddress = null
        }
        fun deliver(address: String?) {
            if (gen != generation) return
            cancelFallback()
            if (isInitial) {
                resolve(gen, mapOf("address" to address, "interfaces" to LocalHotspot.interfaces()), null)
            } else {
                resolveRejoin(gen, true)
            }
        }
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = main.post {
                if (gen != generation || callback !== this) return@post
                runCatching { cm.bindProcessToNetwork(network) }
                joined = network
                val address = runCatching {
                    cm.getLinkProperties(network)?.linkAddresses
                        ?.firstOrNull { it.address is java.net.Inet4Address }?.address?.hostAddress
                }.getOrNull()
                if (address != null) {
                    deliver(address)
                } else if ((pending != null || rejoinPending != null) && fallbackAddress == null) {
                    val wait = Runnable { deliver(null) }
                    fallbackAddress = wait
                    main.postDelayed(wait, 2_000L)
                }
            }.let { }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) = main.post {
                if (gen != generation || callback !== this || (pending == null && rejoinPending == null) || joined != network) return@post
                val address = linkProperties.linkAddresses
                    .firstOrNull { it.address is java.net.Inet4Address }?.address?.hostAddress ?: return@post
                deliver(address)
            }.let { }

            override fun onUnavailable() = main.post {
                if (gen != generation || callback !== this) return@post
                cancelFallback()
                callback = null
                if (isInitial) {
                    request = null
                    resolve(gen, null, "unavailable") // refused by the user, or not found
                } else {
                    // Keep request so Dart's retry loop can try again or call leave() (#346).
                    resolveRejoin(gen, false)
                }
            }.let { }

            override fun onLost(network: Network) = main.post {
                if (gen != generation || callback !== this || !shouldHandleNetworkLoss(joined, network)) return@post
                cancelFallback()
                runCatching { cm.bindProcessToNetwork(null) }
                joined = null
                callback = null
                runCatching { cm.unregisterNetworkCallback(this) }
                if (isInitial && pending != null) {
                    // Initial join failed before answering: leave cleanly so no request lingers in background.
                    generation++
                    request = null
                    val prev = pending
                    pending = null
                    prev?.invoke(null, "lost")
                    return@post
                }
                if (!isInitial && rejoinPending != null) {
                    resolveRejoin(gen, false)
                    return@post
                }
                changed()
            }.let { }
        }
        callback = cb
        try {
            cm.requestNetwork(r, cb, timeoutMs)
        } catch (e: Exception) {
            callback = null
            if (isInitial) {
                request = null
                resolve(gen, null, e.message ?: "failed")
            } else {
                resolveRejoin(gen, false)
            }
        }
    }

    fun leave() {
        generation++
        main.removeCallbacksAndMessages(null)
        val prev = pending
        pending = null
        val prevRejoin = rejoinPending
        rejoinPending = null
        request = null
        callback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
        callback = null
        joined = null
        runCatching { cm.bindProcessToNetwork(null) }
        prev?.invoke(null, "cancelled")
        prevRejoin?.invoke(false)
    }

    fun close() {
        pending = null
        rejoinPending = null
        leave()
    }

    companion object {
        const val WIFI_OFF = "wifi_off"
        const val NO_BAND = "no_band"
        private const val INITIAL_TIMEOUT_MS = 60_000
        private const val REJOIN_TIMEOUT_MS = 15_000
    }
}
