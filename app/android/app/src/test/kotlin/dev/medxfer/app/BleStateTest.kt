package dev.medxfer.app

import java.io.File

private var failures = 0

private fun check(cond: Boolean, name: String, detail: String) {
    if (!cond) {
        System.err.println("FAIL $name: $detail")
        failures++
    }
}

private fun kotlinMainDir(args: Array<String>): File {
    val candidates = buildList {
        if (args.isNotEmpty()) add(File(args[0]))
        add(File("app/android/app/src/main/kotlin/dev/medxfer/app"))
        add(File("android/app/src/main/kotlin/dev/medxfer/app"))
        add(File("app/src/main/kotlin/dev/medxfer/app"))
    }
    return candidates.firstOrNull { File(it, "Ble.kt").isFile }
        ?: throw IllegalStateException("Cannot locate Ble.kt directory")
}

fun main(args: Array<String>) {
    // 1. M-16: async advertise/scan failure resets active generation only, never stale ones.
    val tokens = BleAsyncTokens<String, String>()
    tokens.advertising = "adv-1"
    tokens.scanning = "scan-1"
    check(tokens.isActiveScan("scan-1"), "TestBleActiveScan", "active scan must match")
    tokens.clearAll()
    check(tokens.advertising == null && tokens.scanning == null && !tokens.isActiveScan("scan-1"),
        "TestBleClearAll", "clearAll must reset both tokens")

    tokens.advertising = "adv-2"
    tokens.scanning = "scan-2"
    check(!tokens.onAdvertiseFailed("adv-1") && tokens.advertising == "adv-2",
        "TestBleStaleAdvFail", "stale advertise failure must not clear active adv")
    check(tokens.onAdvertiseFailed("adv-2") && tokens.advertising == null,
        "TestBleActiveAdvFail", "active advertise failure must reset advertising")
    check(!tokens.onScanFailed("scan-1") && tokens.scanning == "scan-2",
        "TestBleStaleScanFail", "stale scan failure must not clear active scan")
    check(tokens.onScanFailed("scan-2") && tokens.scanning == null && !tokens.isActiveScan("scan-2"),
        "TestBleActiveScanFail", "active scan failure must reset scanning")

    // 2. BleSeenTracker throttles within interval and caps entries at MAX_BLE_SEEN_ADDRESSES.
    val seen = BleSeenTracker(MAX_BLE_SEEN_ADDRESSES)
    check(seen.shouldEmit("AA:BB:CC:DD:EE:01", 1000L, 2000L), "TestSeenFirst", "first sight emits")
    check(!seen.shouldEmit("AA:BB:CC:DD:EE:01", 2500L, 2000L), "TestSeenThrottle", "suppresses under 2 s")
    check(seen.shouldEmit("AA:BB:CC:DD:EE:01", 3000L, 2000L), "TestSeenReEmit", "emits at >= 2 s")
    seen.clear()
    for (i in 0..MAX_BLE_SEEN_ADDRESSES) {
        val addr = "AA:BB:CC:DD:%02X:%02X".format(i / 256, i % 256)
        seen.shouldEmit(addr, 10_000L + i, 2000L)
    }
    check(seen.size() == MAX_BLE_SEEN_ADDRESSES &&
        !seen.contains("AA:BB:CC:DD:00:00") &&
        seen.contains("AA:BB:CC:DD:%02X:%02X".format(MAX_BLE_SEEN_ADDRESSES / 256, MAX_BLE_SEEN_ADDRESSES % 256)),
        "TestSeenBounded", "seen tracker must cap entries and evict oldest")

    // 3. H-19: safeReadValue handles null API<33 reads and isolates caller buffer from source mutation.
    check(safeReadValue(null).isEmpty(), "TestSafeReadNull", "null value must map to empty array")
    val src = byteArrayOf(1, 2, 3)
    val copied = safeReadValue(src)
    src[0] = 99
    check(copied.contentEquals(byteArrayOf(1, 2, 3)), "TestSafeReadCopy", "copy must not alias source buffer")

    // 4. H-19: MAC address validation rejects malformed / held: / lowercase IDs.
    check(isValidBleAddress("AA:BB:CC:DD:EE:FF"), "TestValidMac", "uppercase MAC must pass")
    check(!isValidBleAddress("") && !isValidBleAddress("aa:bb:cc:dd:ee:ff") &&
        !isValidBleAddress("held:AA:BB:CC:DD:EE:FF") && !isValidBleAddress("not-a-mac"),
        "TestInvalidMac", "invalid addresses must be rejected")

    // 5. H-19 / M-16 regression checks on Ble.kt.
    val ble = File(kotlinMainDir(args), "Ble.kt").readText()
    check(ble.contains("BleAsyncTokens") && ble.contains("BleSeenTracker"), "TestBleUsesState", "Ble must use BleAsyncTokens and BleSeenTracker")
    check(ble.contains("safeReadValue(") && ble.contains("isValidBleAddress(") && ble.contains("safeSendResponse("),
        "TestBleUsesHelpers", "Ble must use safeReadValue, isValidBleAddress, and safeSendResponse")
    check(ble.contains("SecurityException") && ble.contains("IllegalArgumentException"),
        "TestBleCatchesExceptions", "Ble must catch SecurityException and IllegalArgumentException")
    check(ble.contains("if (g !== gatt)") && ble.contains("runCatching { it.disconnect() }"),
        "TestBleGattGuards", "Client callbacks must check g === gatt and isolate disconnect/close")
    check(ble.contains("server?.cancelConnection("),
        "TestBleStopCancelsServerClients", "Ble.stop must cancel active GATT server connections (#342)")

    if (failures == 0) {
        println("ALL PASSED (BleStateTest)")
    } else {
        System.err.println("$failures failure(s)")
        kotlin.system.exitProcess(1)
    }
}
