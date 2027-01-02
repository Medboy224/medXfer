package dev.medxfer.app

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

// The app's platform side (lib/platform/*.dart): one channel, no plugin. WP-B.4 adds the
// background service, the network information and the storage.
class MainActivity : FlutterActivity() {
    private val main = Handler(Looper.getMainLooper())
    private val hotspotLazy = lazy { LocalHotspot(this) }
    private val hotspot by hotspotLazy
    private var channel: MethodChannel? = null
    private var audioChannel: MethodChannel? = null
    private var shareChannel: MethodChannel? = null
    private val pendingShared = mutableListOf<Map<String, Any>>()
    // The joined network lost, then joined again: the core gets the new one (DISC-10, J6c).
    private val joinLazy = lazy { WifiJoin(this) { runOnUiThread { channel?.invokeMethod("networkChanged", null) } } }
    private val join by joinLazy
    private val p2pLazy = lazy { WifiDirectGroup(this) }
    private val p2p by p2pLazy
    private val bleProbeLazy = lazy { BleProbe(this) }
    private val bleProbe by bleProbeLazy
    private var bleChannel: MethodChannel? = null
    // The path by BLE (WP-D.3): its events go to Dart on its own channel.
    private val bleLazy = lazy { Ble(this) { name, args -> runOnUiThread { bleChannel?.invokeMethod("event", args + ("event" to name)) } } }
    private val ble by bleLazy
    private val networkLazy = lazy { Network(this) }
    private val network by networkLazy
    private val storageLazy = lazy { Storage(this) }
    private val storage by storageLazy
    private val libraryLazy = lazy { Library(this) }
    private val library by libraryLazy
    private val pdfLazy = lazy { PdfDocs(this) }
    private val pdf by pdfLazy
    private var wifiPanelPoll: Runnable? = null
    private var destroyed = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.medxfer.app/platform")
        this.channel = channel
        // A network came, went or changed: the core gets the interfaces again (DISC-10).
        network.watch { runOnUiThread { channel.invokeMethod("networkChanged", null) } }
        // The device's content changed: the explorer reads its lists again (22 November 2026).
        val libraryChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.medxfer.app/library")
        library.watch { libraryChannel.invokeMethod("changed", null) }
        // Background audio playback service (#461): media notification, focus, headset unplug.
        val audioChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.medxfer.app/audio")
        this.audioChannel = audioChannel
        val shareChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.medxfer.app/share")
        this.shareChannel = shareChannel
        shareChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "takeInitial" -> {
                    val items = pendingShared.toList()
                    pendingShared.clear()
                    result.success(items)
                }
                else -> result.notImplemented()
            }
        }
        AudioService.setCommandListener { action, pos ->
            runOnUiThread {
                val args = if (pos != null) mapOf("action" to action, "positionMs" to pos) else mapOf("action" to action)
                this.audioChannel?.invokeMethod("command", args)
            }
        }
        audioChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    val snap = AudioService.Snapshot(
                        title = call.argument<String>("title") ?: "medXfer",
                        artist = call.argument<String>("artist") ?: "",
                        playing = call.argument<Boolean>("playing") == true,
                        positionMs = (call.argument<Number>("positionMs") ?: 0).toLong(),
                        durationMs = (call.argument<Number>("durationMs") ?: 0).toLong(),
                        hasPrevious = call.argument<Boolean>("hasPrevious") == true,
                        hasNext = call.argument<Boolean>("hasNext") == true,
                    )
                    AudioService.update(
                        this,
                        snap,
                        artworkChanged = call.argument<Boolean>("artworkChanged") == true,
                        artwork = call.argument<ByteArray>("artwork"),
                    )
                    result.success(null)
                }
                "stop" -> { AudioService.stop(this); result.success(null) }
                else -> result.notImplemented()
            }
        }
        // The path by BLE (bible §6.6, WP-D.3): the radio here, the messages in the core.
        val bleChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.medxfer.app/ble")
        this.bleChannel = bleChannel
        bleChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "supported" -> result.success(ble.supported)
                "enabled" -> result.success(ble.enabled)
                "bands" -> result.success(ble.bands())
                "permission" -> askBlePermission { result.success(it) }
                "granted" -> result.success(blePermissions().all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED })
                "turnOn" -> turnBluetoothOn { result.success(it) }
                "openSettings" -> {
                    runCatching { startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS)) }
                    result.success(null)
                }
                "start" -> ble.start(call.argument<Boolean>("advertise") == true, call.argument<Boolean>("scan") == true) { err ->
                    if (err != null) result.error(err, err, null) else result.success(null)
                }
                "stop" -> { ble.stop(); result.success(null) }
                "reply" -> { ble.reply(call.argument<String>("conn") ?: "", call.argument<ByteArray>("data") ?: ByteArray(0)); result.success(null) }
                "exchange" -> ble.exchange(call.argument<String>("device") ?: "", call.argument<ByteArray>("data") ?: ByteArray(0)) { answer, err ->
                    if (err != null) result.error("ble", err, null) else result.success(answer)
                }
                "disconnect" -> { ble.disconnect(call.argument<String>("device") ?: ""); result.success(null) }
                "release" -> { ble.release(call.argument<String>("device") ?: ""); result.success(null) }
                else -> result.notImplemented()
            }
        }
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    // Private to the app: identity, trusted devices, reports (B6).
                    "dataDir" -> result.success(filesDir.absolutePath)
                    // medXfer/ at the root with the access to all files, else Download/medXfer/ (J2).
                    "downloadDir" -> result.success(storage.receiveRoot())
                    "allFiles" -> result.success(storage.allFiles())
                    "askAllFiles" -> storage.askAllFiles { result.success(it) }
                    // Sending from the phone: the system's picker, by descriptor (STO-16).
                    "pickFiles" -> storage.pickFiles { result.success(it) }
                    // Files picked then left aside before reaching the core: closed here, not
                    // kept open until the app ends (Web Share's list, J7).
                    "closeFiles" -> {
                        for (fd in call.argument<List<Int>>("fds") ?: emptyList()) {
                            try { android.os.ParcelFileDescriptor.adoptFd(fd).close() } catch (_: Exception) {}
                        }
                        result.success(null)
                    }
                    "openFolder" -> result.success(storage.openFolder(call.argument<String>("path") ?: ""))
                    // « Ouvrir avec une autre application » (WP-8.2): the chooser, the file read
                    // through its content:// address, the permission to read it given with it.
                    // Partager (WP-8.2): the system's share sheet, the file given by its content:// address.
                    "shareMedia" -> {
                        val send = Intent(Intent.ACTION_SEND)
                            .setType(call.argument<String>("mime") ?: "*/*")
                            .putExtra(Intent.EXTRA_STREAM, android.net.Uri.parse(call.argument<String>("uri") ?: ""))
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        result.success(try {
                            startActivity(Intent.createChooser(send, null))
                            true
                        } catch (e: Exception) {
                            false
                        })
                    }
                    "openWith" -> {
                        val view = Intent(Intent.ACTION_VIEW)
                            .setDataAndType(android.net.Uri.parse(call.argument<String>("uri") ?: ""), call.argument<String>("mime") ?: "*/*")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        result.success(try {
                            startActivity(Intent.createChooser(view, null))
                            true
                        } catch (e: Exception) {
                            false
                        })
                    }
                    // The interfaces the core cannot list by itself (DISC-10), the multicast lock (DISC-03).
                    "networkInterfaces" -> result.success(network.interfaces())
                    "multicast" -> { network.multicast(call.argument<Boolean>("on") == true); result.success(null) }
                    // The local access point (DISC-12, WP-B.7) needs this permission, asked once.
                    "hotspotPermission" -> askHotspotPermission { result.success(it) }
                    // The foreground service and its notification (API-08).
                    "holdService" -> {
                        MedxferService.hold(this, call.argument<String>("title") ?: "medXfer", call.argument<String>("text") ?: "", call.argument<Int>("progress") ?: -1)
                        result.success(null)
                    }
                    "releaseService" -> { MedxferService.release(this); result.success(null) }
                    // Back on the home screen (22 November 2026): to the background, all kept;
                    // or quit, all stopped, the process with it (the core runs in it, and kept
                    // the session open once the screen had gone).
                    "toBack" -> { moveTaskToBack(true); result.success(null) }
                    "quit" -> {
                        result.success(null)
                        MedxferService.release(this)
                        AudioService.stop(this)
                        finishAndRemoveTask()
                        Handler(Looper.getMainLooper()).postDelayed({ android.os.Process.killProcess(android.os.Process.myPid()) }, 400)
                    }
                    "notificationPermission" -> ask(Manifest.permission.POST_NOTIFICATIONS) { result.success(it) }
                    "hotspotStart" -> hotspot.start { info, err ->
                        if (err != null) result.error(localHotspotErrorCode(err), err, null) else result.success(info)
                    }
                    "hotspotStop" -> { hotspot.stop(); result.success(null) }
                    // Android may stop it on its own (onStopped), without a word to the app (#219).
                    "hotspotAlive" -> result.success(hotspot.running)
                    // The Wi-Fi Direct group at 5 GHz, kept by the app when it gets it (WP-D.4).
                    "groupStart" -> p2p.start(call.argument<String>("band") ?: "5") { info, err ->
                        if (err != null) result.error("group", err, null) else result.success(info)
                    }
                    "groupStop" -> p2p.stop { result.success(null) }
                    "groupAlive" -> p2p.alive { result.success(it) }
                    "otherWifi" -> result.success(p2p.otherWifi())
                    "hotspotJoin" -> {
                        val ssid = call.argument<String>("ssid") ?: ""
                        val passphrase = call.argument<String>("passphrase") ?: ""
                        val security = call.argument<Int>("security") ?: 1
                        val band = call.argument<String>("band")
                        val finishJoin: (Map<String, Any?>?, String?) -> Unit = { info, err ->
                            if (err != null) result.error(if (err == WifiJoin.WIFI_OFF || err == WifiJoin.NO_BAND) err else "join", err, null) else result.success(info)
                        }
                        // Remove any lingering medXfer P2P group (192.168.49.1) before joining another.
                        p2p.clearOurs {
                            join.join(ssid, passphrase, security, band, finishJoin)
                        }
                    }
                    "openWifiPanel" -> openWifiPanel(call.argument<Boolean>("always") == true) { result.success(it) }
                    // While a transfer runs (#256): the screen gone off, the network that carried
                    // it was lost (real tests of 2 and 3 November 2026).
                    "keepAwake" -> {
                        if (call.argument<Boolean>("on") == true) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(null)
                    }
                    // The video player's gestures (WP-8.2, mockup 26): this window's brightness,
                    // given back to the system's (null) as the player closes; the media volume,
                    // set without the system's bar (the player shows its own).
                    "windowBrightness" -> {
                        val own = window.attributes.screenBrightness
                        result.success(if (own >= 0f) own.toDouble() else systemBrightness())
                    }
                    "setWindowBrightness" -> {
                        val value = call.argument<Double>("value")
                        window.attributes = window.attributes.also {
                            it.screenBrightness = value?.toFloat()?.coerceIn(0.01f, 1f) ?: WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        }
                        result.success(null)
                    }
                    "mediaVolume" -> {
                        val audio = getSystemService(AUDIO_SERVICE) as AudioManager
                        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        result.success(if (max > 0) audio.getStreamVolume(AudioManager.STREAM_MUSIC).toDouble() / max else 0.0)
                    }
                    "setMediaVolume" -> {
                        val audio = getSystemService(AUDIO_SERVICE) as AudioManager
                        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        val value = (call.argument<Double>("value") ?: 0.0).coerceIn(0.0, 1.0)
                        try {
                            audio.setStreamVolume(AudioManager.STREAM_MUSIC, Math.round(value * max).toInt(), 0)
                        } catch (_: SecurityException) {
                            // « Ne pas déranger » may refuse it: the video plays on.
                        }
                        result.success(null)
                    }
                    // « Afficher sous l'encoche » (WP-8.2): the window over the camera's notch,
                    // or beside it; given back (null) as the player closes.
                    "setUnderNotch" -> {
                        if (Build.VERSION.SDK_INT >= 28) {
                            val v = call.argument<Double>("value")
                            window.attributes = window.attributes.also {
                                it.layoutInDisplayCutoutMode = when (v) {
                                    null -> WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT
                                    0.0 -> WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_NEVER
                                    else -> WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                                }
                            }
                        }
                        result.success(null)
                    }
                    // The app's camera screen (QrScanActivity.kt), drawn with the texts and colors
                    // the Dart gives: {text} read, {pin} for its PIN tab, null for back.
                    "scanQr" -> {
                        scanSlot.replace({ result.success(it) }, null)
                        try {
                            val intent = Intent(this, QrScanActivity::class.java)
                                .putExtra("log", call.argument<Boolean>("log") == true)
                                .putExtra("light", call.argument<Boolean>("light") == true)
                            for (key in QrScanActivity.TEXTS) intent.putExtra(key, call.argument<String>(key))
                            // A Dart int above 2^31 arrives as a Long: its low 32 bits are the ARGB.
                            call.argument<Map<String, Number>>("colors")?.forEach { (k, v) -> intent.putExtra("color.$k", v.toLong().toInt()) }
                            startActivityForResult(intent, SCAN_REQUEST)
                        } catch (_: Exception) {
                            scanSlot.complete(null)
                        }
                    }
                    "hotspotRejoin" -> join.rejoin { result.success(it) }
                    "hotspotLeave" -> { join.leave(); result.success(null) }
                    "hotspotJoinedNetwork" -> result.success(join.network)
                    // The explorer by categories (WP-B.9).
                    "libApps" -> library.apps { v, e -> reply(result, v, e) }
                    "libSelfApp" -> library.selfApp { v, e -> reply(result, v, e) }
                    "libAppIcon" -> library.appIcon(call.argument<String>("package") ?: "", call.argument<Int>("size") ?: 96) { v, e -> reply(result, v, e) }
                    "libMedia" -> library.media(
                        call.argument<String>("kind") ?: "images", call.argument<Int>("offset") ?: 0, call.argument<Int>("limit") ?: 200,
                        call.argument<String>("sort") ?: "date", call.argument<Boolean>("descending") ?: true, call.argument<String>("search") ?: "",
                        call.argument<String>("album") ?: "",
                    ) { v, e -> reply(result, v, e) }
                    "libAlbums" -> library.albums(call.argument<String>("kind") ?: "images") { v, e -> reply(result, v, e) }
                    "libMediaAt" -> library.mediaAt(call.argument<String>("kind") ?: "images", call.argument<List<String>>("paths") ?: emptyList()) { v, e -> reply(result, v, e) }
                    "libThumbnail" -> library.thumbnail(call.argument<String>("kind") ?: "images", (call.argument<Number>("id") ?: 0).toLong(), call.argument<Int>("size") ?: 256) { v, e -> reply(result, v, e) }
                    "libPrepareSharp" -> {
                        library.prepareSharp(call.argument<Int>("height") ?: 0, call.argument<Int>("width") ?: 0, call.argument<Boolean>("on") == true)
                        result.success(null)
                    }
                    "libSharpThumbnail" -> library.sharpThumbnail(
                        call.argument<String>("kind") ?: "images", (call.argument<Number>("id") ?: 0).toLong(),
                        call.argument<Int>("height") ?: 256, call.argument<Int>("width") ?: 256,
                        (call.argument<Number>("modified") ?: 0).toLong(), call.argument<Boolean>("keptOnly") == true,
                    ) { v, e -> reply(result, v, e) }
                    "libDecodePhoto" -> library.decodePhoto(call.argument<String>("path") ?: "", call.argument<Int>("width") ?: 1080, call.argument<Int>("height") ?: 1920) { v, e -> reply(result, v, e) }
                    "libContentUri" -> library.contentUri(call.argument<String>("path") ?: "") { v, e -> reply(result, v, e) }
                    // The PDF reader (WP-8.2): Android's renderer, one thread per document.
                    "pdfOpen" -> pdf.open(call.argument<String>("path") ?: "") { v, e ->
                        if (e == PdfDocs.PROTECTED) result.error("protected", e, null) else reply(result, v, e)
                    }
                    "pdfRender" -> pdf.render(
                        call.argument<Int>("id") ?: 0, call.argument<Int>("page") ?: 0, call.argument<Int>("width") ?: 1080,
                        call.argument<Int>("left") ?: 0, call.argument<Int>("top") ?: 0, call.argument<Int>("w") ?: 0, call.argument<Int>("h") ?: 0,
                    ) { v, e -> reply(result, v, e) }
                    "pdfClose" -> {
                        pdf.close(call.argument<Int>("id") ?: 0)
                        result.success(null)
                    }
                    "libFileThumb" -> library.fileThumbnail(call.argument<String>("path") ?: "", call.argument<Int>("size") ?: 128) { v, e -> reply(result, v, e) }
                    "libDirSize" -> library.dirSize(call.argument<String>("path") ?: "") { v, e -> reply(result, v, e) }
                    "libFiles" -> library.files(call.argument<String>("category") ?: "documents", call.argument<Int>("offset") ?: 0, call.argument<Int>("limit") ?: 200) { v, e -> reply(result, v, e) }
                    "libListDir" -> library.listDir(call.argument<String>("path") ?: "") { v, e -> reply(result, v, e) }
                    "libOpen" -> library.open(call.argument<List<Map<String, Any?>>>("files") ?: emptyList()) { v, e -> reply(result, v, e) }
                    "mediaAllowed" -> result.success(library.mediaAllowed())
                    "askMedia" -> askAll(
                        if (Build.VERSION.SDK_INT >= 33) Library.MEDIA_PERMISSIONS else arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE),
                    ) { result.success(library.mediaAllowed()) }
                    else -> result.notImplemented()
                }
            }
    }

    private val permissionSlot = OneShotSlot<Boolean>()

    // The system's brightness, from 0 to 1, where the window sets none of its own.
    private fun systemBrightness(): Double = try {
        Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS) / 255.0
    } catch (_: Exception) {
        0.5
    }

    private fun <T> reply(result: MethodChannel.Result, value: T?, error: String?) {
        if (error != null) result.error("library", error, null) else result.success(value)
    }

    // Several permissions at once (the media of Android 13 on); done once answered, whatever
    // the answer: the caller checks what it got.
    private fun askAll(permissions: Array<String>, done: (Boolean) -> Unit) {
        val missing = permissions.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) return done(true)
        permissionSlot.replace(done, false)
        try {
            requestPermissions(missing.toTypedArray(), PERMISSION_REQUEST)
        } catch (_: Exception) {
            permissionSlot.complete(false)
        }
    }

    // NEARBY_WIFI_DEVICES (Android 13 on, neverForLocation), the location before: what both the
    // local hotspot and the joining of another device's need. done gets whether it is granted.
    private fun hotspotPermissions(sdkInt: Int): Array<String> = if (sdkInt >= 33) {
        arrayOf(Manifest.permission.NEARBY_WIFI_DEVICES)
    } else {
        // Android 12 ignores a fine-only request unless COARSE is requested alongside it (#378, H-17).
        arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
    }

    private fun askHotspotPermission(done: (Boolean) -> Unit) {
        val required = if (Build.VERSION.SDK_INT >= 33) {
            Manifest.permission.NEARBY_WIFI_DEVICES
        } else {
            Manifest.permission.ACCESS_FINE_LOCATION
        }
        if (checkSelfPermission(required) == PackageManager.PERMISSION_GRANTED) return done(true)
        permissionSlot.replace({ done(checkSelfPermission(required) == PackageManager.PERMISSION_GRANTED) }, false)
        try {
            requestPermissions(hotspotPermissions(Build.VERSION.SDK_INT), PERMISSION_REQUEST)
        } catch (_: Exception) {
            permissionSlot.complete(false)
        }
    }

    // BLE's permissions (BLE-12): scan (without the location), advertise and connect from
    // Android 12 on; the precise location before, which the system needs to scan. done gets
    // whether all are granted.
    private fun blePermissions() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT)
    } else {
        arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }

    private fun askBlePermission(done: (Boolean) -> Unit) {
        val wanted = blePermissions()
        askAll(wanted) { done(wanted.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }) }
    }

    private val bluetoothSlot = OneShotSlot<Boolean>()

    // The system's request to turn Bluetooth on, which the user answers: an app may not turn it
    // on by itself. done gets whether it is on afterwards.
    private fun turnBluetoothOn(done: (Boolean) -> Unit) {
        if (ble.enabled) return done(true)
        bluetoothSlot.replace(done, false)
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE), BLUETOOTH_REQUEST)
        } catch (_: Exception) {
            bluetoothSlot.complete(false)
        }
    }

    // One runtime permission; done gets whether it is granted. POST_NOTIFICATIONS exists from
    // Android 13 on: before, notifications need no permission.
    private fun ask(permission: String, done: (Boolean) -> Unit) {
        if (permission == Manifest.permission.POST_NOTIFICATIONS && Build.VERSION.SDK_INT < 33) return done(true)
        if (checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) return done(true)
        permissionSlot.replace(done, false) // a request still open counts as refused
        try {
            requestPermissions(arrayOf(permission), PERMISSION_REQUEST)
        } catch (_: Exception) {
            permissionSlot.complete(false)
        }
    }

    private val wifiPanelSlot = OneShotSlot<Boolean>()
    private val scanSlot = OneShotSlot<Map<String, Any>?>()

    // The system's Wi-Fi panel, for the user to turn Wi-Fi on: an app cannot, from Android 10 on
    // (#218). always: opened with Wi-Fi on too, for the user to leave a network (WP-D.4). done
    // gets whether it is on once the panel closes.
    private fun openWifiPanel(always: Boolean, done: (Boolean) -> Unit) {
        if (!always && join.wifiOn) return done(true)
        wifiPanelPoll?.let { main.removeCallbacks(it) }
        wifiPanelPoll = null
        wifiPanelSlot.replace(done, false) // a panel still open counts as closed with Wi-Fi off
        try {
            startActivityForResult(Intent(Settings.Panel.ACTION_WIFI), WIFI_PANEL_REQUEST)
        } catch (_: Exception) {
            wifiPanelSlot.complete(false)
        }
    }

    // Turned on, Wi-Fi is "enabling" for a moment: up to 3 s to be on.
    private fun wifiPanelClosed(done: (Boolean) -> Unit) {
        wifiPanelPoll?.let { main.removeCallbacks(it) }
        var tries = 0
        var finished = false
        val check = object : Runnable {
            override fun run() {
                if (destroyed || finished) return
                if (join.wifiOn || ++tries >= 10) {
                    finished = true
                    wifiPanelPoll = null
                    done(join.wifiOn)
                } else {
                    main.postDelayed(this, 300)
                }
            }
        }
        wifiPanelPoll = check
        check.run()
    }

    @Deprecated("The system's pages answer here; no activity result API without AndroidX")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == SCAN_REQUEST) {
            val text = data?.getStringExtra("text")
            scanSlot.complete(
                when {
                    resultCode != RESULT_OK -> null
                    text != null -> mapOf("text" to text)
                    data?.getBooleanExtra("pin", false) == true -> mapOf("pin" to true)
                    else -> null
                },
            )
            return
        }
        if (requestCode == WIFI_PANEL_REQUEST) {
            wifiPanelSlot.take()?.let { wifiPanelClosed(it) }
            return
        }
        if (requestCode == BLUETOOTH_REQUEST) {
            bluetoothSlot.complete(ble.enabled)
            return
        }
        if (!storage.onResult(requestCode, resultCode, data)) super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERMISSION_REQUEST) return
        permissionSlot.complete(grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED)
    }

    private var pendingProbe: Intent? = null

    // Skia where Impeller would draw through OpenGL ES (Renderer.kt): before the engine starts.
    override fun getFlutterShellArgs(): FlutterShellArgs {
        val args = super.getFlutterShellArgs()
        val skia = Renderer.skiaBecause(this)
        Log.i("medxfer", if (skia == null) "renderer: Impeller" else "renderer: Skia ($skia)")
        if (skia != null) args.add(FlutterShellArgs.ARG_DISABLE_IMPELLER)
        return args
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        pendingProbe = intent
        if (savedInstanceState == null) captureShareIntent(intent, pushToFlutter = false)
    }

    override fun onDestroy() {
        destroyed = true
        wifiPanelPoll?.let { main.removeCallbacks(it) }
        wifiPanelPoll = null
        main.removeCallbacksAndMessages(null)
        permissionSlot.cancel()
        bluetoothSlot.cancel()
        wifiPanelSlot.cancel()
        scanSlot.cancel()
        channel?.setMethodCallHandler(null)
        channel = null
        AudioService.setCommandListener(null)
        audioChannel?.setMethodCallHandler(null)
        audioChannel = null
        shareChannel?.setMethodCallHandler(null)
        shareChannel = null
        pendingShared.clear()
        bleChannel?.setMethodCallHandler(null)
        bleChannel = null
        if (bleLazy.isInitialized()) runCatching { ble.close() }
        if (bleProbeLazy.isInitialized()) runCatching { bleProbe.stop() }
        if (hotspotLazy.isInitialized()) runCatching { hotspot.close() }
        if (joinLazy.isInitialized()) runCatching { join.close() }
        if (p2pLazy.isInitialized()) runCatching { p2p.close() }
        if (networkLazy.isInitialized()) runCatching { network.close() }
        if (storageLazy.isInitialized()) runCatching { storage.cancelPending() }
        if (libraryLazy.isInitialized()) runCatching { library.unwatch() }
        if (pdfLazy.isInitialized()) runCatching { pdf.closeAll() }
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        pendingProbe = intent
        captureShareIntent(intent, pushToFlutter = true)
    }

    private fun captureShareIntent(intent: Intent?, pushToFlutter: Boolean) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        val raw = mutableListOf<String>()
        if (action == Intent.ACTION_SEND) {
            val stream = if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (stream != null) raw.add(stream.toString())
        } else {
            val streams = if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            streams?.forEach { if (it != null) raw.add(it.toString()) }
        }
        val clip = intent.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { raw.add(it.toString()) }
            }
        }
        val uris = dedupeSharedUris(raw, packageName)
        if (uris.isEmpty()) return
        val items = uris.map { describeSharedUri(Uri.parse(it)) }
        if (pushToFlutter && shareChannel != null) {
            runOnUiThread { shareChannel?.invokeMethod("shared", items) }
        } else {
            pendingShared.addAll(items)
        }
    }

    private fun describeSharedUri(uri: Uri): Map<String, Any> {
        var displayName: String? = null
        var size = 0L
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    if (!c.isNull(0)) displayName = c.getString(0)
                    if (!c.isNull(1)) size = c.getLong(1).coerceAtLeast(0L)
                }
            }
        } catch (_: Exception) {
        }
        val name = sanitizeSharedName(displayName ?: uri.lastPathSegment)
        return mapOf("path" to uri.toString(), "name" to name, "size" to size)
    }

    // Once resumed: Android starts a local hotspot only for an app in the foreground.
    override fun onResume() {
        super.onResume()
        pendingProbe?.let { pendingProbe = null; probe(it) }
    }

    // The probes of WP-B.7 and WP-C.0, driven by adb: `am start -n dev.medxfer.app/.MainActivity
    // --es probe hotspot-start|hotspot-stop|join|p2p-start|p2p-stop|ble-… --es ssid … --es pass …
    // --ei security … --es band 5|2|auto`; they report in logcat under the tag medxfer-probe.
    // The passphrases are the probes' own test networks'.
    // Debuggable builds only: the activity is exported, any app could send these extras.
    private fun probe(intent: Intent?) {
        if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        val what = intent?.getStringExtra("probe") ?: return
        val log: (Map<String, Any?>?, String?) -> Unit = { m, err ->
            Log.i(PROBE_TAG, JSONObject(mapOf("probe" to what, "ok" to (err == null), "error" to err, "info" to m?.let { JSONObject(it) })).toString())
        }
        when (what) {
            "hotspot-start" -> hotspot.start(log)
            "hotspot-stop" -> { hotspot.stop(); log(null, null) }
            "join" -> join.join(intent.getStringExtra("ssid") ?: "", intent.getStringExtra("pass") ?: "", intent.getIntExtra("security", 1), intent.getStringExtra("band"), log)
            "leave" -> { join.leave(); log(null, null) }
            "interfaces" -> log(mapOf("interfaces" to LocalHotspot.interfaces()), null)
            // Wi-Fi Direct (WP-C.0 of the J6c plan): the band asked, the one obtained.
            "p2p-start" -> p2p.start(intent.getStringExtra("band") ?: "5", log)
            "p2p-stop" -> p2p.stop { log(null, null) }
            // BLE (WP-D.0 of the J6d plan): --ei seconds … --ei bytes … --es addr …
            "ble-caps" -> bleProbe.caps(log)
            "ble-serve" -> bleProbe.serve(intent.getIntExtra("seconds", 60), intent.getIntExtra("bytes", 200), log)
            "ble-scan" -> bleProbe.scan(intent.getIntExtra("seconds", 15), log)
            "ble-exchange" -> bleProbe.exchange(intent.getStringExtra("addr"), intent.getIntExtra("bytes", 200), log)
            "ble-callee" -> bleProbe.callee(intent.getIntExtra("seconds", 120), log)
            "ble-holder" -> bleProbe.holder(intent.getIntExtra("seconds", 90), log)
            "ble-stop" -> { bleProbe.stop(); log(null, null) }
        }
    }

    companion object {
        const val PROBE_TAG = "medxfer-probe"
        private const val PERMISSION_REQUEST = 0x6d78
        private const val WIFI_PANEL_REQUEST = 0x6d7b // Storage has 0x6d79 and 0x6d7a
        private const val SCAN_REQUEST = 0x6d7c
        private const val BLUETOOTH_REQUEST = 0x6d7d
    }
}
