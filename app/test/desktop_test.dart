// The desktop layout (mockup « 10. Bureau ») on the fake core: the side menu and its pages,
// files and folders chosen together, and the connection beside them (WP-B.8, 27 October).
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/app.dart';
import 'package:medxfer/app_state.dart';
import 'package:medxfer/connection/connection.dart';
import 'package:medxfer/core/core.dart';
import 'package:medxfer/core/fake_core.dart';
import 'package:medxfer/media/media_player.dart';
import 'package:medxfer/platform/library.dart';
import 'package:medxfer/platform/open_folder.dart';
import 'package:medxfer/platform/open_with.dart';
import 'package:medxfer/platform/cable.dart';
import 'package:medxfer/platform/file_picker.dart';
import 'package:medxfer/platform/firewall.dart';
import 'package:medxfer/platform/folders.dart';
import 'package:medxfer/platform/hotspot.dart';
import 'package:medxfer/platform/network.dart';
import 'package:medxfer/settings.dart';
import 'package:medxfer/transfer/history.dart';

class _TestFolders implements Folders {
  const _TestFolders();
  @override
  Future<String> dataDir() async => '/tmp/medxfer-test/data';
  @override
  Future<String> downloadDir() async => '/tmp/medxfer-test/out';
}

/// The system's dialogs: these files, then this folder, each time.
class _Picker implements FilePicker {
  const _Picker(this.paths, this.folderPath);
  final List<String> paths;
  final String folderPath;
  @override
  bool get supported => true;
  @override
  bool get folders => true;
  @override
  Future<Picked> files() async => Picked(paths: paths);
  @override
  Future<String?> folder() async => folderPath;
  @override
  Future<void> close(List<OpenFile> files) async {}
}

/// A video or a song of the basket, played (WP-8.2b): what was asked of it.
class _Player extends MediaPlayer {
  _Player(this.log);
  final List<String> log;
  MediaEntry? _m;
  bool _playing = false;
  Duration _at = Duration.zero;
  double _volume = 1;

  @override
  Future<void> open(MediaEntry m) async {
    _m = m;
    _at = Duration.zero;
    log.add('open ${m.name}');
    notifyListeners();
  }

  @override
  bool get ready => _m != null;
  @override
  bool get playing => _playing;
  @override
  bool get finished => false;
  @override
  Duration get position => _at;
  @override
  Duration get duration => const Duration(minutes: 3);
  @override
  double get volume => _volume;
  @override
  double get aspect => 16 / 9;
  @override
  String? get error => null;
  @override
  Future<void> play() async {
    _playing = true;
    log.add('play');
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    log.add('pause');
    notifyListeners();
  }

  @override
  Future<void> seek(Duration to) async {
    _at = to;
    log.add('seek ${to.inSeconds}');
    notifyListeners();
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
    log.add('volume ${(volume * 10).round()}');
    notifyListeners();
  }

  @override
  Widget view({BoxFit fit = BoxFit.contain}) => const SizedBox.expand(key: Key('video-view'));
}

class _Players implements MediaPlayers {
  final log = <String>[];
  @override
  bool get supported => true;
  @override
  MediaPlayer create() => _Player(log);
}

class _OpenWith implements OpenWith {
  final files = <String>[];
  @override
  bool get supported => true;
  @override
  Future<bool> open(MediaEntry m) async => openFile(m.path, mimeOf(m));
  @override
  Future<bool> share(MediaEntry m) async => false;
  @override
  Future<bool> openFile(String path, String mime) async {
    files.add('$path $mime');
    return true;
  }

  @override
  Future<bool> shareFile(String path, String mime) async => false;
}

/// The system's file manager: what it was given to open.
class _Opener implements FolderOpener {
  final opened = <String>[];
  @override
  bool get supported => true;
  @override
  Future<void> open(String folder) async => opened.add(folder);
}

const _media = ['/home/a/plage.jpg', '/home/a/concert.mp4', '/home/a/mariage.mp4', '/home/a/chanson.mp3', '/home/a/rapport.pdf', '/home/a/notes.txt'];

const _file = '/home/a/rapport.pdf';
const _folder = '/home/a/Vacances 2026';

FakeCore _core() => FakeCore()
  ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'PC Naruto'})]))
  ..on('scan', (_) => const FakeAnswer(replies: [
        CoreEvent('peers_list', data: [
          {'device_name': 'medXfer-1A2B', 'trusted_alias': 'Galaxy A57', 'host_ip': '192.168.1.30', 'port': 18887},
          {'device_name': 'medXfer-91c0', 'host_ip': '192.168.1.40', 'port': 18887},
        ]),
      ]))
  ..on('send', (_) => const FakeAnswer(broadcast: [CoreEvent('file_offered', data: {'file_name': 'rapport.pdf', 'file_size': 2048})]));

/// A PC's wired cards (WP-E.2, WP-E.3 of the cable plan): an address given, a sharing's left.
class _Cable implements CableLink {
  _Cable({this.given = const {}, this.manual});

  final Set<String> given;
  final ManualAddress? manual;

  @override
  Future<Set<String>> check() async => given;

  @override
  Future<void> release() async {}

  @override
  Future<ManualAddress?> manualAddress() async => manual;
}

/// Windows' firewall of the second PC of the real test of 1 November: medXfer let in on the
/// cable only; allowed once the user agrees.
class _Firewall implements Firewall {
  bool allowed = false;

  @override
  Future<List<FirewallNetwork>> status() async => [FirewallNetwork(name: 'TECNO POP 7', category: 'private', allowed: allowed)];

  @override
  Future<bool> allow() async => allowed = true;
}

/// The network a computer creates (WP-C.2 of the J6c plan), as WindowsHotspot gives it.
class _PcHotspot implements Hotspot {
  _PcHotspot({this.leavesWifi = false, this.dropsClients = false, this.wifi = true});

  final log = <String>[];

  /// The computer's Wi-Fi (#219); turned on by [openWifiPanel].
  bool wifi;

  @override
  bool get supported => true;

  @override
  bool get canJoin => false;

  /// Linux: the Wi-Fi it was on is left while the network runs.
  @override
  final bool leavesWifi;

  /// Windows without its connection sharing: the phones dropped every 2 minutes.
  final bool dropsClients;

  @override
  Future<bool> permission() async => true;

  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async {
    log.add('start');
    return HotspotInfo(
      ssid: 'DIRECT-AB-medXfer',
      passphrase: 'K7XQ2MPRT9ZD',
      security: 1,
      address: '192.168.137.1',
      net: const NetInterface(name: 'Connexion au réseau local* 2', index: 23, addrs: ['192.168.137.1/24']),
      dropsClients: dropsClients,
      addressHeldBy: dropsClients ? 'Ethernet' : null,
      sharingAddress: dropsClients ? '192.168.137.1' : null,
    );
  }

  @override
  Future<void> stop() async => log.add('stop');

  @override
  Future<HotspotInfo> join(String ssid, String passphrase, {int security = 1, WifiBand? band}) => throw UnsupportedError('no');

  @override
  Future<void> leave() async {}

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
  Future<bool> alive() async => true;

  @override
  Future<int> otherWifi() async => 0;

  @override
  Future<bool> wifiOn() async => wifi;
}

Future<AppState> _app(
  WidgetTester tester,
  FakeCore core, {
  Hotspot hotspot = const NoHotspot(),
  CableLink cable = const NoCableLink(),
  Firewall firewall = const NoFirewall(),
  List<String> files = const [_file],
  MediaPlayers players = const NoMediaPlayers(),
  OpenWith openWith = const NoOpenWith(),
  FolderOpener folderOpener = const NoFolderOpener(),
}) async {
  final state = AppState(
    core: core,
    folders: const _TestFolders(),
    filePicker: _Picker(files, _folder),
    players: players,
    openWith: openWith,
    folderOpener: folderOpener,
    history: MemoryHistoryStore(),
    desktop: true,
    hotspot: hotspot,
    cable: cable,
    firewall: firewall,
  );
  tester.platformDispatcher.localesTestValue = [const Locale('fr')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MedxferApp(state: state, settings: AppSettings()));
  await state.start();
  await tester.pumpAndSettle();
  return state;
}

/// Pumps a few frames: a transfer screen's waiting bar never settles.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('WP-8.2b: ⤢ on the basket\'s photos, videos, songs and PDF; a video played at the keyboard, its neighbour by Ctrl →', (tester) async {
    final players = _Players();
    final opener = _Opener();
    await _app(tester, _core(), files: _media, players: players, openWith: _OpenWith(), folderOpener: opener);
    await tester.tap(find.byKey(const Key('pick-files')));
    await tester.pumpAndSettle();
    for (final i in [0, 1, 2, 3, 4]) {
      expect(find.byKey(ValueKey('basket-open-$i')), findsOneWidget, reason: _media[i]);
    }
    expect(find.byKey(const ValueKey('basket-open-5')), findsNothing, reason: 'a text: nothing to open it with here');

    // The PDF: the system's app for PDFs, as a double click (no reader of PDF on a computer yet;
    // through the « Ouvrir avec » window, nothing opened, real test of 25 November 2026).
    await tester.tap(find.byKey(const ValueKey('basket-open-4')));
    await tester.pump();
    expect(opener.opened, ['/home/a/rapport.pdf']);

    // The second video: among the two videos of the basket.
    await tester.tap(find.byKey(const ValueKey('basket-open-2')));
    await tester.pumpAndSettle();
    expect(find.text('mariage.mp4'), findsOneWidget);
    expect(find.textContaining('2 / 2'), findsOneWidget);
    expect(players.log, ['open mariage.mp4', 'play']);
    expect(find.byKey(const Key('video-view')), findsOneWidget);
    expect(find.text('Espace'), findsOneWidget, reason: 'the keys, written below');

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(players.log.last, 'pause');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(players.log.last, 'seek 5');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(players.log.last, 'volume 9');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('concert.mp4'), findsOneWidget, reason: 'its neighbour');
    expect(find.textContaining('1 / 2'), findsOneWidget);

    // F: the whole window; Échap leaves it, then closes.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pump();
    expect(find.byKey(const Key('player-close')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byKey(const Key('player-close')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('drop-card')), findsOneWidget, reason: 'back to the Accueil');
  });

  testWidgets('WP-8.2b: a photo of the basket, zoomed by the wheel; Espace takes it out of the selection, as « Sélectionner »', (tester) async {
    final state = await _app(tester, _core(), files: _media, players: _Players(), openWith: _OpenWith());
    await tester.tap(find.byKey(const Key('pick-files')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('basket-open-0')));
    await tester.pumpAndSettle();
    expect(find.text('plage.jpg'), findsOneWidget);
    expect(find.textContaining('Ajusté à la fenêtre'), findsOneWidget);
    expect(find.byKey(const Key('desktop-play')), findsNothing, reason: 'a photo has no controls');
    expect(state.selection.contains('/home/a/plage.jpg'), isTrue);

    final at = tester.getCenter(find.byKey(const ValueKey('desktop-photo-/home/a/plage.jpg')));
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(at));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -300)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ajusté à la fenêtre'), findsNothing, reason: 'zoomed in');
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.pumpAndSettle();
    expect(find.textContaining('Ajusté à la fenêtre'), findsOneWidget, reason: '0: back to the window');

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(state.selection.contains('/home/a/plage.jpg'), isFalse);
  });

  testWidgets('the side menu: this computer, and its pages', (tester) async {
    await _app(tester, _core());
    expect(find.byKey(const Key('side-menu')), findsOneWidget);
    expect(find.text('Cet appareil : PC Naruto'), findsOneWidget);
    expect(find.text('Déposez ici des fichiers ou des dossiers'), findsOneWidget);
    expect(find.text('Connexion'), findsOneWidget);

    expect(find.byKey(const Key('nav-receive')), findsNothing, reason: 'no page Recevoir: its folder is in the settings');
    await tester.tap(find.byKey(const Key('nav-history')));
    await tester.pumpAndSettle();
    expect(find.text('Aucun transfert pour le moment.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('nav-trusted')));
    await tester.pumpAndSettle();
    expect(find.text('Aucun appareil de confiance pour le moment.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    expect(find.text('Dossier de réception'), findsOneWidget);
    expect(find.byKey(const Key('dev-mode')), findsOneWidget);
    await tester.tap(find.byKey(const Key('nav-home')));
    await tester.pumpAndSettle();
    expect(find.text('Accueil'), findsOneWidget);
    expect(find.byKey(const Key('drop-card')), findsOneWidget);
  });

  testWidgets('27 Oct.: the window open, this computer is seen by its network, whatever the page', (tester) async {
    final core = _core();
    await _app(tester, core);
    expect(core.calls.where((c) => c.action == 'set_discoverable').last.payload, {'on': true});
    expect(core.calls.where((c) => c.action == 'scan'), isNotEmpty);
    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nav-home')));
    await tester.pumpAndSettle();
    expect(core.calls.where((c) => c.action == 'set_discoverable').last.payload, {'on': true}, reason: 'a page is no reason to hide');
  });

  testWidgets('WP-B.8: files and a folder, chosen one after the other, go to the connected device in one transfer', (tester) async {
    final core = _core();
    await _app(tester, core);
    await tester.tap(find.byKey(const Key('pick-files')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-folder')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-files'))); // chosen again: still once
    await tester.pumpAndSettle();
    expect(find.textContaining('2 éléments'), findsOneWidget);
    expect(find.text('rapport.pdf'), findsOneWidget);
    expect(find.text('Vacances 2026'), findsOneWidget);
    // Not connected: nothing to send to yet.
    expect(find.byKey(const Key('send')), findsNothing);
    expect(find.byKey(const Key('connect-to-send')), findsOneWidget);

    core.emit(const CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Galaxy A57'}));
    await tester.pumpAndSettle();
    expect(find.text('Envoyer à Galaxy A57'), findsOneWidget);
    expect(core.calls.where((c) => c.action == 'send'), isEmpty, reason: 'connected, not sent yet');
    await tester.tap(find.byKey(const Key('send')));
    await _frames(tester);
    expect(core.calls.where((c) => c.action == 'send').single.payload, {
      'paths': [_file, _folder],
    });
    expect(find.byKey(const Key('basket')), findsNothing, reason: 'the list is emptied once sent');
  });

  testWidgets('27 Oct.: the devices of the same network are connected, not sent to; one not trusted asks its PIN', (tester) async {
    final core = _core()..on('pair', (_) => const FakeAnswer(broadcast: [CoreEvent('pin_needed', data: {'target': '192.168.1.40:18887'})]));
    await _app(tester, core);
    expect(find.text('De confiance · connexion sans code'), findsOneWidget);
    expect(find.text('Il affichera un PIN à taper ici'), findsOneWidget);

    await tester.tap(find.byKey(const Key('pick-files')));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('device-192.168.1.40')), matching: find.byType(FilledButton)));
    await tester.pumpAndSettle();
    expect(core.calls.where((c) => c.action == 'pair').single.payload, containsPair('ip', '192.168.1.40'));
    expect(find.text('medXfer-91c0'), findsWidgets, reason: 'the PIN window names the device');
    expect(core.calls.where((c) => c.action == 'send'), isEmpty, reason: 'connecting sends nothing');
  });

  testWidgets('WP-E.3: a PC by cable and by Wi-Fi offers both, and the one picked is used; by cable alone, said', (tester) async {
    final core = _core()
      ..on('scan', (_) => const FakeAnswer(replies: [
            CoreEvent('peers_list', data: [
              {
                'device_name': 'medXfer-1c6e', 'host_ip': '169.254.57.98', 'port': 18887,
                'paths': [{'ip': '169.254.57.98', 'kind': 'ethernet'}, {'ip': '192.168.42.91', 'kind': 'wifi'}],
              },
              {'device_name': 'medXfer-77aa', 'host_ip': '169.254.9.9', 'port': 18887, 'paths': [{'ip': '169.254.9.9', 'kind': 'ethernet'}]},
            ]),
          ]))
      ..on('pair', (_) => const FakeAnswer());
    await _app(tester, core);
    expect(find.textContaining('Relié par câble et par Wi-Fi : choisissez'), findsOneWidget);
    expect(find.text('Il affichera un PIN à taper ici · par câble'), findsOneWidget);
    final wifi = find.byKey(const Key('device-169.254.57.98-wifi-192.168.42.91'));
    expect(find.descendant(of: wifi, matching: find.text('Wi-Fi')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('device-169.254.57.98-cable-169.254.57.98')), matching: find.text('Câble')), findsOneWidget);
    await tester.tap(find.descendant(of: wifi, matching: find.byType(FilledButton)));
    await tester.pumpAndSettle();
    expect(core.calls.where((c) => c.action == 'pair').single.payload, containsPair('ip', '192.168.42.91'),
        reason: 'the path the user picked, not the first one (decision E2)');
    // Real test of 1 November: while the attempt runs, the button tried says so, and no other
    // attempt starts (13 in 2 s then).
    expect(find.descendant(of: wifi, matching: find.text('Connexion…')), findsOneWidget);
    final cable = find.byKey(const Key('device-169.254.57.98-cable-169.254.57.98'));
    expect(tester.widget<FilledButton>(find.descendant(of: cable, matching: find.byType(FilledButton))).onPressed, isNull);
    // No answer at all: the buttons come back after connectingLimit.
    await tester.pump(Connection.connectingLimit);
    expect(find.descendant(of: wifi, matching: find.text('Wi-Fi')), findsOneWidget);
  });

  testWidgets("WP-E.3: the PIN gives an address per network; the cable's notices are said", (tester) async {
    final core = _core()
      ..on('pair_pin_show', (_) => const FakeAnswer(replies: [
            CoreEvent('pair_pin_shown', data: {
              'pin': '054 461', 'expires': 1900000000, 'address': '192.168.42.174:18887', 'instance': 'medXfer-7810',
              'addresses': [{'address': '169.254.185.66:18887', 'kind': 'ethernet'}, {'address': '192.168.42.174:18887', 'kind': 'wifi'}],
            }),
          ]));
    final state = await _app(tester, core, cable: _Cable(given: {'enp0s25'}, manual: const ManualAddress(card: 'Ethernet', address: '192.168.137.1')));
    expect(find.byKey(const Key('cable-given-enp0s25')), findsOneWidget);
    expect(find.textContaining('192.168.137.1'), findsOneWidget);
    await tester.tap(find.byKey(const Key('not-listed')));
    await tester.pumpAndSettle();
    expect(find.text('Câble : 169.254.185.66:18887'), findsOneWidget);
    expect(find.text('Wi-Fi : 192.168.42.174:18887'), findsOneWidget);
    await state.cable.stop();
  });

  testWidgets("2 November: a wired card's address set by hand is said, with the way back to automatic", (tester) async {
    final state = await _app(tester, _core(), cable: _Cable(manual: const ManualAddress(card: 'Ethernet', address: '192.168.10.2')));
    expect(find.byKey(const Key('cable-manual')), findsOneWidget);
    expect(find.textContaining('« Ethernet » est réglée à la main (192.168.10.2)'), findsOneWidget);
    expect(find.textContaining('Automatique (DHCP)'), findsOneWidget);
    expect(find.byKey(const Key('cable-sharing-left')), findsNothing);
    await state.cable.stop();
  });

  testWidgets('real test of 1 November: the firewall keeps medXfer out of a network, said first, let in by the button', (tester) async {
    final state = await _app(tester, _core(), firewall: _Firewall());
    expect(find.byKey(const Key('firewall-blocks')), findsOneWidget);
    expect(find.textContaining('« TECNO POP 7 » (privé)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('firewall-allow')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('firewall-blocks')), findsNothing);
    state.firewall.stop();
  });

  testWidgets('one item removed, then all', (tester) async {
    await _app(tester, _core());
    await tester.tap(find.byKey(const Key('pick-files')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-folder')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('basket-remove-0')));
    await tester.pumpAndSettle();
    expect(find.text('rapport.pdf'), findsNothing);
    expect(find.text('Vacances 2026'), findsOneWidget);
    await tester.tap(find.byKey(const Key('basket-clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('basket')), findsNothing);
  });

  testWidgets('WP-C.3: this computer creates its network; the session over, it stops', (tester) async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_show', (_) => const FakeAnswer(replies: [
            CoreEvent('pair_show', data: {'uri': 'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=192.168.137.1&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000', 'expires': 1900000000, 'instance': 'medXfer-7810'}),
          ]))
      ..on('pair_pin_show', (_) => const FakeAnswer(replies: [
            CoreEvent('pair_pin_shown', data: {'pin': '054 461', 'expires': 1900000000, 'address': '192.168.137.1:18887', 'instance': 'medXfer-7810'}),
          ]));
    final h = _PcHotspot();
    await _app(tester, core, hotspot: h);
    expect(find.byKey(const Key('hotspot-leaves-wifi')), findsNothing);
    await tester.tap(find.byKey(const Key('hotspot-start')));
    await _frames(tester);
    expect(h.log, ['start']);
    expect(core.calls.where((c) => c.action == 'set_network_info').last.payload, {
      'interfaces': [
        {'name': 'Connexion au réseau local* 2', 'index': 23, 'addrs': ['192.168.137.1/24']},
      ],
    });
    expect(find.text('Point d\'accès actif'), findsOneWidget);
    expect(find.byKey(const Key('hotspot-unstable')), findsNothing);

    // The phone scanned the QR code: paired, the screen closes, the network stays for the session.
    core.emit(const CoreEvent('paired', data: {'ip': '192.168.137.20', 'device_name': 'Galaxy A57'}));
    await _frames(tester);
    expect(find.text('Point d\'accès actif'), findsNothing);
    expect(h.log, ['start']);
    core.emit(const CoreEvent('disconnected', data: {'reason': 'peer requested disconnect'}));
    await _frames(tester);
    expect(h.log, ['start', 'stop']);
    expect(core.calls.where((c) => c.action == 'set_network_info').last.payload, {'enumerate': true});
  });

  testWidgets('J6c: under Linux, the Wi-Fi left while the network runs is said before and during', (tester) async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_show', (_) => const FakeAnswer())
      ..on('pair_pin_show', (_) => const FakeAnswer());
    await _app(tester, core, hotspot: _PcHotspot(leavesWifi: true));
    expect(find.byKey(const Key('hotspot-leaves-wifi')), findsOneWidget);
    await tester.tap(find.byKey(const Key('hotspot-start')));
    await _frames(tester);
    expect(find.text("Wi-Fi de ce PC quitté le temps du partage, retrouvé à l'arrêt"), findsOneWidget);
  });

  testWidgets('#219: its Wi-Fi off, the network screen says it needs it, and the button brings the network', (tester) async {
    final old = Connection.hotspotCheck;
    Connection.hotspotCheck = const Duration(milliseconds: 50);
    addTearDown(() => Connection.hotspotCheck = old);
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_show', (_) => const FakeAnswer(replies: [
            CoreEvent('pair_show', data: {'uri': 'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=192.168.137.1&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000', 'expires': 1900000000, 'instance': 'medXfer-7810'}),
          ]))
      ..on('pair_pin_show', (_) => const FakeAnswer(replies: [
            CoreEvent('pair_pin_shown', data: {'pin': '054 461', 'expires': 1900000000, 'address': '192.168.137.1:18887', 'instance': 'medXfer-7810'}),
          ]));
    final h = _PcHotspot(wifi: false);
    await _app(tester, core, hotspot: h);
    await tester.tap(find.byKey(const Key('hotspot-start')));
    await _frames(tester);
    expect(find.byKey(const Key('hotspot-wifi-off')), findsOneWidget);
    expect(find.text('Le Wi-Fi de cet appareil est désactivé'), findsOneWidget);
    expect(h.log, isEmpty); // no try, no error

    await tester.tap(find.byKey(const Key('hotspot-turn-wifi-on')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
    await _frames(tester);
    expect(h.log, ['wifi on', 'start']);
    expect(find.byKey(const Key('hotspot-wifi-off')), findsNothing);
    expect(find.byKey(const Key('my-qr')), findsOneWidget);
    await tester.tap(find.byTooltip('Retour'));
    await _frames(tester);
  });

  testWidgets('WP-C.5: Windows without its connection sharing says the phones will be dropped, and why', (tester) async {
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_show', (_) => const FakeAnswer(replies: [
            CoreEvent('pair_show', data: {'uri': 'medxfer://v1/pair?fp=BDIT4HBWQWRXEBCU2SDYMPXJ6BOEMDZ3ESH7UVXEYYCGO2NW7JSA&a=169.254.121.148&p=18887&s=q3Lk9xYd0r_2mWz8Vt1pAg&exp=1900000000', 'expires': 1900000000, 'instance': 'medXfer-7810'}),
          ]))
      ..on('pair_pin_show', (_) => const FakeAnswer(replies: [
            CoreEvent('pair_pin_shown', data: {'pin': '054 461', 'expires': 1900000000, 'address': '169.254.121.148:18887', 'instance': 'medXfer-7810'}),
          ]));
    await _app(tester, core, hotspot: _PcHotspot(dropsClients: true));
    await tester.tap(find.byKey(const Key('hotspot-start')));
    await _frames(tester);
    final warning = find.byKey(const Key('hotspot-unstable'));
    expect(warning, findsOneWidget);
    expect(find.descendant(of: warning, matching: find.textContaining("« Ethernet » détient l'adresse 192.168.137.1")), findsOneWidget);
  });

  testWidgets("J6c: a session lost keeps this computer's network for the device to come back; then it stops", (tester) async {
    final old = Connection.rejoinFor;
    Connection.rejoinFor = const Duration(seconds: 30);
    addTearDown(() => Connection.rejoinFor = old);
    final core = _core()
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('pair_show', (_) => const FakeAnswer())
      ..on('pair_pin_show', (_) => const FakeAnswer());
    final h = _PcHotspot();
    await _app(tester, core, hotspot: h);
    await tester.tap(find.byKey(const Key('hotspot-start')));
    await _frames(tester);
    core.emit(const CoreEvent('paired', data: {'ip': '192.168.137.20', 'device_name': 'Galaxy A57'}));
    await _frames(tester);
    // The session timed out (the phone dropped by Windows, not back within 15 s): kept.
    core.emit(const CoreEvent('reconnecting', data: {}));
    core.emit(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));
    await _frames(tester);
    expect(h.log, ['start'], reason: 'stopped, the phone had no network to come back to');
    // Back: the session, and the network stays.
    core.emit(const CoreEvent('paired', data: {'ip': '192.168.137.20', 'device_name': 'Galaxy A57'}));
    await tester.pump(const Duration(seconds: 40));
    expect(h.log, ['start']);
    // Lost again, not back: stopped after rejoinFor.
    core.emit(const CoreEvent('disconnected', data: {'reason': 'connection timed out'}));
    await tester.pump(const Duration(seconds: 31));
    expect(h.log, ['start', 'stop']);
  });

  testWidgets('J7: the selection to a browser: the page shown with it, its paths offered at the start', (tester) async {
    final core = _core()
      ..on('web_share_start', (_) => const FakeAnswer(replies: [
            CoreEvent('web_share_started', data: {
              'url': 'https://192.168.1.20:19999/s#t=0123456789abcdef0123456789abcdef',
              'pin': '054461',
              'fingerprint': '9E:81',
              'addr': '192.168.1.20',
              'port': 19999,
              'receive': true,
            }),
          ]))
      ..on('web_share_stop', (_) => const FakeAnswer());
    final state = await _app(tester, core);
    await tester.tap(find.byKey(const Key('pick-files')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-folder')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('send-browser')));
    await tester.tap(find.byKey(const Key('send-browser')));
    await tester.pumpAndSettle();
    expect(state.selection.count, 2, reason: 'kept: the same files may go to a device with medXfer too');
    expect([for (final d in state.webShare.draft) d.name], ['rapport.pdf', 'Vacances 2026']);
    expect(find.text('rapport.pdf'), findsOneWidget); // listed on the page, offered at the start
    expect(find.text('Vacances 2026'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('web-share-start')));
    await tester.tap(find.byKey(const Key('web-share-start')));
    await tester.pumpAndSettle();
    expect(core.calls.firstWhere((c) => c.action == 'web_share_start').payload['paths'], [_file, _folder]);
    expect((state.webShare.session != null, state.webShare.draft.isEmpty), (true, true));
  });

  testWidgets('#461: desktop audio persists in side menu MiniAudioPlayer without overflow', (tester) async {
    final players = _Players();
    final core = _core()
      ..on('set_discoverable', (_) => const FakeAnswer())
      ..on('trust_list', (_) => const FakeAnswer());
    final state = await _app(tester, core, files: _media, players: players, openWith: _OpenWith());
    await tester.tap(find.byKey(const Key('pick-files')));
    await tester.pumpAndSettle();
    // _media[3] is the song in the desktop basket.
    await tester.tap(find.byKey(const ValueKey('basket-open-3')));
    await tester.pumpAndSettle();
    expect(state.audio.playing, isTrue);

    await tester.tap(find.byKey(const Key('player-close')));
    await tester.pumpAndSettle();
    expect(state.audio.playing, isTrue);
    expect(find.byKey(const Key('mini-audio-player')), findsOneWidget);

    await tester.tap(find.byKey(const Key('mini-audio-close')));
    await tester.pumpAndSettle();
    expect(state.audio.active, isFalse);
    expect(find.byKey(const Key('mini-audio-player')), findsNothing);
  });
}
