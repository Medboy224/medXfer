/// This device's access point (mockup « Point d'accès actif », DISC-12): created when the screen
/// opens, by the phone or, since J6c, by a computer. Its QR code carries the network and the pairing: the other device joins and connects
/// at once. Without a camera, three steps: join this Wi-Fi, come back to medXfer, type the
/// address and PIN. Leaving before anyone joined stops the access point; once paired, the
/// screen closes and the access point stays for the session.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../../app.dart';
import '../../connection/connection.dart';
import '../../l10n/app_localizations.dart';
import '../../platform/hotspot.dart' show WifiBand;
import '../../theme.dart';
import '../../widgets/qr_view.dart';
import 'connect_screen.dart';

class HotspotScreen extends StatefulWidget {
  const HotspotScreen({super.key});

  @override
  State<HotspotScreen> createState() => _HotspotScreenState();
}

class _HotspotScreenState extends State<HotspotScreen> {
  late final Connection _c;
  bool _pinTab = false;
  bool _left = false;

  /// Android names the network itself; a computer's screen needs a larger code.
  bool get _phone => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _c = AppScope.of(context, listen: false).state.connection;
    _c.addListener(_changed);
    // After the first frame: starting notifies the model's listeners, built at this moment.
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_start()));
  }

  Future<void> _start() async {
    if (!mounted || _left) return;
    await _c.startHotspot();
    if (!mounted || _left) return;
    // Refused or failed: the notice says why, the Connect screen is back. Waiting for its Wi-Fi,
    // the screen says so and stays.
    if (_c.myHotspot == null && !_c.hotspotWifiOff) {
      Navigator.of(context).pop();
      return;
    }
    await _c.openCode(); // drawn once the access point exists: the QR code carries it
  }

  void _leave() {
    if (_left) return;
    _left = true;
    // Not during unmount or pop: the model tells its listeners, and the tree may be locked.
    scheduleMicrotask(() {
      _c.closeCode();
      if (_c.session == null && !_c.hotspotInUse()) unawaited(_c.stopHotspot()); // nobody joined
    });
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    _leave();
    super.dispose();
  }

  void _changed() {
    if (!mounted || _c.session == null) return;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      route.isCurrent ? Navigator.of(context).pop() : Navigator.of(context).removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _leave();
      },
      child: Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.hotspotActive),
            Text(_c.hotspot.leavesWifi ? l.hotspotLeftWifi : l.hotspotNoInternet, style: TextStyle(color: c.muted, fontSize: 13)),
          ],
        ),
      ),
      body: ListenableBuilder(
        listenable: _c,
        builder: (context, _) {
          final h = _c.myHotspot;
          final pin = _c.pin;
          // Its Wi-Fi off: said here, not in a passing message; the network comes once it is on.
          if (h == null && _c.hotspotWifiOff) {
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    key: const Key('hotspot-wifi-off'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.wifi_off_rounded, size: 48, color: c.muted),
                      const SizedBox(height: 16),
                      Text(l.hotspotWifiOffTitle, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 8),
                      Text(l.hotspotWifiOffBody, textAlign: TextAlign.center, style: TextStyle(color: c.muted, height: 1.4)),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        key: const Key('hotspot-turn-wifi-on'),
                        onPressed: () => unawaited(_c.turnWifiOn()),
                        icon: const Icon(Icons.wifi_rounded),
                        label: Text(l.wifiTurnOn),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          if (h == null || _c.qrData == null || pin == null) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [const CircularProgressIndicator(), const SizedBox(height: 16), Text(l.hotspotBusy, style: TextStyle(color: c.muted))],
              ),
            );
          }
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                children: [
                  SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(value: false, label: Text(l.tabQr, key: const Key('tab-qr'))),
                      ButtonSegment(value: true, label: Text(l.tabPinNoCamera, key: const Key('tab-pin'))),
                    ],
                    selected: {_pinTab},
                    showSelectedIcon: false,
                    onSelectionChanged: (s) => setState(() => _pinTab = s.first),
                  ),
                  // The band obtained (WP-D.4 of the J6d plan): 5 GHz carries ten times more.
                  if (h.band case final band?) ...[
                    const SizedBox(height: 12),
                    Row(
                      key: const Key('hotspot-band'),
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(band == WifiBand.ghz24 ? Icons.wifi_rounded : Icons.speed_rounded, size: 18, color: c.accent),
                        const SizedBox(width: 6),
                        Text(
                          l.hotspotBandLine(switch (band) { WifiBand.ghz24 => l.band24, WifiBand.ghz5 => l.band5, WifiBand.ghz6 => l.band6 }),
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 18),
                  // Connected to another Wi-Fi as well, the phone's radio switches between the two
                  // channels: said, with the way to leave it (WP-C.0 of the J6c plan).
                  if (_c.hotspotOtherWifi) ...[
                    Container(
                      key: const Key('hotspot-other-wifi'),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: c.surface, border: Border.all(color: c.warn, width: 2), borderRadius: BorderRadius.circular(cardRadius)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l.hotspotOtherWifi, style: const TextStyle(fontSize: 13, height: 1.4)),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            key: const Key('hotspot-wifi-settings'),
                            onPressed: () => unawaited(_c.leaveOtherWifi()),
                            icon: const Icon(Icons.wifi_rounded),
                            label: Text(l.hotspotOpenWifiSettings),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  // Its Wi-Fi off, the phone made its network at 2.4 GHz, several times slower:
                  // said, with the way back to 5 GHz (reserve 5 of the J6d report).
                  if (_c.hotspotSlowWifiOff) ...[
                    Container(
                      key: const Key('hotspot-wifi-off-slow'),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: c.surface, border: Border.all(color: c.border, width: 2), borderRadius: BorderRadius.circular(cardRadius)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l.hotspotWifiOffSlow, style: const TextStyle(fontSize: 13, height: 1.4)),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            key: const Key('hotspot-wifi-on'),
                            onPressed: _c.session == null ? () => unawaited(_c.turnWifiOnForFiveGhz()) : null,
                            icon: const Icon(Icons.wifi_rounded),
                            label: Text(l.wifiTurnOn),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  // Windows serves no addresses here: said before the phone is dropped, with the
                  // cause and the way to a stable connection (WP-C.5 of the J6c plan).
                  if (h.dropsClients) ...[
                    Container(
                      key: const Key('hotspot-unstable'),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: c.surface, border: Border.all(color: c.warn, width: 2), borderRadius: BorderRadius.circular(cardRadius)),
                      child: Text(
                        h.addressHeldBy != null && h.sharingAddress != null
                            ? l.hotspotUnstableHeld(h.addressHeldBy!, h.sharingAddress!)
                            : l.hotspotUnstable,
                        style: const TextStyle(fontSize: 13, height: 1.4),
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (!_pinTab) ...[
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(24)),
                        // A computer's screen shows it at about 1 mm a module at 230 (real test of
                        // 29 October 2026): the camera needs to be close, where it cannot focus.
                        child: SizedBox.square(dimension: _phone ? 230 : 340, child: QrView(key: const Key('my-qr'), data: _c.qrData!)),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(l.hotspotQrHint, textAlign: TextAlign.center, style: const TextStyle(fontSize: 15, height: 1.45)),
                  ] else ...[
                    _Step(
                      n: 1,
                      title: l.stepJoinWifi,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 8),
                          _Field(label: l.networkLabel, value: h.ssid ?? '', valueKey: const Key('hotspot-ssid')),
                          _Field(label: l.passwordLabel, value: h.passphrase ?? '', valueKey: const Key('hotspot-password')),
                          const SizedBox(height: 4),
                          Text(_phone ? l.chosenByAndroid : l.chosenByApp, style: TextStyle(color: c.muted, fontSize: 12)),
                        ],
                      ),
                    ),
                    _Step(n: 2, title: l.stepBack),
                    _Step(
                      n: 3,
                      title: l.stepTypePin,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 6),
                          SelectableText(pin.address, key: const Key('my-address'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, fontFeatures: tabular)),
                          SelectableText(
                            pin.pin,
                            key: const Key('my-pin'),
                            style: titleStyle(40, weight: FontWeight.w900, color: c.accent).copyWith(letterSpacing: 2, fontFeatures: tabular),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Center(child: CodeCountdown(until: pin.expires, onExpired: () => unawaited(_c.showCode()))),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2.5, color: c.accent)),
                      const SizedBox(width: 8),
                      Flexible(child: Text(l.waitingOther, style: TextStyle(color: c.muted))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // 5 GHz by default (decision of 2 November 2026); off for a phone or a card
                  // without it (WP-D.4). Shown when there is a choice: the phone got 5 GHz, or
                  // left it. Not during a session: the network made again would cut it.
                  if (h.band == WifiBand.ghz5 || _c.hotspotLowBand) ...[
                    _Card(
                      child: SwitchListTile(
                        key: const Key('hotspot-five-ghz'),
                        value: !_c.hotspotLowBand,
                        onChanged: _c.session == null ? (v) => unawaited(_c.setHotspotFiveGhz(v)) : null,
                        title: Text(l.hotspotFiveGhz, style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text(l.hotspotFiveGhzHint),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  _Card(
                    child: SwitchListTile(
                      key: const Key('remember'),
                      value: _c.remember,
                      onChanged: (v) => unawaited(_c.setRemember(v)),
                      title: Text(l.rememberDevice, style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text(l.rememberHint),
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const Key('hotspot-stop'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.danger,
                      side: BorderSide(color: c.danger, width: 2),
                      minimumSize: const Size.fromHeight(56),
                    ),
                    onPressed: () => Navigator.of(context).pop(), // leaving stops it (dispose)
                    icon: const Icon(Icons.portable_wifi_off_rounded),
                    label: Text(l.hotspotStop),
                  ),
                ],
              ),
            ),
          );
        },
      ),
      ),
    );
  }
}

/// One numbered step of the way without a camera.
class _Step extends StatelessWidget {
  const _Step({required this.n, required this.title, this.child});

  final int n;
  final String title;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(cardRadius)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.strong, borderRadius: BorderRadius.circular(10)),
            child: Text('$n', style: TextStyle(color: c.onStrong, fontWeight: FontWeight.w900)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, height: 1.4)),
                ?child,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A label and its value, the value selectable.
class _Field extends StatelessWidget {
  const _Field({required this.label, required this.value, this.valueKey});

  final String label;
  final String value;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(width: 110, child: Text(label, style: TextStyle(color: context.colors.muted))),
          Expanded(child: SelectableText(value, key: valueKey, style: const TextStyle(fontWeight: FontWeight.w700))),
        ],
      ),
    );
  }
}

/// A card for a switch.
class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Material(color: context.colors.surface, borderRadius: BorderRadius.circular(cardRadius), clipBehavior: Clip.antiAlias, child: child);
}
