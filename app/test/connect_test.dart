// The screens of WP-B.2 on the fake core: Connect, the session banner, what the other device
// asks of this user, the refusal of ID-05, the trusted devices.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/app.dart';
import 'package:medxfer/app_state.dart';
import 'package:medxfer/core/core.dart';
import 'package:medxfer/core/fake_core.dart';
import 'package:medxfer/features/connect/connect_screen.dart';
import 'package:medxfer/features/connect/hotspot_screen.dart';
import 'package:medxfer/platform/folders.dart';
import 'package:medxfer/platform/hotspot.dart';
import 'package:medxfer/platform/qr_scanner.dart';
import 'package:medxfer/settings.dart';
import 'package:medxfer/transfer/history.dart';

const _expires = 1900000000;

/// Scrolls the Connect screen until finder is built, then on screen: its list builds lazily,
/// and the home screen's scrollables stay below it.
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  final list = find.descendant(of: find.byType(ConnectScreen), matching: find.byType(Scrollable)).first;
  await tester.scrollUntilVisible(finder, 200, scrollable: list);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

class _TestFolders implements Folders {
  const _TestFolders();
  @override
  Future<String> dataDir() async => '/tmp/medxfer-test/data';
  @override
  Future<String> downloadDir() async => '/tmp/medxfer-test/out';
}

FakeCore _core() => FakeCore()
  ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'Galaxy A57', 'instance': 'medXfer-7810'})]))
  ..on('set_discoverable', (_) => const FakeAnswer())
  ..on('pair_show', (_) => const FakeAnswer(replies: [
        CoreEvent('pair_show', data: {'uri': 'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=192.168.1.20&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires', 'expires': _expires, 'instance': 'medXfer-7810'}),
      ]))
  ..on('pair_pin_show', (_) => const FakeAnswer(replies: [
        CoreEvent('pair_pin_shown', data: {'pin': '054 461', 'expires': _expires, 'address': '192.168.1.20:18887', 'instance': 'medXfer-7810'}),
      ]))
  ..on('scan', (_) => const FakeAnswer(replies: [
        CoreEvent('peers_list', data: [
          {'device_name': 'medXfer-1A2B', 'host_ip': '192.168.1.30', 'port': 18887},
        ]),
      ]));

/// A hotspot that starts at once.
class _Hotspot implements Hotspot {
  @override
  bool get supported => true;
  @override
  bool get canJoin => true;

  @override
  bool get leavesWifi => false;
  @override
  Future<bool> permission() async => true;
  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async => const HotspotInfo(ssid: 'AndroidShare_1732', passphrase: 'vvrtsy', security: 2, address: '10.46.56.232');
  @override
  Future<void> stop() async {}
  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) async => const HotspotInfo();
  @override
  Future<void> leave() async {}

  @override
  Future<Rejoined> rejoin() async => Rejoined.notYet;
  @override
  Future<int> joinedNetwork() async => 0;

  @override
  Future<bool> openWifiPanel({bool always = false}) async => false;

  @override
  Future<bool> alive() async => true;

  @override
  Future<int> otherWifi() async => 0;

  @override
  Future<bool> wifiOn() async => true;
}

/// This phone's Wi-Fi off (#218): joins refused until the system's panel turns it on.
class _WifiOffHotspot extends _Hotspot {
  bool on = false;
  final log = <String>[];

  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) async {
    log.add('join');
    if (!on) throw PlatformException(code: 'wifi_off');
    return const HotspotInfo();
  }

  @override
  Future<bool> openWifiPanel({bool always = false}) async {
    log.add('panel');
    return on = true;
  }
}

/// The phone's Wi-Fi Direct group at 5 GHz (WP-D.4), its Wi-Fi on another network until the
/// panel is opened; the local hotspot when asked at 2.4 GHz.
class _GroupHotspot extends _Hotspot {
  final starts = <bool>[];
  bool other = true;

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async {
    starts.add(fiveGhz);
    if (!fiveGhz) return super.start(fiveGhz: false);
    return const HotspotInfo(ssid: 'DIRECT-KQ-medXfer', passphrase: 'k3pq8z2mxa7d', security: 1, address: '192.168.49.1', band: WifiBand.ghz5);
  }

  @override
  Future<int> otherWifi() async => other ? 2412 : 0;

  @override
  Future<bool> openWifiPanel({bool always = false}) async {
    if (always) other = false; // the user left it
    return true;
  }
}

/// A camera that ends at once with [end]: a link read, or its PIN tab.
class _Scanner implements QrScanner {
  const _Scanner(this.end);
  final QrScan end;
  @override
  bool get supported => true;
  @override
  Future<QrScan?> scan(BuildContext context, {bool pinTab = false}) async => pinTab || end is! QrTypePin ? end : null;
}

Future<(FakeCore, AppState)> _app(WidgetTester tester, FakeCore core, {Hotspot hotspot = const NoHotspot(), QrScanner scanner = const NoQrScanner()}) async {
  final state = AppState(core: core, folders: const _TestFolders(), hotspot: hotspot, qrScanner: scanner, history: MemoryHistoryStore());
  tester.platformDispatcher.localesTestValue = [const Locale('fr')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.75;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MedxferApp(state: state, settings: AppSettings()));
  await state.start();
  await tester.pumpAndSettle();
  return (core, state);
}

void main() {
  testWidgets('Connect: no QR code of the shared network, a device of the list, its PIN, then the banner', (tester) async {
    final core = _core()
      ..on('pair', (_) => const FakeAnswer(broadcast: [CoreEvent('pin_needed', data: {'target': '192.168.1.30:18887'})]))
      ..on('pair_pin', (_) => const FakeAnswer(broadcast: [
            CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': false}),
          ]))
      ..on('disconnect', (_) => const FakeAnswer(broadcast: [CoreEvent('disconnected', data: {'reason': 'user requested disconnect'})]));
    await _app(tester, core);

    await tester.tap(find.byKey(const Key('connect')));
    await tester.pumpAndSettle();
    // A QR code scanned off this network would fail: the screen shows none, and draws no code.
    expect(find.byKey(const Key('my-qr')), findsNothing);
    expect(core.calls.where((c) => c.action == 'pair_show' || c.action == 'pair_pin_show'), isEmpty);
    // The name the other user picks in their list (DISC-07).
    expect(find.text('Vous apparaissez comme medXfer-7810'), findsOneWidget);
    expect(find.text('Il affichera un PIN à taper ici'), findsOneWidget);
    expect(core.calls.firstWhere((c) => c.action == 'set_discoverable').payload, {'on': true});

    await _reveal(tester, find.text('medXfer-1A2B'));
    await tester.tap(find.text('medXfer-1A2B'));
    await tester.pumpAndSettle();
    expect(find.text('Tapez le PIN affiché sur medXfer-1A2B.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('pin-field')), '054 461');
    await tester.pump();
    await tester.tap(find.byKey(const Key('pin-ok')));
    await tester.pumpAndSettle();

    expect(core.calls.firstWhere((c) => c.action == 'pair_pin').payload, {'target': '192.168.1.30:18887', 'pin': '054 461', 'trust': true});
    // Paired: the Connect screen closed, this device stopped announcing itself.
    expect(find.byKey(const Key('my-qr')), findsNothing);
    expect(core.calls.last.action, 'set_discoverable');
    expect(core.calls.last.payload, {'on': false});
    expect(find.byKey(const Key('session-banner')), findsOneWidget);
    expect(find.text('Connecté à Pixel 8'), findsWidgets);

    await tester.tap(find.byKey(const Key('disconnect')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('session-banner')), findsNothing);
    expect(find.byKey(const Key('connect')), findsOneWidget);
  });

  testWidgets('#263: a device by cable and by Wi-Fi: the row tries them in order, a path button only its path', (tester) async {
    final core = _core()
      ..on('scan', (_) => const FakeAnswer(replies: [
            CoreEvent('peers_list', data: [
              {
                'device_name': 'medXfer-1A2B',
                'host_ip': '10.210.49.42',
                'port': 18887,
                'paths': [
                  {'ip': '10.210.49.42', 'kind': 'ethernet'},
                  {'ip': '192.168.199.174', 'kind': 'wifi'},
                ],
              },
            ]),
          ]))
      ..on('pair', (_) => const FakeAnswer());
    final (_, state) = await _app(tester, core);
    await tester.tap(find.byKey(const Key('connect')));
    await tester.pumpAndSettle();
    final wifi = find.byKey(const Key('nearby-10.210.49.42-wifi-192.168.199.174'));
    await _reveal(tester, wifi);
    expect(find.byKey(const Key('nearby-10.210.49.42-cable-10.210.49.42')), findsOneWidget);
    await tester.tap(wifi);
    await tester.pumpAndSettle();
    expect(core.calls.lastWhere((c) => c.action == 'pair').payload, {'ip': '192.168.199.174', 'port': 18887, 'trust': true});
    expect(find.text('Connexion…'), findsWidgets); // the row and its button say it
    // Unanswered there: said, the cable not tried behind the user's choice.
    final mine = core.calls.length;
    state.connection.take(CoreEvent('action_error', id: 'ui-$mine', data: {
      'error': 'failed to pair', 'code': 'unreachable', 'target': '192.168.199.174:18887',
    }));
    await tester.pumpAndSettle();
    expect(core.calls.where((c) => c.action == 'pair'), hasLength(1));
  });

  testWidgets('Connect: a PIN typed with the address of the other device', (tester) async {
    final core = _core()..on('pair_pin', (_) => const FakeAnswer());
    await _app(tester, core);
    await tester.tap(find.byKey(const Key('connect')));
    await tester.pumpAndSettle();
    await _reveal(tester, find.byKey(const Key('type-pin')));
    await tester.tap(find.byKey(const Key('type-pin')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('pin-field')), '054461');
    await tester.pump();
    // No address yet: the button waits.
    expect(tester.widget<FilledButton>(find.byKey(const Key('pin-ok'))).onPressed, isNull);
    await tester.enterText(find.byKey(const Key('pin-address')), '192.168.1.30');
    await tester.pump();
    await tester.tap(find.byKey(const Key('pin-ok')));
    await tester.pumpAndSettle();
    expect(core.calls.last.payload, {'target': '192.168.1.30', 'pin': '054461', 'trust': true});
  });

  testWidgets('a device asks for a PIN: shown on any screen, gone once paired', (tester) async {
    final core = _core();
    final (_, state) = await _app(tester, core);
    core.emit(const CoreEvent('pin_requested', data: {'pin': '123 456', 'expires': _expires, 'from': '192.168.1.40'}));
    await tester.pumpAndSettle();
    expect(find.text('Demande de connexion'), findsOneWidget);
    expect(find.text('192.168.1.40 veut se connecter. Donnez-lui ce PIN :'), findsOneWidget);
    expect(find.text('123 456'), findsOneWidget);
    core.emit(const CoreEvent('paired', data: {'ip': '192.168.1.40', 'device_name': 'PC du salon'}));
    await tester.pumpAndSettle();
    expect(find.text('123 456'), findsNothing);
    expect(state.connection.session!.name, 'PC du salon');
  });

  testWidgets('mutual trust offered: the key to compare, then the answer', (tester) async {
    final core = _core()..on('trust_answer', (_) => const FakeAnswer());
    await _app(tester, core);
    core.emit(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8'}));
    core.emit(const CoreEvent('trust_offered', data: {'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'timeout_s': 60}));
    await tester.pumpAndSettle();
    expect(find.text('Faire confiance à Pixel 8 ?'), findsOneWidget);
    expect(find.textContaining('BDIT-4HBW'), findsOneWidget);
    await tester.tap(find.byKey(const Key('trust-accept')));
    await tester.pumpAndSettle();
    expect(core.calls.last.action, 'trust_answer');
    expect(core.calls.last.payload, {'accept': true});
    expect(find.text('Faire confiance à Pixel 8 ?'), findsNothing);
  });

  testWidgets('a trust offer left unanswered goes with its deadline', (tester) async {
    final core = _core();
    final (_, state) = await _app(tester, core);
    core.emit(const CoreEvent('trust_offered', data: {'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'timeout_s': 2}));
    await tester.pumpAndSettle();
    expect(find.text('Faire confiance à Pixel 8 ?'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Faire confiance à Pixel 8 ?'), findsNothing);
    expect(state.connection.trustOffer, isNull);
  });

  testWidgets('a known device with another key: refused, said plainly (ID-05)', (tester) async {
    final core = _core();
    await _app(tester, core);
    core.emit(const CoreEvent('action_error', id: 'ui-9', data: {'error': "failed to pair with 192.168.1.30:18887: REFUSED: 192.168.1.30 is the address of 'Bureau'"}));
    await tester.pumpAndSettle();
    expect(find.text('Connexion refusée'), findsOneWidget);
    expect(find.text("192.168.1.30 is the address of 'Bureau'"), findsOneWidget);
  });

  testWidgets('the trusted devices: listed, renamed', (tester) async {
    final core = _core()
      ..on('trust_list', (_) => const FakeAnswer(replies: [
            CoreEvent('trusted_devices', data: {
              'devices': [
                {'fingerprint': 'BDIT4HBWIMJS', 'short': 'BDIT-4HBW', 'alias': 'Pixel 8', 'last_address': '192.168.1.30'},
              ],
            }),
          ]))
      ..on('trust_rename', (p) => FakeAnswer(replies: [
            CoreEvent('trusted_devices', data: {
              'devices': [
                {'fingerprint': 'BDIT4HBWIMJS', 'short': 'BDIT-4HBW', 'alias': p['name'], 'last_address': '192.168.1.30'},
              ],
            }),
          ]));
    await _app(tester, core);
    await tester.tap(find.byKey(const Key('home-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Appareils de confiance'));
    await tester.pumpAndSettle();
    expect(find.text('Pixel 8'), findsOneWidget);
    expect(find.text('Clé BDIT-4HBW · 192.168.1.30'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('trusted-menu-BDIT4HBWIMJS')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Renommer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('rename-field')), 'Téléphone de Awa');
    await tester.tap(find.byKey(const Key('rename-ok')));
    await tester.pumpAndSettle();
    expect(core.calls.last.payload, {'fingerprint': 'BDIT4HBWIMJS', 'name': 'Téléphone de Awa'});
    expect(find.text('Téléphone de Awa'), findsOneWidget);
  });

  testWidgets('no common Wi-Fi: the access point, its QR code with the network, the steps without camera', (tester) async {
    final core = _core();
    final (_, state) = await _app(tester, core, hotspot: _Hotspot());
    await tester.tap(find.byKey(const Key('connect')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('hotspot-start')));
    // The spinner of "waiting for the other device" never settles: pump a while instead.
    Future<void> pumpABit() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    await pumpABit();
    // The QR code carries the access point: scanning it works without a common Wi-Fi.
    expect(find.byKey(const Key('my-qr')), findsOneWidget);
    expect(state.connection.qrData, contains('ws=AndroidShare_1732'));
    await tester.tap(find.byKey(const Key('tab-pin')));
    await pumpABit();
    expect(find.text('AndroidShare_1732'), findsOneWidget);
    expect(find.text('vvrtsy'), findsOneWidget);
    expect(find.text('054 461'), findsOneWidget);
    // Stopped: back on the Connect screen, the access point gone.
    final list = find.descendant(of: find.byType(HotspotScreen), matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(find.byKey(const Key('hotspot-stop')), 200, scrollable: list);
    await pumpABit();
    await tester.tap(find.byKey(const Key('hotspot-stop')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('hotspot-start')), findsOneWidget);
    expect(state.connection.myHotspot, isNull);
  });

  testWidgets('WP-D.4: the group at 5 GHz said; the other Wi-Fi said, then left; the 5 GHz switch both ways', (tester) async {
    final core = _core();
    final h = _GroupHotspot();
    final (_, state) = await _app(tester, core, hotspot: h);
    await tester.tap(find.byKey(const Key('connect')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('hotspot-start')));
    Future<void> pumpABit() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    await pumpABit();
    expect(find.text('Réseau à 5 GHz'), findsOneWidget);
    expect(state.connection.qrData, allOf(contains('ws=DIRECT-KQ-medXfer'), contains('wb=5')));
    // Also on another Wi-Fi: said, and the settings opened to leave it.
    expect(find.byKey(const Key('hotspot-other-wifi')), findsOneWidget);
    await tester.tap(find.byKey(const Key('hotspot-wifi-settings')));
    await pumpABit();
    expect(find.byKey(const Key('hotspot-other-wifi')), findsNothing);
    // The other device does not see 5 GHz: high speed off, the network again at 2.4 GHz, in
    // the QR code too; the switch stays, to come back.
    final list = find.descendant(of: find.byType(HotspotScreen), matching: find.byType(Scrollable)).first;
    final fiveGhz = find.byKey(const Key('hotspot-five-ghz'));
    await tester.scrollUntilVisible(fiveGhz, 200, scrollable: list);
    expect(tester.widget<SwitchListTile>(fiveGhz).value, isTrue);
    await tester.tap(fiveGhz);
    await pumpABit();
    expect(h.starts, [true, false]);
    expect(state.connection.qrData, allOf(contains('ws=AndroidShare_1732'), isNot(contains('wb='))));
    expect(find.byKey(const Key('hotspot-band')), findsNothing);
    await tester.scrollUntilVisible(fiveGhz, 200, scrollable: list);
    expect(tester.widget<SwitchListTile>(fiveGhz).value, isFalse);
    await tester.tap(fiveGhz);
    await pumpABit();
    expect(h.starts, [true, false, true]);
    expect(state.connection.qrData, contains('ws=DIRECT-KQ-medXfer'));
    await tester.scrollUntilVisible(find.byKey(const Key('hotspot-stop')), 200, scrollable: list);
    await pumpABit();
    await tester.tap(find.byKey(const Key('hotspot-stop')));
    await tester.pumpAndSettle();
    expect(state.connection.myHotspot, isNull);
  });

  testWidgets("a device missing from the list: this one's address and PIN, no QR code", (tester) async {
    final core = _core();
    await _app(tester, core);
    await tester.tap(find.byKey(const Key('connect')));
    await tester.pumpAndSettle();
    await _reveal(tester, find.byKey(const Key('not-listed')));
    await tester.tap(find.byKey(const Key('not-listed')));
    await tester.pumpAndSettle();
    expect(find.text('Connexion par adresse'), findsOneWidget);
    expect(find.text('192.168.1.20:18887'), findsOneWidget);
    expect(find.text('054 461'), findsOneWidget);
    expect(find.byKey(const Key('my-qr')), findsNothing);
  });

  testWidgets('a PIN asked for, refused: the PIN no longer pairs', (tester) async {
    final core = _core()..on('pin_refuse', (_) => const FakeAnswer(replies: [CoreEvent('pin_refused')]));
    final (_, state) = await _app(tester, core);
    core.emit(const CoreEvent('pin_requested', data: {'pin': '123 456', 'expires': _expires, 'from': '192.168.1.40'}));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('refuse-pin')));
    await tester.pumpAndSettle();
    expect(core.calls.last.action, 'pin_refuse');
    expect(find.text('123 456'), findsNothing);
    expect(state.connection.askedPin, isNull);
    // The other device types the refused PIN: no "connection failed" for the user who refused.
    core.emit(const CoreEvent('pair_failed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('La connexion a échoué'), findsNothing);
  });

  testWidgets('the camera reads a link: paired by it', (tester) async {
    const link = 'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=192.168.1.30&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000';
    final core = _core()..on('pair_uri', (_) => const FakeAnswer());
    await _app(tester, core, scanner: const _Scanner(QrRead(link)));
    await tester.tap(find.byTooltip('Scanner un QR pour rejoindre'));
    await tester.pumpAndSettle();
    expect(core.calls.last.action, 'pair_uri');
    expect(core.calls.last.payload['uri'], link);
  });

  testWidgets('#442: the camera\'s PIN tab, from the home screen: the PIN window, then paired by it', (tester) async {
    final core = _core()..on('pair_pin', (_) => const FakeAnswer());
    await _app(tester, core, scanner: const _Scanner(QrTypePin()));
    await tester.tap(find.byTooltip('Scanner un QR pour rejoindre'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('pin-address')), '192.168.1.30');
    await tester.enterText(find.byKey(const Key('pin-field')), '054461');
    await tester.pump();
    await tester.tap(find.byKey(const Key('pin-ok')));
    await tester.pumpAndSettle();
    expect(core.calls.last.action, 'pair_pin');
    expect(core.calls.last.payload, {'target': '192.168.1.30', 'pin': '054461', 'trust': true});
  });

  testWidgets('#442: the camera\'s PIN tab, from Connect: the same window as « Taper un PIN »', (tester) async {
    final core = _core()..on('pair_pin', (_) => const FakeAnswer());
    await _app(tester, core, scanner: const _Scanner(QrTypePin()));
    // Three join tiles in a row: the test font, wider than Archivo, needs a wider screen.
    tester.view.physicalSize = const Size(1440, 2400);
    await tester.tap(find.byKey(const Key('connect')));
    await tester.pumpAndSettle();
    await _reveal(tester, find.byKey(const Key('scan-qr')));
    await tester.tap(find.byKey(const Key('scan-qr')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('pin-address')), '192.168.1.30');
    await tester.enterText(find.byKey(const Key('pin-field')), '054461');
    await tester.pump();
    await tester.tap(find.byKey(const Key('pin-ok')));
    await tester.pumpAndSettle();
    expect(core.calls.last.payload, {'target': '192.168.1.30', 'pin': '054461', 'trust': true});
  });

  testWidgets('#218: Wi-Fi off after the scan: said, the panel opened, then the same link joined', (tester) async {
    const link = 'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=10.46.56.232&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000&ws=AndroidShare_1732&wp=vvrtsy&wt=2';
    final core = _core()
      ..on('pair_uri', (_) => const FakeAnswer())
      ..on('set_network_info', (_) => const FakeAnswer());
    final h = _WifiOffHotspot();
    await _app(tester, core, hotspot: h, scanner: const _Scanner(QrRead(link)));
    await tester.tap(find.byTooltip('Scanner un QR pour rejoindre'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi-off')), findsOneWidget);
    expect(find.textContaining('AndroidShare_1732'), findsOneWidget);
    expect(core.calls.where((c) => c.action == 'pair_uri'), isEmpty);

    await tester.tap(find.byKey(const Key('wifi-turn-on')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi-off')), findsNothing);
    expect(h.log, ['join', 'panel', 'join']);
    expect(core.calls.last.action, 'pair_uri');
  });

  testWidgets('a desktop pastes a link that names a network: told to join it first', (tester) async {
    const link = 'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=10.46.56.232&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000&ws=AndroidShare_1732&wp=vvrtsy&wt=2';
    final core = _core()..on('pair_uri', (_) => const FakeAnswer());
    // The link dialog reads the clipboard first: empty here.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => call.method == 'Clipboard.getData' ? {'text': ''} : null);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _app(tester, core);
    await tester.tap(find.byTooltip('Scanner un QR pour rejoindre'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('link-field')), link);
    await tester.pump();
    await tester.tap(find.byKey(const Key('link-ok')));
    await tester.pumpAndSettle();
    expect(find.textContaining('AndroidShare_1732'), findsOneWidget);
    expect(find.textContaining('vvrtsy'), findsOneWidget);
    expect(core.calls.where((c) => c.action == 'pair_uri'), isEmpty);
    await tester.tap(find.byKey(const Key('join-wifi-ok')));
    await tester.pumpAndSettle();
    expect(core.calls.last.payload['uri'], link);
  });

  testWidgets('#343: leaving HotspotScreen while starting cancels the network and re-opening works cleanly', (tester) async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _SlowHotspot();
    final (_, state) = await _app(tester, core, hotspot: h);

    await tester.tap(find.byKey(const Key('connect')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('hotspot-start')));
    Future<void> pumpABit() async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    await pumpABit();
    expect(find.text('Préparation du réseau…'), findsOneWidget);
    expect(h.pendingStarts, hasLength(1));

    // Leave while start() is still pending: HotspotScreen closes and stop() runs at once.
    // ConnectScreen shows _HotspotCard's spinner while the cancelled start is settling, so pump instead of settling.
    await tester.tap(find.descendant(of: find.byType(HotspotScreen), matching: find.byType(BackButton)));
    await pumpABit();
    expect(find.byType(HotspotScreen), findsNothing);
    expect(h.log, contains('stop'));

    // Late answer from the cancelled start: torn down, no active hotspot, no error snackbar.
    h.pendingStarts.removeAt(0).complete(const HotspotInfo(ssid: 'DIRECT-OLD-medXfer', passphrase: 'old', security: 1, address: '192.168.49.1'));
    await tester.pumpAndSettle();
    expect(state.connection.myHotspot, isNull);
    expect(find.byType(SnackBar), findsNothing);

    // Re-open: starts a fresh network and shows its QR code.
    await tester.tap(find.byKey(const Key('hotspot-start')));
    await pumpABit();
    expect(h.pendingStarts, hasLength(1));
    h.pendingStarts.removeAt(0).complete(const HotspotInfo(ssid: 'DIRECT-NEW-medXfer', passphrase: 'new', security: 1, address: '192.168.49.1'));
    await pumpABit();
    expect(find.byKey(const Key('my-qr')), findsOneWidget);
    expect(state.connection.qrData, contains('ws=DIRECT-NEW-medXfer'));

    await tester.tap(find.descendant(of: find.byType(HotspotScreen), matching: find.byType(BackButton)));
    await tester.pumpAndSettle();
    expect(state.connection.myHotspot, isNull);
  });

  testWidgets('#364: timeout disconnection shows connection lost instead of peer disconnected', (tester) async {
    final core = _core();
    await _app(tester, core);

    core.emit(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': true}));
    await tester.pumpAndSettle();
    core.emit(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));
    await tester.pumpAndSettle();
    expect(find.text('Connexion perdue.'), findsOneWidget);
    expect(find.text("L'autre appareil s'est déconnecté."), findsNothing);

    core.emit(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': true}));
    await tester.pumpAndSettle();
    core.emit(const CoreEvent('disconnected', data: {'reason': 'peer requested disconnect'}));
    await tester.pumpAndSettle();
    expect(find.text("L'autre appareil s'est déconnecté."), findsOneWidget);

    core.emit(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': true}));
    await tester.pumpAndSettle();
    core.emit(const CoreEvent('disconnected', data: {'reason': 'user requested disconnect'}));
    await tester.pumpAndSettle();
    expect(find.text('Déconnecté.'), findsOneWidget);
  });

  testWidgets('#500: Android hotspot failure notices match real cause instead of always blaming system hotspot', (tester) async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _FailingHotspot();
    final (_, state) = await _app(tester, core, hotspot: h);

    h.error = PlatformException(code: 'location_off', message: 'failed:location_off');
    await state.connection.startHotspot();
    await tester.pump();
    expect(find.textContaining('localisation'), findsOneWidget);
    expect(find.textContaining('Coupez le point d\'accès du système'), findsNothing);

    h.error = PlatformException(code: 'incompatible_mode', message: 'failed:incompatible_mode');
    await state.connection.startHotspot();
    await tester.pump();
    expect(find.textContaining('déconnectez temporairement le Wi-Fi'), findsOneWidget);

    h.error = PlatformException(code: 'tethering_disallowed', message: 'failed:tethering_disallowed');
    await state.connection.startHotspot();
    await tester.pump();
    expect(find.textContaining('profil d\'appareil'), findsOneWidget);
    expect(state.connection.cannotCreate, isTrue);

    h.error = PlatformException(code: 'no_address', message: 'no_address');
    await state.connection.startHotspot();
    await tester.pump();
    expect(find.textContaining('adresse IP'), findsOneWidget);
    expect(find.textContaining('Coupez le point d\'accès du système'), findsNothing);

    h.error = PlatformException(code: 'hotspot', message: 'failed:no_channel');
    await state.connection.startHotspot();
    await tester.pump();
    expect(find.textContaining('failed:no_channel'), findsOneWidget);
    expect(find.textContaining('Coupez le point d\'accès du système'), findsNothing);
  });
}

class _FailingHotspot extends _Hotspot {
  PlatformException? error;

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async => throw error ?? PlatformException(code: 'hotspot', message: 'failed:generic');
}

class _SlowHotspot extends _Hotspot {
  final log = <String>[];
  final pendingStarts = <Completer<HotspotInfo>>[];

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) {
    log.add('start');
    final c = Completer<HotspotInfo>();
    pendingStarts.add(c);
    return c.future;
  }

  @override
  Future<void> stop() async => log.add('stop');
}
