package dev.medxfer.app

import java.io.File

private var failures = 0

private fun check(cond: Boolean, name: String, detail: String) {
    if (!cond) {
        System.err.println("FAIL $name: $detail")
        failures++
    }
}

private fun repoRoot(args: Array<String>): File {
    val candidates = buildList {
        if (args.isNotEmpty()) add(File(args[0]))
        add(File("."))
        add(File(".."))
    }
    return candidates.firstOrNull { File(it, "app/android/app/src/main/kotlin/dev/medxfer/app/MainActivity.kt").isFile }
        ?: throw IllegalStateException("Cannot locate repository root")
}

fun main(args: Array<String>) {
    // 1. M-18: OneShotSlot guarantees single reply under double, re-entrant, replace, take, and cancel.
    val slot = OneShotSlot<String>()
    val calls = mutableListOf<String>()
    slot.replace({ calls.add("first:$it") }, "replaced")
    check(slot.complete("ok"), "TestSlotFirstComplete", "first complete should succeed")
    check(!slot.complete("second"), "TestSlotDoubleComplete", "second complete must be ignored")
    check(calls == listOf("first:ok"), "TestSlotSingleInvoke", "got $calls")

    calls.clear()
    slot.replace({ calls.add("reentrant:$it"); slot.complete("inner") }, "replaced")
    check(slot.complete("outer"), "TestSlotReentrantOuter", "outer complete should return true")
    check(calls == listOf("reentrant:outer"), "TestSlotReentrantOnce", "got $calls")

    calls.clear()
    slot.replace({ calls.add("old:$it") }, "dropped")
    slot.replace({ calls.add("new:$it") }, "dropped")
    val taken = slot.take()
    check(taken != null && slot.take() == null, "TestSlotTakeOnce", "take must return callback once")
    taken?.invoke("taken")
    check(!slot.complete("afterTake"), "TestSlotCompleteAfterTake", "complete after take must fail")
    check(calls == listOf("old:dropped", "new:taken"), "TestSlotReplaceAndTake", "got $calls")

    calls.clear()
    slot.replace({ calls.add("cancelled:$it") }, "dropped")
    slot.cancel()
    check(!slot.complete("late"), "TestSlotCancelSuppresses", "cancel must drop callback")
    check(calls.isEmpty(), "TestSlotCancelNoInvoke", "got $calls")

    // 2. M-18: extractClipUris ignores null entries inside ClipData and falls back to single data URI.
    check(extractClipUris(listOf("u1", null, "u2"), "fallback") == listOf("u1", "u2"),
        "TestClipSkipsNulls", "null ClipData items must be skipped without throwing")
    check(extractClipUris(listOf<String?>(null, null), "single") == listOf("single"),
        "TestClipAllNullFallback", "all-null ClipData must fall back to data URI")
    check(extractClipUris(emptyList<String?>(), null).isEmpty(),
        "TestClipEmptyNoFallback", "empty with null fallback must be empty")

    // 3. M-20: QrScanActivity falls back from back camera to front camera or none.
    check(selectQrCamera(hasBack = true, hasFront = true) == CameraChoice.BACK, "TestQrBack", "prefer back")
    check(selectQrCamera(hasBack = false, hasFront = true) == CameraChoice.FRONT, "TestQrFront", "fallback front")
    check(selectQrCamera(hasBack = false, hasFront = false) == CameraChoice.NONE, "TestQrNone", "none available")

    // 4. H-19 / M-18 / M-20 wiring checks across Kotlin & Linux files.
    val root = repoRoot(args)
    val ktDir = File(root, "app/android/app/src/main/kotlin/dev/medxfer/app")
    val mainKt = File(ktDir, "MainActivity.kt").readText()
    check(mainKt.contains("OneShotSlot") && mainKt.contains("hotspot.close()") && mainKt.contains("join.close()") &&
        mainKt.contains("p2p.close()") && mainKt.contains("network.close()") && mainKt.contains("storage.cancelPending()"),
        "TestMainDestroyWiring", "MainActivity onDestroy must close initialized resources and slots")
    val storageKt = File(ktDir, "Storage.kt").readText()
    check(storageKt.contains("OneShotSlot") && storageKt.contains("extractClipUris"),
        "TestStorageWiring", "Storage must use OneShotSlot and extractClipUris")
    val qrKt = File(ktDir, "QrScanActivity.kt").readText()
    check(qrKt.contains("selectQrCamera") && qrKt.contains("CameraChoice.NONE"),
        "TestQrUsesSelector", "QrScanActivity must use selectQrCamera")
    val mpvC = File(root, "app/linux/mpv_relay/mpv_relay.c").readText()
    check(mpvC.contains("syms") && mpvC.contains("pthread_once") &&
        !mpvC.contains("static int (*f)") && !mpvC.contains("static void (*f)"),
        "TestMpvRelayOnceInit", "mpv_relay.c must resolve all symbols under pthread_once")

    if (failures == 0) {
        println("ALL PASSED (AndroidSafetyTest)")
    } else {
        System.err.println("$failures failure(s)")
        kotlin.system.exitProcess(1)
    }
}
