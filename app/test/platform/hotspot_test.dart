import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/platform/hotspot.dart';

/// nmcli as Zorin answers it (probe WP-C.1), recording each call.
class _Nmcli {
  final calls = <String>[];
  bool hotspotFails = false;

  /// The hotspot connection active: up once started, until something else takes the device.
  bool up = false;

  Future<ProcessResult> call(String exe, List<String> args) async {
    final line = '$exe ${args.join(' ')}';
    calls.add(line);
    var out = '';
    var code = 0;
    if (line.contains('-f DEVICE,TYPE device')) out = 'enp0s25:ethernet\nwlo1:wifi\nlo:loopback\n';
    if (line.contains('connection show --active')) out = 'TECNO POP 7:wlo1\nlo:lo\n';
    if (line.contains('device wifi hotspot')) {
      if (hotspotFails) {
        code = 4;
      } else {
        up = true;
      }
    }
    if (line.contains('-f NAME connection show --active')) out = up ? 'medxfer-hotspot\nlo\n' : 'TECNO POP 7\nlo\n';
    if (line.contains('IP4.ADDRESS')) out = '10.42.0.1/24\n';
    return ProcessResult(0, code, out, code == 0 ? '' : 'Error: hotspot network creation took too long');
  }
}

void main() {
  test('WP-C.2: a desktop network says nothing of the device, a passphrase drawn each time', () {
    final a = drawNetwork(Random(1));
    final b = drawNetwork(Random(2));
    expect(a.ssid, matches(RegExp(r'^DIRECT-[A-Z]{2}-medXfer$')));
    expect(a.passphrase, hasLength(12));
    expect(a.passphrase, isNot(b.passphrase));
  });

  test('WP-C.2: Linux, NetworkManager at 2.4 GHz; the network it was on comes back at the stop', () async {
    final nm = _Nmcli();
    final h = LinuxHotspot(run: nm.call);
    expect((h.supported, h.canJoin, h.leavesWifi), (true, false, true));
    final info = await h.start();
    expect(info.address, '10.42.0.1');
    expect(info.security, 1);
    expect(info.net!.name, 'wlo1');
    expect(info.net!.addrs, ['10.42.0.1/24']);
    final up = nm.calls.singleWhere((c) => c.contains('device wifi hotspot'));
    expect(up, contains('ifname wlo1 con-name medxfer-hotspot ssid ${info.ssid} band bg password ${info.passphrase}'));
    nm.calls.clear();
    await h.stop();
    expect(nm.calls, [
      'nmcli connection down medxfer-hotspot',
      'nmcli connection delete medxfer-hotspot',
      'nmcli connection up TECNO POP 7',
    ]);
  });

  test('#219: Linux, the network is alive while its connection is active', () async {
    final nm = _Nmcli();
    final h = LinuxHotspot(run: nm.call);
    expect(await h.alive(), isFalse);
    await h.start();
    expect(await h.alive(), isTrue);
    nm.up = false; // the user picked another Wi-Fi: NetworkManager ended the hotspot
    expect(await h.alive(), isFalse);
  });

  test('WP-C.2: Linux, a network that does not come up says why, and leaves nothing', () async {
    final nm = _Nmcli()..hotspotFails = true;
    final h = LinuxHotspot(run: nm.call);
    await expectLater(h.start(), throwsA(isA<PlatformException>().having((e) => e.message, 'message', contains('took too long'))));
    expect(nm.calls.last, 'nmcli connection up TECNO POP 7');
    expect(nm.calls, contains('nmcli connection delete medxfer-hotspot'));
  });

  test('#343: Linux, stop while nmcli hotspot creation is in flight tears down the late hotspot', () async {
    final nm = _Nmcli();
    final hotspotDone = Completer<ProcessResult>();
    final calls = <String>[];
    final h = LinuxHotspot(run: (exe, args) {
      final line = '$exe ${args.join(' ')}';
      calls.add(line);
      if (line.contains('device wifi hotspot')) return hotspotDone.future;
      return nm.call(exe, args);
    });

    final starting = h.start();
    await Future<void>.delayed(Duration.zero);
    await h.stop();
    hotspotDone.complete(ProcessResult(0, 0, '', ''));
    await expectLater(starting, throwsA(isA<PlatformException>().having((e) => e.message, 'message', 'stopped')));
    expect(calls.last, 'nmcli connection up TECNO POP 7');
    expect(calls.where((c) => c == 'nmcli connection delete medxfer-hotspot').length, greaterThanOrEqualTo(2));
  });

  test('#381 M-24: Linux without NetworkManager: refused as the other adapters refuse, nothing thrown else', () async {
    Future<ProcessResult> missing(String exe, List<String> args) async => throw ProcessException(exe, args, 'No such file or directory', 2);
    final h = LinuxHotspot(run: missing);
    await expectLater(h.start(), throwsA(isA<PlatformException>().having((e) => e.message, 'message', contains('nmcli'))));
    expect(await h.alive(), isFalse);
    expect(await h.openWifiPanel(), isFalse);
    await h.stop();
  });

  group('WP-C.5: Windows', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('dev.medxfer.app/hotspot');
    final calls = <String>[];
    late Map<String, Object?> group;
    var alive = false;
    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return switch (call.method) { 'start' => group, 'alive' => alive, _ => null };
      });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    test('Windows serves the addresses: no server of ours, a stable network', () async {
      group = {'name': 'Connexion au réseau local* 2', 'index': 25, 'address': '192.168.137.1', 'prefix': 24, 'windowsDhcp': true, 'heldBy': '', 'sharingAddress': ''};
      final served = <String>[];
      final h = WindowsHotspot(addressServer: (server, prefix) async {
        served.add('${server.address}/$prefix');
        return () {};
      });
      final info = await h.start();
      expect(served, isEmpty);
      expect((info.address, info.dropsClients, info.addressHeldBy), ('192.168.137.1', false, null));
      expect(info.net!.addrs, ['192.168.137.1/24']);
    });

    test('#219: alive as the runner says it', () async {
      final h = WindowsHotspot(addressServer: (server, prefix) async => () {});
      alive = true;
      expect(await h.alive(), isTrue);
      alive = false;
      expect(await h.alive(), isFalse);
      expect(calls, ['alive', 'alive']);
    });

    test('its sharing taken by another card: our server, and the card named', () async {
      group = {'name': 'Connexion au réseau local* 2', 'index': 25, 'address': '169.254.121.148', 'prefix': 16, 'windowsDhcp': false, 'heldBy': 'Ethernet', 'sharingAddress': '192.168.137.1'};
      final served = <String>[];
      final h = WindowsHotspot(addressServer: (server, prefix) async {
        served.add('${server.address}/$prefix');
        return () => served.add('closed');
      });
      final info = await h.start();
      expect(served, ['169.254.121.148/16']);
      expect((info.dropsClients, info.addressHeldBy, info.sharingAddress), (true, 'Ethernet', '192.168.137.1'));
      await h.stop();
      expect(served.last, 'closed');
      expect(calls, ['start', 'stop']);
    });

    test('WP-D.3: joins another device\'s network itself, its band said; leaving goes back', () async {
      Object? asked;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'join') asked = call.arguments;
        return switch (call.method) {
          'join' => {'name': 'Wi-Fi', 'index': 12, 'address': '192.168.49.23', 'prefix': 24, 'frequency': 5745},
          _ => null,
        };
      });
      final h = WindowsHotspot(addressServer: (server, prefix) async => () {});
      expect(h.canJoin, isTrue);
      final info = await h.join('DIRECT-ab-Galaxy', 'K3PQ8Z2M', security: 1, band: WifiBand.ghz5);
      expect(asked, {'ssid': 'DIRECT-ab-Galaxy', 'passphrase': 'K3PQ8Z2M', 'security': 1, 'band': '5'});
      expect((info.address, info.band, info.net!.index), ('192.168.49.23', WifiBand.ghz5, 12));
      expect(info.net!.addrs, ['192.168.49.23/24']);
      await h.leave();
      expect(calls, ['join', 'leave']);
    });

    test('#423: rejoin reads what WifiJoin::Rejoin found', () async {
      final answers = <Object?>['joined', 'on', 'busy', 'user', 'gone', 'failed', null];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return answers.removeAt(0);
      });
      final h = WindowsHotspot(addressServer: (server, prefix) async => () {});
      expect([for (var i = 0; i < 7; i++) await h.rejoin()], [
        Rejoined.back,
        Rejoined.notYet,
        Rejoined.notYet,
        Rejoined.userElsewhere,
        Rejoined.gone,
        Rejoined.notYet,
        Rejoined.notYet,
      ]);
      expect(calls, List.filled(7, 'rejoin'));
    });

    test('#343: stop while Windows start is in flight stops a late result without starting DHCP', () async {
      final startGate = Completer<Map<String, Object?>>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'start') return startGate.future;
        return null;
      });
      var dhcpStarted = false;
      final h = WindowsHotspot(addressServer: (server, prefix) async {
        dhcpStarted = true;
        return () {};
      });

      final starting = h.start();
      await Future<void>.delayed(Duration.zero);
      await h.stop();
      expect(calls, ['start', 'stop']);

      startGate.complete({'name': 'Local Area Connection* 2', 'index': 25, 'address': '169.254.1.1', 'prefix': 16, 'windowsDhcp': false});
      await expectLater(starting, throwsA(isA<PlatformException>().having((e) => e.message, 'message', 'stopped')));
      expect(dhcpStarted, isFalse);
      expect(calls, ['start', 'stop', 'stop']);
    });
  });

  group('WP-D.4, #256: Android, the Wi-Fi Direct group at the band asked, else the local hotspot', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('test/android-hotspot');
    final calls = <String>[];
    var frequency = 5180;
    String? groupError;
    setUp(() {
      calls.clear();
      frequency = 5180;
      groupError = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.arguments == null ? call.method : '${call.method} ${call.arguments}');
        return switch (call.method) {
          'groupStart' when groupError != null => throw PlatformException(code: 'group', message: groupError),
          'groupStart' => {'ssid': 'DIRECT-KQ-medXfer', 'passphrase': 'secret', 'security': 1, 'frequency': frequency, 'address': '192.168.49.1'},
          'hotspotStart' => {'ssid': 'AndroidShare_1732', 'passphrase': 'secret', 'security': 2, 'address': '10.46.56.232'},
          'groupAlive' || 'hotspotAlive' => true,
          'otherWifi' => 2412, // its frequency, MHz
          _ => null,
        };
      });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    test('the group obtained at 5 GHz is kept; it is the one checked and stopped', () async {
      final h = AndroidHotspot(channel: channel);
      final info = await h.start();
      expect((info.ssid, info.security, info.address, info.band), ('DIRECT-KQ-medXfer', 1, '192.168.49.1', WifiBand.ghz5));
      expect(await h.alive(), isTrue);
      expect(await h.otherWifi(), 2412);
      await h.stop();
      expect(calls, ['groupStart {band: 5}', 'groupAlive', 'otherWifi', 'groupStop']);
    });

    test('#256: asked at 5 GHz, the group got 2.4 GHz: kept, not the local hotspot', () async {
      frequency = 2437;
      final h = AndroidHotspot(channel: channel);
      final info = await h.start();
      expect((info.ssid, info.band), ('DIRECT-KQ-medXfer', WifiBand.ghz24));
      expect(await h.alive(), isTrue);
      await h.stop();
      expect(calls, ['groupStart {band: 5}', 'groupAlive', 'groupStop']);
    });

    test('no group (Wi-Fi off, no Wi-Fi Direct, the radio busy): the local hotspot, checked and stopped', () async {
      groupError = 'wifi_off';
      final h = AndroidHotspot(channel: channel);
      final info = await h.start();
      expect((info.ssid, info.wifiOff), ('AndroidShare_1732', true)); // said: 2.4 GHz for want of Wi-Fi
      expect(await h.alive(), isTrue);
      expect(await h.otherWifi(), 0, reason: 'measured for the group only');
      await h.stop();
      expect(calls, ['groupStart {band: 5}', 'hotspotStart', 'hotspotAlive', 'hotspotStop']);
    });

    test('no group for another reason, or 2.4 GHz asked: not taken for Wi-Fi off', () async {
      groupError = 'busy';
      expect((await AndroidHotspot(channel: channel).start()).wifiOff, isFalse);
      groupError = 'wifi_off';
      expect((await AndroidHotspot(channel: channel).start(fiveGhz: false)).wifiOff, isFalse);
    });

    test('#256: asked at 2.4 GHz, the group at 2.4 GHz: the local hotspot dropped a phone whose screen was off', () async {
      frequency = 2412;
      final info = await AndroidHotspot(channel: channel).start(fiveGhz: false);
      expect((info.ssid, info.band), ('DIRECT-KQ-medXfer', WifiBand.ghz24));
      expect(calls, ['groupStart {band: 2}']);
    });

    test('the Wi-Fi panel opens with Wi-Fi on, to leave the other network', () async {
      await AndroidHotspot(channel: channel).openWifiPanel(always: true);
      expect(calls, ['openWifiPanel {always: true}']);
    });

    test('groupStart without an IPv4 address stops the group and falls back to LocalHotspot', () async {
      const noAddrChannel = MethodChannel('test/android-hotspot-no-addr');
      final log = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(noAddrChannel, (call) async {
        log.add(call.method);
        return switch (call.method) {
          'groupStart' => {'ssid': 'DIRECT-KQ-medXfer', 'passphrase': 'secret', 'security': 1, 'frequency': 5180, 'address': null},
          'hotspotStart' => {'ssid': 'AndroidShare_1732', 'passphrase': 'secret', 'security': 2, 'address': '10.46.56.232'},
          _ => null,
        };
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(noAddrChannel, null));
      final info = await AndroidHotspot(channel: noAddrChannel).start();
      expect((info.ssid, info.address), ('AndroidShare_1732', '10.46.56.232'));
      expect(log, ['groupStart', 'groupStop', 'hotspotStart']);
    });

    test('#343: stop while groupStart is in flight calls groupStop and never falls back to hotspotStart', () async {
      const cancelChannel = MethodChannel('test/android-hotspot-cancel-group');
      final log = <String>[];
      final groupGate = Completer<Map<Object?, Object?>>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(cancelChannel, (call) async {
        log.add(call.method);
        if (call.method == 'groupStart') return groupGate.future;
        if (call.method == 'groupStop' && !groupGate.isCompleted) {
          groupGate.completeError(PlatformException(code: 'group', message: 'stopped'));
        }
        return null;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(cancelChannel, null));

      final h = AndroidHotspot(channel: cancelChannel);
      final starting = h.start();
      final expectation = expectLater(starting, throwsA(isA<PlatformException>().having((e) => e.message, 'message', 'stopped')));
      await Future<void>.delayed(Duration.zero);
      await h.stop();
      await expectation;
      expect(log, ['groupStart', 'groupStop']);
    });

    test('#343: stop while groupStart resolves late tears down the group without falling back', () async {
      const lateChannel = MethodChannel('test/android-hotspot-late-group');
      final log = <String>[];
      final groupGate = Completer<Map<Object?, Object?>>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(lateChannel, (call) async {
        log.add(call.method);
        if (call.method == 'groupStart') return groupGate.future;
        return null;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(lateChannel, null));

      final h = AndroidHotspot(channel: lateChannel);
      final starting = h.start();
      await Future<void>.delayed(Duration.zero);
      await h.stop();
      groupGate.complete({'ssid': 'DIRECT-KQ-medXfer', 'passphrase': 'secret', 'security': 1, 'frequency': 5180, 'address': '192.168.49.1'});
      await expectLater(starting, throwsA(isA<PlatformException>().having((e) => e.message, 'message', 'stopped')));
      expect(log, ['groupStart', 'groupStop', 'groupStop']);
    });

    test('#343: stop while hotspotStart fallback is in flight calls hotspotStop and tears down a late result', () async {
      const fallbackChannel = MethodChannel('test/android-hotspot-cancel-local');
      final log = <String>[];
      final localGate = Completer<Map<Object?, Object?>>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(fallbackChannel, (call) async {
        log.add(call.method);
        return switch (call.method) {
          'groupStart' => throw PlatformException(code: 'group', message: 'wifi_off'),
          'hotspotStart' => localGate.future,
          _ => null,
        };
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(fallbackChannel, null));

      final h = AndroidHotspot(channel: fallbackChannel);
      final starting = h.start();
      await Future<void>.delayed(Duration.zero);
      await h.stop();
      localGate.complete({'ssid': 'AndroidShare_1732', 'passphrase': 'secret', 'security': 2, 'address': '10.46.56.232'});
      await expectLater(starting, throwsA(isA<PlatformException>().having((e) => e.message, 'message', 'stopped')));
      expect(log, ['groupStart', 'hotspotStart', 'hotspotStop', 'hotspotStop']);
    });

    test('#346: rejoin invokes hotspotRejoin on the platform channel and returns its answer', () async {
      const rejoinChannel = MethodChannel('test/android-hotspot-rejoin');
      final log = <String>[];
      var back = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(rejoinChannel, (call) async {
        log.add(call.method);
        if (call.method == 'hotspotRejoin') return back;
        return null;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(rejoinChannel, null));

      final h = AndroidHotspot(channel: rejoinChannel);
      expect(await h.rejoin(), Rejoined.back);
      back = false;
      expect(await h.rejoin(), Rejoined.notYet);
      expect(log, ['hotspotRejoin', 'hotspotRejoin']);
    });

    test('#500: preserves structured error codes from LocalHotspot fallback', () async {
      const errChannel = MethodChannel('test/android-hotspot-errors');
      String code = 'location_off';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(errChannel, (call) async {
        return switch (call.method) {
          'groupStart' => throw PlatformException(code: 'group', message: 'failed:error'),
          'hotspotStart' => throw PlatformException(code: code, message: 'failed:$code'),
          _ => null,
        };
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(errChannel, null));

      final h = AndroidHotspot(channel: errChannel);
      for (final c in ['location_off', 'incompatible_mode', 'tethering_disallowed']) {
        code = c;
        await expectLater(
          h.start(),
          throwsA(isA<PlatformException>().having((e) => e.code, 'code', c).having((e) => e.message, 'message', 'failed:$c')),
        );
      }
    });

    test('#500: missing local hotspot IPv4 throws structured no_address code', () async {
      const noAddrLocal = MethodChannel('test/android-hotspot-no-addr-local');
      final log = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(noAddrLocal, (call) async {
        log.add(call.method);
        return switch (call.method) {
          'groupStart' => throw PlatformException(code: 'group', message: 'failed:error'),
          'hotspotStart' => {'ssid': 'AndroidShare_1732', 'passphrase': 'secret', 'security': 2, 'address': null},
          _ => null,
        };
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(noAddrLocal, null));

      final h = AndroidHotspot(channel: noAddrLocal);
      await expectLater(
        h.start(),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'no_address').having((e) => e.message, 'message', 'no_address')),
      );
      expect(log, ['groupStart', 'hotspotStart', 'hotspotStop']);
    });
  });

  test('WP-D.4: the band of a frequency', () {
    expect([for (final mhz in [2412, 2484, 5180, 5825, 5955, 0, 60480]) WifiBand.of(mhz)], [
      WifiBand.ghz24,
      WifiBand.ghz24,
      WifiBand.ghz5,
      WifiBand.ghz5,
      WifiBand.ghz6,
      null,
      null,
    ]);
  });

  test('HotspotInfo reads what LocalHotspot.kt sends', () {
    final info = HotspotInfo.fromMap({
      'ssid': 'AndroidShare_1732',
      'passphrase': 'secret',
      'security': 2,
      'address': '10.46.56.232',
      'interfaces': ['wlan0=192.168.1.20', 'swlan0=10.46.56.232'],
    });
    expect(info.ssid, 'AndroidShare_1732');
    expect(info.passphrase, 'secret');
    expect(info.security, 2);
    expect(info.address, '10.46.56.232');
    expect(info.interfaces, ['wlan0=192.168.1.20', 'swlan0=10.46.56.232']);
  });

  test('HotspotInfo of a join: an address, no network secrets', () {
    final info = HotspotInfo.fromMap({'address': '10.46.56.91', 'interfaces': null});
    expect(info.ssid, isNull);
    expect(info.passphrase, isNull);
    expect(info.security, 0);
    expect(info.interfaces, isEmpty);
  });
}
