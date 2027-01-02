/// The local access point (DISC-12, WP-B.7 of the J6b plan): the platform creates it, never
/// the core. Android: a Wi-Fi Direct group at 5 GHz when the phone gets it, else the local
/// hotspot (WP-D.4 of the J6d plan). Windows and Linux (WP-C.2 of the J6c plan): a network
/// the computer creates at 2.4 GHz, its cards refusing 5 GHz on their own (probe WP-C.1);
/// Windows by Wi-Fi Direct with a name and passphrase of the app's (decision C4), Linux by
/// NetworkManager. Joining another's network: Android and Windows (WP-D.3 of the J6d plan) do it
/// themselves; on Linux the user does, in the system's settings ([Hotspot.canJoin]).
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

import 'dhcp_server.dart';
import 'folders.dart' show platformChannel;
import 'network.dart';

/// A Wi-Fi band.
enum WifiBand {
  ghz24,
  ghz5,
  ghz6;

  /// The band of a frequency in MHz; null for none.
  static WifiBand? of(int mhz) => switch (mhz) {
        >= 2400 && < 2500 => ghz24,
        >= 4900 && < 5925 => ghz5,
        >= 5925 && < 7125 => ghz6,
        _ => null,
      };

  /// Its code in a QR code (wb) and to the platform: 2, 5 or 6.
  String get code => switch (this) { ghz24 => '2', ghz5 => '5', ghz6 => '6' };

  /// The band of a code; null for none, or one unknown.
  static WifiBand? ofCode(String? code) => switch (code) { '2' => ghz24, '5' => ghz5, '6' => ghz6, _ => null };
}

/// What [Hotspot.rejoin] found.
enum Rejoined {
  /// Back on the joined network.
  back,

  /// Not back: already on it, a connection under way left alone, or this attempt failed.
  notYet,

  /// On a network the user chose since (#423): the joined one is theirs to give up.
  userElsewhere,

  /// The joined network is not around.
  gone;

  /// The Windows runner's answer (WifiJoin::Rejoin).
  static Rejoined ofWindows(Object? status) => switch (status) {
        'joined' => back,
        'user' => userElsewhere,
        'gone' => gone,
        _ => notYet,
      };
}

/// A network created, or joined, by the app.
class HotspotInfo {
  const HotspotInfo({
    this.ssid,
    this.passphrase,
    this.security = 0,
    this.address,
    this.interfaces = const [],
    this.net,
    this.dropsClients = false,
    this.addressHeldBy,
    this.sharingAddress,
    this.band,
    this.frequency = 0,
    this.wifiOff = false,
  });

  factory HotspotInfo.fromMap(Map<Object?, Object?> m, {bool wifiOff = false}) => HotspotInfo(
        ssid: m['ssid'] as String?,
        passphrase: m['passphrase'] as String?,
        security: (m['security'] as num?)?.toInt() ?? 0,
        address: m['address'] as String?,
        interfaces: [for (final i in (m['interfaces'] as List?) ?? const []) '$i'],
        band: WifiBand.of((m['frequency'] as num?)?.toInt() ?? 0),
        frequency: (m['frequency'] as num?)?.toInt() ?? 0,
        wifiOff: wifiOff,
      );

  /// Android: 5 GHz asked, but this device's Wi-Fi was off, which the Wi-Fi Direct group needs;
  /// the local hotspot runs instead, at 2.4 GHz (reserve 5 of the J6d report).
  final bool wifiOff;

  /// The band obtained; null when the system does not say (Android's local hotspot, Windows).
  final WifiBand? band;

  /// Its frequency in MHz, for the transfer reports; 0 when the system does not say.
  final int frequency;

  /// Name and passphrase, chosen by Android: secrets of the network, never logged.
  final String? ssid;
  final String? passphrase;

  /// 1: WPA2-PSK, 2: WPA3 transition, 3: WPA3-SAE (SoftApConfiguration).
  final int security;

  /// This device's address on that network.
  final String? address;
  final List<String> interfaces;

  /// A desktop: the interface the core uses while the network runs (DISC-10), its QR code,
  /// PIN and announce then carry this address. Android gives its own interfaces.
  final NetInterface? net;

  /// Windows serves no addresses on this network: it drops each phone after 2 minutes, the
  /// phone comes back by itself (WP-C.5 of the J6c plan). The card that holds its connection
  /// sharing's address, and that address, when one does.
  final bool dropsClients;
  final String? addressHeldBy;
  final String? sharingAddress;
}

/// Starts the address server on the network's address; gives its close. [DhcpServer], or a
/// fake in the tests.
typedef AddressServer = Future<void Function()> Function(InternetAddress server, int prefix);

Future<void Function()> _dhcpServer(InternetAddress server, int prefix) async => (await DhcpServer.start(server, prefix)).close;

abstract interface class Hotspot {
  /// This device creates a network ([start]).
  bool get supported;

  /// This device joins another's network itself ([join]): Android, Windows. Linux's user joins
  /// it in the system's settings.
  bool get canJoin;

  /// The Wi-Fi this device is on is left while the network runs, and comes back at [stop]:
  /// Linux, whose card is one or the other (NetworkManager, without administrator rights).
  /// Android and Windows create theirs on a second, virtual interface.
  bool get leavesWifi;

  /// Asks the permission both start and join need (Android: NEARBY_WIFI_DEVICES); true once
  /// granted.
  Future<bool> permission();

  /// Creates the access point: its name, passphrase and this device's address on it. [fiveGhz]
  /// false: at 2.4 GHz, for a device that cannot join 5 GHz (Android; a desktop's is at 2.4).
  Future<HotspotInfo> start({bool fiveGhz = true});
  Future<void> stop();

  /// Joins another device's access point (the QR gives ssid and passphrase): the app's
  /// connections, the core's included, then go through it. [band], when the QR gives it: a
  /// device whose radio lacks it refuses at once, with the code no_band (WP-D.4), rather than
  /// let Android search for a network it cannot see.
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band});
  Future<void> leave();

  /// Joins again the network [join] joined, when this device left it after a loss (Android and
  /// Windows, #346): one attempt. Never cuts a connection under way nor takes back a network the
  /// user chose (Windows, #423).
  Future<Rejoined> rejoin();

  /// The joined network's handle, for the core's sockets (pkg/netbind); 0 for none. It changes
  /// when the network, lost, is joined again (Android, J6c).
  Future<int> joinedNetwork();

  /// Turns this device's Wi-Fi on, or lets the user do it: Android before [join], by the
  /// system's panel (an app cannot since Android 10, and joins with Wi-Fi off are refused, #218);
  /// a desktop before [start] (#219). [always]: the panel opens with Wi-Fi on too, for the user
  /// to leave a network ([otherWifi]). Whether Wi-Fi is on afterwards.
  Future<bool> openWifiPanel({bool always = false});

  /// Whether this device's Wi-Fi is connected to another network while the access point runs,
  /// which slows the access point to a crawl: Android's Wi-Fi Direct group, whose radio then
  /// switches between the two channels (215 ms of ping, WP-C.0 of the J6c plan; about 3 times
  /// slower, real tests of 17 November 2026). That network's frequency in MHz; 0 for none, 1
  /// for one whose frequency is not known.
  Future<int> otherWifi();

  /// Whether the Wi-Fi [start] needs is on: a desktop's network needs it (#219); Android's local
  /// hotspot starts with Wi-Fi off.
  Future<bool> wifiOn();

  /// Whether the access point [start] created still runs. The system may stop it without a
  /// word to the app: Windows when the computer's Wi-Fi joins another network, Android its local
  /// hotspot (#219). False when none was started.
  Future<bool> alive();
}

/// Android, through the app's Kotlin: a Wi-Fi Direct group (WifiDirectGroup.kt), at 5 GHz when
/// this phone gets it (53 MB/s in WP-C.0 of the J6c plan), at 2.4 GHz for a device that joins
/// only there; else, without Wi-Fi or Wi-Fi Direct, the local hotspot (LocalHotspot.kt, 2.4 GHz).
/// The group needs Wi-Fi on, the local hotspot does not. Joining: WifiJoin.kt.
class AndroidHotspot implements Hotspot {
  AndroidHotspot({this.channel = platformChannel});

  final MethodChannel channel;

  /// The group runs rather than the local hotspot. Each is stopped by its own call: removing a
  /// group that is not ours would end another app's.
  bool _group = false;
  bool _startingGroup = false;
  int _gen = 0;

  @override
  bool get supported => Platform.isAndroid;

  @override
  bool get canJoin => Platform.isAndroid;

  @override
  bool get leavesWifi => false;

  @override
  Future<bool> permission() async => await channel.invokeMethod<bool>('hotspotPermission') ?? false;

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async {
    final gen = ++_gen;
    // The group first, at the band asked, 2.4 GHz included: the local hotspot dropped a phone
    // whose screen was off each time this phone searched for networks (#256).
    var wifiOff = false;
    _startingGroup = true;
    try {
      final group = HotspotInfo.fromMap((await channel.invokeMethod<Map<Object?, Object?>>('groupStart', {'band': fiveGhz ? '5' : '2'}))!);
      if (gen != _gen) {
        await channel.invokeMethod<void>('groupStop');
        throw PlatformException(code: 'group', message: 'stopped');
      }
      if (group.address != null && group.address!.isNotEmpty) {
        _group = true;
        return group;
      }
      await channel.invokeMethod<void>('groupStop');
    } on PlatformException catch (e) {
      if (gen != _gen || e.message == 'stopped') rethrow;
      // No Wi-Fi Direct, Wi-Fi off, or the radio busy: the local hotspot needs none of them.
      wifiOff = fiveGhz && e.message == 'wifi_off';
    } finally {
      if (gen == _gen) _startingGroup = false;
    }
    if (gen != _gen) throw PlatformException(code: 'hotspot', message: 'stopped');
    _group = false;
    final local = HotspotInfo.fromMap((await channel.invokeMethod<Map<Object?, Object?>>('hotspotStart'))!, wifiOff: wifiOff);
    if (gen != _gen) {
      await channel.invokeMethod<void>('hotspotStop');
      throw PlatformException(code: 'hotspot', message: 'stopped');
    }
    if (local.address == null || local.address!.isEmpty) {
      await channel.invokeMethod<void>('hotspotStop');
      throw PlatformException(code: 'no_address', message: 'no_address');
    }
    return local;
  }

  @override
  Future<void> stop() async {
    ++_gen;
    final group = _group || _startingGroup;
    _group = false;
    _startingGroup = false;
    await channel.invokeMethod<void>(group ? 'groupStop' : 'hotspotStop');
  }

  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) async => HotspotInfo.fromMap((await channel.invokeMethod<Map<Object?, Object?>>(
      'hotspotJoin', {'ssid': ssid, 'passphrase': passphrase, 'security': security, if (band != null) 'band': band.code}))!);

  @override
  Future<void> leave() => channel.invokeMethod<void>('hotspotLeave');

  /// WifiJoin.rejoin: one reconnect attempt on the saved network request (#346).
  @override
  Future<Rejoined> rejoin() async => (await channel.invokeMethod<bool>('hotspotRejoin') ?? false) ? Rejoined.back : Rejoined.notYet;

  @override
  Future<int> joinedNetwork() async => await channel.invokeMethod<int>('hotspotJoinedNetwork') ?? 0;

  @override
  Future<bool> openWifiPanel({bool always = false}) async => await channel.invokeMethod<bool>('openWifiPanel', {'always': always}) ?? false;

  @override
  Future<int> otherWifi() async => _group ? await channel.invokeMethod<int>('otherWifi') ?? 0 : 0;

  @override
  Future<bool> alive() async => await channel.invokeMethod<bool>(_group ? 'groupAlive' : 'hotspotAlive') ?? false;

  @override
  Future<bool> wifiOn() async => true; // the local hotspot starts with Wi-Fi off
}

/// No hotspot from the app (the user joins a network in the system's settings).
class NoHotspot implements Hotspot {
  const NoHotspot();

  @override
  bool get supported => false;

  @override
  bool get canJoin => false;

  @override
  bool get leavesWifi => false;

  @override
  Future<bool> permission() async => false;

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) => throw UnsupportedError('no hotspot on this platform');

  @override
  Future<void> stop() async {}

  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) => throw UnsupportedError('no joining on this platform');

  @override
  Future<void> leave() async {}

  @override
  Future<Rejoined> rejoin() async => Rejoined.notYet;

  @override
  Future<int> joinedNetwork() async => 0;

  @override
  Future<bool> openWifiPanel({bool always = false}) async => false;

  @override
  Future<int> otherWifi() async => 0;

  @override
  Future<bool> alive() async => false;

  @override
  Future<bool> wifiOn() async => true;
}

/// What a desktop's network looks like: a name that says nothing of the device (DISC-07), and a
/// passphrase drawn here, for each start.
({String ssid, String passphrase}) drawNetwork([Random? random]) {
  final r = random ?? Random.secure();
  const letters = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  const all = '${letters}23456789';
  String draw(int n, String from) => String.fromCharCodes([for (var i = 0; i < n; i++) from.codeUnitAt(r.nextInt(from.length))]);
  return (ssid: 'DIRECT-${draw(2, letters)}-medXfer', passphrase: draw(12, all));
}

/// Windows: a Wi-Fi Direct group this computer owns, joined as an ordinary Wi-Fi network
/// (WiFiDirectAdvertisementPublisher, "legacy" settings), through the runner's C++/WinRT
/// (hotspot.cpp). No Internet connection to share, no administrator rights (probe WP-C.1).
/// Windows serves the addresses on it, through its connection sharing, and accepts the phones.
/// When that sharing is taken by another card, it serves none: [DhcpServer] does, on the group's
/// address only, and Windows drops each phone after 2 minutes ([HotspotInfo.dropsClients]).
/// Another device's network is joined through Windows' Wi-Fi API (wifi_join.cpp), with a profile
/// of this user's that leaving deletes; the computer then goes back to its network.
class WindowsHotspot implements Hotspot {
  WindowsHotspot({this.channel = const MethodChannel('dev.medxfer.app/hotspot'), AddressServer? addressServer})
      : _addressServer = addressServer ?? _dhcpServer;

  final MethodChannel channel;
  final AddressServer _addressServer;
  void Function()? _closeDhcp;
  int _gen = 0;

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
    final gen = ++_gen;
    _closeDhcp?.call();
    _closeDhcp = null;
    final net = drawNetwork();
    final group = (await channel.invokeMapMethod<String, Object?>('start', {'ssid': net.ssid, 'passphrase': net.passphrase}))!;
    if (gen != _gen) {
      await channel.invokeMethod<void>('stop');
      throw PlatformException(code: 'stopped', message: 'stopped');
    }
    final address = '${group['address']}';
    final prefix = (group['prefix'] as num?)?.toInt() ?? 16;
    // Two servers on one network would answer each other's clients: ours only when Windows
    // serves none.
    final windowsDhcp = group['windowsDhcp'] == true;
    if (!windowsDhcp) {
      try {
        final close = await _addressServer(InternetAddress(address), prefix);
        if (gen != _gen) {
          close();
          await channel.invokeMethod<void>('stop');
          throw PlatformException(code: 'stopped', message: 'stopped');
        }
        _closeDhcp = close;
      } on SocketException catch (e) {
        await stop();
        throw PlatformException(code: 'hotspot', message: 'no address server: ${e.message}');
      }
    }
    String? text(String key) => switch (group[key]) { final String s when s.isNotEmpty => s, _ => null };
    return HotspotInfo(
      ssid: net.ssid,
      passphrase: net.passphrase,
      security: 1,
      address: address,
      net: NetInterface(name: '${group['name']}', index: (group['index'] as num?)?.toInt() ?? 0, addrs: ['$address/$prefix']),
      dropsClients: !windowsDhcp,
      addressHeldBy: text('heldBy'),
      sharingAddress: text('sharingAddress'),
    );
  }

  @override
  Future<void> stop() async {
    ++_gen;
    _closeDhcp?.call();
    _closeDhcp = null;
    await channel.invokeMethod<void>('stop');
  }

  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) async {
    final m = (await channel.invokeMapMethod<String, Object?>(
        'join', {'ssid': ssid, 'passphrase': passphrase, 'security': security, if (band != null) 'band': band.code}))!;
    final address = '${m['address']}';
    final prefix = (m['prefix'] as num?)?.toInt() ?? 24;
    return HotspotInfo(
      ssid: ssid,
      passphrase: passphrase,
      security: security,
      address: address,
      interfaces: ['${m['name']}'],
      net: NetInterface(name: '${m['name']}', index: (m['index'] as num?)?.toInt() ?? 0, addrs: ['$address/$prefix']),
      band: WifiBand.of((m['frequency'] as num?)?.toInt() ?? 0),
    );
  }

  @override
  Future<void> leave() => channel.invokeMethod<void>('leave');

  /// WifiJoin::Rejoin: the network's profile, kept, joined again within 25 s.
  @override
  Future<Rejoined> rejoin() async => Rejoined.ofWindows(await channel.invokeMethod<Object?>('rejoin'));

  /// The core's sockets follow Windows' routes: the card that joined is the computer's Wi-Fi.
  @override
  Future<int> joinedNetwork() async => 0;

  /// Turned on through Windows' radios, when the user lets apps do it; else its settings open.
  @override
  Future<bool> openWifiPanel({bool always = false}) async => await channel.invokeMethod<bool>('turnWifiOn') ?? false;

  /// The group is a second, virtual interface beside the computer's Wi-Fi (WP-C.1).
  @override
  Future<int> otherWifi() async => 0;

  @override
  Future<bool> alive() async => await channel.invokeMethod<bool>('alive') ?? false;

  @override
  Future<bool> wifiOn() async => await channel.invokeMethod<bool>('wifiOn') ?? true;
}

/// Runs a program: Process.run, or a fake in the tests.
typedef Runner = Future<ProcessResult> Function(String executable, List<String> arguments);

/// Linux: NetworkManager's hotspot on the Wi-Fi device (nmcli), 2.4 GHz. The network it was on
/// comes back at the stop. The passphrase goes through nmcli's arguments, seen by the local
/// users for an instant: a passphrase of this network only, drawn at each start.
class LinuxHotspot implements Hotspot {
  LinuxHotspot({Runner? run}) : _run = run ?? Process.run;

  final Runner _run;
  static const connection = 'medxfer-hotspot';
  String? _previous;
  int _gen = 0;

  @override
  bool get supported => true;

  @override
  bool get canJoin => false;

  @override
  bool get leavesWifi => true;

  @override
  Future<bool> permission() async => true;

  /// nmcli, or, without NetworkManager, a failure its callers read as one of nmcli's: never a
  /// ProcessException, which the app's callers do not expect (#381, M-24).
  Future<ProcessResult> _nmcli(List<String> args) async {
    try {
      return await _run('nmcli', args);
    } on ProcessException catch (e) {
      return ProcessResult(0, 127, '', 'nmcli not found (NetworkManager is needed): ${e.message}');
    }
  }

  Future<void> _teardown({String? fallbackPrevious}) async {
    await _nmcli(['connection', 'down', connection]);
    await _nmcli(['connection', 'delete', connection]);
    final previous = _previous ?? fallbackPrevious;
    _previous = null;
    if (previous != null) await _nmcli(['connection', 'up', previous]);
  }

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async {
    final gen = ++_gen;
    final devices = await _nmcli(['-t', '-f', 'DEVICE,TYPE', 'device']);
    if (gen != _gen) throw PlatformException(code: 'stopped', message: 'stopped');
    final device = [
      for (final l in '${devices.stdout}'.split('\n'))
        if (l.endsWith(':wifi')) l.substring(0, l.length - ':wifi'.length),
    ].firstOrNull;
    if (devices.exitCode == 127) throw PlatformException(code: 'hotspot', message: '${devices.stderr}');
    if (devices.exitCode != 0 || device == null) throw PlatformException(code: 'hotspot', message: 'no Wi-Fi device');
    final active = await _nmcli(['-t', '-f', 'NAME,DEVICE', 'connection', 'show', '--active']);
    if (gen != _gen) throw PlatformException(code: 'stopped', message: 'stopped');
    final previous = [
      for (final l in '${active.stdout}'.split('\n'))
        if (l.endsWith(':$device')) l.substring(0, l.length - ':$device'.length).replaceAll('\\:', ':'),
    ].firstOrNull;
    _previous = previous;
    await _nmcli(['connection', 'delete', connection]); // left by an earlier run, if any
    if (gen != _gen) throw PlatformException(code: 'stopped', message: 'stopped');
    final net = drawNetwork();
    final up = await _nmcli([
      'device', 'wifi', 'hotspot', 'ifname', device, 'con-name', connection, //
      'ssid', net.ssid, 'band', 'bg', 'password', net.passphrase,
    ]);
    if (gen != _gen) {
      await _teardown(fallbackPrevious: previous);
      throw PlatformException(code: 'stopped', message: 'stopped');
    }
    if (up.exitCode != 0) {
      await _teardown(fallbackPrevious: previous);
      throw PlatformException(code: 'hotspot', message: '${up.stderr}'.trim());
    }
    String? cidr;
    for (var i = 0; i < 20 && (cidr == null || cidr.isEmpty); i++) {
      if (gen != _gen) {
        await _teardown(fallbackPrevious: previous);
        throw PlatformException(code: 'stopped', message: 'stopped');
      }
      final ip = await _nmcli(['-g', 'IP4.ADDRESS', 'connection', 'show', connection]);
      cidr = '${ip.stdout}'.split('\n').first.split('|').first.trim();
      if (cidr.isEmpty) await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (gen != _gen) {
      await _teardown(fallbackPrevious: previous);
      throw PlatformException(code: 'stopped', message: 'stopped');
    }
    if (cidr == null || !cidr.contains('/')) {
      await _teardown(fallbackPrevious: previous);
      throw PlatformException(code: 'hotspot', message: 'the network has no address');
    }
    final index = (await NetworkInterface.list(includeLinkLocal: true)).where((i) => i.name == device).map((i) => i.index).firstOrNull ?? 0;
    if (gen != _gen) {
      await _teardown(fallbackPrevious: previous);
      throw PlatformException(code: 'stopped', message: 'stopped');
    }
    return HotspotInfo(
      ssid: net.ssid,
      passphrase: net.passphrase,
      security: 1,
      address: cidr.split('/').first,
      net: NetInterface(name: device, index: index, addrs: [cidr]),
      band: WifiBand.ghz24, // band bg
    );
  }

  @override
  Future<void> stop() async {
    ++_gen;
    await _teardown();
  }

  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) => throw UnsupportedError('joining is the system settings\' job');

  @override
  Future<void> leave() async {}

  @override
  Future<Rejoined> rejoin() async => Rejoined.notYet;

  @override
  Future<int> joinedNetwork() async => 0;

  @override
  Future<bool> openWifiPanel({bool always = false}) async => (await _nmcli(['radio', 'wifi', 'on'])).exitCode == 0;

  /// The card is the network's only: the Wi-Fi it was on is left ([leavesWifi]).
  @override
  Future<int> otherWifi() async => 0;

  /// The connection still active: NetworkManager gives the Wi-Fi device back to another network
  /// the user picks, ending it.
  @override
  Future<bool> alive() async {
    final active = await _nmcli(['-t', '-f', 'NAME', 'connection', 'show', '--active']);
    return '${active.stdout}'.split('\n').contains(connection);
  }

  @override
  Future<bool> wifiOn() async => '${(await _nmcli(['radio', 'wifi'])).stdout}'.trim() != 'disabled';
}

Hotspot systemHotspot() {
  if (Platform.isAndroid) return AndroidHotspot();
  if (Platform.isWindows) return WindowsHotspot();
  if (Platform.isLinux) return LinuxHotspot();
  return const NoHotspot();
}
