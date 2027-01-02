package dev.medxfer.app

import android.content.Context
import android.location.LocationManager
import android.net.wifi.SoftApConfiguration
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.net.Inet4Address
import java.net.NetworkInterface

// The access point the app creates itself (DISC-12, WP-B.7 of the J6b plan): Android's local
// hotspot. Android picks its name and passphrase; it gives no Internet. One reservation at a
// time; stop() gives it back.
class LocalHotspot(private val context: Context) {
    private val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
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
        val before = ipv4Addresses().keys
        try {
            wifi.startLocalOnlyHotspot(object : WifiManager.LocalOnlyHotspotCallback() {
                override fun onStarted(r: WifiManager.LocalOnlyHotspotReservation) {
                    if (!state.onStarted(gen, r)) {
                        runCatching { r.close() }
                        return
                    }
                    // The hotspot's own address appears a moment after it starts.
                    main.postDelayed({ describeOnceAddressed(r, before, tries = 8, gen = gen) }, 1500)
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
            describe(r, before)
        } catch (_: Exception) {
            return resolve(gen, null, "failed:describe")
        }
        if (d["address"] == null && tries > 1 && state.shouldDeliver(gen, r)) {
            main.postDelayed({ describeOnceAddressed(r, before, tries - 1, gen) }, 500)
            return
        }
        resolve(gen, d, null)
    }

    private fun describe(r: WifiManager.LocalOnlyHotspotReservation, before: Set<String> = emptySet()): Map<String, Any?> {
        val out = mutableMapOf<String, Any?>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val c: SoftApConfiguration = r.softApConfiguration
            out["ssid"] = if (Build.VERSION.SDK_INT >= 33) c.wifiSsid?.toString()?.trim('"') else @Suppress("DEPRECATION") c.ssid
            out["passphrase"] = c.passphrase
            out["security"] = c.securityType // 1: WPA2-PSK, 2: WPA3-SAE transition, 3: WPA3-SAE
            // The band is not in the public API: the probe reads it from `dumpsys wifi`.
        }
        // The hotspot's address: an IPv4 that was not there before it started, on an interface of
        // an access point when one stands out (swlan0, ap0…), else on any interface but the mobile
        // data's and USB's. The TECNO BF6 runs its hotspot on wlan0, its one Wi-Fi interface, which
        // the names alone missed (real test of 2 November 2026). Else any access point's address.
        val fresh = ipv4Addresses().filterKeys { it !in before }.filterValues { name -> NOT_WIFI.none { name.startsWith(it) } }
        out["address"] = fresh.entries.firstOrNull { isApName(it.value) }?.key ?: fresh.keys.firstOrNull() ?: apAddresses().firstOrNull()
        out["interfaces"] = interfaces()
        return out
    }

    companion object {
        // Interfaces that are no access point of this phone: mobile data, USB tethering, Wi-Fi Direct.
        private val NOT_WIFI = listOf("rmnet", "seth", "ccmni", "usb", "rndis", "ncm", "p2p", "lo", "dummy", "tun")

        private fun isApName(n: String) = n.startsWith("swlan") || n.startsWith("ap") || n.startsWith("softap") || n == "wlan1" || n.startsWith("wlan2")

        /** IPv4 addresses of the interfaces an Android access point usually uses. */
        fun apAddresses(): Set<String> {
            val out = linkedSetOf<String>()
            val ifaces = runCatching { NetworkInterface.getNetworkInterfaces() }.getOrNull() ?: return out
            for (ni in ifaces) {
                runCatching {
                    val n = ni.name ?: return@runCatching
                    if (!ni.isUp || !isApName(n)) return@runCatching
                    ni.inetAddresses.toList().filterIsInstance<Inet4Address>().forEach { it.hostAddress?.let(out::add) }
                }
            }
            return out
        }

        /** Every IPv4 address of the interfaces that are up, with its interface's name. */
        fun ipv4Addresses(): Map<String, String> {
            val out = linkedMapOf<String, String>()
            val ifaces = runCatching { NetworkInterface.getNetworkInterfaces() }.getOrNull() ?: return out
            for (ni in ifaces) {
                runCatching {
                    if (!ni.isUp || ni.isLoopback) return@runCatching
                    ni.inetAddresses.toList().filterIsInstance<Inet4Address>().forEach { addr ->
                        addr.hostAddress?.let { out[it] = ni.name }
                    }
                }
            }
            return out
        }

        /** name=address of every interface that is up, for the probe's report. */
        fun interfaces(): List<String> = try {
            (NetworkInterface.getNetworkInterfaces()?.toList() ?: emptyList())
                .mapNotNull { ni ->
                    runCatching {
                        if (!ni.isUp || ni.isLoopback) return@mapNotNull null
                        ni.inetAddresses.toList().filterIsInstance<Inet4Address>()
                            .mapNotNull { addr -> addr.hostAddress?.let { "${ni.name}=$it" } }
                    }.getOrNull()
                }
                .flatten()
        } catch (_: Exception) {
            emptyList()
        }
    }
}
