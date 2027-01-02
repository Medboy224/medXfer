package dev.medxfer.app

import android.content.Context
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.SoftApConfiguration
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface

// The access point the app creates itself (DISC-12, WP-B.7 of the J6b plan): Android's local
// hotspot. Android picks its name and passphrase; it gives no Internet. One reservation at a
// time; stop() gives it back.
class LocalHotspot(private val context: Context) {
    private val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val cm = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager?
    private val main = Handler(Looper.getMainLooper())
    private val state = HotspotState<WifiManager.LocalOnlyHotspotReservation>()
    private var pending: ((Map<String, Any?>?, String?) -> Unit)? = null

    val running: Boolean get() = state.reservation != null

    private fun resolve(gen: Int, data: Map<String, Any?>?, error: String?) {
        if (gen != state.generation) return
        val cb = pending ?: return
        pending = null
        cb(data, error)
    }

    /** Starts the hotspot; done gets its description, or an error ("failed:<reason>"). */
    fun start(done: (Map<String, Any?>?, String?) -> Unit) {
        main.removeCallbacksAndMessages(null)
        val prev = pending
        pending = done
        val gen = state.nextGeneration()
        prev?.invoke(null, "stopped")
        start(attempts = 8, gen = gen)
    }

    private fun start(attempts: Int, gen: Int) {
        if (gen != state.generation) return
        val active = state.reservation
        if (active != null) {
            resolve(gen, runCatching { describe(active) }.getOrNull(), null)
            return
        }
        val before = allIpv4Addresses().keys
        try {
            wifi.startLocalOnlyHotspot(object : WifiManager.LocalOnlyHotspotCallback() {
                override fun onStarted(r: WifiManager.LocalOnlyHotspotReservation) {
                    if (!state.onStarted(gen, r)) {
                        runCatching { r.close() }
                        return
                    }
                    // The hotspot's own address appears a moment after it starts (up to ~9 s on slow OEMs, #500).
                    main.postDelayed({ describeOnceAddressed(r, before, tries = 18, gen = gen) }, 800)
                }

                override fun onStopped() {
                    if (state.onStopped(gen)) {
                        main.removeCallbacksAndMessages(null)
                        val cb = pending
                        pending = null
                        cb?.invoke(null, "stopped")
                    }
                }

                override fun onFailed(reason: Int) {
                    if (gen != state.generation) return
                    val locOn = locationEnabled()
                    if (shouldFailFastLocationOff(reason == ERROR_INCOMPATIBLE_MODE, Build.VERSION.SDK_INT, locOn)) {
                        return resolve(gen, null, "failed:location_off")
                    }
                    // Retry transient ERROR_INCOMPATIBLE_MODE after a recent stop or background transition.
                    if (reason == ERROR_INCOMPATIBLE_MODE && attempts > 1) {
                        main.postDelayed({ start(attempts - 1, gen) }, 2500)
                        return
                    }
                    resolve(gen, null, "failed:" + when (reason) {
                        ERROR_NO_CHANNEL -> "no_channel"
                        ERROR_GENERIC -> "generic"
                        ERROR_INCOMPATIBLE_MODE -> "incompatible_mode"
                        ERROR_TETHERING_DISALLOWED -> "tethering_disallowed"
                        else -> "code_$reason"
                    })
                }
            }, main)
        } catch (e: SecurityException) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU && !locationEnabled()) {
                resolve(gen, null, "failed:location_off")
            } else {
                resolve(gen, null, "permission:" + (e.message ?: "denied"))
            }
        } catch (e: IllegalStateException) {
            resolve(gen, null, "state:" + (e.message ?: "busy"))
        } catch (e: Exception) {
            resolve(gen, null, "failed:" + (e.message ?: "error"))
        }
    }

    private fun locationEnabled(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return true
        val lm = context.applicationContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager?
        return runCatching { lm?.isLocationEnabled ?: true }.getOrDefault(true)
    }

    fun stop() {
        main.removeCallbacksAndMessages(null)
        val prev = pending
        pending = null
        val prevRes = state.clearOnStop()
        runCatching { prevRes?.close() }
        prev?.invoke(null, "stopped")
    }

    fun close() {
        pending = null
        stop()
    }

    // The description once the hotspot has its address, which a slow phone gives later.
    private fun describeOnceAddressed(r: WifiManager.LocalOnlyHotspotReservation, before: Set<String>, tries: Int, gen: Int) {
        if (!state.shouldDeliver(gen, r)) return
        val d = try {
            describe(r, before, allowBindProbe = tries <= 8)
        } catch (_: Exception) {
            return resolve(gen, null, "failed:describe")
        }
        if (d["address"] == null && tries > 1 && state.shouldDeliver(gen, r)) {
            main.postDelayed({ describeOnceAddressed(r, before, tries - 1, gen) }, 500)
            return
        }
        resolve(gen, d, null)
    }

    private fun allIpv4Addresses(): Map<String, String> = linkedMapOf<String, String>().apply {
        putAll(ipv4Addresses())
        putAll(connectivityIpv4Addresses(cm))
    }

    private fun describe(
        r: WifiManager.LocalOnlyHotspotReservation,
        before: Set<String> = emptySet(),
        allowBindProbe: Boolean = true,
    ): Map<String, Any?> {
        val out = mutableMapOf<String, Any?>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val c: SoftApConfiguration = r.softApConfiguration
            out["ssid"] = if (Build.VERSION.SDK_INT >= 33) c.wifiSsid?.toString()?.trim('"') else @Suppress("DEPRECATION") c.ssid
            out["passphrase"] = c.passphrase
            out["security"] = c.securityType // 1: WPA2-PSK, 2: WPA3-SAE transition, 3: WPA3-SAE
            // The band is not in the public API: the probe reads it from `dumpsys wifi`.
        }
        val wifiOn = runCatching { wifi.isWifiEnabled }.getOrDefault(false)
        out["address"] = pickHotspotAddress(
            current = allIpv4Addresses(),
            before = before,
            wifiEnabled = wifiOn,
            canBind = { ip -> allowBindProbe && canBindLocalIpv4(ip) },
        )
        out["interfaces"] = interfaces()
        return out
    }

    companion object {
        /** Tests whether [ip] is bound on a local interface of this device when enumeration is restricted (#500). */
        fun canBindLocalIpv4(ip: String): Boolean = runCatching {
            DatagramSocket(0, InetAddress.getByName(ip)).use { true }
        }.getOrDefault(false)

        /** IPv4 addresses reported via ConnectivityManager LinkProperties (fallback when NetworkInterface hides AP). */
        @Suppress("DEPRECATION")
        fun connectivityIpv4Addresses(cm: ConnectivityManager?): Map<String, String> {
            val out = linkedMapOf<String, String>()
            if (cm == null) return out
            val nets = runCatching { cm.allNetworks }.getOrNull() ?: return out
            for (net in nets) {
                runCatching {
                    val caps = cm.getNetworkCapabilities(net)
                    if (caps != null && (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) || caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN))) {
                        return@runCatching
                    }
                    val lp = cm.getLinkProperties(net) ?: return@runCatching
                    val name = lp.interfaceName ?: "net"
                    for (la in lp.linkAddresses) {
                        val addr = la.address
                        if (addr is Inet4Address && !addr.isLoopbackAddress) {
                            addr.hostAddress?.let { out[it] = name }
                        }
                    }
                }
            }
            return out
        }

        /** Every non-loopback IPv4 address on interfaces that are up or unreadable via isUp (#500). */
        fun ipv4Addresses(): Map<String, String> {
            val out = linkedMapOf<String, String>()
            val ifaces = runCatching { NetworkInterface.getNetworkInterfaces() }.getOrNull() ?: return out
            for (ni in ifaces) {
                runCatching {
                    if (runCatching { ni.isLoopback }.getOrDefault(false)) return@runCatching
                    val up = runCatching { ni.isUp }.getOrDefault(true)
                    val name = ni.name ?: return@runCatching
                    if (!up && !isHotspotInterfaceName(name) && !name.startsWith("p2p") && !name.startsWith("wlan")) return@runCatching
                    ni.inetAddresses.toList().filterIsInstance<Inet4Address>().forEach { addr ->
                        if (!addr.isLoopbackAddress) addr.hostAddress?.let { out[it] = name }
                    }
                }
            }
            return out
        }

        /** name=address of every non-loopback IPv4 interface, for diagnostics. */
        fun interfaces(): List<String> = ipv4Addresses().entries.map { "${it.value}=${it.key}" }
    }
}
