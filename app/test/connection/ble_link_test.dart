// The path by BLE between the radio and the core (WP-D.3): the radio and the core faked, the
// steps the link runs and what it does with their answers checked.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/connection/ble_link.dart';
import 'package:medxfer/connection/connection.dart';
import 'package:medxfer/core/core.dart';
import 'package:medxfer/core/fake_core.dart';
import 'package:medxfer/platform/ble.dart';
import 'package:medxfer/platform/hotspot.dart';

/// The radio: what it was asked to send, and the answers it gets.
class _Radio implements Ble {
  final _events = StreamController<BleEvent>.broadcast();
  final replies = <String, Uint8List>{};
  final disconnected = <String>[];
  final hang = <String>{}; // devices that never answer: out of reach, or an old address
  int drops = 0; // the next exchanges failing, as Android's do when the other goes out of reach
  String dropWhy = 'timeout';
  bool on = true, allowed = true, started = false;
  bool canAdvertise = true, advertising = false; // no peripheral role: Windows says no_advertiser
  int asked = 0; // the permission's system dialog
  WifiBands bands = (create: 3, join: 3);

  void add(BleEvent e) => _events.add(e);

  @override
  bool get supported => true;
  @override
  Future<bool> enabled() async => on;
  @override
  Future<bool> permission() async {
    asked++;
    return allowed;
  }

  @override
  Future<bool> granted() async => allowed;
  @override
  Future<bool> turnOn() async => on = true;
  @override
  Future<void> openSettings() async {}
  @override
  Future<void> start({bool advertise = true, bool scan = true}) async {
    if (advertise && !canAdvertise) throw PlatformException(code: 'no_advertiser');
    advertising = advertise;
    started = true;
  }
  Completer<void>? stopGate; // a stop the radio takes its time over
  bool replyFails = false; // the other gone before this device's reply

  @override
  Future<void> stop() async {
    if (stopGate case final g?) await g.future;
    started = false;
  }

  @override
  Stream<BleEvent> get events => _events.stream;
  @override
  Future<void> reply(String conn, Uint8List data) async {
    if (replyFails) throw PlatformException(code: 'ble', message: 'gone');
    replies[conn] = data;
  }
  @override
  Future<Uint8List> exchange(String device, Uint8List message) {
    if (drops > 0) {
      drops--;
      return Future.error(PlatformException(code: 'ble', message: dropWhy));
    }
    return hang.contains(device) ? Completer<Uint8List>().future : Future.value(Uint8List.fromList([...message, 0]));
  }

  @override
  Future<void> disconnect(String device) async => disconnected.add(device);

  final released = <String>[];
  @override
  Future<void> release(String device) async => released.add(device);
  @override
  Future<WifiBands> wifiBands() async => bands;
}

/// The phone's networks: the one it creates, the ones it joins.
class _Hotspot implements Hotspot {
  final starts = <bool>[];
  final joins = <String>[];
  PlatformException? startError; // the system refusing the network
  int wifiPanelOpens = 0;
  bool Function()? onOpenWifiPanel;

  @override
  bool get supported => true;
  @override
  bool get canJoin => true;
  @override
  bool get leavesWifi => false;
  @override
  Future<bool> permission() async => true;
  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async {
    starts.add(fiveGhz);
    if (startError case final e?) throw e;
    return fiveGhz
        ? const HotspotInfo(ssid: 'DIRECT-KQ-medXfer', passphrase: 'K3PQ8Z2MXA7D', security: 1, address: '192.168.49.1', band: WifiBand.ghz5)
        : const HotspotInfo(ssid: 'AndroidShare_1853', passphrase: 'vvrtsy12', security: 2, address: '10.34.109.23');
  }

  @override
  Future<void> stop() async {}
  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) async {
    joins.add('$ssid $band');
    return const HotspotInfo(address: '192.168.49.20');
  }

  @override
  Future<void> leave() async {}

  @override
  Future<Rejoined> rejoin() async => Rejoined.notYet;
  @override
  Future<int> joinedNetwork() async => 0;
  @override
  Future<bool> openWifiPanel({bool always = false}) async {
    wifiPanelOpens++;
    return onOpenWifiPanel?.call() ?? true;
  }
  @override
  Future<int> otherWifi() async => 0;
  @override
  Future<bool> alive() async => true;
  @override
  Future<bool> wifiOn() async => true;
}

/// Until [done], at most [within]: a timer of the code under test comes late on a busy machine
/// (the CI's, 23 November 2026: the third try came after the test's fixed 100 ms).
Future<void> _until(bool Function() done, {Duration within = const Duration(seconds: 2)}) async {
  final deadline = DateTime.now().add(within);
  while (!done() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await _settle();
  }
}

Future<void> _settle() async {
  for (var i = 0; i < 30; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

FakeAnswer _reply(String action, Map<String, Object?> data) => FakeAnswer(replies: [CoreEvent(action, data: data)]);

final _data = base64Encode([1, 2, 3]);

/// The steps of the core's ble_client a test scripts, by name; the others answer with data. [at]:
/// when each step was first asked.
void _client(FakeCore core, Map<String, Map<String, Object?>> steps, {Map<String, DateTime>? at}) => core.on('ble_client', (p) {
  at?.putIfAbsent('${p['step']}', DateTime.now);
  return _reply('ble_client', steps[p['step']] ?? {'data': _data});
});

void main() {
  late FakeCore core;
  late _Radio radio;
  late _Hotspot hotspot;
  late Connection connection;
  late BleLink link;
  setUpAll(() {
    BleLink.holdsHeardWithin = Duration.zero; // the tests' devices say at once whether they hold
    BleLink.recognizeJitter = Duration.zero;
    BleLink.touchRetryAfter = Duration.zero;
  });

  setUp(() {
    core = FakeCore()..on('set_network_info', (_) => const FakeAnswer());
    radio = _Radio();
    hotspot = _Hotspot();
    connection = Connection(core, hotspot: hotspot);
    link = BleLink(core, radio, connection);
  });
  tearDown(() async {
    await connection.stopHotspot();
    link.dispose();
    connection.dispose();
  });

  Iterable<Map<String, Object?>> steps(String action) => core.calls.where((c) => c.action == action).map((c) => c.payload);

  group('J8: a phone keeps its link with a computer', () {
    late bool waits;
    setUp(() => waits = BleLink.waitsForHolds);
    tearDown(() => BleLink.waitsForHolds = waits);

    test('the computer: a phone that holds is never connected to; its link recognized at once, then listed', () async {
      BleLink.waitsForHolds = true;
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
      });
      await link.start();
      radio.add(const BleSeen('46:90', -55, holds: true)); // its advertisement: it will connect
      await _settle();
      expect(steps('ble_client'), isEmpty, reason: 'its requests, unanswered 20 to 50 s when paired (17 November)');
      radio.add(const BleHeld('BluetoothLE#…-71:90', held: true)); // its link, another address
      await _settle();
      final hello = steps('ble_client').where((p) => p['step'] == 'hello').single;
      expect(hello['conn'], 'BluetoothLE#…-71:90');
      expect(link.devices.map((d) => (d.device, d.name)), [('BluetoothLE#…-71:90', 'medXfer-6e2a')]);
      expect(radio.disconnected, isEmpty);
      // Its advertisement, the old way's address, is still never connected to.
      radio.add(const BleSeen('46:90', -55, holds: true));
      await _settle();
      expect(steps('ble_client').where((p) => p['step'] == 'hello'), hasLength(1));
      // Its link gone: off the list.
      radio.add(const BleHeld('BluetoothLE#…-71:90', held: false));
      await _settle();
      expect(link.devices, isEmpty);
    });

    test('the computer: a device is not connected to before its scan response could say it holds', () async {
      BleLink.waitsForHolds = true;
      final heard = BleLink.holdsHeardWithin;
      BleLink.holdsHeardWithin = const Duration(milliseconds: 80);
      addTearDown(() => BleLink.holdsHeardWithin = heard);
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
      });
      await link.start();
      radio.add(const BleSeen('46:90', -55)); // the advertisement
      await _settle();
      radio.add(const BleSeen('46:90', -55, holds: true)); // its scan response, a moment after
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await _settle();
      expect(steps('ble_client'), isEmpty);
      // Another computer, which does not hold: recognized once the moment passed.
      radio.add(const BleSeen('55:dd', -60));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await _settle();
      expect(steps('ble_client').where((p) => p['step'] == 'hello').single['conn'], '55:dd');
    });

    test('the computer: the advertisement of a phone whose link came is left alone, without spinning', () async {
      BleLink.waitsForHolds = true;
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
      });
      await link.start();
      radio.add(const BleSeen('46:90', -55, holds: true));
      await _settle();
      radio.add(const BleHeld('conn-1', held: true));
      await _settle();
      final calls = core.calls.length;
      // Its advertisement keeps coming; the computer stays still (it froze, 18 November).
      for (var i = 0; i < 5; i++) {
        radio.add(const BleSeen('46:90', -55, holds: true));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(core.calls.length, calls);
      expect(steps('ble_client').where((p) => p['conn'] == '46:90'), isEmpty);
    });

    test('the computer: a phone that says it holds but whose link never comes is recognized the old way', () async {
      BleLink.waitsForHolds = true;
      final within = BleLink.holdWithin;
      BleLink.holdWithin = const Duration(milliseconds: 60);
      addTearDown(() => BleLink.holdWithin = within);
      final at = <String, DateTime>{};
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
      }, at: at);
      await link.start();
      final seen = DateTime.now();
      radio.add(const BleSeen('46:90', -55, holds: true));
      // Waited for up to 2 s: a shared CI machine is slow (#293).
      await _until(() => steps('ble_client').isNotEmpty);
      expect(steps('ble_client').where((p) => p['step'] == 'hello').single['conn'], '46:90');
      // Its link awaited first: no sooner than holdWithin, however slow the machine (#433).
      expect(at['hello']!.difference(seen), greaterThanOrEqualTo(BleLink.holdWithin));
    });

    test('the phone: the computer it recognized stays connected, held, and is never forgotten for silence', () async {
      BleLink.waitsForHolds = false;
      final old = BleLink.forgetAfter;
      BleLink.forgetAfter = const Duration(milliseconds: 50);
      addTearDown(() => BleLink.forgetAfter = old);
      _client(core, {
        'recognize': {'suffix': '4f2a', 'trusted': false},
      });
      await link.start();
      radio.add(const BleSeen('BC:A8', -50));
      await _settle();
      expect(radio.released, ['BC:A8']);
      radio.add(const BleHeld('BC:A8', held: true)); // subscribed to its calls
      await Future<void>.delayed(const Duration(milliseconds: 1200)); // past forgetAfter, unreported
      expect(link.devices.map((d) => d.name), ['medXfer-4f2a']);
      radio.add(const BleHeld('BC:A8', held: false));
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(link.devices, isEmpty);
    });

    test('the phone: the computer calls over the held link; it is answered as any device that connects', () async {
      BleLink.waitsForHolds = false;
      core.on('ble_server', (_) => _reply('ble_server', {'conn': 'held:BC:A8', 'data': _data}));
      await link.start();
      radio.add(BleMessage('held:BC:A8', Uint8List.fromList([1, 2])));
      await _settle();
      expect(steps('ble_server').single['conn'], 'held:BC:A8');
      expect(radio.replies['held:BC:A8'], isNotNull);
    });

    test('#414: the computer recovers a phone via fallback recognition after its held link drops', () async {
      BleLink.waitsForHolds = true;
      final within = BleLink.holdWithin;
      BleLink.holdWithin = const Duration(milliseconds: 60);
      addTearDown(() => BleLink.holdWithin = within);
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
      });
      await link.start();
      radio.add(const BleSeen('46:90', -55, holds: true));
      await _settle();
      radio.add(const BleHeld('conn-1', held: true));
      await _settle();
      expect(link.devices.map((d) => (d.device, d.name)), [('conn-1', 'medXfer-6e2a')]);

      // The phone's held link drops while its advertisement keeps coming.
      radio.add(const BleHeld('conn-1', held: false));
      await _settle();
      expect(link.devices, isEmpty);
      radio.add(const BleSeen('46:90', -55, holds: true));
      await _until(() => link.devices.isNotEmpty, within: const Duration(milliseconds: 500));
      expect(link.devices.map((d) => (d.device, d.name)), [('46:90', 'medXfer-6e2a')]);
    });

    test('#414: the computer re-lists a phone over a new held link without touching its advertisement', () async {
      BleLink.waitsForHolds = true;
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
      });
      await link.start();
      radio.add(const BleSeen('46:90', -55, holds: true));
      await _settle();
      radio.add(const BleHeld('conn-1', held: true));
      await _settle();
      radio.add(const BleHeld('conn-1', held: false));
      await _settle();
      expect(link.devices, isEmpty);

      // The phone reconnects its held link promptly: recognized on conn-2, 46:90 untouched.
      radio.add(const BleHeld('conn-2', held: true));
      await _settle();
      expect(link.devices.map((d) => (d.device, d.name)), [('conn-2', 'medXfer-6e2a')]);
      expect(steps('ble_client').where((p) => p['conn'] == '46:90'), isEmpty);
    });

    test('#414: the phone re-establishes a dropped held link when the computer keeps advertising', () async {
      BleLink.waitsForHolds = false;
      _client(core, {
        'recognize': {'suffix': '4f2a', 'trusted': false},
      });
      await link.start();
      radio.add(const BleSeen('BC:A8', -50));
      await _settle();
      radio.add(const BleHeld('BC:A8', held: true));
      await _settle();
      expect(steps('ble_client').where((p) => p['step'] == 'hello' && p['conn'] == 'BC:A8'), hasLength(1));

      // Link dropped, then the computer's next advertisement triggers a fresh recognition to re-hold.
      radio.add(const BleHeld('BC:A8', held: false));
      await _settle();
      radio.add(const BleSeen('BC:A8', -50));
      await _settle();
      expect(steps('ble_client').where((p) => p['step'] == 'hello' && p['conn'] == 'BC:A8'), hasLength(2));
    });
  });

  test('BLE-12: no permission, Bluetooth off: said; turned on, it runs', () async {
    radio.allowed = false;
    await link.start();
    expect((link.running, link.problem), (false, 'permission'));
    radio
      ..allowed = true
      ..on = false;
    await link.start();
    expect((link.running, link.problem), (false, 'bluetooth_off'));
    await link.turnOn();
    expect((link.running, link.problem, radio.started), (true, null, true));
  });

  test('D3: the connection screen opens: started without the permission dialog; it closes: stopped', () async {
    radio.allowed = false;
    await connection.openConnect();
    await _settle();
    expect((link.running, link.problem, radio.asked), (false, 'permission', 0)); // the screen gives the reason first
    radio.allowed = true;
    await link.start(); // the user's "Allow"
    expect((link.running, radio.asked), (true, 1));
    await connection.closeConnect();
    await _settle();
    expect((link.running, radio.started), (false, false));
    await connection.openConnect();
    await _settle();
    expect((link.running, radio.asked), (true, 1));
  });

  test('D3: paused while a session is open, started again after it', () async {
    await connection.openConnect();
    await _settle();
    expect(radio.started, isTrue);
    connection.take(const CoreEvent('paired', data: {'ip': '10.34.109.23', 'device_name': 'TECNO'}));
    await _settle();
    expect((radio.started, link.running, link.paused), (false, false, true));
    connection.take(const CoreEvent('disconnected', data: {'reason': 'peer requested disconnect'}));
    await _settle();
    expect((radio.started, link.running, link.paused), (true, true, false));
  });

  test('#381 M-22: a session that ends while BLE stops for it does not leave BLE paused for good', () async {
    await connection.openConnect();
    await _settle();
    expect(radio.started, isTrue);
    final gate = radio.stopGate = Completer<void>();
    connection.take(const CoreEvent('paired', data: {'ip': '10.34.109.23', 'device_name': 'TECNO'}));
    await _settle();
    connection.take(const CoreEvent('disconnected', data: {'reason': 'peer requested disconnect'}));
    await _settle();
    gate.complete();
    await _settle();
    expect((link.paused, link.running, radio.started), (false, true, true), reason: 'the screen still open: BLE looks again');
  });

  test('#381 M-22: a message whose reply the radio refuses fails quietly, and the next is served', () async {
    core.on('ble_server', (p) => _reply('ble_server', {'conn': p['conn'], 'data': base64Encode([7, 7])}));
    await link.start();
    radio.replyFails = true;
    radio.add(BleMessage('aa', Uint8List.fromList([1, 2])));
    await _settle();
    radio.replyFails = false;
    radio.add(BleMessage('bb', Uint8List.fromList([3])));
    await _settle();
    expect(radio.replies.keys, ['bb']);
    expect(link.running, isTrue);
  });

  test('#381 M-22: a network to join that the answer lacks fails the touch, never leaves it connecting', () async {
    _client(core, {
      'recognize': {'suffix': 'ab12', 'trusted': true, 'fingerprint': 'FPA', 'alias': 'Phone'},
      'reply': {'fingerprint': 'FPA', 'outcome': 1, 'band': 2},
    });
    await link.start();
    radio.add(const BleSeen('33:33', -40));
    await _settle();
    await link.connect(link.devices.single);
    expect(link.stage, BleStage.failed);
    expect(hotspot.joins, isEmpty);
  });

  test('#381 M-6: the alias given to a trusted device is not logged', () async {
    final printed = <String>[];
    final print = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add(message ?? '');
    addTearDown(() => debugPrint = print);
    _client(core, {
      'recognize': {'suffix': 'ab12', 'trusted': true, 'fingerprint': 'FPA', 'alias': 'Phone of Fatou'},
    });
    await link.start();
    radio.add(const BleSeen('33:33', -40));
    await _settle();
    expect(link.devices.single.name, 'Phone of Fatou');
    expect(printed.where((l) => l.startsWith('ble: 33:33 is')), isNotEmpty);
    expect(printed.where((l) => l.contains('Fatou')), isEmpty);
  });

  test('touched by an unknown device: the core answers each message, the phone creates its network at 5 GHz, the answer is read', () async {
    core.on(
      'ble_server',
      (p) => switch (p['step']) {
        'message' => _reply('ble_server', {
          'conn': 'aa',
          'request': {'fingerprint': 'FPB', 'trusted': false, 'create': 1, 'join': 3, 'outcome': 1, 'band': 2},
        }),
        'answer' => _reply('ble_server', {
          'conn': 'aa',
          'data': base64Encode([7, 7]),
        }),
        _ => const FakeAnswer(),
      },
    );
    await link.start();
    radio.add(BleMessage('aa', Uint8List.fromList([1, 2])));
    await _settle();
    final message = steps('ble_server').first;
    expect((message['data'], message['create'], message['join']), (base64Encode([1, 2]), 3, 3));
    expect(hotspot.starts, [true]);
    final answer = steps('ble_server').last;
    expect(answer['outcome'], 1);
    expect(answer['network'], {
      'ssid': 'DIRECT-KQ-medXfer',
      'passphrase': 'K3PQ8Z2MXA7D',
      'security': 1,
      'band': 2,
      'addrs': ['192.168.49.1'],
    });
    expect(radio.replies['aa'], [7, 7]);
  });

  test('devices seen: each recognized once; the same device under a new address replaces the old', () async {
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
    });
    await link.start();
    radio.add(const BleSeen('11:11', -60));
    await _settle();
    expect(link.devices.map((d) => (d.name, d.trusted)), [('medXfer-6e2a', false)]);
    radio.add(const BleSeen('22:22', -50));
    await _settle();
    expect(link.devices.map((d) => d.device), ['22:22']);
    expect(radio.released, ['11:11', '22:22']); // each recognition done with its connection (J8: a held one stays)
    expect(radio.disconnected, ['11:11']); // the old address closed
  });

  test('a device of mutual trust: its network joined at 5 GHz, then the session by P3', () async {
    _client(core, {
      'recognize': {'suffix': 'ab12', 'trusted': true, 'fingerprint': 'FPA', 'alias': 'Phone'},
      'reply': {
        'fingerprint': 'FPA',
        'outcome': 1,
        'band': 2,
        'network': {
          'ssid': 'DIRECT-KQ-medXfer',
          'passphrase': 'K3PQ8Z2MXA7D',
          'security': 1,
          'band': 2,
          'port': 18887,
          'addrs': ['192.168.49.1'],
        },
      },
    });
    core.on('pair', (_) => const FakeAnswer());
    await link.start();
    radio.add(const BleSeen('33:33', -40));
    await _settle();
    final phone = link.devices.single;
    expect((phone.name, phone.trusted), ('Phone', true));
    await link.connect(phone);
    expect(steps('ble_client').map((p) => p['step']), containsAllInOrder(['hello', 'recognize', 'trusted', 'reply']));
    expect(hotspot.joins, ['DIRECT-KQ-medXfer WifiBand.ghz5']);
    expect(steps('pair').single, {'ip': '192.168.49.1', 'port': 18887});
    expect(link.stage, BleStage.idle);
    // WP-D.6: each step's time, from the touch to the session.
    connection.take(const CoreEvent('paired', data: {'ip': '192.168.49.1', 'device_name': 'Phone'}));
    await _settle();
    expect(link.lastTimings.split(', ').map((m) => m.substring(0, m.lastIndexOf(' '))), ['touched', 'asking', 'confirming', 'connecting', 'joined ghz5', 'idle', 'session']);
  });

  test('an unknown device: its PIN typed; a wrong one is refused, said', () async {
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
      'pin_ready': {'ready': true},
      'pin_reply': {'refused': true},
    });
    await link.start();
    radio.add(const BleSeen('11:11', -60));
    await _settle();
    await link.connect(link.devices.single);
    expect(link.stage, BleStage.pinNeeded);
    await link.typePin('123 456');
    expect(steps('ble_client').firstWhere((p) => p['step'] == 'pin')['pin'], '123 456');
    expect((link.stage, link.failure), (BleStage.failed, 'refused'));
  });

  test('an unknown device that cannot create a network: this phone creates it, at the band given, and gives it', () async {
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
      'pin_ready': {'ready': true},
      'reply': {'fingerprint': 'FPB', 'outcome': 2, 'band': 1},
      'ack': {'done': true},
    });
    await link.start();
    radio.add(const BleSeen('11:11', -60));
    await _settle();
    await link.connect(link.devices.single);
    await link.typePin('123456');
    expect(hotspot.starts, [false]); // at 2.4 GHz: the other does not join 5 GHz
    final network = steps('ble_client').firstWhere((p) => p['step'] == 'network')['network'];
    expect(network, {
      'ssid': 'AndroidShare_1853',
      'passphrase': 'vvrtsy12',
      'security': 2,
      'band': 1,
      'addrs': ['10.34.109.23'],
    });
    // The other joins it, then connects (pair_ble): said meanwhile, until the session.
    expect((link.stage, link.target?.name), (BleStage.waiting, 'medXfer-6e2a'));
    connection.take(const CoreEvent('paired', data: {'ip': '10.34.109.20', 'device_name': 'medXfer-6e2a'}));
    await _settle();
    expect((link.stage, link.target), (BleStage.idle, null));
    expect(link.lastTimings, contains('waiting'));
  });

  test('this device gave its network, the other never connects: failed after joinWithin', () async {
    final within = BleLink.joinWithin;
    BleLink.joinWithin = const Duration(milliseconds: 50);
    addTearDown(() => BleLink.joinWithin = within);
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
      'pin_ready': {'ready': true},
      'reply': {'fingerprint': 'FPB', 'outcome': 2, 'band': 2},
      'ack': {'done': true},
    });
    await link.start();
    radio.add(const BleSeen('11:11', -60));
    await _settle();
    await link.connect(link.devices.single);
    await link.typePin('123456');
    expect(link.stage, BleStage.waiting);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect((link.stage, link.failure), (BleStage.failed, 'not_joined'));
  });

  test('a device the radio stops reporting leaves the list; one recognition at a time', () async {
    final old = BleLink.forgetAfter;
    BleLink.forgetAfter = const Duration(milliseconds: 50);
    addTearDown(() => BleLink.forgetAfter = old);
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
    });
    await link.start();
    radio
      ..add(const BleSeen('11:11', -60))
      ..add(const BleSeen('22:22', -60)); // the same moment: waits for the first
    await _settle();
    // One after the other, never two at once; the same device under its new address replaces
    // the old one.
    expect(steps('ble_client').map((p) => '${p['step']} ${p['conn']}'), ['hello 11:11', 'recognize 11:11', 'hello 22:22', 'recognize 22:22']);
    expect(link.devices.map((d) => d.device), ['22:22']);
    await Future<void>.delayed(const Duration(milliseconds: 1200)); // the check runs every second
    expect(link.devices, isEmpty);
    expect(radio.disconnected, containsAll(['11:11', '22:22']));
  });

  test('DISC-05: stopped, this device answers nothing, the platform keeping its service; the last reports are ignored', () async {
    core.on('ble_server', (_) => _reply('ble_server', {'conn': 'aa', 'data': _data}));
    radio
      ..add(BleMessage('aa', Uint8List.fromList([1])))
      ..add(const BleSeen('11:11', -60)); // delivered after the stop
    await _settle();
    expect(link.devices, isEmpty);
    expect(steps('ble_client'), isEmpty);
    expect(steps('ble_server'), isEmpty);
    expect(radio.replies, isEmpty);
  });

  test('a device being recognized by another waits servedQuiet before recognizing it in turn', () async {
    final quiet = BleLink.servedQuiet;
    BleLink.servedQuiet = const Duration(milliseconds: 80);
    addTearDown(() => BleLink.servedQuiet = quiet);
    core.on('ble_server', (_) => _reply('ble_server', {'conn': 'aa', 'data': _data}));
    final at = <String, DateTime>{};
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
    }, at: at);
    await link.start();
    final served = DateTime.now();
    radio.add(BleMessage('aa', Uint8List.fromList([1]))); // the other recognizes this one
    await _settle();
    radio.add(const BleSeen('11:11', -60));
    await _until(() => link.devices.any((d) => d.recognized));
    expect(link.devices.map((d) => d.name), ['medXfer-6e2a']);
    // Not while the other recognizes this one: no sooner than servedQuiet after its message,
    // however slow the machine (#433).
    expect(at['hello']!.difference(served), greaterThanOrEqualTo(BleLink.servedQuiet));
  });

  test('a recognition with no answer is given up: the next device has its turn, the first waits retryAfter', () async {
    final within = BleLink.recognizeWithin;
    BleLink.recognizeWithin = const Duration(milliseconds: 50);
    addTearDown(() => BleLink.recognizeWithin = within);
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
    });
    await link.start();
    radio.hang.add('old');
    radio.add(const BleSeen('old', -70)); // a phone's old address, no longer advertised
    await _settle();
    radio.add(const BleSeen('new', -50));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await _settle();
    expect(link.devices.map((d) => d.device), ['new']);
    expect(radio.disconnected, contains('old'));
    radio.add(const BleSeen('old', -70)); // seen again at once: not tried before retryAfter
    await _settle();
    expect(steps('ble_client').where((p) => p['step'] == 'hello' && p['conn'] == 'old'), hasLength(1));
  });

  test('a recognition with no answer from a device still advertising is tried again soon', () async {
    final within = BleLink.recognizeWithin;
    final soon = BleLink.retrySoonAfter;
    BleLink.recognizeWithin = const Duration(milliseconds: 50);
    BleLink.retrySoonAfter = const [Duration(milliseconds: 40), Duration(milliseconds: 80)];
    addTearDown(() {
      BleLink.recognizeWithin = within;
      BleLink.retrySoonAfter = soon;
    });
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
    });
    await link.start();
    radio.hang.add('11:11');
    radio.add(const BleSeen('11:11', -62));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    radio.add(const BleSeen('11:11', -62)); // its advertisements go on (every 2 s on Windows)
    await Future<void>.delayed(const Duration(milliseconds: 90)); // given up at 50 ms, tried at 90
    await _settle();
    expect(steps('ble_client').where((p) => p['step'] == 'hello' && p['conn'] == '11:11'), hasLength(2));
  });

  test('BLE-09: a network created for BLE that nobody joins is stopped after bleUnjoinedFor', () async {
    final old = Connection.bleUnjoinedFor;
    Connection.bleUnjoinedFor = const Duration(milliseconds: 60);
    addTearDown(() => Connection.bleUnjoinedFor = old);
    final net = await connection.networkForBle(fiveGhz: true);
    expect((net?.ssid, connection.myHotspot?.ssid), ('DIRECT-KQ-medXfer', 'DIRECT-KQ-medXfer'));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(connection.myHotspot, isNull);
    // Joined in time: kept.
    await connection.networkForBle(fiveGhz: true);
    connection.take(const CoreEvent('paired', data: {'ip': '192.168.49.20', 'device_name': 'PC'}));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(connection.myHotspot?.ssid, 'DIRECT-KQ-medXfer');
  });

  test('an adapter that cannot advertise: it scans, and touches the others', () async {
    radio.canAdvertise = false;
    _client(core, {
      'recognize': {'suffix': 'ab12', 'trusted': true, 'fingerprint': 'FPA', 'alias': 'Phone'},
    });
    await link.start();
    expect((link.running, link.scanOnly, link.problem, radio.advertising), (true, true, null, false));
    radio.add(const BleSeen('33:33', -40));
    await _settle();
    await link.connect(link.devices.single);
    expect(steps('ble_client').map((p) => p['step']), containsAllInOrder(['hello', 'recognize', 'trusted']));
    // Started again (the screen opened again): scanning only at once.
    await link.stop();
    await link.start();
    expect((link.running, radio.advertising), (true, false));
  });

  test('a computer whose system refused its network: the other device creates it, until one is created', () async {
    final notices = <ConnectionNotice>[];
    final sub = connection.notices.listen(notices.add);
    addTearDown(sub.cancel);
    // Busy (the system's hotspot on): it may be turned off, nothing remembered.
    hotspot.startError = PlatformException(code: 'busy', message: 'resource in use');
    await connection.startHotspot();
    expect(connection.cannotCreate, isFalse);
    hotspot.startError = PlatformException(code: 'refused', message: 'aborted without a reason');
    await connection.startHotspot();
    await _settle();
    expect(connection.cannotCreate, isTrue);
    expect([for (final n in notices.whereType<HotspotFailed>()) n.code], ['busy', 'refused']);
    _client(core, {
      'recognize': {'suffix': 'ab12', 'trusted': true, 'fingerprint': 'FPA', 'alias': 'Phone'},
    });
    await link.start();
    radio.add(const BleSeen('33:33', -40));
    await _settle();
    await link.connect(link.devices.single);
    final asked = steps('ble_client').firstWhere((p) => p['step'] == 'trusted');
    expect((asked['create'], asked['join']), (0, 3));
    // Created after all (a driver updated): announced again.
    hotspot.startError = null;
    await connection.startHotspot();
    expect(connection.cannotCreate, isFalse);
  });

  /// A device seen at [rssi] and recognized: of mutual trust, its network given at 5 GHz.
  Future<BleDevice> trustedAt(int rssi) async {
    _client(core, {
      'recognize': {'suffix': 'ab12', 'trusted': true, 'fingerprint': 'FPA', 'alias': 'PC'},
      'reply': {
        'fingerprint': 'FPA',
        'outcome': 1,
        'band': 2,
        'network': {
          'ssid': 'DIRECT-KQ-medXfer',
          'passphrase': 'K3PQ8Z2MXA7D',
          'security': 1,
          'band': 2,
          'port': 18887,
          'addrs': ['192.168.49.1'],
        },
      },
    });
    core.on('pair', (_) => const FakeAnswer());
    await link.start();
    radio.add(BleSeen('33:33', rssi));
    await _settle();
    return link.devices.single;
  }

  test('the edge of reach: a touch the radio drops runs again by itself, afresh', () async {
    final pc = await trustedAt(-88);
    radio.drops = 2; // the first try's hello, the second's trusted request
    await link.connect(pc);
    expect(steps('ble_client').where((p) => p['step'] == 'hello'), hasLength(4)); // the recognition, then 3 tries
    expect(radio.released, ['33:33']); // the recognition's
    expect(radio.disconnected.where((d) => d == '33:33'), hasLength(2)); // each try dropped
    expect(link.stage, BleStage.idle);
    expect(steps('pair').single, {'ip': '192.168.49.1', 'port': 18887});
    expect(link.lastTimings, contains('retry timeout'));
  });

  test('the edge of reach: still dropped after touchTries, "too far" when the signal is weak', () async {
    final pc = await trustedAt(-90);
    expect(pc.weak, isTrue);
    radio.drops = 99;
    await link.connect(pc);
    expect((link.stage, link.failure), (BleStage.failed, 'far'));
    expect(steps('ble_client').where((p) => p['step'] == 'hello'), hasLength(1 + BleLink.touchTries));
  });

  test('the radio fails with a good signal: its error said, the exchange may start again', () async {
    final pc = await trustedAt(-60);
    expect(pc.weak, isFalse);
    radio.drops = 99;
    await link.connect(pc);
    expect((link.stage, link.failure), (BleStage.failed, 'timeout'));
    radio.drops = 0;
    await link.connect(pc);
    expect(link.stage, BleStage.idle);
  });

  test('given up while it waits to run the touch again: not run again', () async {
    final pc = await trustedAt(-90);
    final wait = BleLink.touchRetryAfter;
    BleLink.touchRetryAfter = const Duration(milliseconds: 50);
    addTearDown(() => BleLink.touchRetryAfter = wait);
    radio.drops = 1;
    final touch = link.connect(pc);
    await _settle();
    link.reset();
    await touch;
    expect(steps('ble_client').where((p) => p['step'] == 'hello'), hasLength(2));
    expect((link.stage, link.target), (BleStage.idle, null));
  });

  test('a device at the edge of reach is kept forgetWeakAfter, for the list not to blink', () async {
    final (forget, weak) = (BleLink.forgetAfter, BleLink.forgetWeakAfter);
    BleLink.forgetAfter = const Duration(milliseconds: 50);
    BleLink.forgetWeakAfter = const Duration(milliseconds: 2500);
    addTearDown(() {
      BleLink.forgetAfter = forget;
      BleLink.forgetWeakAfter = weak;
    });
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
    });
    await link.start();
    radio.add(const BleSeen('11:11', -91));
    await _settle();
    await Future<void>.delayed(const Duration(milliseconds: 1200)); // past forgetAfter: still there
    expect(link.devices.map((d) => d.device), ['11:11']);
    await Future<void>.delayed(const Duration(milliseconds: 2400));
    expect(link.devices, isEmpty);
  });

  test('the edge of reach: a recognition the radio drops is tried again soon, by itself, then later', () async {
    final soon = BleLink.retrySoonAfter;
    BleLink.retrySoonAfter = const [Duration(milliseconds: 40), Duration(milliseconds: 80)];
    addTearDown(() => BleLink.retrySoonAfter = soon);
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
    });
    await link.start();
    radio
      ..drops = 3
      ..dropWhy = 'write_status:133'; // Android's, through two walls (8 November)
    radio.add(const BleSeen('11:11', -88)); // reported once: the tries again come without a report
    await _settle();
    Iterable<Map<String, Object?>> hellos() => steps('ble_client').where((p) => p['step'] == 'hello');
    expect(hellos(), hasLength(1));
    await _until(() => hellos().length >= 2);
    expect(hellos(), hasLength(2)); // after 40 ms
    await _until(() => hellos().length >= 3);
    expect(hellos(), hasLength(3)); // after 80 ms more
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await _settle();
    expect(hellos(), hasLength(3), reason: 'the third failure waits retryAfter');
    expect(link.devices, isEmpty);
  });

  test('Central-only PC (scanOnly): skips 8 s holdWithin wait and completes role inversion', () async {
    final waits = BleLink.waitsForHolds;
    final within = BleLink.holdWithin;
    BleLink.waitsForHolds = true;
    BleLink.holdWithin = const Duration(seconds: 8);
    addTearDown(() {
      BleLink.waitsForHolds = waits;
      BleLink.holdWithin = within;
    });
    radio.canAdvertise = false;
    radio.bands = (create: 1, join: 3);
    _client(core, {
      'recognize': {'suffix': '6e2a', 'trusted': false},
      'pin_ready': {'ready': true},
      'reply': {'fingerprint': 'FPB', 'outcome': 2, 'band': 1},
      'ack': {'done': true},
    });
    await link.start();
    expect(link.scanOnly, isTrue);
    radio.add(const BleSeen('46:90', -55, holds: true));
    await _settle();
    expect(link.devices.map((d) => d.name), ['medXfer-6e2a']);
    await link.connect(link.devices.single);
    await link.typePin('123456');
    expect(hotspot.starts, [false]);
    expect(link.stage, BleStage.waiting);
  });

  test('iOS capability profile (create=0, join=3): lets peer host 5 GHz and joins', () async {
    final waits = BleLink.waitsForHolds;
    BleLink.waitsForHolds = false;
    addTearDown(() => BleLink.waitsForHolds = waits);
    radio.bands = (create: 0, join: 3);
    _client(core, {
      'recognize': {'suffix': 'ab12', 'trusted': true, 'fingerprint': 'FPA', 'alias': 'Android'},
      'reply': {
        'fingerprint': 'FPA',
        'outcome': 1,
        'band': 2,
        'network': {
          'ssid': 'DIRECT-KQ-medXfer',
          'passphrase': 'K3PQ8Z2MXA7D',
          'security': 1,
          'band': 2,
          'port': 18887,
          'addrs': ['192.168.49.1'],
        },
      },
    });
    core.on('pair', (_) => const FakeAnswer());
    await link.start();
    radio.add(const BleSeen('33:33', -40));
    await _settle();
    await link.connect(link.devices.single);
    final trusted = steps('ble_client').firstWhere((p) => p['step'] == 'trusted');
    expect((trusted['create'], trusted['join']), (0, 3));
    expect(hotspot.joins, ['DIRECT-KQ-medXfer WifiBand.ghz5']);
    expect(steps('pair').single, {'ip': '192.168.49.1', 'port': 18887});
  });

  test('LAN + BLE race guard: active LAN connecting blocks BLE connect, hotspot creation, and BLE join', () async {
    core.on('pair', (_) => const FakeAnswer());
    _client(core, {
      'recognize': {'suffix': 'ab12', 'trusted': true, 'fingerprint': 'FPA', 'alias': 'Phone'},
    });
    await link.start();
    radio.add(const BleSeen('33:33', -40));
    await _settle();
    final peer = link.devices.single;

    await connection.pairWith(const NearbyDevice(name: 'Phone', ip: '192.168.1.30', port: 18887));
    expect(connection.connecting, '192.168.1.30');
    await link.connect(peer);
    expect(steps('ble_client').where((p) => p['step'] == 'trusted'), isEmpty);

    core.on(
      'ble_server',
      (p) => switch (p['step']) {
        'message' => _reply('ble_server', {
          'conn': 'aa',
          'request': {'fingerprint': 'FPB', 'trusted': true, 'create': 1, 'join': 3, 'outcome': 1, 'band': 2},
          'network': {'ssid': 'Net', 'passphrase': 'secret', 'security': 1, 'band': 2, 'port': 18887, 'addrs': ['192.168.49.1']},
        }),
        'answer' => _reply('ble_server', {'conn': 'aa', 'data': base64Encode([7])}),
        _ => const FakeAnswer(),
      },
    );
    radio.add(BleMessage('aa', Uint8List.fromList([1, 2])));
    await _settle();
    expect(hotspot.starts, isEmpty);
    expect(hotspot.joins, isEmpty);
    expect(steps('ble_server').last['outcome'], 3);
  });

  group('#344: Bluetooth radio turned off and back on while on the screen', () {
    test('#344: radio off switches to bluetooth_off and clears devices; radio on restarts BLE automatically', () async {
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
      });
      await link.start();
      radio.add(const BleSeen('11:11', -60));
      await _settle();
      expect(link.devices.map((d) => d.name), ['medXfer-6e2a']);

      radio
        ..on = false
        ..started = false
        ..add(const BleRadioState(enabled: false));
      await _settle();
      expect((link.running, link.problem), (false, 'bluetooth_off'));
      expect(link.devices, isEmpty);

      radio
        ..on = true
        ..add(const BleRadioState(enabled: true));
      await _settle();
      expect((link.running, link.problem, radio.started), (true, null, true));

      radio.add(const BleSeen('22:22', -55));
      await _settle();
      expect(link.devices.map((d) => d.name), ['medXfer-6e2a']);
    });

    test('#344: started while Bluetooth was already off restarts automatically when the radio turns on', () async {
      radio.on = false;
      await connection.openConnect();
      await _settle();
      expect((link.running, link.problem), (false, 'bluetooth_off'));

      radio
        ..on = true
        ..add(const BleRadioState(enabled: true));
      await _settle();
      expect((link.running, link.problem, radio.started), (true, null, true));
    });

    test('#344: radio on does not start BLE when stopped (DISC-05) or paused during a session (D3)', () async {
      // Stopped: never starts behind the user's back.
      radio
        ..on = false
        ..add(const BleRadioState(enabled: false));
      await _settle();
      radio
        ..on = true
        ..add(const BleRadioState(enabled: true));
      await _settle();
      expect((link.running, radio.started), (false, false));

      // Open then closed while Bluetooth is off: radio on later must not start BLE.
      radio.on = false;
      await connection.openConnect();
      await _settle();
      await connection.closeConnect();
      await _settle();
      radio
        ..on = true
        ..add(const BleRadioState(enabled: true));
      await _settle();
      expect((link.running, radio.started), (false, false));

      // Paused during a session: radio toggle must not restart BLE until the session ends.
      await connection.openConnect();
      await _settle();
      expect(link.running, isTrue);
      connection.take(const CoreEvent('paired', data: {'ip': '10.34.109.23', 'device_name': 'PC'}));
      await _settle();
      expect((link.running, link.paused), (false, true));
      radio
        ..on = false
        ..add(const BleRadioState(enabled: false));
      await _settle();
      radio
        ..on = true
        ..add(const BleRadioState(enabled: true));
      await _settle();
      expect((link.running, radio.started, link.paused), (false, false, true));
    });

    test('#344: ChannelBle decodes radio events from the platform channel', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const ch = MethodChannel('test/ble-radio');
      final channelBle = ChannelBle(channel: ch);
      final received = <BleEvent>[];
      final sub = channelBle.events.listen(received.add);
      addTearDown(sub.cancel);

      Future<void> send(Map<String, Object?> args) async {
        final call = const StandardMethodCodec().encodeMethodCall(MethodCall('event', args));
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(ch.name, call, (_) {});
      }

      await send({'event': 'radio', 'on': false});
      await send({'event': 'radio', 'on': true});
      await _settle();
      expect(received, hasLength(2));
      expect((received[0] as BleRadioState).enabled, isFalse);
      expect((received[1] as BleRadioState).enabled, isTrue);
    });
  });

  group('#366: Wi-Fi required before BLE pairing exchange, 5 GHz preferred', () {
    test('#366: touch with Wi-Fi off does not start BLE exchange or ask for a PIN', () async {
      radio.bands = (create: 1, join: 0);
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
        'pin_ready': {'ready': true},
      });
      await link.start();
      expect(link.wifiOff, isTrue);
      radio.add(const BleSeen('11:11', -60));
      await _settle();
      final peer = link.devices.single;
      await link.connect(peer);
      expect(steps('ble_client').where((p) => p['step'] == 'pin_wanted'), isEmpty);
      expect(link.stage, BleStage.wifiOff);
      expect(link.target, peer);
    });

    test('#366: connectWithWifiOn turns Wi-Fi on, resumes touch, and completes at 5 GHz', () async {
      radio.bands = (create: 1, join: 0);
      hotspot.onOpenWifiPanel = () {
        radio.bands = (create: 3, join: 3);
        return true;
      };
      _client(core, {
        'recognize': {'suffix': 'ab12', 'trusted': true, 'fingerprint': 'FPA', 'alias': 'Phone'},
        'reply': {
          'fingerprint': 'FPA',
          'outcome': 1,
          'band': 2,
          'network': {
            'ssid': 'DIRECT-KQ-medXfer',
            'passphrase': 'K3PQ8Z2MXA7D',
            'security': 1,
            'band': 2,
            'port': 18887,
            'addrs': ['192.168.49.1'],
          },
        },
      });
      core.on('pair', (_) => const FakeAnswer());
      await link.start();
      expect(link.wifiOff, isTrue);
      radio.add(const BleSeen('33:33', -40));
      await _settle();
      final peer = link.devices.single;

      await link.connect(peer);
      expect(link.stage, BleStage.wifiOff);
      expect(steps('ble_client').where((p) => p['step'] == 'trusted'), isEmpty);

      await link.connectWithWifiOn(peer);
      expect(hotspot.wifiPanelOpens, 1);
      expect(link.wifiOff, isFalse);
      final trusted = steps('ble_client').firstWhere((p) => p['step'] == 'trusted');
      expect((trusted['create'], trusted['join']), (3, 3));
      expect(hotspot.joins, ['DIRECT-KQ-medXfer WifiBand.ghz5']);
      expect(link.lastTimings, contains('joined ghz5'));
      expect(link.stage, BleStage.idle);
    });

    test('#366: connectWithWifiOn resets when Wi-Fi stays off; turnWifiOn refreshes wifiOff', () async {
      radio.bands = (create: 1, join: 0);
      hotspot.onOpenWifiPanel = () => false;
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
      });
      await link.start();
      radio.add(const BleSeen('11:11', -60));
      await _settle();
      final peer = link.devices.single;

      await link.connect(peer);
      expect(link.stage, BleStage.wifiOff);
      await link.connectWithWifiOn(peer);
      expect((link.stage, link.target, link.wifiOff), (BleStage.idle, null, true));
      expect(steps('ble_client').where((p) => p['step'] == 'pin_wanted'), isEmpty);

      hotspot.onOpenWifiPanel = () {
        radio.bands = (create: 3, join: 3);
        return true;
      };
      await link.turnWifiOn();
      expect(link.wifiOff, isFalse);
    });
  });

  group('#498: 3+ devices side by side', () {
    test('#498: continuous incoming BLE messages from multiple neighbors do not starve outbound recognition', () async {
      final quiet = BleLink.servedQuiet;
      BleLink.servedQuiet = const Duration(milliseconds: 80);
      addTearDown(() => BleLink.servedQuiet = quiet);
      core.on('ble_server', (p) => _reply('ble_server', {'conn': p['conn'], 'data': _data}));
      core.on(
        'ble_client',
        (p) => _reply('ble_client', switch (p['step']) {
          'recognize' => {'suffix': p['conn'] == '11:11' ? 'aaaa' : 'bbbb', 'trusted': false},
          _ => {'data': _data},
        }),
      );
      await link.start();
      radio
        ..add(BleMessage('aa', Uint8List.fromList([1])))
        ..add(const BleSeen('11:11', -58))
        ..add(const BleSeen('22:22', -62));
      // Simulate steady incoming chatter from other neighbors faster than servedQuiet.
      var n = 0;
      final chatter = Timer.periodic(const Duration(milliseconds: 30), (_) {
        radio.add(BleMessage('peer-${n++ % 3}', Uint8List.fromList([1])));
      });
      addTearDown(chatter.cancel);
      await _until(() => link.devices.length == 2, within: const Duration(milliseconds: 350));
      chatter.cancel();
      expect(link.devices.map((d) => d.name).toSet(), {'medXfer-aaaa', 'medXfer-bbbb'});
    });

    test('#498: fair scheduling recognizes untried neighbors before retrying a failing peer', () async {
      final quiet = BleLink.servedQuiet;
      final soon = BleLink.retrySoonAfter;
      BleLink.servedQuiet = const Duration(milliseconds: 60);
      BleLink.retrySoonAfter = const [Duration(milliseconds: 10), Duration(milliseconds: 20)];
      addTearDown(() {
        BleLink.servedQuiet = quiet;
        BleLink.retrySoonAfter = soon;
      });
      core.on('ble_server', (p) => _reply('ble_server', {'conn': p['conn'], 'data': _data}));
      final order = <String>[];
      core.on('ble_client', (p) {
        if (p['step'] == 'hello') order.add('${p['conn']}');
        return _reply('ble_client', switch (p['step']) {
          'recognize' => {'suffix': (p['conn'] as String).replaceAll(':', ''), 'trusted': false},
          _ => {'data': _data},
        });
      });
      await link.start();
      radio
        ..drops = 1
        ..dropWhy = 'write_status:133'
        ..add(const BleSeen('11:11', -55));
      await _settle();
      expect(order, ['11:11']);
      // Hold recognition briefly with servedQuiet so 22:22, 33:33, and a fresher ad from 11:11 queue together.
      radio
        ..add(BleMessage('aa', Uint8List.fromList([1])))
        ..add(const BleSeen('22:22', -60))
        ..add(const BleSeen('33:33', -62));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      radio.add(const BleSeen('11:11', -50)); // newer seenAt, but already failed once
      await _until(() => link.devices.length == 3, within: const Duration(milliseconds: 800));
      // Both untried peers (22:22 and 33:33) must get their turn before 11:11 is retried.
      expect(order.sublist(1, 3).toSet(), {'22:22', '33:33'});
      expect(order.last, '11:11');
    });

    test('#498: a device currently being recognized is not forgotten mid-exchange', () async {
      final oldForget = BleLink.forgetAfter;
      BleLink.forgetAfter = const Duration(milliseconds: 50);
      addTearDown(() => BleLink.forgetAfter = oldForget);
      final gate = Completer<Uint8List>();
      final gated = _GatedRadio(gate);
      final gatedLink = BleLink(core, gated, connection);
      addTearDown(gatedLink.dispose);
      _client(core, {
        'recognize': {'suffix': '6e2a', 'trusted': false},
      });
      await gatedLink.start();
      gated.add(const BleSeen('11:11', -60));
      await _settle();
      // Let the 1 s _forgetSilent timer fire past forgetAfter while exchange is still in flight.
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(gated.disconnected, isNot(contains('11:11')));
      gate.complete(Uint8List.fromList([1, 2, 3, 0]));
      await _settle();
      expect(gatedLink.devices.map((d) => d.name), ['medXfer-6e2a']);
    });

    test('#498: on a computer, one held phone does not block fallback recognition of a second advertising phone', () async {
      final waits = BleLink.waitsForHolds;
      final within = BleLink.holdWithin;
      BleLink.waitsForHolds = true;
      BleLink.holdWithin = const Duration(milliseconds: 60);
      addTearDown(() {
        BleLink.waitsForHolds = waits;
        BleLink.holdWithin = within;
      });
      core.on(
        'ble_client',
        (p) => _reply('ble_client', switch (p['step']) {
          'recognize' => {'suffix': p['conn'] == '22:22' ? 'bbbb' : 'aaaa', 'trusted': false},
          _ => {'data': _data},
        }),
      );
      await link.start();
      radio
        ..add(const BleSeen('11:11', -55, holds: true))
        ..add(const BleSeen('22:22', -58, holds: true));
      await _settle();
      // Only Phone 1 establishes a held link; Phone 2 stays advertising without holding.
      radio.add(const BleHeld('conn-1', held: true));
      await _settle();
      expect(link.devices.map((d) => d.name), ['medXfer-aaaa']);
      await _until(() => link.devices.length == 2, within: const Duration(milliseconds: 600));
      expect(link.devices.map((d) => d.name).toSet(), {'medXfer-aaaa', 'medXfer-bbbb'});
    });

    test('#498: on a computer, when both advertising phones establish held links, neither advertisement is touched', () async {
      final waits = BleLink.waitsForHolds;
      final within = BleLink.holdWithin;
      BleLink.waitsForHolds = true;
      BleLink.holdWithin = const Duration(milliseconds: 60);
      addTearDown(() {
        BleLink.waitsForHolds = waits;
        BleLink.holdWithin = within;
      });
      core.on(
        'ble_client',
        (p) => _reply('ble_client', switch (p['step']) {
          'recognize' => {'suffix': p['conn'] == 'conn-2' ? 'bbbb' : 'aaaa', 'trusted': false},
          _ => {'data': _data},
        }),
      );
      await link.start();
      radio
        ..add(const BleSeen('11:11', -55, holds: true))
        ..add(const BleSeen('22:22', -58, holds: true));
      await _settle();
      radio
        ..add(const BleHeld('conn-1', held: true))
        ..add(const BleHeld('conn-2', held: true));
      await _settle();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await _settle();
      expect(link.devices.map((d) => d.name).toSet(), {'medXfer-aaaa', 'medXfer-bbbb'});
      expect(steps('ble_client').where((p) => p['conn'] == '11:11' || p['conn'] == '22:22'), isEmpty);
    });
  });
}

class _GatedRadio extends _Radio {
  _GatedRadio(this.gate);
  final Completer<Uint8List> gate;

  @override
  Future<Uint8List> exchange(String device, Uint8List message) => gate.future;
}
