/// The devices found by BLE in the lists of devices nearby (WP-D.5 of the J6d plan), on the
/// phone's Connect screen and in the computer's connection column: the same list as the devices
/// of the same network, the path said. Touching one runs the exchange of [BleLink]: the network
/// created or joined, then the session (mutual trust) or the PIN the other shows (unknown).
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../connection/ble_link.dart';
import '../../connection/connection.dart';
import '../../l10n/app_localizations.dart';
import '../../theme.dart';
import 'dialogs.dart';

/// The devices found by BLE that the list does not show already: a device on the same network
/// is reached there, by its name (the alias of a trusted one, else medXfer-xxxx, DISC-07).
List<BleDevice> bleOnly(BleLink link, Connection connection) {
  final named = {for (final d in connection.nearby) d.name, if (connection.session case final s?) s.name};
  return [
    for (final d in link.devices)
      if (!named.contains(d.name)) d,
  ];
}

/// What the row of [d] says: where the exchange stands when it is the one touched, else the path
/// and whether it asks for a PIN.
/// [withPath]: « Bluetooth » first, where no label says it already (the desktop's list).
String bleDetail(AppLocalizations l, BleLink link, BleDevice d, {bool withPath = true}) {
  if (link.target == d) {
    final stage = switch (link.stage) {
      BleStage.asking => l.bleStageAsking,
      BleStage.pinNeeded || BleStage.confirming => l.bleStageConfirming,
      BleStage.networking => l.bleStageNetworking,
      BleStage.connecting => l.bleStageConnecting,
      BleStage.waiting => l.bleStageWaiting(d.name),
      BleStage.idle || BleStage.wifiOff || BleStage.failed => null,
    };
    if (stage != null) return stage;
  }
  return [if (withPath) l.pathBluetooth, if (d.weak) l.bleWeak, d.trusted ? l.nearbyTrusted : l.nearbyAsksPin].join(' · ');
}

/// One exchange at a time.
bool bleBusy(BleLink link) => link.stage != BleStage.idle && link.stage != BleStage.failed;

/// [d] is the device being touched: its row shows it works.
bool bleTouching(BleLink link, BleDevice d) => link.target == d && bleBusy(link) && link.stage != BleStage.pinNeeded && link.stage != BleStage.wifiOff;

/// Why BLE does not run, with what to do: the permission, with its reason first (BLE-12), or
/// Bluetooth to turn on; or that it runs one way only, this device not seen by the others.
/// Also invites the user to turn Wi-Fi on when BLE is running with Wi-Fi off (#366).
class BleStatus extends StatelessWidget {
  const BleStatus({super.key, required this.link});

  final BleLink link;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final problem = link.running && link.scanOnly ? 'scan_only' : link.problem;
    final showBle = link.supported && problem != null && problem != 'unsupported' && (!link.running || link.scanOnly);
    final showWifi = link.supported && link.running && link.wifiOff;
    if (!showBle && !showWifi) return const SizedBox.shrink();
    Widget row({
      required IconData icon,
      required Key textKey,
      required String text,
      Key? actionKey,
      String? action,
      Future<void> Function()? onAction,
    }) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
      child: Row(
        children: [
          Icon(icon, color: c.muted, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              key: textKey,
              style: TextStyle(color: c.muted, fontSize: 13, height: 1.35),
            ),
          ),
          if (action != null && onAction != null) TextButton(key: actionKey, onPressed: () => unawaited(onAction()), child: Text(action)),
        ],
      ),
    );
    Widget? bleRow;
    if (showBle) {
      final (text, action, onAction) = switch (problem) {
        'scan_only' => (l.bleScanOnly, null, null),
        'permission' => (l.bleWhy, l.bleAllow, link.start),
        'bluetooth_off' => (l.bleOff, l.bleTurnOn, link.turnOn),
        _ => (l.bleUnavailable(problem), null, null),
      };
      bleRow = row(
        icon: problem == 'scan_only' ? Icons.bluetooth_searching_rounded : Icons.bluetooth_disabled_rounded,
        textKey: const Key('ble-status'),
        text: text,
        actionKey: const Key('ble-action'),
        action: action,
        onAction: onAction,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?bleRow,
        if (showWifi)
          row(
            icon: Icons.wifi_off_rounded,
            textKey: const Key('ble-wifi-status'),
            text: l.bleWifiOffHint,
            actionKey: const Key('ble-wifi-action'),
            action: l.wifiTurnOn,
            onAction: link.turnWifiOn,
          ),
      ],
    );
  }
}

/// Follows the exchange this device started: asks to turn Wi-Fi on if off (#366), asks for the
/// PIN the other shows, and says why it failed. Around the screen that lists the devices.
class BleFlow extends StatefulWidget {
  const BleFlow({super.key, required this.link, required this.child});

  final BleLink link;
  final Widget child;

  @override
  State<BleFlow> createState() => _BleFlowState();
}

class _BleFlowState extends State<BleFlow> with WidgetsBindingObserver {
  bool _asking = false;
  bool _askingWifi = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.link.addListener(_changed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.link.removeListener(_changed);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.link.running && widget.link.wifiOff) {
      unawaited(widget.link.refreshWifi());
    }
  }

  void _changed() {
    if (!mounted) return;
    final link = widget.link;
    final d = link.target;
    if (d == null) return;
    if (link.stage == BleStage.wifiOff && !_askingWifi) unawaited(_askWifiOn(d));
    if (link.stage == BleStage.pinNeeded && !_asking) unawaited(_askPin(d));
    if (link.stage == BleStage.failed) {
      final l = AppLocalizations.of(context);
      final why = switch (link.failure) {
        'refused' => l.bleFailedRefused(d.name),
        'no_network' => l.bleFailedNetwork(d.name),
        'no_band' => l.bleFailedNoWifi(d.name),
        'join' => l.bleFailedJoin(d.name),
        'far' => l.bleFailedFar(d.name),
        'not_joined' => l.bleFailedNotJoined(d.name),
        _ => l.bleFailedRadio(d.name),
      };
      // Said once: the exchange may start again.
      link.reset();
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(why)));
    }
  }

  Future<void> _askWifiOn(BleDevice d) async {
    _askingWifi = true;
    try {
      final l = AppLocalizations.of(context);
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          key: const Key('ble-wifi-off'),
          icon: const Icon(Icons.wifi_off_rounded, size: 40),
          title: Text(l.wifiOffTitle),
          content: Text(l.bleWifiOffBody(d.name)),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l.cancel)),
            FilledButton(key: const Key('ble-wifi-turn-on'), onPressed: () => Navigator.of(context).pop(true), child: Text(l.wifiTurnOn)),
          ],
        ),
      );
      if (go != true) {
        if (widget.link.stage == BleStage.wifiOff) widget.link.reset();
        return;
      }
      await widget.link.connectWithWifiOn(d);
    } finally {
      _askingWifi = false;
    }
  }

  Future<void> _askPin(BleDevice d) async {
    _asking = true;
    final answer = await askPin(context, target: d.device, device: d.name);
    _asking = false;
    if (answer == null) {
      widget.link.reset();
      return;
    }
    await widget.link.typePin(answer.$2);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
