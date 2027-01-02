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

    // 4. #500: Wi-Fi Direct band fallback sequence and LocalHotspot error classification.
    check(p2pBandSequence("5", supports5Ghz = true) == listOf("5", "2", "auto"),
        "TestP2pBandSeq5Supported", "5 GHz capable phone should try 5 -> 2 -> auto")
    check(p2pBandSequence("5", supports5Ghz = false) == listOf("2", "auto"),
        "TestP2pBandSeq5Unsupported", "2.4 GHz only phone should skip 5 GHz and try 2 -> auto")
    check(p2pBandSequence("2", supports5Ghz = true) == listOf("2", "auto"),
        "TestP2pBandSeq2", "2.4 GHz request should try 2 -> auto")
    check(p2pBandSequence("auto", supports5Ghz = true) == listOf("auto"),
        "TestP2pBandSeqAuto", "auto request should try auto only")

    check(shouldFallbackP2pBand("failed:error") && shouldFallbackP2pBand("failed:busy") && shouldFallbackP2pBand("failed:no_group") && shouldFallbackP2pBand("failed:no_address"),
        "TestP2pBandFallbackRetryable", "band/radio errors should fall back to next P2P band")
    check(!shouldFallbackP2pBand("wifi_off") && !shouldFallbackP2pBand("stopped") && !shouldFallbackP2pBand("failed:p2p_unsupported") && !shouldFallbackP2pBand("permission:denied") && !shouldFallbackP2pBand("unsupported:no_p2p"),
        "TestP2pBandFallbackTerminal", "terminal errors must not retry another P2P band")

    check(shouldFailFastLocationOff(incompatibleMode = true, sdkInt = 31, locationEnabled = false),
        "TestFailFastLocationOffPre33", "Android < 13 with location off must fail fast on INCOMPATIBLE_MODE")
    check(!shouldFailFastLocationOff(incompatibleMode = true, sdkInt = 31, locationEnabled = true),
        "TestNoFailFastLocationOnPre33", "Android < 13 with location on keeps normal retries")
    check(!shouldFailFastLocationOff(incompatibleMode = true, sdkInt = 33, locationEnabled = false),
        "TestNoFailFastApi33", "Android 13+ does not fail fast on location off")

    check(localHotspotErrorCode("failed:location_off") == "location_off",
        "TestLocalHotspotErrLocationOff", "location_off maps to structured code")
    check(localHotspotErrorCode("failed:tethering_disallowed") == "tethering_disallowed",
        "TestLocalHotspotErrTethering", "tethering_disallowed maps to structured code")
    check(localHotspotErrorCode("failed:incompatible_mode") == "incompatible_mode",
        "TestLocalHotspotErrIncompatible", "incompatible_mode maps to structured code")
    check(localHotspotErrorCode("failed:no_channel") == "hotspot",
        "TestLocalHotspotErrGeneric", "other errors map to generic hotspot code")

    // 5. #500 no_address: hotspot & Wi-Fi Direct IPv4 resolution across OEM interfaces and fallbacks.
    check(isHotspotInterfaceName("swlan0") && isHotspotInterfaceName("ap_br_wlan0") && isHotspotInterfaceName("sap0") && isHotspotInterfaceName("uap0") && isHotspotInterfaceName("wlan1") && !isHotspotInterfaceName("wlan0") && !isHotspotInterfaceName("rmnet0"),
        "TestIsHotspotInterfaceName", "OEM SoftAP interface names must be recognized")
    check(pickHotspotAddress(mapOf("10.0.0.2" to "rmnet0", "192.168.43.1" to "sap0"), setOf("10.0.0.2"), wifiEnabled = true) == "192.168.43.1",
        "TestPickHotspotFreshOemAp", "fresh OEM SoftAP interface must be picked")
    check(pickHotspotAddress(mapOf("192.168.43.1" to "wlan0"), setOf("192.168.43.1"), wifiEnabled = false) == "192.168.43.1",
        "TestPickHotspotReusedWlan0WifiOff", "reused wlan0 hotspot IP with Wi-Fi STA off must still be picked")
    check(pickHotspotAddress(mapOf("192.168.1.20" to "wlan0"), setOf("192.168.1.20"), wifiEnabled = true) == null,
        "TestPickHotspotDoesNotPickRouterWlan0", "must not confuse existing router wlan0 IP with hotspot when Wi-Fi is on")
    check(pickHotspotAddress(mapOf("10.0.0.2" to "rmnet0"), setOf("10.0.0.2"), wifiEnabled = true, canBind = { it == "192.168.43.1" }) == "192.168.43.1",
        "TestPickHotspotBindProbeFallback", "bind probe recovers 192.168.43.1 when interface enumeration is restricted")
    check(pickP2pAddress("p2p0", mapOf("192.168.49.1" to "p2p-wlan0-0"), canBind = { false }) == "192.168.49.1",
        "TestPickP2pByPrefixFallback", "p2p-* interface fallback when g.interface has no IPv4")
    check(pickP2pAddress(null, emptyMap(), canBind = { it == "192.168.49.1" }) == "192.168.49.1",
        "TestPickP2pBindProbeFallback", "bind probe recovers 192.168.49.1 when p2p enumeration is hidden")

    // 6. H-19 / M-19 / #500 wiring checks across the Android network classes.
    val ktDir = kotlinMainDir(args)
    val hotspotKt = File(ktDir, "LocalHotspot.kt").readText()
    val wifiJoinKt = File(ktDir, "WifiJoin.kt").readText()
    val p2pKt = File(ktDir, "WifiDirectGroup.kt").readText()
    val networkKt = File(ktDir, "Network.kt").readText()
    val mainActivityKt = File(ktDir, "MainActivity.kt").readText()
    check(hotspotKt.contains("HotspotState") && hotspotKt.contains("fun close()") && hotspotKt.contains("shouldFailFastLocationOff") && hotspotKt.contains("pickHotspotAddress"),
        "TestHotspotWiring", "LocalHotspot must use HotspotState, expose close(), detect location_off, and use pickHotspotAddress")
    check(wifiJoinKt.contains("shouldHandleNetworkLoss") && wifiJoinKt.contains("fun close()"),
        "TestWifiJoinWiring", "WifiJoin must use shouldHandleNetworkLoss and expose close()")
    check(p2pKt.contains("fun close()") && p2pKt.contains("fun clearOurs(") && p2pKt.contains("isMedxferP2pGroup") && p2pKt.contains("p2pBandSequence") && p2pKt.contains("shouldFallbackP2pBand") && p2pKt.contains("pickP2pAddress") && networkKt.contains("fun unwatch()") && networkKt.contains("fun close()"),
        "TestP2pAndNetworkClose", "WifiDirectGroup must use p2pBandSequence/shouldFallbackP2pBand/pickP2pAddress and expose cleanup")
    check(mainActivityKt.contains("p2p.clearOurs") && mainActivityKt.contains("localHotspotErrorCode"),
        "TestMainActivityClearsP2pBeforeJoin", "MainActivity must clear lingering P2P group and emit structured hotspot error codes")

    if (failures == 0) {
        println("ALL PASSED (AndroidNetworkStateTest)")
    } else {
        System.err.println("$failures failure(s)")
        kotlin.system.exitProcess(1)
    }
}
