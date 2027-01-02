package dev.medxfer.app

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pGroup
import android.net.wifi.p2p.WifiP2pManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.net.Inet4Address
import java.net.NetworkInterface
import java.security.SecureRandom

// The access point the app creates at 5 GHz (DISC-12, WP-D.4 of the J6d plan): a Wi-Fi Direct
// group this device owns, joined by the others as an ordinary Wi-Fi network, by name and
// passphrase. Unlike the local hotspot, the app may ask for a band. It asks, through the
// official API; Android and the Wi-Fi driver decide, on a channel the country allows, or stay
// at 2.4 GHz. The frequency obtained is given: the app keeps the group only at 5 GHz (decision
// C7 of the J6c plan). Wi-Fi must be on; the local hotspot does without.
class WifiDirectGroup(context: Context) {
    private val app = context.applicationContext
    private val manager = app.getSystemService(Context.WIFI_P2P_SERVICE) as WifiP2pManager?
    private val channel = manager?.initialize(app, Looper.getMainLooper(), null)
    private val wifi = app.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val main = Handler(Looper.getMainLooper())

    /** A group created here and not stopped since: only that one is removed, never another app's. */
    var running = false
        private set
    private var generation = 0
    private var pending: ((Map<String, Any?>?, String?) -> Unit)? = null

    private fun resolve(gen: Int, data: Map<String, Any?>?, error: String?) {
        if (gen != generation) return
        val cb = pending ?: return
        pending = null
        cb(data, error)
    }

    /** Creates the group; band: "5", "2" or "auto". Falls back across lower P2P bands before failing (#500). */
    @SuppressLint("MissingPermission") // NEARBY_WIFI_DEVICES is asked before (hotspotPermission)
    fun start(band: String, done: (Map<String, Any?>?, String?) -> Unit) {
        val m = manager
        val ch = channel
        if (m == null || ch == null) return done(null, "unsupported:no_p2p")
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return done(null, "unsupported:api_${Build.VERSION.SDK_INT}")
        if (!runCatching { wifi.isWifiEnabled }.getOrDefault(false)) return done(null, "wifi_off")
        val supports5Ghz = runCatching { wifi.is5GHzBandSupported }.getOrDefault(false)
        val bands = p2pBandSequence(band, supports5Ghz)
        val prev = pending
        pending = done
        running = false
        val gen = ++generation
        prev?.invoke(null, "stopped")
        try {
            // Remove any lingering medXfer group and wait for its callback before creating the new one.
            m.requestGroupInfo(ch) { g: WifiP2pGroup? ->
                if (gen != generation) return@requestGroupInfo
                val ours = g != null && isMedxferP2pGroup(g.isGroupOwner, g.networkName)
                if (!ours) return@requestGroupInfo createBand(m, ch, bands, 0, gen)
                removeAndThen(m, ch, gen) { createBand(m, ch, bands, 0, gen) }
            }
        } catch (e: SecurityException) {
            resolve(gen, null, "permission:" + (e.message ?: "denied"))
        } catch (e: Exception) {
            resolve(gen, null, "failed:" + (e.message ?: "error"))
        }
    }

    @SuppressLint("MissingPermission")
    private fun removeAndThen(m: WifiP2pManager, ch: WifiP2pManager.Channel, gen: Int, next: () -> Unit) {
        var proceeded = false
        val proceed = {
            if (!proceeded && gen == generation) {
                proceeded = true
                next()
            }
        }
        val guard = Runnable { proceed() }
        main.postDelayed(guard, 1500)
        try {
            m.removeGroup(ch, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    main.removeCallbacks(guard)
                    main.postDelayed({ proceed() }, 300)
                }

                override fun onFailure(reason: Int) {
                    main.removeCallbacks(guard)
                    main.postDelayed({ proceed() }, 300)
                }
            })
        } catch (_: Exception) {
            main.removeCallbacks(guard)
            proceed()
        }
    }

    private fun buildConfig(band: String): WifiP2pConfig = WifiP2pConfig.Builder()
        .setNetworkName("DIRECT-" + random(2, LETTERS) + "-medXfer")
        .setPassphrase(random(12, LETTERS + DIGITS))
        .setGroupOperatingBand(
            when (band) {
                "5" -> WifiP2pConfig.GROUP_OWNER_BAND_5GHZ
                "2" -> WifiP2pConfig.GROUP_OWNER_BAND_2GHZ
                else -> WifiP2pConfig.GROUP_OWNER_BAND_AUTO
            },
        )
        .build()

    @SuppressLint("MissingPermission")
    private fun createBand(m: WifiP2pManager, ch: WifiP2pManager.Channel, bands: List<String>, idx: Int, gen: Int) {
        if (gen != generation) return
        val config = try {
            buildConfig(bands[idx])
        } catch (_: IllegalArgumentException) {
            return failOrFallback(m, ch, bands, idx, gen, "failed:invalid_config")
        } catch (e: Exception) {
            return failOrFallback(m, ch, bands, idx, gen, "failed:" + (e.message ?: "config"))
        }
        try {
            m.createGroup(ch, config, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    if (gen != generation) {
                        runCatching { m.removeGroup(ch, null) }
                        return
                    }
                    running = true
                    // The group, its frequency and address come a moment after.
                    main.postDelayed({ if (gen == generation) describe(tries = 14, gen = gen, bands = bands, idx = idx) }, 800)
                }

                override fun onFailure(reason: Int) {
                    failOrFallback(m, ch, bands, idx, gen, "failed:" + reasonName(reason))
                }
            })
        } catch (e: SecurityException) {
            resolve(gen, null, "permission:" + (e.message ?: "denied"))
        } catch (e: Exception) {
            failOrFallback(m, ch, bands, idx, gen, "failed:" + (e.message ?: "error"))
        }
    }

    @SuppressLint("MissingPermission")
    private fun failOrFallback(
        m: WifiP2pManager,
        ch: WifiP2pManager.Channel,
        bands: List<String>,
        idx: Int,
        gen: Int,
        error: String,
    ) {
        if (gen != generation) return
        if (idx + 1 < bands.size && shouldFallbackP2pBand(error)) {
            if (running) {
                running = false
                removeAndThen(m, ch, gen) { createBand(m, ch, bands, idx + 1, gen) }
            } else {
                main.postDelayed({ createBand(m, ch, bands, idx + 1, gen) }, 300)
            }
            return
        }
        if (running) {
            running = false
            removeAndThen(m, ch, gen) { resolve(gen, null, error) }
            return
        }
        resolve(gen, null, error)
    }

    @SuppressLint("MissingPermission")
    fun stop(done: () -> Unit) {
        generation++
        main.removeCallbacksAndMessages(null)
        val prev = pending
        pending = null
        prev?.invoke(null, "stopped")
        val m = manager
        val ch = channel
        if (!running || m == null || ch == null) return done()
        running = false
        var finished = false
        fun finish() {
            if (finished) return
            finished = true
            done()
        }
        try {
            m.removeGroup(ch, object : WifiP2pManager.ActionListener {
                override fun onSuccess() = finish()
                override fun onFailure(reason: Int) = finish()
            })
        } catch (_: Exception) {
            finish()
        }
    }

    /**
     * Removes any active medXfer Wi-Fi Direct group, including an orphan left by an earlier run,
     * before joining another device's network so local 192.168.49.1 routing cannot hijack the dial.
     * Never removes another app's group.
     */
    @SuppressLint("MissingPermission")
    fun clearOurs(done: () -> Unit) {
        if (running) return stop(done)
        if (pending != null) {
            generation++
            val prev = pending
            pending = null
            prev?.invoke(null, "stopped")
        }
        val m = manager
        val ch = channel
        if (m == null || ch == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return done()
        if (!runCatching { wifi.isWifiEnabled }.getOrDefault(false)) return done()
        var finished = false
        val timeout = Runnable {
            if (!finished) {
                finished = true
                done()
            }
        }
        fun finish() {
            if (finished) return
            finished = true
            main.removeCallbacks(timeout)
            done()
        }
        main.postDelayed(timeout, 1500)
        try {
            m.requestGroupInfo(ch) { g: WifiP2pGroup? ->
                if (finished) return@requestGroupInfo
                if (g == null || !isMedxferP2pGroup(g.isGroupOwner, g.networkName)) return@requestGroupInfo finish()
                try {
                    m.removeGroup(ch, object : WifiP2pManager.ActionListener {
                        override fun onSuccess() {
                            main.postDelayed({ finish() }, 300)
                        }

                        override fun onFailure(reason: Int) = finish()
                    })
                } catch (_: Exception) {
                    finish()
                }
            }
        } catch (_: SecurityException) {
            finish()
        } catch (_: Exception) {
            finish()
        }
    }

    /** Whether the group still runs: Android removes it without a word when Wi-Fi goes off. */
    @SuppressLint("MissingPermission")
    fun alive(done: (Boolean) -> Unit) {
        val m = manager
        val ch = channel
        if (!running || m == null || ch == null) return done(false)
        var finished = false
        fun finish(ok: Boolean) {
            if (finished) return
            finished = true
            done(ok)
        }
        try {
            m.requestGroupInfo(ch) { g: WifiP2pGroup? ->
                if (g == null || !g.isGroupOwner) running = false
                finish(running)
            }
        } catch (_: SecurityException) {
            finish(false)
        } catch (_: Exception) {
            finish(false)
        }
    }

    fun close() {
        generation++
        main.removeCallbacksAndMessages(null)
        pending = null
        val m = manager
        val ch = channel
        if (running && m != null && ch != null) {
            running = false
            runCatching { m.removeGroup(ch, null) }
        }
        runCatching { ch?.close() }
    }

    /**
     * The frequency (MHz) of the network this device's Wi-Fi is connected to as well; 0 for
     * none, 1 for one whose frequency is not known. Its single radio then switches between the
     * two channels, and the group slows to a crawl (215 ms of ping, 5 to 7 MB/s, in WP-C.0 of
     * the J6c plan; 12 MB/s against 35 on 17 November 2026). Android 16 lists the group itself
     * as a Wi-Fi network (p2p-wlan0-0, real test of 2 November 2026): Wi-Fi Direct interfaces
     * are left out. The frequency only: the network's name needs the location permission.
     */
    @Suppress("DEPRECATION") // allNetworks, connectionInfo: a callback would only say the same, later
    fun otherWifi(): Int = try {
        val on = cm.allNetworks.any {
            cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true &&
                cm.getLinkProperties(it)?.interfaceName?.startsWith("p2p") != true
        }
        if (!on) 0 else {
            val mhz = wifi.connectionInfo?.frequency ?: 0
            if (mhz > 1) mhz else 1
        }
    } catch (_: Exception) {
        0
    }

    @SuppressLint("MissingPermission")
    private fun describe(tries: Int, gen: Int, bands: List<String>, idx: Int) {
        if (gen != generation) return
        val m = manager
        val ch = channel
        if (m == null || ch == null) return resolve(gen, null, "failed:no_p2p")
        val again = { main.postDelayed({ describe(tries - 1, gen, bands, idx) }, 500); Unit }
        try {
            m.requestGroupInfo(ch) { g: WifiP2pGroup? ->
                if (gen != generation) return@requestGroupInfo
                if (g == null || !g.isGroupOwner) {
                    if (tries > 1) return@requestGroupInfo again()
                    running = false
                    return@requestGroupInfo failOrFallback(m, ch, bands, idx, gen, "failed:no_group")
                }
                // The group's address comes from Android's address server, a moment after the group.
                val candidates = linkedMapOf<String, String>().apply {
                    g.`interface`?.let { iface ->
                        runCatching {
                            NetworkInterface.getByName(iface)?.inetAddresses?.toList()
                                ?.filterIsInstance<Inet4Address>()?.forEach { addr ->
                                    if (!addr.isLoopbackAddress) addr.hostAddress?.let { put(it, iface) }
                                }
                        }
                    }
                    putAll(LocalHotspot.ipv4Addresses())
                    putAll(LocalHotspot.connectivityIpv4Addresses(cm))
                }
                val address = pickP2pAddress(
                    groupInterface = g.`interface`,
                    current = candidates,
                    canBind = { ip -> tries <= 6 && LocalHotspot.canBindLocalIpv4(ip) },
                )
                if (address == null && tries > 1) return@requestGroupInfo again()
                if (address == null) {
                    return@requestGroupInfo failOrFallback(m, ch, bands, idx, gen, "failed:no_address")
                }
                resolve(
                    gen,
                    mapOf(
                        "ssid" to g.networkName,
                        "passphrase" to g.passphrase, // a secret of this network: never logged
                        "security" to 1, // WPA2-PSK, what Wi-Fi Direct offers the devices that join as Wi-Fi
                        "frequency" to (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) g.frequency else 0),
                        "address" to address,
                        "interface" to g.`interface`,
                        "interfaces" to LocalHotspot.interfaces(),
                    ),
                    null,
                )
            }
        } catch (e: SecurityException) {
            resolve(gen, null, "permission:" + (e.message ?: "denied"))
        } catch (e: Exception) {
            resolve(gen, null, "failed:" + (e.message ?: "error"))
        }
    }

    private fun reasonName(reason: Int) = when (reason) {
        WifiP2pManager.P2P_UNSUPPORTED -> "p2p_unsupported"
        WifiP2pManager.BUSY -> "busy"
        WifiP2pManager.ERROR -> "error"
        WifiP2pManager.NO_SERVICE_REQUESTS -> "no_service_requests"
        else -> "code_$reason"
    }

    private fun random(n: Int, alphabet: String): String {
        val r = SecureRandom()
        return String(CharArray(n) { alphabet[r.nextInt(alphabet.length)] })
    }

    companion object {
        private const val LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ"
        private const val DIGITS = "23456789"
    }
}
