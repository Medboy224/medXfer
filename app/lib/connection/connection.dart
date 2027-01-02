/// The connection between this device and another (WP-B.2 of the J6b plan): the devices
/// nearby, this device's QR code and PIN, pairing by each path, the open session, and mutual
/// trust. It speaks only to the [Core]; the screens read it and call its actions.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/core.dart';
import '../platform/hotspot.dart';
import '../platform/network.dart';
import 'pair_link.dart';

/// The kind of link a path goes through (DISC-13): the core's `ethernet`, `wifi`, `other`.
enum PathKind {
  cable,
  wifi,
  other;

  static PathKind parse(Object? kind) => switch (kind) {
    'ethernet' => cable,
    'wifi' => wifi,
    _ => other,
  };
}

/// One way to reach a device, or this one: an address on one of the networks, and its kind.
@immutable
class NetPath {
  const NetPath(this.address, this.kind);

  final String address;
  final PathKind kind;

  @override
  bool operator ==(Object other) => other is NetPath && other.address == address && other.kind == kind;

  @override
  int get hashCode => Object.hash(address, kind);
}

/// A device found on the network (`peers_list`).
@immutable
class NearbyDevice {
  const NearbyDevice({required this.name, required this.ip, required this.port, this.trusted = false, this.paths = const []});

  factory NearbyDevice.fromJson(Map<String, Object?> m) {
    final alias = (m['trusted_alias'] as String?) ?? '';
    return NearbyDevice(
      // A device of mutual trust under the name recorded here; any other under the generic
      // name it announces, medXfer-xxxx (DISC-07). Its address names no one.
      name: alias.isNotEmpty ? alias : (m['device_name'] as String?) ?? '',
      ip: (m['host_ip'] as String?) ?? '',
      port: (m['port'] as num?)?.toInt() ?? 0,
      trusted: alias.isNotEmpty,
      paths: [
        for (final p in (m['paths'] as List?) ?? const [])
          if (p is Map && p['ip'] is String) NetPath(p['ip'] as String, PathKind.parse(p['kind'])),
      ],
    );
  }

  final String name;
  final String ip;
  final int port;
  final bool trusted;

  /// One per network the device was seen on, cable first (DISC-13); [ip] is the first one's.
  /// Two of them: the user chooses (decision E2 of the cable plan).
  final List<NetPath> paths;

  String get target => port > 0 ? '$ip:$port' : ip;

  /// The kind of the path [ip] goes through.
  PathKind get kind => paths.where((p) => p.address == ip).map((p) => p.kind).firstOrNull ?? PathKind.other;

  /// The same device, reached by path.
  NearbyDevice via(NetPath path) => NearbyDevice(name: name, ip: path.address, port: port, trusted: trusted, paths: paths);
}

/// This device's QR code (`pair_show`): single use, until [expires].
@immutable
class QrInvitation {
  const QrInvitation({required this.uri, required this.expires, required this.instance});

  final String uri;
  final DateTime expires;

  /// The name under which the other device sees this one (DISC-07).
  final String instance;
}

/// A PIN this device shows: on its own (`pair_pin_shown`), or because a device asked for one
/// (`pin_requested`, PAIR-11). Empty and [stopped] after too many wrong PINs.
@immutable
class ShownPin {
  const ShownPin({
    required this.pin,
    required this.expires,
    this.address = '',
    this.addresses = const [],
    this.from = '',
    this.instance = '',
    this.stopped = false,
  });

  factory ShownPin.fromJson(Map<String, Object?> m) => ShownPin(
        pin: (m['pin'] as String?) ?? '',
        expires: _time(m['expires']),
        address: (m['address'] as String?) ?? '',
        addresses: [
          for (final a in (m['addresses'] as List?) ?? const [])
            if (a is Map && a['address'] is String) NetPath(a['address'] as String, PathKind.parse(a['kind'])),
        ],
        from: (m['from'] as String?) ?? '',
        instance: (m['instance'] as String?) ?? '',
        stopped: m['stopped'] == true,
      );

  final String pin;
  final DateTime expires;

  /// Where the other device reaches this one (pair_pin_shown), or who asked (pin_requested).
  final String address;

  /// This device's address on each of its networks, cable first (DISC-13): a PC on a cable and
  /// on Wi-Fi shows both, the other PC types the one of the network they share.
  final List<NetPath> addresses;
  final String from;
  final String instance;
  final bool stopped;
}

/// The open session: both devices send and receive as long as it lasts.
@immutable
class PeerSession {
  const PeerSession({required this.name, required this.ip, this.fingerprint = '', this.mutual = false});

  final String name;
  final String ip;
  final String fingerprint;

  /// A device of mutual trust: the next time, no PIN or QR code is needed.
  final bool mutual;

  PeerSession copyWith({String? name, String? fingerprint, bool? mutual}) => PeerSession(
        name: name ?? this.name,
        ip: ip,
        fingerprint: fingerprint ?? this.fingerprint,
        mutual: mutual ?? this.mutual,
      );
}

/// The other device offers mutual trust (`trust_offered`): answer before [deadline].
@immutable
class TrustOffer {
  const TrustOffer({required this.deviceName, required this.fingerprint, required this.deadline});

  final String deviceName;
  final String fingerprint;
  final DateTime deadline;
}

/// A trusted device, as the core keeps it (`trusted_devices`).
@immutable
class TrustedDevice {
  const TrustedDevice({required this.fingerprint, required this.short, required this.alias, this.lastAddress = ''});

  factory TrustedDevice.fromJson(Map<String, Object?> m) => TrustedDevice(
        fingerprint: (m['fingerprint'] as String?) ?? '',
        short: (m['short'] as String?) ?? '',
        alias: (m['alias'] as String?) ?? '',
        lastAddress: (m['last_address'] as String?) ?? '',
      );

  final String fingerprint;
  final String short;
  final String alias;
  final String lastAddress;
}

/// Something to tell the user once: a pairing that failed, a trust that changed.
sealed class ConnectionNotice {
  const ConnectionNotice();
}

class Paired extends ConnectionNotice {
  const Paired(this.name);
  final String name;
}

/// The pairing failed; on purpose, the core says nothing more (PAIR-07).
class PairFailed extends ConnectionNotice {
  const PairFailed();
}

/// A known device came back with another key: the connection was refused (ID-05).
class KeyChanged extends ConnectionNotice {
  const KeyChanged(this.message);
  final String message;
}

class ConnectError extends ConnectionNotice {
  const ConnectError(this.message);
  final String message;
}

/// The device did not answer on this network (the core's code "unreachable"): its firewall
/// likely keeps medXfer out on this kind of network. Real test of 1 November: a PC let medXfer
/// in on its cable only, and the other one got « failed to pair … i/o timeout ».
class PeerUnreachable extends ConnectionNotice {
  const PeerUnreachable(this.name);
  final String name;
}

class Disconnected extends ConnectionNotice {
  const Disconnected({required this.byPeer, this.timedOut = false});

  /// True when the other device ended the session; false when this user asked or the link timed out.
  final bool byPeer;

  /// True when the session ended after the grace period elapsed without response (#364).
  final bool timedOut;
}

class TrustEstablished extends ConnectionNotice {
  const TrustEstablished(this.name);
  final String name;
}

class TrustDeclined extends ConnectionNotice {
  const TrustDeclined({required this.noAnswer});
  final bool noAnswer;
}

/// The trust is on one side only (PAIR-09): [local] when this device still trusts the other.
class TrustIncomplete extends ConnectionNotice {
  const TrustIncomplete({required this.name, required this.local});
  final String name;
  final bool local;
}

/// The access point could not be created: the permission refused, or the system said no.
/// [code] says why when it knows (Windows): radio_off, busy (the system's hotspot on among
/// others), refused (the card or its driver, [Connection.cannotCreate]); [reason] for the logs.
class HotspotFailed extends ConnectionNotice {
  const HotspotFailed({required this.permission, this.code = '', this.reason = ''});
  final bool permission;
  final String code;
  final String reason;
}

/// This device's access point stopped without the app during a session: the computer's Wi-Fi
/// off or on another network, Android stopping its local hotspot (#219). With nobody on it, a
/// new one is created instead, its screen showing what goes on.
class HotspotLost extends ConnectionNotice {
  const HotspotLost();
}

/// This device's Wi-Fi joined another network during a session: its own network slows down
/// (54 → 19 MB/s in the real test of 2 November 2026), and the access point's screen, which
/// says so, is closed by then. [already]: it was on it when the session opened, the network
/// made through BLE, whose path never shows that screen (12 MB/s against 35, real tests of
/// 17 November 2026).
class HotspotSlowed extends ConnectionNotice {
  const HotspotSlowed({this.already = false});
  final bool already;
}

/// The other device's access point could not be joined (refused by the user, not found).
class JoinFailed extends ConnectionNotice {
  const JoinFailed(this.ssid);
  final String ssid;
}

/// The other device's access point is on a band this phone's radio lacks (a 5 GHz network, a
/// phone at 2.4 GHz only): the other device can make it again at 2.4 GHz (WP-D.4).
class JoinBandMissing extends ConnectionNotice {
  const JoinBandMissing(this.band);
  final WifiBand band;
}

/// This phone's Wi-Fi is off: Android refuses to join [link]'s network then, and an app cannot
/// turn it on (#218). [Connection.joinWithWifiOn] opens the system's panel, then joins.
class WifiOff extends ConnectionNotice {
  const WifiOff(this.link);
  final PairLink link;
}

class Connection extends ChangeNotifier {
  Connection(this.core, {this.network = const NoNetworkInfo(), this.hotspot = const NoHotspot()}) {
    _sub = core.events.listen(take);
    // Another Wi-Fi, a hotspot gone: the core gets the interfaces again (DISC-10).
    _netSub = network.changes.listen((_) => unawaited(_onNetworkChanged()));
  }

  StreamSubscription<void>? _netSub;

  final Core core;

  /// What the core cannot see by itself on Android: the interfaces, the multicast lock.
  final NetworkInfo network;

  /// The access point this device creates, or joins (DISC-12, WP-B.7).
  final Hotspot hotspot;
  HotspotInfo? _myHotspot;
  bool _gaveNet = false; // a desktop gave the core its own network's interface (pushNetwork)
  LinkNetwork? _joined;
  Timer? _giveUp; // the joined network kept after a session timed out (rejoinFor)
  String? _linkPair; // the pair_uri a QR code's network was joined for, until it pairs (M-22)

  /// How long the joined network is kept, and joined again if lost, once its session timed out:
  /// as long as the core dials it again (redialFor, J6c). Then left.
  static Duration rejoinFor = const Duration(minutes: 10);

  /// While the session is lost, how often this device checks it is still on the joined network,
  /// and joins it again if not ([Hotspot.rejoin]).
  static Duration rejoinEvery = const Duration(seconds: 10);
  Timer? _rejoinTimer;
  bool _rejoining = false;

  /// The joined network not around this many checks in a row is left (#423): its device made
  /// another, or stopped it.
  static int rejoinGoneAfter = 3;
  int _gone = 0;

  /// A network created for a device met by BLE that nobody joined is stopped after this long
  /// (BLE-09): it runs only for that device.
  static Duration bleUnjoinedFor = const Duration(minutes: 2);
  Timer? _bleUnjoined;

  /// How often this device's access point is checked to still run: the system may stop it
  /// without a word to the app (#219).
  static Duration hotspotCheck = const Duration(seconds: 5);
  Timer? _hotspotWatch;
  Timer? _hotspotRetry;
  bool _checkingHotspot = false;
  bool _wantHotspot = false; // asked by the user, not stopped yet
  bool _hotspotWifiOff = false;
  bool _hotspotLowBand = false; // asked at 2.4 GHz, until stopped (setHotspotFiveGhz)
  bool _cannotCreate = false;
  int _hotspotGen = 0;
  Future<void>? _hotspotStart;
  int _hotspotStartGen = -1;
  Future<void>? _hotspotStop;
  bool _hotspotCallInFlight = false;
  bool _disposed = false;
  Timer? _hotspotGiveUp; // this device's network kept after its session was lost
  bool _hotspotOtherWifi = false;
  int _otherWifiMhz = 0; // its frequency, for the reports (pushNetwork)
  int _joinedMhz = 0; // the frequency of the network joined, when the system says it

  /// This device's network is wanted, but its Wi-Fi is off: it comes once it is on (#219).
  bool get hotspotWifiOff => _hotspotWifiOff;

  /// This device's Wi-Fi is connected to another network as well, which slows its own to a crawl
  /// ([Hotspot.otherWifi]): the screen says so, until the user leaves it.
  bool get hotspotOtherWifi => _hotspotOtherWifi;

  /// This device is on another's network, joined by its QR code, or joining it again (J6c).
  bool get joining => _joined != null;

  /// Wi-Fi band of the active transfer link when created or joined by medXfer, or null on a LAN.
  WifiBand? get transferBand {
    final mine = _myHotspot;
    if (mine != null) return mine.band ?? WifiBand.ghz24;
    final joined = _joined;
    if (joined != null) return WifiBand.of(_joinedMhz) ?? joined.band;
    return null;
  }

  /// The last session ended by its grace period running out: lost, not ended (J6c). The other
  /// device may come back.
  bool get lastEndTimedOut => _lastEndTimedOut;
  bool _lastEndTimedOut = false;
  bool _hotspotBusy = false;
  Timer? _scanLimit;
  late final StreamSubscription<CoreEvent> _sub;
  final _notices = StreamController<ConnectionNotice>.broadcast();

  /// The requests of this model whose errors are the user's to see.
  final _mine = <String>{};

  String? _connecting;
  Timer? _connectingLimit;

  /// The address a tap on a device of the list is connecting to, until it is paired, refused,
  /// asks for a PIN or fails: its button says so, and no other attempt starts meanwhile (real
  /// test of 1 November: 13 attempts in 2 s, nothing on the screen while each took 6 s).
  String? get connecting => _connecting;

  /// The longest an attempt holds the buttons, whatever the core says.
  static const connectingLimit = Duration(seconds: 30);

  void _doneConnecting() {
    _connectingLimit?.cancel();
    _connectingLimit = null;
    if (_connecting == null) return;
    _connecting = null;
    notifyListeners();
  }

  List<NearbyDevice> _nearby = const [];
  bool _scanning = false;
  bool _quietScan = false;
  QrInvitation? _invitation;
  ShownPin? _pin;
  ShownPin? _askedPin;
  String? _pinNeeded;
  PeerSession? _session;
  bool _reconnecting = false;
  bool _trustPending = false;
  TrustOffer? _trustOffer;
  List<TrustedDevice> _trusted = const [];
  bool _showing = false;
  bool _codeOpen = false;
  String _instance = '';

  /// This user refused a PIN asked for, until then: the failure it causes here is no news.
  DateTime? _refusedUntil;

  bool _remember = true;

  /// Offer mutual trust once paired (PAIR-10): the other device's user is asked.
  bool get remember => _remember;

  /// The QR code and PIN on screen carry the choice: new ones are drawn.
  Future<void> setRemember(bool value) async {
    if (value == _remember) return;
    _remember = value;
    notifyListeners();
    if (_codeOpen) await showCode();
  }

  /// The generic name this device announces, medXfer-xxxx (DISC-07): the one a device not yet
  /// trusted sees in its list. The Connect screen shows it, so the other user picks this one.
  String get instance => _instance;

  /// The status the application asked for at start: a reply, which [take] does not see.
  void takeStatus(CoreEvent status) => take(status);

  /// The name of the device at ip in the list, else its address: who asks for a PIN.
  String nameAt(String ip) {
    for (final d in _nearby) {
      if (d.ip == ip) return d.name;
    }
    return ip;
  }

  /// The access point this device created: its name and passphrase go in the QR code.
  HotspotInfo? get myHotspot => _myHotspot;

  /// Creating or joining an access point is under way.
  bool get hotspotBusy => _hotspotBusy;

  /// A screen shows this device's code (openCode).
  bool get codeOpen => _codeOpen;

  /// What the QR code shows: the core's link, with the network when this device created one.
  String? get qrData {
    final inv = _invitation;
    if (inv == null || inv.uri.isEmpty) return null;
    final h = _myHotspot;
    if (h == null || (h.ssid ?? '').isEmpty) return inv.uri;
    return PairLink.withNetwork(inv.uri, LinkNetwork(ssid: h.ssid!, passphrase: h.passphrase ?? '', security: h.security, band: h.band));
  }

  /// The Connect screen is open: this device announces itself.
  bool get showing => _showing;

  /// Something else serves on this device's network: a browser share (J7). The stops that come by
  /// themselves (a screen left, a session ended, a device met by BLE that never joined) leave the
  /// network then. Real test of 10 November 2026: the network made on the Connect screen went
  /// with it, and the share served on the mobile data. AppState says it ([releaseHotspot]).
  bool Function() hotspotInUse = _notInUse;
  static bool _notInUse() => false;

  bool get _hasOrStartingHotspot => _myHotspot != null || _wantHotspot || _hotspotStart != null;

  /// The browser share ended: its network goes too, unless a session or the Connect screen
  /// still has it.
  Future<void> releaseHotspot() async {
    if (_hasOrStartingHotspot && _session == null && !_showing && !_codeOpen && !hotspotInUse()) await stopHotspot();
  }

  List<NearbyDevice> get nearby => _nearby;
  /// A search shown: its spinner, « Recherche… ». The quiet ones, every 5 s, are not: the
  /// spinner turned on and on, and the window was drawn again at every frame for it (93 % of a
  /// core on Windows at rest, 42 % on Zorin, measured on 25 November 2026).
  bool get scanning => _scanning && !_quietScan;

  /// A search running, shown or not.
  bool get scanRunning => _scanning;
  QrInvitation? get invitation => _invitation;

  /// The PIN this device shows on the Connect screen.
  ShownPin? get pin => _pin;

  /// The PIN a device asked for (PAIR-11): this user reads it out to the other one.
  ShownPin? get askedPin => _askedPin;

  /// The device that asks this user to type its PIN (`pin_needed`): its address.
  String? get pinNeeded => _pinNeeded;
  PeerSession? get session => _session;
  bool get reconnecting => _reconnecting;

  /// This user offered mutual trust ([offerTrust]) and the other one has not answered yet.
  bool get trustPending => _trustPending;
  TrustOffer? get trustOffer => _trustOffer;
  List<TrustedDevice> get trusted => _trusted;

  /// One-shot messages for the user.
  Stream<ConnectionNotice> get notices => _notices.stream;

  // Actions.

  /// The Connect screen opens: this device announces itself (DISC-05: only when the user
  /// asks) and looks for devices nearby. It shows no QR code: a QR code exists only with an
  /// access point, which it carries, so scanning one works wherever the devices are.
  Future<void> openConnect() async {
    _showing = true;
    // The network may have changed since the last time (another Wi-Fi, a hotspot).
    await pushNetwork();
    await network.multicast(true);
    await _call('set_discoverable', {'on': true});
    await scan();
  }

  /// A screen shows this device's code: the access point's QR code and PIN, or the address
  /// and PIN typed by hand when a device does not see this one in its list.
  Future<void> openCode() async {
    _codeOpen = true;
    await showCode();
  }

  void closeCode() {
    _codeOpen = false;
    _invitation = null;
    _pin = null;
    notifyListeners();
  }

  /// The Connect screen closes: this device stops announcing itself. An access point nobody
  /// joined goes with it; one that carries the session stays until the session ends.
  Future<void> closeConnect() async {
    _showing = false;
    _scanLimit?.cancel();
    _scanning = false;
    _invitation = null;
    _pin = null;
    notifyListeners();
    await _call('set_discoverable', {'on': false});
    await network.multicast(false);
    if (_hasOrStartingHotspot && _session == null && !hotspotInUse()) await stopHotspot();
  }

  /// Gives the core the interfaces the platform sees (DISC-10). While this device's access point
  /// runs, that interface alone: the QR code, the PIN and the announcements then carry the
  /// address the joining device reaches (probe of WP-B.7). A desktop's core enumerates by
  /// itself, except while the computer's own network runs (WP-C.2 of the J6c plan): it gets
  /// that interface, then the enumeration back.
  Future<void> pushNetwork() async {
    var interfaces = await network.interfaces();
    if (interfaces == null) {
      final net = _myHotspot?.net;
      if (net != null) {
        _gaveNet = true;
        await _call('set_network_info', {'interfaces': [net.toJson()]});
      } else if (_gaveNet) {
        _gaveNet = false;
        await _call('set_network_info', {'enumerate': true});
      }
      return;
    }
    final ap = _myHotspot?.address;
    if (ap != null && ap.isNotEmpty) {
      final only = [for (final i in interfaces) if (i.addrs.any((a) => a.split('/').first == ap)) i];
      interfaces = only.isNotEmpty ? only : [NetInterface(name: 'ap', addrs: ['$ap/24'])];
    }
    if (interfaces.isEmpty) return;
    // A network joined by a QR code: the core's own sockets go through it (pkg/netbind, J6c);
    // asked each time, its handle changes when it is joined again after a loss.
    final joined = _joined != null ? await hotspot.joinedNetwork() : 0;
    await _call('set_network_info', {
      'interfaces': [for (final i in interfaces) i.toJson()],
      if (joined != 0) 'network': joined,
      'link': ?_link(),
    });
  }

  /// The Wi-Fi a transfer goes through, for its report: the network this device created or
  /// joined, its frequency, and the other network it is on as well. No name, no address.
  Map<String, Object>? _link() {
    final mine = _myHotspot;
    if (mine != null) {
      return {'network': 'created', 'frequency_mhz': mine.frequency, 'other_wifi_mhz': _otherWifiMhz};
    }
    if (_joined != null) return {'network': 'joined', 'frequency_mhz': _joinedMhz};
    return null;
  }

  /// Creates this device's access point, then a QR code and PIN that carry it. Wanted until
  /// [stopHotspot]: with this device's Wi-Fi off, the screen says so and the network comes once
  /// it is on; stopped by the system, it is created again ([_keepHotspot], #219).
  Future<void> startHotspot() async {
    if (!hotspot.supported) return;
    _wantHotspot = true;
    await _startHotspot();
  }

  /// One try. [quiet]: a failure is not said (the tries of [_keepHotspot]).
  Future<void> _startHotspot({bool quiet = false}) async {
    if (!_wantHotspot) return;
    final gen = _hotspotGen;
    // Wait for a cancelled start or an in-flight stop to settle before starting again (#343).
    while (_hotspotStart != null || _hotspotStop != null) {
      final running = _hotspotStart;
      if (running != null && _hotspotStartGen == gen) {
        await running;
        return;
      }
      if (running != null) await running;
      if (_hotspotStop != null) await _hotspotStop;
      if (!_wantHotspot || gen != _hotspotGen || _myHotspot != null) return;
    }
    if (_hotspotBusy || _myHotspot != null) return;
    final run = _runStartHotspot(gen, quiet: quiet);
    _hotspotStart = run;
    _hotspotStartGen = gen;
    try {
      await run;
    } finally {
      if (identical(_hotspotStart, run)) {
        _hotspotStart = null;
        _hotspotStartGen = -1;
      }
    }
  }

  Future<void> _runStartHotspot(int gen, {required bool quiet}) async {
    _hotspotBusy = true;
    if (!_disposed) notifyListeners();
    try {
      if (!await hotspot.permission()) {
        if (gen != _hotspotGen) return;
        _wantHotspot = false;
        _notices.add(const HotspotFailed(permission: true));
        return;
      }
      if (gen != _hotspotGen) return;
      // Wi-Fi off: no try, no error; the screen asks for it, the network comes once it is on.
      final wifiOn = await hotspot.wifiOn();
      if (gen != _hotspotGen) return;
      _hotspotWifiOff = !wifiOn;
      if (_hotspotWifiOff) {
        _keepHotspot();
        return;
      }
      final clock = Stopwatch()..start();
      _hotspotCallInFlight = true;
      final HotspotInfo info;
      try {
        info = await hotspot.start(fiveGhz: !_hotspotLowBand);
      } finally {
        _hotspotCallInFlight = false;
      }
      if (gen != _hotspotGen) {
        await hotspot.stop();
        return;
      }
      final otherMhz = await hotspot.otherWifi();
      if (gen != _hotspotGen) {
        await hotspot.stop();
        return;
      }
      _myHotspot = info;
      _cannotCreate = false;
      _otherWifiMhz = otherMhz;
      _hotspotOtherWifi = _otherWifiMhz > 0;
      debugPrint('hotspot: started, ${_myHotspot!.band?.name ?? 'band unknown'}, ${clock.elapsedMilliseconds} ms, '
          '${_myHotspot!.frequency} MHz, other Wi-Fi ${_otherWifiMhz == 0 ? 'none' : '$_otherWifiMhz MHz'}');
      _hotspotWatch = Timer.periodic(hotspotCheck, (_) => unawaited(_checkHotspot()));
      await pushNetwork();
      if (gen != _hotspotGen) return;
      if (_codeOpen) await showCode();
    } on PlatformException catch (e) {
      if (gen != _hotspotGen) return;
      _myHotspot = null;
      if (_refusedCodes.contains(e.code)) _cannotCreate = true;
      debugPrint('hotspot: failed ${e.code} (${e.message ?? ''})');
      if (!quiet) {
        _wantHotspot = false;
        _notices.add(HotspotFailed(permission: false, code: e.code, reason: e.message ?? e.code));
      }
    } finally {
      _hotspotBusy = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Stops this device's access point; the core gets every interface back.
  Future<void> stopHotspot() async {
    _hotspotGen++;
    _hotspotGiveUp?.cancel();
    _hotspotGiveUp = null;
    _bleUnjoined?.cancel();
    _bleUnjoined = null;
    _wantHotspot = false;
    _hotspotWifiOff = false;
    _hotspotLowBand = false;
    _hotspotOtherWifi = false;
    _otherWifiMhz = 0;
    _hotspotRetry?.cancel();
    _hotspotRetry = null;
    await _dropHotspot(forceStop: _hotspotCallInFlight);
  }

  Future<void> _dropHotspot({bool forceStop = false}) async {
    _hotspotWatch?.cancel();
    _hotspotWatch = null;
    final had = _myHotspot != null;
    if (!had && !forceStop) {
      if (!_disposed) notifyListeners();
      return;
    }
    _myHotspot = null;
    if (!_disposed) notifyListeners();
    final stop = _runDropHotspot(had: had);
    _hotspotStop = stop;
    try {
      await stop;
    } finally {
      if (identical(_hotspotStop, stop)) _hotspotStop = null;
    }
  }

  Future<void> _runDropHotspot({required bool had}) async {
    await hotspot.stop();
    if (!had || _disposed) return;
    await pushNetwork();
    if (_codeOpen && !_disposed) await showCode();
  }

  /// Turns this device's Wi-Fi on, or opens the system's settings for the user to: the network
  /// then comes by itself ([_keepHotspot]).
  Future<void> turnWifiOn() => hotspot.openWifiPanel();

  /// Opens the system's Wi-Fi settings for the user to leave the other network
  /// ([hotspotOtherWifi]); read again once they close.
  Future<void> leaveOtherWifi() async {
    await hotspot.openWifiPanel(always: true);
    await _readOtherWifi();
  }

  Future<void> _readOtherWifi() async {
    final mhz = _myHotspot != null ? await hotspot.otherWifi() : 0;
    if (mhz == _otherWifiMhz) return;
    _otherWifiMhz = mhz;
    final other = mhz > 0;
    debugPrint('hotspot: other Wi-Fi ${other ? '$mhz MHz' : 'none'}');
    unawaited(pushNetwork()); // the reports say it
    if (other == _hotspotOtherWifi) return;
    _hotspotOtherWifi = other;
    if (other && _session != null) _notices.add(const HotspotSlowed());
    notifyListeners();
  }

  /// This device's network runs at 2.4 GHz because its Wi-Fi was off ([HotspotInfo.wifiOff]): the
  /// screen says so, and [turnWifiOnForFiveGhz] makes it again at 5 GHz.
  bool get hotspotSlowWifiOff => (_myHotspot?.wifiOff ?? false) && !_hotspotLowBand;

  /// Opens the system's Wi-Fi panel; Wi-Fi on once it closes, the network is made again at
  /// 5 GHz, with a new QR code. Not during a session, which that would cut.
  Future<void> turnWifiOnForFiveGhz() async {
    if (!await hotspot.openWifiPanel()) return;
    if (!hotspotSlowWifiOff || _hotspotBusy || _session != null) return;
    debugPrint('hotspot: Wi-Fi on, made again at 5 GHz');
    await _dropHotspot();
    await _startHotspot();
  }

  /// This device's network at 2.4 GHz, asked by the user ([setHotspotFiveGhz]).
  bool get hotspotLowBand => _hotspotLowBand;

  /// This device's network made again at 5 GHz, the default, or at 2.4 GHz for a device that
  /// does not see 5 GHz (a phone or a card without it). Kept until the network is stopped; not
  /// during a session, which the network made again would cut.
  Future<void> setHotspotFiveGhz(bool on) async {
    if (on != _hotspotLowBand || _myHotspot == null || _hotspotBusy || _session != null) return;
    _hotspotLowBand = !on;
    await _dropHotspot();
    await _startHotspot();
  }

  /// The access point stopped by the system (#219), stopped here too. Nobody on it yet: another
  /// is created ([_keepHotspot]), the screen showing what goes on, its Wi-Fi off included. During
  /// a session, said, and none behind it.
  Future<void> _checkHotspot() async {
    if (_myHotspot == null || _hotspotBusy || _checkingHotspot) return;
    _checkingHotspot = true;
    try {
      if (await hotspot.alive() || _myHotspot == null) {
        await _readOtherWifi();
        return;
      }
      if (_session != null) {
        _notices.add(const HotspotLost());
        await stopHotspot();
        return;
      }
      await _dropHotspot();
      if (!_wantHotspot) return;
      final wifiOn = await hotspot.wifiOn();
      if (!_wantHotspot) return;
      _hotspotWifiOff = !wifiOn;
      if (!_disposed) notifyListeners();
      _keepHotspot();
    } finally {
      _checkingHotspot = false;
    }
  }

  /// The wanted access point, tried every [hotspotCheck] until it runs, with no error said:
  /// created at once, it failed while the computer's Wi-Fi was still off (real test of
  /// 30 October 2026), and the QR code never came back. Wi-Fi off, no try: the screen says so.
  void _keepHotspot() {
    if (_hotspotRetry != null) return;
    Future<void> tryOnce() async {
      if (!_wantHotspot || _session != null || _myHotspot != null) {
        _hotspotRetry?.cancel();
        _hotspotRetry = null;
        return;
      }
      if (_hotspotStart != null) return;
      await _startHotspot(quiet: true);
      if (_myHotspot != null) {
        _hotspotRetry?.cancel();
        _hotspotRetry = null;
      }
    }

    _hotspotRetry = Timer.periodic(hotspotCheck, (_) => unawaited(tryOnce()));
  }

  /// Pairs by a scanned or pasted link. When it names an access point, this device joins it
  /// first (Android; on a desktop the user joins it in the system's settings beforehand).
  Future<void> pairLink(PairLink link) async {
    final n = link.network;
    var joined = false;
    final usable = n != null && link.usableAt(DateTime.now());
    // Stop any own hotspot before joining another device's network: Android Wi-Fi Direct groups
    // share 192.168.49.1 (Windows: 192.168.137.1), where local routing beats network binding.
    if (usable && (_myHotspot != null || _wantHotspot || _hotspotCallInFlight)) {
      await stopHotspot();
    }
    // A link the core will refuse joins no network: the core still says why (M-22).
    if (usable && hotspot.canJoin && _joined?.ssid != n.ssid) {
      _hotspotBusy = true;
      notifyListeners();
      try {
        if (!await hotspot.permission()) {
          _notices.add(const HotspotFailed(permission: true));
          return;
        }
        _joinedMhz = (await hotspot.join(n.ssid, n.passphrase, security: n.security, band: n.band)).frequency;
        _joined = n;
        joined = true;
        await pushNetwork();
      } on PlatformException catch (e) {
        _notices.add(switch (e.code) {
          'wifi_off' => WifiOff(link),
          'no_band' when n.band != null => JoinBandMissing(n.band!),
          _ => JoinFailed(n.ssid),
        });
        return;
      } finally {
        _hotspotBusy = false;
        notifyListeners();
      }
    }
    final reply = await _pairUri(link.uri);
    if (!joined) return;
    if (reply.ok && reply.first('action_error') == null) {
      _linkPair = reply.id; // its failure, told later, leaves the network
    } else {
      _linkFailed();
    }
  }

  /// The pairing a QR code's network was joined for failed: that network is left, unless a
  /// session holds it.
  void _linkFailed() {
    _linkPair = null;
    if (_session == null) unawaited(leaveJoined());
  }

  /// The system's Wi-Fi panel for the user to turn Wi-Fi on, then [link] joined at once: the QR
  /// code need not be scanned again. Still off, said again.
  Future<void> joinWithWifiOn(PairLink link) async {
    if (await hotspot.openWifiPanel()) return pairLink(link);
    _notices.add(WifiOff(link));
  }

  /// Leaves the access point joined by [pairLink]: back to the usual network.
  Future<void> leaveJoined() async {
    _linkPair = null;
    _giveUp?.cancel();
    _giveUp = null;
    _rejoinTimer?.cancel();
    _rejoinTimer = null;
    if (_joined == null) return;
    _joined = null;
    notifyListeners();
    await hotspot.leave();
    await pushNetwork();
  }

  Future<void> _onNetworkChanged() async {
    await pushNetwork();
    // Android reports a lost joined network via network.changes before TCP times out (#346).
    if (_joined != null && hotspot.canJoin && (_session != null || _reconnecting) && await hotspot.joinedNetwork() == 0) {
      _keepJoined();
    }
  }

  /// The session lost while on a joined network: this device back on it at once, then every
  /// [rejoinEvery] until the session is back or the network left (#346).
  void _keepJoined() {
    if (_joined == null || !hotspot.canJoin) return;
    if (_rejoinTimer == null) _gone = 0;
    unawaited(_rejoin());
    _rejoinTimer ??= Timer.periodic(rejoinEvery, (_) => unawaited(_rejoin()));
  }

  Future<void> _rejoin() async {
    if (_rejoining || _joined == null) return;
    _rejoining = true;
    try {
      final found = await hotspot.rejoin();
      if (_joined == null) return;
      _gone = found == Rejoined.gone ? _gone + 1 : 0;
      if (found == Rejoined.back) {
        debugPrint('hotspot: joined again');
        await pushNetwork();
        if (_session != null && !_reconnecting) {
          _rejoinTimer?.cancel();
          _rejoinTimer = null;
        }
      } else if (found == Rejoined.userElsewhere || _gone >= rejoinGoneAfter) {
        // The network the user chose is kept, and one gone is not chased (#423). The session, if
        // any, is the core's to redial.
        debugPrint('hotspot: joined network left, ${found.name}');
        await leaveJoined();
      }
    } on PlatformException catch (e) {
      debugPrint('hotspot: rejoin failed ${e.code}');
    } finally {
      _rejoining = false;
    }
  }

  /// A new QR code and PIN; the previous ones stop working.
  Future<void> showCode() async {
    await _call('pair_show', {if (remember) 'trust': true});
    await _call('pair_pin_show', {if (remember) 'trust': true});
  }

  /// Looks for the devices around; [quiet]: without showing it (the regular ones).
  Future<void> scan({bool quiet = false}) async {
    _scanning = true;
    _quietScan = quiet;
    notifyListeners();
    // The list stays as it was if no answer comes: the spinner stops all the same.
    _scanLimit?.cancel();
    _scanLimit = Timer(scanLimit, () {
      if (!_scanning) return;
      _scanning = false;
      notifyListeners();
    });
    await _call('scan');
  }

  /// How long a scan may show as running.
  static const scanLimit = Duration(seconds: 20);

  /// Pairs with a device of the list: directly with a device of mutual trust; any other
  /// shows a PIN on its screen, which this user types ([pinNeeded]). Unanswered on its first
  /// path, it is tried on the next ones (#263: a PC seen through the phone's USB tethering and on
  /// the Wi-Fi, its USB address no longer answering: tethering draws new addresses each time it
  /// starts); [only] a path the user chose (decision E2 of the cable plan).
  Future<void> pairWith(NearbyDevice d, {bool only = false}) async {
    if (_connecting != null) return;
    _pairing = only ? null : d;
    _triedPaths
      ..clear()
      ..add(d.ip);
    await _pairAt(d.ip, d.port);
  }

  NearbyDevice? _pairing; // the device pairWith tries, path after path
  final _triedPaths = <String>{};

  Future<void> _pairAt(String ip, int port) async {
    _connecting = ip;
    _connectingLimit?.cancel();
    _connectingLimit = Timer(connectingLimit, _doneConnecting);
    notifyListeners();
    await _call('pair', {'ip': ip, if (port > 0) 'port': port, if (remember) 'trust': true});
  }

  /// The next path of the device pairWith tries, after one unanswered at host: null if none.
  NetPath? _nextPath(String host) {
    final d = _pairing;
    if (d == null || !_triedPaths.contains(host)) return null;
    final next = d.paths.where((p) => !_triedPaths.contains(p.address)).firstOrNull;
    if (next == null) _pairing = null;
    return next;
  }

  /// Pairs with the device whose QR code was scanned, or whose link was pasted.
  Future<void> pairUri(String uri) => _pairUri(uri);

  Future<CoreReply> _pairUri(String uri) => _call('pair_uri', {'uri': uri.trim(), if (remember) 'trust': true});

  // The path by BLE (bible §6.6, BleLink): the network created or joined as for a QR code, then
  // the session on it.

  /// The system refused to create this device's network for a reason that stays (the card or its
  /// driver: a Windows 10 PC with an Intel AC 3165, 9 November 2026), until one is created: BLE
  /// then lets the other device create it ([BleLink], bible §6.6).
  bool get cannotCreate => _cannotCreate;
  static const _refusedCodes = {'refused', 'not_started', 'no_interface', 'failed', 'tethering_disallowed'};

  /// This device's network for a device met by BLE: the one running, else one created at 5 GHz
  /// when the other joins it there ([fiveGhz]). Null when none could be created.
  Future<HotspotInfo?> networkForBle({required bool fiveGhz}) async {
    if (!hotspot.supported) return null;
    if (_myHotspot == null) {
      _wantHotspot = true;
      _hotspotLowBand = !fiveGhz;
      await _startHotspot();
      if (_myHotspot != null) {
        _bleUnjoined?.cancel();
        _bleUnjoined = Timer(bleUnjoinedFor, () {
          _bleUnjoined = null;
          if (_session == null && !hotspotInUse()) unawaited(stopHotspot());
        });
      }
    }
    return _myHotspot;
  }

  /// Joins the network a device met by BLE created (Android; a desktop's user joins it in the
  /// system's settings). Whether it is joined.
  Future<bool> joinForBle(LinkNetwork n) async {
    if (!hotspot.canJoin) return false;
    if (_myHotspot != null || _wantHotspot || _hotspotCallInFlight) await stopHotspot();
    if (_joined?.ssid == n.ssid) return true;
    _hotspotBusy = true;
    notifyListeners();
    try {
      if (!await hotspot.permission()) {
        _notices.add(const HotspotFailed(permission: true));
        return false;
      }
      _joinedMhz = (await hotspot.join(n.ssid, n.passphrase, security: n.security, band: n.band)).frequency;
      _joined = n;
      debugPrint('hotspot: joined, ${n.band?.name ?? 'band unknown'}');
      await pushNetwork();
      return true;
    } on PlatformException catch (e) {
      debugPrint('hotspot: join failed ${e.code} (${e.message ?? ''})');
      _notices.add(switch (e.code) {
        'no_band' when n.band != null => JoinBandMissing(n.band!),
        _ => JoinFailed(n.ssid),
      });
      return false;
    } finally {
      _hotspotBusy = false;
      notifyListeners();
    }
  }

  /// Opens the session with the device whose network this one joined after BLE, at ip and port:
  /// its key, which BLE authenticated, pinned (pair_ble, BLE-10); a device of mutual trust by P3
  /// (pair).
  Future<void> pairAfterBle(String ip, int port, String fingerprint, {required bool trusted}) {
    if (trusted) return _call('pair', {'ip': ip, 'port': port});
    final target = ip.contains(':') ? '[$ip]:$port' : '$ip:$port';
    return _call('pair_ble', {'target': target, 'fingerprint': fingerprint, if (remember) 'trust': true});
  }

  /// Pairs with the device at target (address, or address:port) by the PIN it shows.
  Future<void> pairPin(String target, String pin) {
    _pinNeeded = null;
    notifyListeners();
    return _call('pair_pin', {'target': target.trim(), 'pin': pin, if (remember) 'trust': true});
  }

  void cancelPinNeeded() {
    _pinNeeded = null;
    notifyListeners();
  }

  /// The user refuses the device that asked for a PIN: the PIN no longer pairs (pin_refuse).
  Future<void> refuseAskedPin() async {
    _askedPin = null;
    _refusedUntil = DateTime.now().add(const Duration(minutes: 2)); // a PIN's life (PAIR-02)
    notifyListeners();
    await _call('pin_refuse');
  }

  /// The user read the PIN out, or does not want to.
  void dismissAskedPin() {
    _askedPin = null;
    notifyListeners();
  }

  Future<void> disconnect() => _call('disconnect');

  /// [trustPending] from the call, not from its reply: the answer may arrive before the reply.
  Future<void> offerTrust() async {
    _trustPending = true;
    notifyListeners();
    var sent = false;
    try {
      sent = (await _call('trust_offer')).ok;
    } finally {
      if (!sent && _trustPending) {
        _trustPending = false;
        notifyListeners();
      }
    }
  }

  Future<void> answerTrust(bool accept) {
    _trustOffer = null;
    notifyListeners();
    return _call('trust_answer', {'accept': accept});
  }

  /// Past its deadline, the offer counts as declined by the core: forget it here too.
  void dropTrustOffer() {
    if (_trustOffer == null) return;
    _trustOffer = null;
    notifyListeners();
  }

  Future<void> loadTrusted() => _call('trust_list');

  Future<void> forget(TrustedDevice d) => _call('trust_forget', {'fingerprint': d.fingerprint});

  Future<void> rename(TrustedDevice d, String name) => _call('trust_rename', {'fingerprint': d.fingerprint, 'name': name.trim()});

  Future<CoreReply> _call(String action, [Map<String, Object?>? payload]) async {
    final reply = await core.call(action, payload);
    if (reply.id != null) _mine.add(reply.id!);
    for (final e in reply.events) {
      take(e);
    }
    if (!reply.ok && reply.error != null && reply.first('action_error') == null) {
      _error(reply.error!);
    }
    return reply;
  }

  // Events: the replies of the actions and what the core tells everyone, alike.

  @visibleForTesting
  void take(CoreEvent e) {
    if (const {'paired', 'pair_failed', 'pin_needed', 'action_error'}.contains(e.name)) _doneConnecting();
    final m = e.map;
    switch (e.name) {
      case 'peers_list':
        _nearby = [
          for (final p in (e.data as List?) ?? const [])
            if (p is Map<String, Object?>) NearbyDevice.fromJson(p),
        ]..sort((a, b) => a.trusted == b.trusted ? a.name.compareTo(b.name) : (a.trusted ? -1 : 1));
        _scanning = false;
        _scanLimit?.cancel();
      case 'pair_show':
        if (!_codeOpen) return;
        _invitation = QrInvitation(
          uri: (m['uri'] as String?) ?? '',
          expires: _time(m['expires']),
          instance: (m['instance'] as String?) ?? '',
        );
      case 'pair_pin_shown':
        if (!_codeOpen) return;
        _pin = ShownPin.fromJson(m);
      case 'pin_requested':
        _askedPin = ShownPin.fromJson(m);
      case 'pin_needed':
        _pinNeeded = (m['target'] as String?) ?? '';
      case 'paired':
        _linkPair = null; // the network now holds a session
        _bleUnjoined?.cancel();
        _bleUnjoined = null;
        _rejoinTimer?.cancel();
        _rejoinTimer = null;
        final ip = (m['ip'] as String?) ?? '';
        final name = (m['device_name'] as String?) ?? '';
        final before = _session;
        // A second paired (pair_accept) brings the name only: keep what the first one said.
        _session = before != null && before.ip == ip
            ? before.copyWith(
                name: name.isEmpty ? null : name,
                fingerprint: m['fingerprint'] as String?,
                mutual: m['mutual'] as bool?,
              )
            : PeerSession(name: name, ip: ip, fingerprint: (m['fingerprint'] as String?) ?? '', mutual: m['mutual'] == true);
        _reconnecting = false;
        // A session started, or started again (its paired says mutual), negotiates trust anew:
        // an offer made before is gone. The peer's pair_accept inside a session does not say it.
        if (m.containsKey('mutual')) _trustPending = false;
        _pinNeeded = null;
        _askedPin = null;
        if (before == null) {
          _notices.add(Paired(_session!.name));
          // On another Wi-Fi as well since its network was made: said now, the transfer to
          // come about 3 times slower; the access point's screen, which says it too, is not
          // on the path through BLE.
          if (_myHotspot != null && _hotspotOtherWifi) _notices.add(const HotspotSlowed(already: true));
        }
      case 'pair_failed':
        final refused = _refusedUntil;
        if (refused != null && DateTime.now().isBefore(refused)) {
          _refusedUntil = null; // the other device typed the refused PIN: this user said no
          return;
        }
        _notices.add(const PairFailed());
      case 'reconnecting':
        _reconnecting = true;
        _keepJoined();
      case 'disconnected':
        final reason = m['reason'] as String?;
        final timedOut = reason == 'connection timed out';
        _lastEndTimedOut = timedOut;
        if (_session != null) {
          _notices.add(Disconnected(
            byPeer: !timedOut && reason != 'user requested disconnect',
            timedOut: timedOut,
          ));
        }
        _session = null;
        _reconnecting = false;
        _trustOffer = null;
        _trustPending = false;
        // The network made for this session: no longer needed once left. Lost, it waits for the
        // other device as long as that one comes back (rejoinFor, as on the joining side): it was
        // stopped at once, and the phone that joined it again 8 s later found none (real test of
        // 2 November 2026).
        if (_myHotspot != null && !_showing && !hotspotInUse()) {
          if (timedOut) {
            _hotspotGiveUp?.cancel();
            _hotspotGiveUp = Timer(rejoinFor, () {
              if (_session == null && !_showing && !hotspotInUse()) unawaited(stopHotspot());
            });
          } else {
            unawaited(stopHotspot());
          }
        }
        if (_joined != null) {
          if (timedOut) {
            // Lost, not left (J6c): the network is joined again (WifiJoin) and the session
            // dialed again (redial), slower in the background, where Android scans less. Leaving
            // now gave up both; it waits rejoinFor.
            _giveUp?.cancel();
            _giveUp = Timer(rejoinFor, () {
              if (_session == null) unawaited(leaveJoined());
            });
            _keepJoined();
          } else {
            unawaited(leaveJoined());
          }
        }
      case 'status':
        _instance = (m['instance'] as String?) ?? _instance;
        if (m['paired'] == true && _session == null) {
          _session = PeerSession(name: (m['paired_device'] as String?) ?? '', ip: (m['paired_ip'] as String?) ?? '');
        } else if (m['paired'] == false && _session != null && !_reconnecting) {
          // Not while the session comes back: the core says "not paired" in its grace period, and
          // a session dropped then let the foreground service go, which Android does not let an
          // app in the background start again: its network was cut (J6c). disconnected decides.
          _session = null;
        }
      case 'trust_offered':
        final seconds = (m['timeout_s'] as num?)?.toInt() ?? 60;
        _trustOffer = TrustOffer(
          deviceName: (m['device_name'] as String?) ?? '',
          fingerprint: (m['fingerprint'] as String?) ?? '',
          deadline: DateTime.now().add(Duration(seconds: seconds)),
        );
      case 'trust_established':
        _session = _session?.copyWith(mutual: true);
        _trustOffer = null;
        _trustPending = false;
        _notices.add(TrustEstablished((m['device_name'] as String?) ?? _session?.name ?? ''));
        unawaited(loadTrusted());
      case 'trust_declined':
        _trustOffer = null;
        _trustPending = false;
        _notices.add(TrustDeclined(noAnswer: m['reason'] == 'no_answer'));
      case 'trust_incomplete':
        _notices.add(TrustIncomplete(name: (m['device_name'] as String?) ?? '', local: m['side'] == 'local'));
      case 'trusted_devices':
        _trusted = [
          for (final d in (m['devices'] as List?) ?? const [])
            if (d is Map<String, Object?>) TrustedDevice.fromJson(d),
        ];
      case 'action_error':
        final error = (m['error'] as String?) ?? '';
        // A late error can arrive before the call that caused it has returned its id: the
        // refusal of ID-05 is shown whatever request it answers.
        if (!error.contains('REFUSED:') && (e.id == null || !_mine.contains(e.id))) return;
        _scanning = false;
        if (m['code'] == 'unreachable') {
          final host = _host((m['target'] as String?) ?? '');
          final next = _nextPath(host);
          if (next != null) {
            _triedPaths.add(next.address);
            debugPrint('pair: $host unanswered, trying ${next.kind.name}');
            unawaited(_pairAt(next.address, _pairing!.port));
            return;
          }
          _notices.add(PeerUnreachable(nameAt(host)));
        } else {
          _error(error);
        }
        if (e.id != null && e.id == _linkPair) _linkFailed();
      default:
        return;
    }
    notifyListeners();
  }

  /// The host of an address with its port: "192.0.2.7:18887", "[fe80::1]:18887".
  static String _host(String target) {
    if (target.startsWith('[')) {
      final end = target.indexOf(']');
      return end > 0 ? target.substring(1, end) : target;
    }
    final i = target.lastIndexOf(':');
    return i > 0 && target.indexOf(':') == i ? target.substring(0, i) : target;
  }

  void _error(String message) {
    // ID-05: a known device that shows another key. The core's message names it and says
    // what to do.
    final i = message.indexOf('REFUSED:');
    _notices.add(i >= 0 ? KeyChanged(message.substring(i + 'REFUSED:'.length).trim()) : ConnectError(message));
  }

  @override
  void dispose() {
    _disposed = true;
    _hotspotGen++;
    _wantHotspot = false;
    _connectingLimit?.cancel();
    _scanLimit?.cancel();
    _giveUp?.cancel();
    _rejoinTimer?.cancel();
    _hotspotGiveUp?.cancel();
    _bleUnjoined?.cancel();
    _hotspotWatch?.cancel();
    _hotspotRetry?.cancel();
    _netSub?.cancel();
    _sub.cancel();
    _notices.close();
    super.dispose();
  }
}

DateTime _time(Object? unix) => DateTime.fromMillisecondsSinceEpoch(((unix as num?)?.toInt() ?? 0) * 1000);
