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
    return candidates.firstOrNull { File(it, "LocalHotspot.kt").isFile }
        ?: throw IllegalStateException("Cannot locate LocalHotspot.kt directory")
}

fun main(args: Array<String>) {
    // 1. M-19: HotspotState invalidates reservation immediately on onStopped and rejects stale onStarted.
    val hotspot = HotspotState<String>()
    val g1 = hotspot.nextGeneration()
    check(hotspot.onStarted(g1, "res-1") && hotspot.reservation == "res-1",
        "TestHotspotStarted", "active generation should accept reservation")
    check(hotspot.shouldDeliver(g1, "res-1"), "TestHotspotShouldDeliver", "active reservation should deliver")
    check(hotspot.onStopped(g1) && hotspot.reservation == null && !hotspot.shouldDeliver(g1, "res-1"),
        "TestHotspotStoppedCancelsDelivery", "onStopped must clear reservation and cancel pending delivery")
    check(!hotspot.onStopped(g1), "TestHotspotStoppedTwice", "repeated onStopped for stale gen returns false")
    val g2 = hotspot.nextGeneration()
    check(!hotspot.onStarted(g1, "stale-res") && hotspot.reservation == null,
        "TestHotspotStaleOnStarted", "stale onStarted must be rejected")
    check(hotspot.onStarted(g2, "res-2") && hotspot.clearOnStop() == "res-2" && hotspot.reservation == null,
        "TestHotspotClearOnStop", "clearOnStop must return active reservation and clear it")

    // 2. M-19: WifiJoin ignores onLost for a superseded network.
    check(!shouldHandleNetworkLoss("net-B", "net-A"), "TestWifiLossStaleNet", "stale onLost must be ignored")
    check(shouldHandleNetworkLoss("net-A", "net-A") && shouldHandleNetworkLoss(null, "net-A"),
        "TestWifiLossActiveOrUnset", "active or unset joined network must handle onLost")

    // 3. Only medXfer-owned Wi-Fi Direct groups may be cleared before joining another network.
    check(isMedxferP2pGroup(true, "DIRECT-GS-medXfer"), "TestIsMedxferP2pGroupOwn", "owner of DIRECT-*-medXfer must match")
    check(!isMedxferP2pGroup(false, "DIRECT-GS-medXfer"), "TestIsMedxferP2pGroupClient", "non-owner must not match")
    check(!isMedxferP2pGroup(true, "DIRECT-5Y-Galaxy A57"), "TestIsMedxferP2pGroupOtherApp", "another app's group must not match")
    check(!isMedxferP2pGroup(true, null) && !isMedxferP2pGroup(true, ""), "TestIsMedxferP2pGroupBlank", "null or blank name must not match")

    // 4. H-19 / M-19 wiring checks across the Android network classes.
    val ktDir = kotlinMainDir(args)
    val hotspotKt = File(ktDir, "LocalHotspot.kt").readText()
    val wifiJoinKt = File(ktDir, "WifiJoin.kt").readText()
    val p2pKt = File(ktDir, "WifiDirectGroup.kt").readText()
    val networkKt = File(ktDir, "Network.kt").readText()
    val mainActivityKt = File(ktDir, "MainActivity.kt").readText()
    check(hotspotKt.contains("HotspotState") && hotspotKt.contains("fun close()"),
        "TestHotspotWiring", "LocalHotspot must use HotspotState and expose close()")
    check(wifiJoinKt.contains("shouldHandleNetworkLoss") && wifiJoinKt.contains("fun close()"),
        "TestWifiJoinWiring", "WifiJoin must use shouldHandleNetworkLoss and expose close()")
    check(p2pKt.contains("fun close()") && p2pKt.contains("fun clearOurs(") && p2pKt.contains("isMedxferP2pGroup") && networkKt.contains("fun unwatch()") && networkKt.contains("fun close()"),
        "TestP2pAndNetworkClose", "WifiDirectGroup and Network must expose close/clearOurs/unwatch cleanup")
    check(mainActivityKt.contains("p2p.clearOurs"),
        "TestMainActivityClearsP2pBeforeJoin", "MainActivity hotspotJoin must clear any lingering medXfer P2P group")

    if (failures == 0) {
        println("ALL PASSED (AndroidNetworkStateTest)")
    } else {
        System.err.println("$failures failure(s)")
        kotlin.system.exitProcess(1)
    }
}
