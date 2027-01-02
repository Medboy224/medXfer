// The connection model on the fake core: what it asks the core, and what it makes of the
// events (WP-B.2).
import 'dart:async';
import 'dart:io' show ProcessException, ProcessResult;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/connection/pair_link.dart';
import 'package:medxfer/platform/hotspot.dart';
import 'package:medxfer/platform/network.dart';
import 'package:medxfer/connection/connection.dart';
import 'package:medxfer/core/core.dart';
import 'package:medxfer/core/fake_core.dart';

const _expires = 1900000000; // 2030: never past in these tests

FakeCore _core() => FakeCore()
  ..on('set_discoverable', (_) => const FakeAnswer())
  ..on('pair_show', (p) => const FakeAnswer(replies: [
        CoreEvent('pair_show', data: {'uri': 'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=192.168.1.20&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires', 'expires': _expires, 'instance': 'medXfer-7810'}),
      ]))
  ..on('pair_pin_show', (_) => const FakeAnswer(replies: [
        CoreEvent('pair_pin_shown', data: {'pin': '054 461', 'expires': _expires, 'address': '192.168.1.20:18887', 'instance': 'medXfer-7810'}),
      ]))
  ..on('scan', (_) => const FakeAnswer(replies: [
        CoreEvent('peers_list', data: [
          {'device_name': 'medXfer-1A2B', 'host_ip': '192.168.1.30', 'port': 18887},
          {'device_name': 'medXfer-9F00', 'host_ip': '192.168.1.31', 'port': 18887, 'trusted_alias': 'Bureau'},
        ]),
      ]));

Future<void> _settle() => Future<void>.delayed(Duration.zero);

/// Waits until [done], 2 s at most: what runs on a timer, whatever the machine's load.
Future<void> _until(bool Function() done) async {
  final end = DateTime.now().add(const Duration(seconds: 2));
  while (!done() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Android as the model sees it: interfaces to give, a multicast lock.
class _AndroidNetwork implements NetworkInfo {
  final locks = <bool>[];
  final _changes = StreamController<void>.broadcast();

  void emitChange() => _changes.add(null);

  @override
  Future<List<NetInterface>?> interfaces() async => const [
        NetInterface(name: 'wlan0', index: 30, addrs: ['192.168.119.123/24']),
        NetInterface(name: 'swlan0', addrs: ['10.46.56.232/24']),
      ];

  @override
  Future<void> multicast(bool on) async => locks.add(on);

  @override
  Stream<void> get changes => _changes.stream;
}

/// Android's hotspot as the model sees it: what was asked, and what to answer.
class _FakeHotspot implements Hotspot {
  bool granted = true;
  bool joinFails = false;

  /// Wi-Fi off: the join refused (#218), until the panel turns it on if [panelTurnsOn].
  bool wifiOff = false;
  bool panelTurnsOn = true;

  /// The phone's Wi-Fi on another network beside its own (WP-D.4).
  bool other = false;

  /// A radio at 2.4 GHz only, as the TECNO BF6's (WP-D.4).
  bool only24 = false;

  /// Answers of [rejoin], one per call, then [Rejoined.notYet].
  final rejoins = <Rejoined>[];
  int joinedHandle = 643355824141;
  final log = <String>[];

  @override
  bool get canJoin => true;

  @override
  bool get leavesWifi => false;

  @override
  bool get supported => true;

  @override
  Future<bool> permission() async {
    log.add('permission');
    return granted;
  }

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async {
    log.add('start');
    // Android with Wi-Fi off: the local hotspot, at 2.4 GHz, said.
    return HotspotInfo(ssid: 'AndroidShare_1732', passphrase: 'vvrtsy', security: 2, address: '10.46.56.232', wifiOff: wifiOff && fiveGhz);
  }

  @override
  Future<void> stop() async => log.add('stop');

  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) async {
    log.add('join $ssid $passphrase $security');
    if (wifiOff) throw PlatformException(code: 'wifi_off', message: 'wifi_off');
    if (only24 && band == WifiBand.ghz5) throw PlatformException(code: 'no_band', message: 'no_band');
    if (joinFails) throw PlatformException(code: 'join', message: 'unavailable');
    return const HotspotInfo(address: '10.46.56.91');
  }

  @override
  Future<void> leave() async => log.add('leave');

  @override
  Future<Rejoined> rejoin() async {
    log.add('rejoin');
    return rejoins.isEmpty ? Rejoined.notYet : rejoins.removeAt(0);
  }

  @override
  Future<int> joinedNetwork() async => joinedHandle;

  @override
  Future<bool> openWifiPanel({bool always = false}) async {
    log.add('wifi panel');
    if (panelTurnsOn) wifiOff = false;
    return !wifiOff;
  }

  @override
  Future<bool> alive() async => true;

  @override
  Future<int> otherWifi() async => other ? 2412 : 0;

  @override
  Future<bool> wifiOn() async => true;
}

/// A desktop's network (WP-C.2 of the J6c plan): it creates one, never joins one itself.
class _DesktopHotspot implements Hotspot {
  final log = <String>[];

  /// The network stopped by the system (#219) when false.
  bool running = true;

  /// Starts that fail before one succeeds.
  int failingStarts = 0;

  /// The computer's Wi-Fi; turned on by [openWifiPanel].
  bool wifi = true;

  @override
  bool get supported => true;

  @override
  bool get canJoin => false;

  @override
  bool get leavesWifi => false;

  @override
  Future<bool> permission() async => true;

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async {
    log.add('start');
    if (failingStarts > 0) {
      failingStarts--;
      throw PlatformException(code: 'hotspot', message: 'the Wi-Fi Direct group was refused (aborted)');
    }
    running = true;
    return const HotspotInfo(
      ssid: 'DIRECT-AB-medXfer',
      passphrase: 'K7XQ2MPRT9ZD',
      security: 1,
      address: '192.168.137.1',
      net: NetInterface(name: 'Connexion au réseau local* 2', index: 23, addrs: ['192.168.137.1/24']),
    );
  }

  @override
  Future<void> stop() async => log.add('stop');

  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) async {
    log.add('join');
    return const HotspotInfo();
  }

  @override
  Future<void> leave() async => log.add('leave');

  @override
  Future<Rejoined> rejoin() async => Rejoined.notYet;

  @override
  Future<int> joinedNetwork() async => 0;

  @override
  Future<bool> openWifiPanel({bool always = false}) async {
    log.add('wifi on');
    return wifi = true;
  }

  @override
  Future<bool> alive() async => running;

  @override
  Future<int> otherWifi() async => 0;

  @override
  Future<bool> wifiOn() async => wifi;
}

List<Object?> _networkNames(FakeCore core) => [
      for (final c in core.calls)
        if (c.action == 'set_network_info') [for (final i in c.payload['interfaces']! as List) (i as Map)['name']],
    ];

void main() {
  test('opening Connect announces this device and looks around; the code is drawn on demand', () async {
    final core = _core();
    final c = Connection(core);
    await c.openConnect();
    // No QR code of the shared network: one scanned elsewhere would fail.
    expect(core.calls.map((x) => x.action), ['set_discoverable', 'scan']);
    expect(core.calls.first.payload, {'on': true});
    expect(c.invitation, isNull);
    // The access point's screen, or a device missing from the list, asks for it.
    await c.openCode();
    expect(core.calls.firstWhere((x) => x.action == 'pair_show').payload, {'trust': true});
    expect(c.invitation!.instance, 'medXfer-7810');
    expect(c.invitation!.expires, DateTime.fromMillisecondsSinceEpoch(_expires * 1000));
    expect(c.pin!.pin, '054 461');
    // Trusted first, under the name recorded here; the others under their generic name.
    expect(c.nearby.map((d) => (d.name, d.trusted, d.target)), [('Bureau', true, '192.168.1.31:18887'), ('medXfer-1A2B', false, '192.168.1.30:18887')]);
    expect(c.scanning, isFalse);

    await c.closeConnect();
    expect(core.calls.last.action, 'set_discoverable');
    expect(core.calls.last.payload, {'on': false});
    expect(c.invitation, isNull);
    expect(c.pin, isNull);
  });

  test('without "remember", the code and the pairings carry no trust offer', () async {
    final core = _core()..on('pair_uri', (_) => const FakeAnswer());
    final c = Connection(core);
    await c.openCode();
    core.calls.clear();
    await c.setRemember(false);
    expect(core.calls.map((x) => x.action), ['pair_show', 'pair_pin_show']);
    expect(core.calls.every((x) => x.payload.isEmpty), isTrue);
    await c.pairUri('  medxfer://v1/pair?fp=AAAA  ');
    expect(core.calls.last.payload, {'uri': 'medxfer://v1/pair?fp=AAAA'});
  });

  test('real test of 1 November: one attempt at a time, and a device that does not answer is said so', () async {
    final core = _core()
      ..on('scan', (_) => const FakeAnswer(replies: [
            CoreEvent('peers_list', data: [
              {'device_name': 'medXfer-2926', 'host_ip': '192.168.42.172', 'port': 18887},
            ]),
          ]))
      ..on('pair', (_) => const FakeAnswer()); // the core answers later, once its dial gave up
    final c = Connection(core);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.scan();
    final d = c.nearby.single;
    await c.pairWith(d);
    final id = 'ui-${core.calls.length}';
    expect(c.connecting, '192.168.42.172');
    await c.pairWith(d); // tapped again meanwhile: no second attempt
    expect(core.calls.where((x) => x.action == 'pair'), hasLength(1));

    c.take(CoreEvent('action_error', id: id, data: {
      'error': 'failed to pair with 192.168.42.172:18887: dial tcp4 192.168.42.172:18887: i/o timeout',
      'code': 'unreachable',
      'target': '192.168.42.172:18887',
    }));
    await _settle();
    expect(c.connecting, isNull);
    expect(notices.single, isA<PeerUnreachable>().having((n) => n.name, 'name', 'medXfer-2926'));
    await c.pairWith(d); // a new attempt is possible again
    expect(core.calls.where((x) => x.action == 'pair'), hasLength(2));
  });

  test('#263: unanswered on its first path, the device is tried on the next one; a path chosen is tried alone', () async {
    final core = _core()
      ..on('scan', (_) => const FakeAnswer(replies: [
            CoreEvent('peers_list', data: [
              {
                'device_name': 'medXfer-2926',
                'host_ip': '10.209.151.174',
                'port': 18887,
                'paths': [
                  {'ip': '10.209.151.174', 'kind': 'ethernet'}, // the phone's USB tethering
                  {'ip': '192.168.199.174', 'kind': 'wifi'},
                ],
              },
            ]),
          ]))
      ..on('pair', (_) => const FakeAnswer());
    final c = Connection(core);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.scan();
    final d = c.nearby.single;
    List<Object?> pairs() => [for (final x in core.calls.where((x) => x.action == 'pair')) x.payload['ip']];
    String lastId() => 'ui-${core.calls.length}';
    void unanswered(String ip, String id) => c.take(CoreEvent('action_error', id: id, data: {
          'error': 'failed to pair with $ip:18887: dial tcp4 $ip:18887: connect: no route to host',
          'code': 'unreachable',
          'target': '$ip:18887',
        }));

    await c.pairWith(d);
    unanswered('10.209.151.174', lastId());
    await _settle();
    expect(pairs(), ['10.209.151.174', '192.168.199.174']);
    expect(c.connecting, '192.168.199.174');
    expect(notices, isEmpty); // nothing said yet: the Wi-Fi is being tried
    // Unanswered there too: said, once.
    unanswered('192.168.199.174', lastId());
    await _settle();
    expect(pairs(), hasLength(2));
    expect(c.connecting, isNull);
    expect(notices.single, isA<PeerUnreachable>());

    // The cable chosen by the user: that path only.
    notices.clear();
    await c.pairWith(d.via(d.paths.first), only: true);
    unanswered('10.209.151.174', lastId());
    await _settle();
    expect(pairs(), hasLength(3));
    expect(notices.single, isA<PeerUnreachable>());
  });

  test('a device of the list asks for its PIN, which the user types', () async {
    final core = _core()
      ..on('pair', (_) => const FakeAnswer(broadcast: [CoreEvent('pin_needed', data: {'target': '192.168.1.30:18887'})]))
      ..on('pair_pin', (_) => const FakeAnswer(broadcast: [
            CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': false}),
          ]));
    final c = Connection(core);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.pairWith(const NearbyDevice(name: 'medXfer-1A2B', ip: '192.168.1.30', port: 18887));
    expect(core.calls.last.payload, {'ip': '192.168.1.30', 'port': 18887, 'trust': true});
    await _settle();
    expect(c.pinNeeded, '192.168.1.30:18887');

    await c.pairPin(c.pinNeeded!, '054461');
    expect(core.calls.last.action, 'pair_pin');
    expect(core.calls.last.payload, {'target': '192.168.1.30:18887', 'pin': '054461', 'trust': true});
    expect(c.pinNeeded, isNull);
    await _settle();
    expect(c.session!.name, 'Pixel 8');
    expect(c.session!.fingerprint, 'BDIT-4HBW');
    expect(notices.single, isA<Paired>());

    // The second paired (pair_accept) brings the name only: the key stays.
    c.take(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8 Pro'}));
    expect(c.session!.name, 'Pixel 8 Pro');
    expect(c.session!.fingerprint, 'BDIT-4HBW');
    expect(notices, hasLength(1));
  });

  test("J6c: the session coming back is kept, whatever status says in the core's grace period", () async {
    final c = Connection(FakeCore());
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
    c.take(const CoreEvent('reconnecting', data: {'message': '…'}));
    // set_network_info, when the network comes back, answers a status: not paired yet.
    c.take(const CoreEvent('status', data: {'paired': false}));
    expect(c.session?.name, 'PC', reason: 'dropped, the foreground service went, and Android cut the network');
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
    expect(c.reconnecting, isFalse);
    // Outside a reconnection, status still says the truth.
    c.take(const CoreEvent('status', data: {'paired': false}));
    expect(c.session, isNull);
  });

  test('a disconnection says who left', () async {
    final c = Connection(FakeCore());
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    c.take(const CoreEvent('paired', data: {'ip': '10.0.0.2', 'device_name': 'PC'}));
    c.take(const CoreEvent('reconnecting', data: {'message': '…'}));
    expect(c.reconnecting, isTrue);
    c.take(const CoreEvent('disconnected', data: {'reason': 'peer requested disconnect'}));
    expect(c.session, isNull);
    expect(c.reconnecting, isFalse);
    c.take(const CoreEvent('paired', data: {'ip': '10.0.0.2', 'device_name': 'PC'}));
    c.take(const CoreEvent('disconnected', data: {'reason': 'user requested disconnect'}));
    // Without a session, a disconnection says nothing.
    c.take(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));
    await _settle();
    expect(notices.whereType<Disconnected>().map((d) => (d.byPeer, d.timedOut)), [(true, false), (false, false)]);
  });

  test('#364: a timed-out disconnection is not attributed to the peer', () async {
    final c = Connection(FakeCore());
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    c.take(const CoreEvent('paired', data: {'ip': '10.0.0.2', 'device_name': 'PC'}));
    c.take(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));
    await _settle();
    final d = notices.whereType<Disconnected>().single;
    expect(d.byPeer, isFalse);
    expect(d.timedOut, isTrue);
  });

  test('the status gives the session after a restart of the interface', () {
    final c = Connection(FakeCore());
    c.take(const CoreEvent('status', data: {'paired': true, 'paired_device': 'PC', 'paired_ip': '10.0.0.2'}));
    expect(c.session!.name, 'PC');
    c.take(const CoreEvent('status', data: {'paired': false}));
    expect(c.session, isNull);
  });

  test('mutual trust: offered, answered, established', () async {
    final core = FakeCore()
      ..on('trust_answer', (_) => const FakeAnswer())
      ..on('trust_list', (_) => const FakeAnswer(replies: [
            CoreEvent('trusted_devices', data: {
              'devices': [
                {'fingerprint': 'BDIT4HBWIMJS', 'short': 'BDIT-4HBW', 'alias': 'Pixel 8', 'last_address': '192.168.1.30'},
              ],
            }),
          ]));
    final c = Connection(core);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    c.take(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'mutual': false}));
    c.take(const CoreEvent('trust_offered', data: {'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'timeout_s': 60}));
    expect(c.trustOffer!.fingerprint, 'BDIT-4HBW');
    expect(c.trustOffer!.deadline.isAfter(DateTime.now().add(const Duration(seconds: 50))), isTrue);
    await c.answerTrust(true);
    expect(core.calls.last.payload, {'accept': true});
    expect(c.trustOffer, isNull);

    c.take(const CoreEvent('trust_established', data: {'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW'}));
    expect(c.session!.mutual, isTrue);
    await _settle();
    expect(core.calls.last.action, 'trust_list');
    expect(c.trusted.single.alias, 'Pixel 8');
    expect(c.trusted.single.lastAddress, '192.168.1.30');

    c.take(const CoreEvent('trust_declined', data: {'reason': 'no_answer'}));
    c.take(const CoreEvent('trust_incomplete', data: {'device_name': 'Bureau', 'side': 'local'}));
    await _settle();
    expect(notices.whereType<TrustEstablished>().single.name, 'Pixel 8');
    expect(notices.whereType<TrustDeclined>().single.noAnswer, isTrue);
    expect(notices.whereType<TrustIncomplete>().single.local, isTrue);
  });

  test('#447: trust offered from here waits for the answer; it ends with the answer, the session, or a refusal', () async {
    final core = FakeCore()..on('trust_offer', (_) => const FakeAnswer());
    final c = Connection(core);
    c.take(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': false}));
    expect(c.trustPending, isFalse);
    await c.offerTrust();
    expect(c.trustPending, isTrue);
    // The peer's own pair_accept, inside the session: the offer still waits.
    c.take(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8'}));
    expect(c.trustPending, isTrue);
    c.take(const CoreEvent('trust_established', data: {'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW'}));
    expect((c.trustPending, c.session!.mutual), (false, true));

    for (final end in const [
      CoreEvent('trust_declined', data: {'reason': 'declined'}),
      CoreEvent('trust_declined', data: {'reason': 'no_answer'}),
      // The session started again: its negotiation is new, the offer gone with the old one.
      CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': false}),
      CoreEvent('disconnected', data: {'reason': 'user requested disconnect'}),
    ]) {
      c.take(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': false}));
      await c.offerTrust();
      expect(c.trustPending, isTrue, reason: end.name);
      c.take(end);
      expect(c.trustPending, isFalse, reason: '${end.name} ${end.map}');
    }

    // Refused by the core (no session there any more): nothing waits.
    core.on('trust_offer', (_) => const FakeAnswer(ok: false, replies: [CoreEvent('action_error', data: {'error': 'not paired with any device'})]));
    c.take(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': false}));
    await c.offerTrust();
    expect(c.trustPending, isFalse);
  });

  test('a known device with another key: refused, and said (ID-05)', () async {
    final core = FakeCore()
      ..on('pair', (_) => const FakeAnswer(
            ok: false,
            error: 'failed',
            replies: [CoreEvent('action_error', data: {'error': "failed to pair with 192.168.1.30:18887: REFUSED: 192.168.1.30 is the address of 'Bureau'"})],
          ));
    final c = Connection(core);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.pairWith(const NearbyDevice(name: 'Bureau', ip: '192.168.1.30', port: 18887));
    // Late, and before the id was known: still shown.
    c.take(const CoreEvent('action_error', id: 'elsewhere', data: {'error': 'REFUSED: again'}));
    // Someone else's error: not this model's to show.
    c.take(const CoreEvent('action_error', id: 'elsewhere', data: {'error': 'disk full'}));
    await _settle();
    expect(notices.map((n) => n is KeyChanged ? n.message : '$n'), ["192.168.1.30 is the address of 'Bureau'", 'again']);
  });

  test('a PIN asked for by another device, then read out (PAIR-11)', () {
    final c = Connection(FakeCore());
    c.take(const CoreEvent('pin_requested', data: {'pin': '123 456', 'expires': _expires, 'from': '192.168.1.40', 'instance': 'medXfer-7810'}));
    expect(c.askedPin!.pin, '123 456');
    expect(c.askedPin!.from, '192.168.1.40');
    c.dismissAskedPin();
    expect(c.askedPin, isNull);
    c.take(const CoreEvent('pin_requested', data: {'pin': '', 'stopped': true}));
    expect(c.askedPin!.stopped, isTrue);
  });

  test('the trusted devices: rename and forget by fingerprint', () async {
    final core = FakeCore()
      ..on('trust_rename', (_) => const FakeAnswer())
      ..on('trust_forget', (_) => const FakeAnswer());
    final c = Connection(core);
    const d = TrustedDevice(fingerprint: 'BDIT4HBWIMJS', short: 'BDIT-4HBW', alias: 'Pixel 8');
    await c.rename(d, ' Téléphone de Awa ');
    expect(core.calls.last.payload, {'fingerprint': 'BDIT4HBWIMJS', 'name': 'Téléphone de Awa'});
    await c.forget(d);
    expect(core.calls.last.payload, {'fingerprint': 'BDIT4HBWIMJS'});
  });

  test('Android: the core gets the interfaces, and multicast is let in while Connect is open', () async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final net = _AndroidNetwork();
    final c = Connection(core, network: net);
    await c.openConnect();
    expect(core.calls.first.action, 'set_network_info');
    expect(core.calls.first.payload, {
      'interfaces': [
        {'name': 'wlan0', 'index': 30, 'addrs': ['192.168.119.123/24']},
        {'name': 'swlan0', 'addrs': ['10.46.56.232/24']},
      ],
    });
    expect(net.locks, [true]);
    await c.closeConnect();
    expect(net.locks, [true, false]);
  });

  testWidgets('a scan that never answers stops showing as running', (tester) async {
    final core = FakeCore()..on('scan', (_) => const FakeAnswer());
    final c = Connection(core);
    await c.scan();
    expect(c.scanning, isTrue);
    await tester.pump(Connection.scanLimit);
    expect(c.scanning, isFalse);
    c.dispose();
  });

  test("this device's access point: only its interface for the core, the network in the QR code", () async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    await c.openConnect();
    core.calls.clear();
    await c.startHotspot();
    expect(h.log, ['permission', 'start']);
    expect(c.myHotspot!.ssid, 'AndroidShare_1732');
    expect(_networkNames(core), [['swlan0']]);
    // The access point's screen draws the code once the access point exists (HotspotScreen).
    await c.openCode();
    expect(core.calls.map((x) => x.action), ['set_network_info', 'pair_show', 'pair_pin_show']);
    final link = PairLink.parse(c.qrData!)!;
    expect(link.network!.ssid, 'AndroidShare_1732');
    expect(link.network!.passphrase, 'vvrtsy');
    expect(link.network!.security, 2);

    // Nobody joined: closing Connect stops it, and the core gets every interface back.
    await c.closeConnect();
    expect(h.log.last, 'stop');
    expect(c.myHotspot, isNull);
    expect(_networkNames(core).last, ['wlan0', 'swlan0']);
  });

  test('an access point that carries the session stays until the session ends', () async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    await c.openConnect();
    await c.startHotspot();
    c.take(const CoreEvent('paired', data: {'ip': '10.46.56.91', 'device_name': 'PC'}));
    await c.closeConnect();
    expect(h.log, isNot(contains('stop')));
    c.take(const CoreEvent('disconnected', data: {'reason': 'peer requested disconnect'}));
    await _settle();
    await _settle();
    expect(h.log.last, 'stop');
  });

  test('a network that serves a browser share stays: Connect closed, a session ended; released after (J7)', () async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    var sharing = true;
    c.hotspotInUse = () => sharing;
    await c.openConnect();
    await c.startHotspot();
    await c.closeConnect(); // real test of 10 November 2026: the network went with Connect
    expect(h.log, isNot(contains('stop')));
    c.take(const CoreEvent('paired', data: {'ip': '192.168.49.174', 'device_name': 'PC'}));
    c.take(const CoreEvent('disconnected', data: {'reason': 'peer requested disconnect'}));
    await _settle();
    await _settle();
    expect(h.log, isNot(contains('stop')), reason: 'a medXfer session ended, the browser share goes on');
    await c.releaseHotspot();
    expect(h.log, isNot(contains('stop')), reason: 'still sharing');
    sharing = false;
    await c.releaseHotspot();
    expect(h.log.last, 'stop');
    expect(c.myHotspot, isNull);
    c.dispose();
  });

  test('a session lost, not left: this device\'s network waits rejoinFor for the other to come back', () async {
    final old = Connection.rejoinFor;
    Connection.rejoinFor = const Duration(milliseconds: 80);
    addTearDown(() => Connection.rejoinFor = old);
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    addTearDown(c.dispose);
    await c.startHotspot();
    c.take(const CoreEvent('paired', data: {'ip': '10.46.56.91', 'device_name': 'TECNO'}));
    c.take(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));
    await _settle();
    expect(h.log, isNot(contains('stop')), reason: 'the other joins it again, then the session comes back (real test)');
    c.take(const CoreEvent('paired', data: {'ip': '10.46.56.91', 'device_name': 'TECNO'})); // it came back
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(h.log, isNot(contains('stop')));
    c.take(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));
    await Future<void>.delayed(const Duration(milliseconds: 120)); // and this time it does not
    expect(h.log.last, 'stop');
    expect(c.myHotspot, isNull);
  });

  test('no permission, no access point: said, nothing started', () async {
    final h = _FakeHotspot()..granted = false;
    final c = Connection(_core(), hotspot: h);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.startHotspot();
    await _settle();
    expect(h.log, ['permission']);
    expect(c.myHotspot, isNull);
    expect((notices.single as HotspotFailed).permission, isTrue);
  });

  test('a link with a network: joined first, then paired; left when the session ends', () async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    final uri = PairLink.withNetwork('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=10.46.56.232&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000',
        const LinkNetwork(ssid: 'AndroidShare_1732', passphrase: 'vvrtsy', security: 2));
    await c.pairLink(PairLink.parse(uri)!);
    expect(h.log, ['permission', 'join AndroidShare_1732 vvrtsy 2']);
    expect(core.calls.map((x) => x.action), ['set_network_info', 'pair_uri']);
    expect(core.calls.last.payload['uri'], uri);
    c.take(const CoreEvent('paired', data: {'ip': '10.46.56.232', 'device_name': 'Galaxy'}));
    c.take(const CoreEvent('disconnected', data: {'reason': 'user requested disconnect'}));
    await _settle();
    expect(h.log.last, 'leave');
  });

  test('a network that cannot be joined: said, and no pairing tried', () async {
    final core = _core()..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot()..joinFails = true;
    final c = Connection(core, hotspot: h);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=10.46.56.232&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000&ws=Net&wp=x')!);
    await _settle();
    expect((notices.single as JoinFailed).ssid, 'Net');
    expect(core.calls.where((x) => x.action == 'pair_uri'), isEmpty);
  });

  test('WP-D.4: a 5 GHz network and a radio at 2.4 GHz only: said at once, with the band', () async {
    final core = _core()..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot()..only24 = true;
    final c = Connection(core, hotspot: h);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=10.46.56.232&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000&ws=DIRECT-ZA-medXfer&wp=x&wt=1&wb=5')!);
    await _settle();
    expect((notices.single as JoinBandMissing).band, WifiBand.ghz5);
    expect(core.calls.where((x) => x.action == 'pair_uri'), isEmpty);
    // The other device made it again at 2.4 GHz: the new QR code joins.
    notices.clear();
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=10.46.56.232&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000&ws=AndroidShare_1853&wp=x&wt=2&wb=2')!);
    await _settle();
    expect(notices, isEmpty);
    expect(core.calls.where((x) => x.action == 'pair_uri'), hasLength(1));
  });

  test('#218: Wi-Fi off, said as such; turned on in the panel, the same link joined without a new scan', () async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot()..wifiOff = true;
    final c = Connection(core, hotspot: h);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    final link = PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=10.46.56.232&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000&ws=Net&wp=x')!;
    await c.pairLink(link);
    await _settle();
    expect(notices.single, isA<WifiOff>().having((n) => n.link, 'link', link));
    expect(core.calls.where((x) => x.action == 'pair_uri'), isEmpty);

    await c.joinWithWifiOn(link);
    await _settle();
    expect(h.log, ['permission', 'join Net x 1', 'wifi panel', 'permission', 'join Net x 1']);
    expect(core.calls.last.action, 'pair_uri');
  });

  test('#218: the panel closed with Wi-Fi still off: said again, nothing joined', () async {
    final core = _core()..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot()
      ..wifiOff = true
      ..panelTurnsOn = false;
    final c = Connection(core, hotspot: h);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    final link = PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=10.46.56.232&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000&ws=Net&wp=x')!;
    await c.joinWithWifiOn(link);
    await _settle();
    expect(notices.single, isA<WifiOff>());
    expect(h.log, ['wifi panel']);
    expect(core.calls.where((x) => x.action == 'pair_uri'), isEmpty);
  });

  test("WP-C.2: a desktop's own network: its interface alone for the core, then the enumeration back", () async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _DesktopHotspot();
    final c = Connection(core, hotspot: h); // a desktop: the core enumerates by itself
    await c.openConnect();
    expect(core.calls.where((x) => x.action == 'set_network_info'), isEmpty);
    await c.startHotspot();
    expect(core.calls.where((x) => x.action == 'set_network_info').single.payload, {
      'interfaces': [
        {'name': 'Connexion au réseau local* 2', 'index': 23, 'addrs': ['192.168.137.1/24']},
      ],
    });
    core.calls.clear();
    await c.stopHotspot();
    expect(h.log.last, 'stop');
    expect(core.calls.where((x) => x.action == 'set_network_info').single.payload, {'enumerate': true});
  });

  test('#219: the network stopped by the system, its QR code on screen: a new one, no message', () async {
    final old = Connection.hotspotCheck;
    Connection.hotspotCheck = const Duration(milliseconds: 20);
    addTearDown(() => Connection.hotspotCheck = old);
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _DesktopHotspot();
    final c = Connection(core, hotspot: h);
    addTearDown(c.dispose);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.openCode();
    await c.startHotspot();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(h.log, ['start']); // still running: nothing done

    h.running = false; // the computer's Wi-Fi joined another network
    await _until(() => h.log.length >= 3 && c.myHotspot != null);
    expect(h.log.take(3), ['start', 'stop', 'start']);
    expect(c.myHotspot, isNotNull);
    expect(notices, isEmpty); // the screen shows what goes on: no passing message
  });

  test('#219: the new network fails, tried again quietly until it runs', () async {
    final old = Connection.hotspotCheck;
    Connection.hotspotCheck = const Duration(milliseconds: 20);
    addTearDown(() => Connection.hotspotCheck = old);
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _DesktopHotspot();
    final c = Connection(core, hotspot: h);
    addTearDown(c.dispose);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.openCode();
    await c.startHotspot();
    h
      ..failingStarts = 3
      ..running = false;
    await _until(() => c.myHotspot != null && h.log.length >= 6);
    expect(h.log, ['start', 'stop', 'start', 'start', 'start', 'start']);
    expect(notices, isEmpty);
  });

  test('#219: its Wi-Fi turned off: said on its screen, no try; turned on, the network comes back', () async {
    final old = Connection.hotspotCheck;
    Connection.hotspotCheck = const Duration(milliseconds: 20);
    addTearDown(() => Connection.hotspotCheck = old);
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _DesktopHotspot();
    final c = Connection(core, hotspot: h);
    addTearDown(c.dispose);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.openCode();
    await c.startHotspot();
    h
      ..wifi = false
      ..running = false;
    await _until(() => c.hotspotWifiOff);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(h.log, ['start', 'stop']); // no try while it is off
    expect(c.myHotspot, isNull);

    await c.turnWifiOn();
    await _until(() => c.myHotspot != null);
    expect(h.log, ['start', 'stop', 'wifi on', 'start']);
    expect(c.hotspotWifiOff, isFalse);
    expect(notices, isEmpty);
  });

  test('J6d reserve 5: Wi-Fi off, the network at 2.4 GHz said; Wi-Fi on from the panel, made again at 5 GHz', () async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _FakeHotspot()
      ..wifiOff = true
      ..panelTurnsOn = true;
    final c = Connection(core, hotspot: h);
    addTearDown(c.dispose);
    await c.startHotspot();
    expect(c.hotspotSlowWifiOff, isTrue);
    await c.turnWifiOnForFiveGhz();
    expect(h.log.where((e) => e == 'wifi panel' || e == 'stop' || e == 'start'), ['start', 'wifi panel', 'stop', 'start']);
    expect(c.hotspotSlowWifiOff, isFalse);
    expect(c.myHotspot, isNotNull);
    // Already on: nothing made again.
    await c.turnWifiOnForFiveGhz();
    expect(h.log.where((e) => e == 'start'), hasLength(2));
  });

  test('J6d reserve 5: the panel closed with Wi-Fi still off: the network kept as it is', () async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _FakeHotspot()
      ..wifiOff = true
      ..panelTurnsOn = false;
    final c = Connection(core, hotspot: h);
    addTearDown(c.dispose);
    await c.startHotspot();
    await c.turnWifiOnForFiveGhz();
    expect(h.log.where((e) => e == 'stop' || e == 'start'), ['start']);
    expect(c.hotspotSlowWifiOff, isTrue);
  });

  test('#219: created with its Wi-Fi off: no error, it waits for the Wi-Fi', () async {
    final old = Connection.hotspotCheck;
    Connection.hotspotCheck = const Duration(milliseconds: 20);
    addTearDown(() => Connection.hotspotCheck = old);
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _DesktopHotspot()..wifi = false;
    final c = Connection(core, hotspot: h);
    addTearDown(c.dispose);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.startHotspot();
    expect((c.myHotspot, c.hotspotWifiOff), (null, true));
    expect(h.log, isEmpty);
    h.wifi = true; // turned on in the system's settings
    await _until(() => c.myHotspot != null);
    expect(h.log, ['start']);
    expect(notices, isEmpty);

    await c.stopHotspot();
    expect(c.hotspotWifiOff, isFalse);
  });

  test('#219: the network stopped during a session: said, none created behind it', () async {
    final old = Connection.hotspotCheck;
    Connection.hotspotCheck = const Duration(milliseconds: 20);
    addTearDown(() => Connection.hotspotCheck = old);
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _DesktopHotspot();
    final c = Connection(core, hotspot: h);
    addTearDown(c.dispose);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.openCode();
    await c.startHotspot();
    c.take(const CoreEvent('paired', data: {'ip': '192.168.137.20', 'device_name': 'Galaxy A57'}));
    h.running = false;
    await _until(() => notices.isNotEmpty && c.myHotspot == null);
    await Future<void>.delayed(const Duration(milliseconds: 60)); // no new one behind it
    expect(notices.whereType<HotspotLost>(), hasLength(1));
    expect(h.log, ['start', 'stop']);
    expect(c.myHotspot, isNull);
  });

  test('J8: on another Wi-Fi when the session opens: said at once; the core told, for the reports', () async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_show', (_) => const FakeAnswer());
    final h = _FakeHotspot()..other = true; // the TECNO's, 2.4 GHz (real tests of 17 November)
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    addTearDown(c.dispose);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.networkForBle(fiveGhz: true); // the path through BLE: no access point's screen
    final link = core.calls.where((x) => x.action == 'set_network_info').last.payload['link'];
    expect(link, {'network': 'created', 'frequency_mhz': 0, 'other_wifi_mhz': 2412});
    c.take(const CoreEvent('paired', data: {'ip': '10.46.56.91', 'device_name': 'Naruto'}));
    await _settle();
    expect(notices.whereType<HotspotSlowed>().single.already, isTrue);
    // The same session again (pair_accept's second paired): not said twice.
    c.take(const CoreEvent('paired', data: {'ip': '10.46.56.91', 'device_name': 'Naruto'}));
    await _settle();
    expect(notices.whereType<HotspotSlowed>(), hasLength(1));
  });

  test('J8: alone on its network, nothing said; the link has no other Wi-Fi', () async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    addTearDown(c.dispose);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.networkForBle(fiveGhz: true);
    expect(core.calls.where((x) => x.action == 'set_network_info').last.payload['link'], {'network': 'created', 'frequency_mhz': 0, 'other_wifi_mhz': 0});
    c.take(const CoreEvent('paired', data: {'ip': '10.46.56.91', 'device_name': 'Naruto'}));
    await _settle();
    expect(notices.whereType<HotspotSlowed>(), isEmpty);
  });

  test('WP-D.4: the phone joins another Wi-Fi during a session: said once, gone once it leaves', () async {
    final old = Connection.hotspotCheck;
    Connection.hotspotCheck = const Duration(milliseconds: 20);
    addTearDown(() => Connection.hotspotCheck = old);
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, hotspot: h);
    addTearDown(c.dispose);
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.openCode();
    await c.startHotspot();
    expect(c.hotspotOtherWifi, isFalse);
    c.take(const CoreEvent('paired', data: {'ip': '10.46.56.91', 'device_name': 'Naruto'}));
    h.other = true; // the TECNO's Wi-Fi joined again, during the transfer (real test)
    await _until(() => c.hotspotOtherWifi);
    await Future<void>.delayed(const Duration(milliseconds: 60)); // said once, not at each check
    expect(notices.whereType<HotspotSlowed>(), hasLength(1));
    h.other = false; // left in the settings the notice opens
    await c.leaveOtherWifi();
    expect(c.hotspotOtherWifi, isFalse);
    expect(h.log, contains('wifi panel'));
    await c.stopHotspot();
  });

  test('#381 M-24: a Linux computer without NetworkManager says its network could not be made', () async {
    final core = _core()..on('set_network_info', (_) => const FakeAnswer());
    Future<ProcessResult> missing(String exe, List<String> args) async => throw ProcessException(exe, args, 'No such file or directory', 2);
    final c = Connection(core, hotspot: LinuxHotspot(run: missing));
    final notices = <ConnectionNotice>[];
    c.notices.listen(notices.add);
    await c.startHotspot();
    await _settle();
    expect(notices.whereType<HotspotFailed>().single.reason, contains('nmcli'));
  });

  test('WP-C.2: a desktop joins no network itself: the link pairs, the user joined it first', () async {
    final core = _core()..on('pair_uri', (_) => const FakeAnswer());
    final h = _DesktopHotspot();
    final c = Connection(core, hotspot: h);
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=10.46.56.232&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=Net&wp=secret12&wt=1')!);
    expect(h.log, isEmpty);
    expect(core.calls.where((x) => x.action == 'pair_uri'), hasLength(1));
  });

  test("J6c: a network joined by a QR code: its handle goes to the core, whose sockets go through it", () async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=DIRECT-VF-medXfer&wp=K7XQ2MPRT9ZD&wt=1')!);
    final joined = core.calls.where((x) => x.action == 'set_network_info').last.payload;
    expect(joined['network'], 643355824141);
    expect(core.calls.last.action, 'pair_uri', reason: 'paired once the network is given');
    await c.leaveJoined();
    expect(core.calls.where((x) => x.action == 'set_network_info').last.payload.containsKey('network'), isFalse);
  });

  group('#381 M-22: a QR code\'s network', () {
    const fp = 'BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA';
    const secret = 'q3Lk9xYd0r_2mWz8Vt1pAg';
    String link({int exp = _expires}) =>
        'medxfer://v1/pair?fp=$fp&a=169.254.121.148&p=18887&s=$secret&exp=$exp&ws=DIRECT-ND-medXfer&wp=K7XQ2MPRT9ZD&wt=1';

    test('is not joined for a link the core will refuse: expired, or missing its own fields', () async {
      final core = _core()
        ..on('set_network_info', (_) => const FakeAnswer())
        ..on('pair_uri', (_) => const FakeAnswer(replies: [CoreEvent('action_error', data: {'error': 'pairing: the QR code has expired'})]));
      final h = _FakeHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      await c.pairLink(PairLink.parse(link(exp: 1))!);
      await c.pairLink(PairLink.parse('medxfer://v1/pair?a=10.46.56.232&ws=Net&wp=x')!);
      expect(h.log.where((x) => x.startsWith('join')), isEmpty);
      expect(core.calls.where((x) => x.action == 'pair_uri'), hasLength(2), reason: 'the core still says why');
      expect(c.joining, isFalse);
    });

    test('is left when the pairing it was joined for fails', () async {
      final core = _core()
        ..on('set_network_info', (_) => const FakeAnswer())
        ..on('pair_uri', (_) => const FakeAnswer());
      final h = _FakeHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      await c.pairLink(PairLink.parse(link())!);
      expect(c.joining, isTrue);
      final id = 'ui-${core.calls.indexWhere((x) => x.action == 'pair_uri') + 1}';
      c.take(CoreEvent('action_error', id: id, data: {'error': 'failed to pair with 169.254.121.148:18887: refused', 'target': '169.254.121.148:18887'}));
      await _until(() => h.log.contains('leave'));
      expect(h.log.last, 'leave');
      expect(c.joining, isFalse);
    });

    test('is kept once paired, whatever fails later', () async {
      final core = _core()
        ..on('set_network_info', (_) => const FakeAnswer())
        ..on('pair_uri', (_) => const FakeAnswer());
      final h = _FakeHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      await c.pairLink(PairLink.parse(link())!);
      final id = 'ui-${core.calls.indexWhere((x) => x.action == 'pair_uri') + 1}';
      c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
      c.take(CoreEvent('action_error', id: id, data: {'error': 'late'}));
      await _settle();
      expect(h.log, isNot(contains('leave')));
      expect(c.joining, isTrue);
    });
  });

  test("J6c: a session timed out keeps the network joined by a QR code, joined again; a disconnect leaves it", () async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    final link = PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=DIRECT-ND-medXfer&wp=K7XQ2MPRT9ZD&wt=1')!;
    await c.pairLink(link);
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
    c.take(const CoreEvent('reconnecting', data: {}));
    c.take(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));
    await _settle();
    expect(h.log, isNot(contains('leave')), reason: 'leaving gave up the rejoin under way, in the background');
    expect(c.joining, isTrue);
    // Back: the session too.
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
    // A disconnect asked for leaves it.
    c.take(const CoreEvent('disconnected', data: {'reason': 'user requested disconnect'}));
    await _settle();
    expect(h.log.last, 'leave');
    expect(c.joining, isFalse);
  });

  test('a session lost on a joined network: joined again at once, then until the session is back', () async {
    final old = Connection.rejoinEvery;
    Connection.rejoinEvery = const Duration(milliseconds: 20);
    addTearDown(() => Connection.rejoinEvery = old);
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot()..rejoins.add(Rejoined.back);
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=DIRECT-ND-medXfer&wp=K7XQ2MPRT9ZD&wt=1')!);
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
    final given = core.calls.where((x) => x.action == 'set_network_info').length;
    c.take(const CoreEvent('reconnecting', data: {}));
    await _settle();
    expect(h.log.where((x) => x == 'rejoin'), hasLength(1), reason: 'at once');
    expect(core.calls.where((x) => x.action == 'set_network_info').length, given + 1, reason: 'joined again: the core told');
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(h.log.where((x) => x == 'rejoin').length, greaterThan(1), reason: 'checked again while lost');
    // Back: no more checks.
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
    final checks = h.log.where((x) => x == 'rejoin').length;
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(h.log.where((x) => x == 'rejoin'), hasLength(checks));
    expect(h.log, isNot(contains('leave')));
  });

  test('#423: on a network the user chose, the joined one is given up, never taken back', () async {
    final old = Connection.rejoinEvery;
    Connection.rejoinEvery = const Duration(milliseconds: 20);
    addTearDown(() => Connection.rejoinEvery = old);
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot()..rejoins.add(Rejoined.userElsewhere);
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=AndroidShare_8856&wp=K7XQ2MPRT9ZD&wt=3')!);
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'A57'}));
    c.take(const CoreEvent('reconnecting', data: {}));
    await _until(() => h.log.contains('leave'));
    expect(h.log.last, 'leave', reason: 'the joined network given up');
    expect(c.joining, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(h.log.where((x) => x == 'rejoin'), hasLength(1), reason: 'the user\'s network never taken back');
  });

  test('#423: a joined network not around rejoinGoneAfter checks in a row is left', () async {
    final old = Connection.rejoinEvery;
    Connection.rejoinEvery = const Duration(milliseconds: 20);
    addTearDown(() => Connection.rejoinEvery = old);
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot()
      ..rejoins.addAll([Rejoined.gone, Rejoined.gone, Rejoined.notYet, Rejoined.gone, Rejoined.gone, Rejoined.gone]);
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=AndroidShare_8856&wp=K7XQ2MPRT9ZD&wt=3')!);
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'A57'}));
    c.take(const CoreEvent('reconnecting', data: {}));
    await _until(() => h.log.contains('leave'));
    expect(h.log.where((x) => x == 'rejoin'), hasLength(6), reason: 'seen once in between: counted again from zero');
    expect(c.joining, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(h.log.where((x) => x == 'rejoin'), hasLength(6), reason: 'no more attempts once left');
  });

  test('a disconnect asked for leaves the joined network without joining it again', () async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=DIRECT-ND-medXfer&wp=K7XQ2MPRT9ZD&wt=1')!);
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
    c.take(const CoreEvent('disconnected', data: {'reason': 'peer requested disconnect'}));
    await _settle();
    expect(h.log, isNot(contains('rejoin')));
    expect(h.log.last, 'leave');
  });

  test('J6c: a network joined that does not come back is left after rejoinFor', () async {
    final old = Connection.rejoinFor;
    Connection.rejoinFor = const Duration(milliseconds: 20);
    addTearDown(() => Connection.rejoinFor = old);
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_uri', (_) => const FakeAnswer());
    final h = _FakeHotspot();
    final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
    await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=DIRECT-ND-medXfer&wp=K7XQ2MPRT9ZD&wt=1')!);
    c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
    c.take(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(h.log.last, 'leave');
    expect(c.joining, isFalse);
  });

  group('#343: cancelling an access point while it is still starting', () {
    test('#343: stopHotspot while start is in flight stops immediately and tears down a late result', () async {
      final core = _core()..on('set_network_info', (_) => const FakeAnswer());
      final h = _SlowHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      addTearDown(c.dispose);
      final notices = <ConnectionNotice>[];
      c.notices.listen(notices.add);

      final startCall = c.startHotspot();
      await _until(() => h.pendingStarts.isNotEmpty);
      expect(c.hotspotBusy, isTrue);

      await c.stopHotspot();
      expect(h.log, ['permission', 'start', 'stop']);

      // Late answer from the platform after stopHotspot already ran: torn down, never kept.
      h.pendingStarts.removeAt(0).complete(const HotspotInfo(ssid: 'DIRECT-AA-medXfer', passphrase: 'secret', security: 1, address: '192.168.49.1'));
      await startCall;
      await _settle();

      expect(h.log, ['permission', 'start', 'stop', 'stop']);
      expect(c.myHotspot, isNull);
      expect(c.hotspotBusy, isFalse);
      expect(c.cannotCreate, isFalse);
      expect(notices, isEmpty);
      expect(core.calls.where((x) => x.action == 'set_network_info'), isEmpty);
    });

    test('#343: native start rejected with stopped emits no notice and does not set cannotCreate', () async {
      final core = _core()..on('set_network_info', (_) => const FakeAnswer());
      final h = _SlowHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      addTearDown(c.dispose);
      final notices = <ConnectionNotice>[];
      c.notices.listen(notices.add);

      final startCall = c.startHotspot();
      await _until(() => h.pendingStarts.isNotEmpty);

      await c.stopHotspot();
      h.pendingStarts.removeAt(0).completeError(PlatformException(code: 'failed', message: 'stopped'));
      await startCall;
      await _settle();

      expect(c.myHotspot, isNull);
      expect(c.hotspotBusy, isFalse);
      expect(c.cannotCreate, isFalse);
      expect(notices, isEmpty);
    });

    test('#343: stopHotspot during permission prevents hotspot.start from running', () async {
      final core = _core();
      final perm = Completer<bool>();
      final h = _SlowHotspot(permissionGate: perm);
      final c = Connection(core, hotspot: h);
      addTearDown(c.dispose);
      final notices = <ConnectionNotice>[];
      c.notices.listen(notices.add);

      final startCall = c.startHotspot();
      await _settle();
      await c.stopHotspot();
      perm.complete(false);
      await startCall;
      await _settle();

      expect(h.log, ['permission']);
      expect(c.myHotspot, isNull);
      expect(notices, isEmpty);
    });

    test('#343: leaving and opening again while the first start is still settling serializes cleanly', () async {
      final core = _core()..on('set_network_info', (_) => const FakeAnswer());
      final h = _SlowHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      addTearDown(c.dispose);
      final notices = <ConnectionNotice>[];
      c.notices.listen(notices.add);

      final first = c.startHotspot();
      await _until(() => h.pendingStarts.length == 1);
      await c.stopHotspot();

      // Re-entered before the first start settled: waits for the first start and its cleanup stop.
      final second = c.startHotspot();
      await _settle();
      expect(h.pendingStarts, hasLength(1), reason: 'second start waits for the cancelled first start to settle');

      h.pendingStarts.removeAt(0).complete(const HotspotInfo(ssid: 'DIRECT-OLD-medXfer', passphrase: 'old', security: 1, address: '192.168.49.1'));
      await first;
      await _until(() => h.pendingStarts.length == 1);

      h.pendingStarts.removeAt(0).complete(const HotspotInfo(ssid: 'DIRECT-NEW-medXfer', passphrase: 'new', security: 1, address: '192.168.49.1'));
      await second;
      await _settle();

      expect(h.log, ['permission', 'start', 'stop', 'stop', 'permission', 'start']);
      expect(c.myHotspot?.ssid, 'DIRECT-NEW-medXfer');
      expect(notices, isEmpty);
    });

    test('#343: closeConnect and releaseHotspot cancel a start still in flight', () async {
      final core = _core()..on('set_network_info', (_) => const FakeAnswer());
      final h = _SlowHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      addTearDown(c.dispose);

      await c.openConnect();
      final first = c.startHotspot();
      await _until(() => h.pendingStarts.length == 1);
      await c.closeConnect();
      expect(h.log, contains('stop'));
      h.pendingStarts.removeAt(0).completeError(PlatformException(code: 'group', message: 'stopped'));
      await first;
      expect(c.myHotspot, isNull);

      h.log.clear();
      final second = c.startHotspot();
      await _until(() => h.pendingStarts.length == 1);
      await c.releaseHotspot();
      expect(h.log, contains('stop'));
      h.pendingStarts.removeAt(0).completeError(PlatformException(code: 'group', message: 'stopped'));
      await second;
      expect(c.myHotspot, isNull);
    });
  });

  group('#346: Android joined-network rejoin policy driven by Dart', () {
    test('#346: network change with handle 0 triggers rejoin at once, retries every rejoinEvery, and stops once back', () async {
      final oldEvery = Connection.rejoinEvery;
      Connection.rejoinEvery = const Duration(milliseconds: 20);
      addTearDown(() => Connection.rejoinEvery = oldEvery);

      final core = _core()
        ..on('set_network_info', (_) => const FakeAnswer())
        ..on('pair_uri', (_) => const FakeAnswer());
      final net = _AndroidNetwork();
      final h = _FakeHotspot()..rejoins.addAll([Rejoined.notYet, Rejoined.back]);
      final c = Connection(core, network: net, hotspot: h);
      addTearDown(c.dispose);

      await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=DIRECT-ND-medXfer&wp=K7XQ2MPRT9ZD&wt=1')!);
      c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));

      // WifiJoin.onLost drops the handle to 0 and emits networkChanged before TCP times out.
      h.joinedHandle = 0;
      net.emitChange();
      await _settle();
      expect(h.log.where((x) => x == 'rejoin'), hasLength(1), reason: 'first rejoin attempt runs immediately on loss');

      // Second attempt succeeds with a new handle; Dart pushes it to the core and stops polling.
      h.joinedHandle = 999888777;
      await _until(() => h.log.where((x) => x == 'rejoin').length >= 2);
      await _settle();
      expect(core.calls.where((x) => x.action == 'set_network_info').last.payload['network'], 999888777);

      final callsAfterBack = h.log.where((x) => x == 'rejoin').length;
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(h.log.where((x) => x == 'rejoin'), hasLength(callsAfterBack), reason: 'polling stops once back on the network');
    });

    test('#346: rejoin loop stops calling rejoin after rejoinFor gives up and leaves the network', () async {
      final oldEvery = Connection.rejoinEvery;
      final oldFor = Connection.rejoinFor;
      Connection.rejoinEvery = const Duration(milliseconds: 15);
      Connection.rejoinFor = const Duration(milliseconds: 60);
      addTearDown(() {
        Connection.rejoinEvery = oldEvery;
        Connection.rejoinFor = oldFor;
      });

      final core = _core()
        ..on('set_network_info', (_) => const FakeAnswer())
        ..on('pair_uri', (_) => const FakeAnswer());
      final h = _FakeHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      addTearDown(c.dispose);

      await c.pairLink(PairLink.parse('medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires&ws=DIRECT-ND-medXfer&wp=K7XQ2MPRT9ZD&wt=1')!);
      c.take(const CoreEvent('paired', data: {'ip': '169.254.121.148', 'device_name': 'PC'}));
      c.take(const CoreEvent('reconnecting', data: {}));
      c.take(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));

      await _until(() => !c.joining);
      expect(h.log.where((x) => x == 'rejoin').length, greaterThanOrEqualTo(2));
      expect(h.log.last, 'leave');
      final totalRejoins = h.log.where((x) => x == 'rejoin').length;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(h.log.where((x) => x == 'rejoin'), hasLength(totalRejoins));
    });
  });

  group('stopping own hotspot before joining another device network', () {
    test('pairLink stops an active own hotspot before joining a peer network', () async {
      final core = _core()
        ..on('set_network_info', (_) => const FakeAnswer())
        ..on('pair_uri', (_) => const FakeAnswer());
      final h = _FakeHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      addTearDown(c.dispose);

      await c.startHotspot();
      expect(c.myHotspot, isNotNull);
      h.log.clear();
      core.calls.clear();

      final uri = PairLink.withNetwork(
        'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=192.168.49.1&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires',
        const LinkNetwork(ssid: 'DIRECT-LJ-medXfer', passphrase: 'secret', security: 1, band: WifiBand.ghz24),
      );
      await c.pairLink(PairLink.parse(uri)!);

      expect(c.myHotspot, isNull);
      final stopIdx = h.log.indexOf('stop');
      final joinIdx = h.log.indexOf('join DIRECT-LJ-medXfer secret 1');
      expect(stopIdx, greaterThanOrEqualTo(0), reason: 'own hotspot must be stopped before joining');
      expect(joinIdx, greaterThan(stopIdx), reason: 'own hotspot must stop before hotspot.join runs');
    });

    test('joinForBle stops an active own hotspot before joining a peer network', () async {
      final core = _core()..on('set_network_info', (_) => const FakeAnswer());
      final h = _FakeHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      addTearDown(c.dispose);

      expect(await c.networkForBle(fiveGhz: false), isNotNull);
      expect(c.myHotspot, isNotNull);
      h.log.clear();

      final ok = await c.joinForBle(const LinkNetwork(ssid: 'DIRECT-LJ-medXfer', passphrase: 'secret', security: 1, band: WifiBand.ghz24));
      expect(ok, isTrue);
      expect(c.myHotspot, isNull);
      final stopIdx = h.log.indexOf('stop');
      final joinIdx = h.log.indexOf('join DIRECT-LJ-medXfer secret 1');
      expect(stopIdx, greaterThanOrEqualTo(0), reason: 'BLE hotspot must be stopped before joining another');
      expect(joinIdx, greaterThan(stopIdx), reason: 'BLE hotspot must stop before hotspot.join runs');
    });

    test('pairLink stops an in-flight own hotspot start before joining', () async {
      final core = _core()
        ..on('set_network_info', (_) => const FakeAnswer())
        ..on('pair_uri', (_) => const FakeAnswer());
      final h = _SlowHotspot();
      final c = Connection(core, network: _AndroidNetwork(), hotspot: h);
      addTearDown(c.dispose);

      final starting = c.startHotspot();
      await _until(() => h.pendingStarts.isNotEmpty);

      final uri = PairLink.withNetwork(
        'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=192.168.49.1&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=$_expires',
        const LinkNetwork(ssid: 'DIRECT-LJ-medXfer', passphrase: 'secret', security: 1, band: WifiBand.ghz24),
      );
      await c.pairLink(PairLink.parse(uri)!);
      h.pendingStarts.removeAt(0).complete(const HotspotInfo(ssid: 'DIRECT-GS-medXfer', passphrase: 'old', security: 1, address: '192.168.49.1'));
      await starting;

      expect(c.myHotspot, isNull);
      final stopIdx = h.log.indexOf('stop');
      final joinIdx = h.log.indexOf('join DIRECT-LJ-medXfer secret 1');
      expect(stopIdx, greaterThanOrEqualTo(0));
      expect(joinIdx, greaterThan(stopIdx));
    });

    test('#500: pushNetwork synthesizes the hotspot interface when Android network enumeration omits it', () async {
      final core = _core()..on('set_network_info', (_) => const FakeAnswer());
      final net = _EmptyAndroidNetwork();
      final h = _FakeHotspot();
      final c = Connection(core, network: net, hotspot: h);
      addTearDown(c.dispose);

      await c.startHotspot();
      final pushed = core.calls.where((call) => call.action == 'set_network_info').last.payload;
      final ifaces = pushed['interfaces'] as List<Object?>;
      expect(ifaces, hasLength(1));
      expect((ifaces.single as Map<Object?, Object?>)['addrs'], ['10.46.56.232/24']);
    });
  });
}

class _EmptyAndroidNetwork extends _AndroidNetwork {
  @override
  Future<List<NetInterface>?> interfaces() async => const [];
}

/// A hotspot whose start (and optionally permission) waits for a Completer, to test cancellation.
class _SlowHotspot extends _FakeHotspot {
  _SlowHotspot({this.permissionGate});

  final Completer<bool>? permissionGate;
  final pendingStarts = <Completer<HotspotInfo>>[];

  @override
  Future<bool> permission() async {
    log.add('permission');
    if (permissionGate != null) return permissionGate!.future;
    return granted;
  }

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) {
    log.add('start');
    final c = Completer<HotspotInfo>();
    pendingStarts.add(c);
    return c.future;
  }
}
