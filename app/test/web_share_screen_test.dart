// « Partager avec un navigateur » (WP-W.5 of the J7 plan) on the fake core: what is offered,
// edited before and during the session, the QR code and PIN, the guest's upload accepted, and
// the screen left and found again with the session still running (real test of 10 November).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/app.dart';
import 'package:medxfer/app_state.dart';
import 'package:medxfer/core/core.dart';
import 'package:medxfer/core/fake_core.dart';
import 'package:medxfer/platform/file_picker.dart';
import 'package:medxfer/platform/folders.dart';
import 'package:medxfer/platform/hotspot.dart';
import 'package:medxfer/platform/library.dart';
import 'package:medxfer/settings.dart';
import 'package:medxfer/transfer/history.dart';
import 'package:medxfer/widgets/qr_view.dart';

class _Folders implements Folders {
  const _Folders();
  @override
  Future<String> dataDir() async => '/tmp/medxfer-test/data';
  @override
  Future<String> downloadDir() async => '/tmp/medxfer-test/out';
}

/// Android's picker: files open already, a new descriptor each time.
class _Picker implements FilePicker {
  int _fd = 40;
  final closed = <int>[];

  @override
  bool get supported => true;
  @override
  bool get folders => false;
  @override
  Future<Picked> files() async => Picked(files: [OpenFile(fd: ++_fd, name: 'Vacances-$_fd.mp4')]);
  @override
  Future<String?> folder() async => null;
  @override
  Future<void> close(List<OpenFile> files) async => closed.addAll([for (final f in files) f.fd]);
}

class _FakeHotspot extends NoHotspot {
  _FakeHotspot(this.info, {this.lowBandInfo});
  final HotspotInfo info;
  final HotspotInfo? lowBandInfo;
  final startedFiveGhz = <bool>[];

  @override
  bool get supported => true;
  @override
  Future<bool> permission() async => true;
  @override
  Future<HotspotInfo> start({bool fiveGhz = true}) async {
    startedFiveGhz.add(fiveGhz);
    return !fiveGhz && lowBandInfo != null ? lowBandInfo! : info;
  }
  @override
  Future<bool> alive() async => true;
}

class _SelfLibrary extends NoLibrary {
  _SelfLibrary(this.info);
  final SelfAppInfo info;
  int _fd = 80;
  final opened = <List<({String path, String name})>>[];

  @override
  bool get supported => true;
  @override
  Future<SelfAppInfo?> selfApp() async => info;
  @override
  Future<List<OpenFile>> open(List<({String path, String name})> files) async {
    opened.add(files);
    return [for (final f in files) OpenFile(fd: ++_fd, name: f.name)];
  }
}

const _started = CoreEvent('web_share_started', data: {
  'url': 'https://192.168.1.20:19999/s#t=0123456789abcdef0123456789abcdef',
  'token': '0123456789abcdef0123456789abcdef',
  'pin': '054461',
  'fingerprint': '9E:81:F2:40',
  'addr': '192.168.1.20',
  'port': 19999,
  'receive': true,
  'expires': '2026-11-10T12:00:00Z',
  'items': [
    {'id': '0', 'name': 'Vacances-41.mp4', 'size': 2048},
  ],
});

void main() {
  testWidgets('J7: chosen, edited, started; more added and withdrawn; the upload accepted; the screen left and found again, the session running', (tester) async {
    final picker = _Picker();
    final core = FakeCore()
      ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'Galaxy A57', 'instance': 'medXfer-7810'})]))
      ..on('web_share_start', (_) => const FakeAnswer(replies: [_started]))
      ..on('web_share_answer', (_) => const FakeAnswer())
      ..on('web_share_add', (_) => const FakeAnswer(replies: [
            CoreEvent('web_share_added', data: {
              'count': 2,
              'items': [
                {'id': '1', 'name': 'Vacances-43.mp4', 'size': 10},
              ],
            }),
          ]))
      ..on('web_share_remove', (p) => FakeAnswer(replies: [CoreEvent('web_share_removed', data: {'id': p['id']})]))
      ..on('web_share_stop', (_) => const FakeAnswer(broadcast: [CoreEvent('web_share_closed', data: {'reason': 'stopped'})]));
    final state = AppState(core: core, folders: const _Folders(), filePicker: picker, history: MemoryHistoryStore());
    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MedxferApp(state: state, settings: AppSettings()));
    await state.start();
    await tester.pumpAndSettle();

    Future<void> openScreen() async {
      await tester.tap(find.byKey(const Key('home-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('menu-browser')));
      await tester.pumpAndSettle();
    }

    await openScreen();
    expect(find.text('Aucun : l’invité pourra seulement vous envoyer des fichiers.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('web-share-files')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('web-share-files')));
    await tester.pumpAndSettle();
    expect(find.text('Vacances-41.mp4'), findsOneWidget);
    expect(find.text('Vacances-42.mp4'), findsOneWidget);
    // Withdrawn before the start: its file, open already, closed.
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('web-share-draft-1')), matching: find.byIcon(Icons.close_rounded)));
    await tester.pumpAndSettle();
    expect(find.text('Vacances-42.mp4'), findsNothing);
    expect(picker.closed, [42]);
    // Left and found again before the start: as it was.
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await openScreen();
    expect(find.text('Vacances-41.mp4'), findsOneWidget);

    await tester.tap(find.byKey(const Key('web-share-start')));
    await tester.pumpAndSettle();
    expect(core.calls.firstWhere((c) => c.action == 'web_share_start').payload, {
      'items': [
        {'fd': 41, 'name': 'Vacances-41.mp4'},
      ],
      'receive': true,
      'auto_accept': false,
    });
    expect(find.byKey(const Key('web-share-qr')), findsOneWidget);
    expect(find.text('054 461'), findsOneWidget);
    expect(find.textContaining('https://192.168.1.20:19999/s'), findsOneWidget);
    expect(find.byKey(const Key('web-share-warning')), findsOneWidget);
    // The way past the warning, in each browser's own words (Safari's differ).
    for (final b in ['chrome', 'safari', 'firefox']) {
      expect(find.byKey(Key('web-share-warning-$b')), findsOneWidget);
    }
    expect(find.textContaining('Safari'), findsOneWidget);
    expect(find.byKey(const ValueKey('web-share-item-0')), findsOneWidget);

    // More offered, then one withdrawn, the session running.
    await tester.ensureVisible(find.byKey(const Key('web-share-files')));
    await tester.tap(find.byKey(const Key('web-share-files')));
    await tester.pumpAndSettle();
    expect(core.calls.last.payload, {
      'items': [
        {'fd': 43, 'name': 'Vacances-43.mp4'},
      ],
    });
    expect(find.byKey(const ValueKey('web-share-item-1')), findsOneWidget);
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('web-share-item-0')), matching: find.byIcon(Icons.close_rounded)));
    await tester.pumpAndSettle();
    expect(core.calls.last.payload, {'id': '0'});
    expect(find.byKey(const ValueKey('web-share-item-0')), findsNothing);

    core.emit(const CoreEvent('web_share_upload_request', data: {
      'ticket': 't1',
      'total': 2048,
      'auto': false,
      'files': [
        {'name': 'photo.jpg', 'size': 2048},
      ],
    }));
    await tester.pumpAndSettle();
    expect(find.text('L’invité veut envoyer 1 fichier (2 Ko).'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('web-share-accept')));
    await tester.tap(find.byKey(const Key('web-share-accept')));
    await tester.pumpAndSettle();
    expect(core.calls.last.payload, {'ticket': 't1', 'accept': true});
    core
      ..emit(const CoreEvent('web_share_upload_accepted', data: {'ticket': 't1'}))
      ..emit(const CoreEvent('web_share_upload_file_done', data: {'ticket': 't1', 'name': 'photo.jpg'}))
      ..emit(const CoreEvent('web_share_upload_done', data: {'ticket': 't1'}));
    await tester.pumpAndSettle();
    expect(state.webShare.received, ['photo.jpg']);

    // Left: the session goes on, its banner on the home, a tap back to it.
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(core.calls.where((c) => c.action == 'web_share_stop'), isEmpty);
    expect(find.byKey(const Key('web-share-banner')), findsOneWidget);
    expect(find.text('code 054 461'), findsOneWidget);
    await tester.tap(find.byKey(const Key('web-share-banner')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('web-share-qr')), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const Key('web-share-received')), 200, scrollable: find.byType(Scrollable).last);
    expect(find.byKey(const Key('web-share-received')), findsOneWidget);

    // Stopped by the host: the banner goes.
    await tester.scrollUntilVisible(find.byKey(const Key('web-share-stop')), 300, scrollable: find.byType(Scrollable).last);
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('web-share-stop')));
    await tester.pumpAndSettle();
    expect(core.calls.where((c) => c.action == 'web_share_stop'), hasLength(1));
    expect(state.webShare.session, isNull);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('web-share-banner')), findsNothing);
  });

  testWidgets('J7: the guest\'s network chosen, never mobile data; none, said (real tests of 10 November)', (tester) async {
    var networks = <Map<String, Object?>>[
      {'ip': '192.168.49.174', 'kind': 'wifi'},
      {'ip': '192.168.81.175', 'kind': 'ethernet'},
    ];
    final core = FakeCore()
      ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'PC', 'instance': 'medXfer-7810'})]))
      ..on('web_share_networks', (_) => FakeAnswer(replies: [CoreEvent('web_share_networks', data: {'networks': networks})]))
      ..on('web_share_start', (p) => p['addr'] == null
          ? const FakeAnswer(ok: false, error: 'no_local_network', replies: [CoreEvent('action_error', data: {'error': 'no_local_network'})])
          : FakeAnswer(replies: [
              CoreEvent('web_share_started', data: {..._started.map, 'addr': p['addr'], 'kind': 'ethernet'}),
            ]))
      ..on('web_share_stop', (_) => const FakeAnswer(broadcast: [CoreEvent('web_share_closed', data: {'reason': 'stopped'})]));
    final state = AppState(core: core, folders: const _Folders(), filePicker: _Picker(), history: MemoryHistoryStore());
    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MedxferApp(state: state, settings: AppSettings()));
    await state.start();
    await tester.pumpAndSettle();

    Future<void> openScreen() async {
      await tester.tap(find.byKey(const Key('home-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('menu-browser')));
      await tester.pumpAndSettle();
    }

    // Two networks: the Wi-Fi first, the cable chosen.
    await openScreen();
    expect(find.text('Wi-Fi · 192.168.49.174'), findsOneWidget);
    expect(find.text('Câble · 192.168.81.175'), findsOneWidget);
    expect(state.webShare.network, '192.168.49.174');
    await tester.ensureVisible(find.byKey(const ValueKey('web-share-network-192.168.81.175')));
    await tester.tap(find.byKey(const ValueKey('web-share-network-192.168.81.175')));
    await tester.pumpAndSettle();
    expect(find.text('L’invité doit être sur le même réseau filaire que cet appareil.'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('web-share-start')));
    await tester.tap(find.byKey(const Key('web-share-start')));
    await tester.pumpAndSettle();
    expect(core.calls.lastWhere((c) => c.action == 'web_share_start').payload['addr'], '192.168.81.175');
    expect(find.byKey(const Key('web-share-same-network')), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const Key('web-share-stop')), 300, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.byKey(const Key('web-share-stop')));
    await tester.pumpAndSettle();

    // Only mobile data: said, and the core's refusal said in words.
    networks = [];
    await tester.ensureVisible(find.byKey(const Key('web-share-networks-refresh')));
    await tester.tap(find.byKey(const Key('web-share-networks-refresh')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('web-share-no-network')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('web-share-start')));
    await tester.tap(find.byKey(const Key('web-share-start')));
    await tester.pumpAndSettle();
    expect(state.webShare.session, isNull);
    expect(state.webShare.error, 'no_local_network');
    expect(find.textContaining('les données mobiles ne servent jamais'), findsNWidgets(2));
  });

  testWidgets('#457: Web Share shows 1 QR on shared Wi-Fi and 2 numbered QRs (Wi-Fi + URL) with an active hotspot', (tester) async {
    final hotspot = _FakeHotspot(
      const HotspotInfo(
        ssid: 'DIRECT-AB-medXfer',
        passphrase: r'pass;with:special\chars"1,2',
        address: '192.168.49.1',
        band: WifiBand.ghz5,
      ),
      lowBandInfo: const HotspotInfo(
        ssid: 'DIRECT-24-medXfer',
        passphrase: 'pass24ghz',
        address: '192.168.43.1',
        band: WifiBand.ghz24,
      ),
    );
    final lib = _SelfLibrary(const SelfAppInfo(
      path: '/data/app/dev.medxfer.app/base.apk',
      size: 42 << 20,
      version: '0.9.0',
      abis: ['arm64-v8a'],
      split: false,
    ));
    final core = FakeCore()
      ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'Galaxy A57', 'instance': 'medXfer-7810'})]))
      ..on('web_share_networks', (_) => const FakeAnswer(replies: [
            CoreEvent('web_share_networks', data: {
              'networks': [
                {'ip': '192.168.1.20', 'kind': 'wifi'},
              ],
            }),
          ]))
      ..on('web_share_start', (p) {
        final addr = '${p['addr'] ?? '192.168.1.20'}';
        return FakeAnswer(
          broadcast: addr == '192.168.43.1' ? const [CoreEvent('web_share_closed', data: {'reason': 'stopped'})] : const [],
          replies: [
            CoreEvent('web_share_started', data: {
              ..._started.map,
              'addr': addr,
              'url': 'https://$addr:19999/s#t=0123456789abcdef0123456789abcdef',
              'kind': 'wifi',
              'items': [
                if ((p['items'] as List?)?.isNotEmpty ?? false) {'id': '0', 'name': 'medXfer-0.9.0-arm64-v8a.apk', 'size': 42 << 20},
              ],
            }),
          ],
        );
      })
      ..on('web_share_stop', (_) => const FakeAnswer(broadcast: [CoreEvent('web_share_closed', data: {'reason': 'stopped'})]));
    final state = AppState(core: core, folders: const _Folders(), hotspot: hotspot, filePicker: _Picker(), library: lib, history: MemoryHistoryStore());
    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MedxferApp(state: state, settings: AppSettings()));
    await state.start();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('home-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('menu-browser')));
    await tester.pumpAndSettle();

    Future<void> showFinder(Finder finder, {double delta = 200}) async {
      await tester.scrollUntilVisible(finder, delta, scrollable: find.byType(Scrollable).last);
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
    }

    // Shared Wi-Fi: 1 QR only (no Wi-Fi step).
    await showFinder(find.byKey(const Key('web-share-start')));
    await tester.tap(find.byKey(const Key('web-share-start')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('web-share-qr')), findsOneWidget);
    expect(find.byKey(const Key('web-share-wifi-qr')), findsNothing);
    expect(find.byKey(const Key('web-share-step-wifi')), findsNothing);
    expect(find.byKey(const Key('web-share-same-network')), findsOneWidget);

    await showFinder(find.byKey(const Key('web-share-stop')), delta: 300);
    await tester.tap(find.byKey(const Key('web-share-stop')));
    await tester.pumpAndSettle();

    // Local hotspot created before start: Wi-Fi QR and 5 GHz switch show immediately on setup.
    await showFinder(find.byKey(const Key('web-share-self-apk')), delta: -200);
    await tester.tap(find.byKey(const Key('web-share-self-apk')));
    await tester.pumpAndSettle();
    await showFinder(find.byKey(const Key('web-share-make-network')));
    await tester.tap(find.byKey(const Key('web-share-make-network')));
    await tester.pumpAndSettle();
    await showFinder(find.byKey(const Key('web-share-wifi-qr')));
    expect(find.byKey(const Key('web-share-wifi-qr')), findsOneWidget);
    await showFinder(find.byKey(const Key('web-share-five-ghz')));
    expect(find.byKey(const Key('web-share-five-ghz')), findsOneWidget);
    expect(find.text('Réseau à 5 GHz'), findsOneWidget);

    await showFinder(find.byKey(const Key('web-share-start')));
    await tester.tap(find.byKey(const Key('web-share-start')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('web-share-step-wifi')), findsOneWidget);
    await showFinder(find.byKey(const Key('web-share-step-open')));
    expect(find.byKey(const Key('web-share-step-open')), findsOneWidget);
    expect(find.byKey(const Key('web-share-same-network')), findsNothing);
    final urlQr = tester.widget<QrView>(find.byKey(const Key('web-share-qr')));
    expect(urlQr.data, 'https://192.168.49.1:19999/s#t=0123456789abcdef0123456789abcdef');
    expect(find.byKey(const Key('web-share-pin')), findsOneWidget);
    await showFinder(find.byKey(const Key('web-share-wifi-qr')), delta: -200);
    final wifiQr = tester.widget<QrView>(find.byKey(const Key('web-share-wifi-qr')));
    expect(wifiQr.data, r'WIFI:T:WPA;S:DIRECT-AB-medXfer;P:pass\;with\:special\\chars\"1\,2;;');

    // Switching 5 GHz -> 2.4 GHz during active Web Share recreates hotspot at 2.4 GHz and rebinds Web Share to its new IP.
    await showFinder(find.byKey(const Key('web-share-five-ghz')));
    await tester.tap(find.byKey(const Key('web-share-five-ghz')));
    await tester.pumpAndSettle();
    expect(hotspot.startedFiveGhz, [true, false]);
    expect(find.text('Réseau à 2,4 GHz'), findsOneWidget);
    await showFinder(find.byKey(const Key('web-share-wifi-qr')), delta: -200);
    expect(tester.widget<QrView>(find.byKey(const Key('web-share-wifi-qr'))).data, 'WIFI:T:WPA;S:DIRECT-24-medXfer;P:pass24ghz;;');
    await showFinder(find.byKey(const Key('web-share-qr')));
    expect(tester.widget<QrView>(find.byKey(const Key('web-share-qr'))).data, 'https://192.168.43.1:19999/s#t=0123456789abcdef0123456789abcdef');
    expect(state.webShare.items.map((it) => it.name), ['medXfer-0.9.0-arm64-v8a.apk']);

    await state.webShare.stop();
    await state.connection.stopHotspot();
    await tester.pumpAndSettle();
  });

  testWidgets('#457: Share medXfer adds named APK before and during session, and warns on Play Store split installs', (tester) async {
    Future<void> openWebShare(AppState state) async {
      await tester.pumpWidget(MedxferApp(state: state, settings: AppSettings()));
      await state.start();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('menu-browser')));
      await tester.pumpAndSettle();
    }

    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);

    // 1) Standalone APK install: adds medXfer-0.9.0-arm64-v8a.apk before start and during session.
    final lib = _SelfLibrary(const SelfAppInfo(
      path: '/data/app/dev.medxfer.app/base.apk',
      size: 42 << 20,
      version: '0.9.0',
      abis: ['arm64-v8a'],
      split: false,
    ));
    final core = FakeCore()
      ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'Galaxy A57', 'instance': 'medXfer-7810'})]))
      ..on('web_share_start', (_) => const FakeAnswer(replies: [
            CoreEvent('web_share_started', data: {
              'url': 'https://192.168.1.20:19999/s#t=0123456789abcdef0123456789abcdef',
              'token': '0123456789abcdef0123456789abcdef',
              'pin': '054461',
              'fingerprint': '9E:81:F2:40',
              'addr': '192.168.1.20',
              'port': 19999,
              'receive': true,
              'expires': '2026-11-10T12:00:00Z',
              'items': [
                {'id': '0', 'name': 'medXfer-0.9.0-arm64-v8a.apk', 'size': 42 << 20},
              ],
            }),
          ]))
      ..on('web_share_remove', (p) => FakeAnswer(replies: [CoreEvent('web_share_removed', data: {'id': p['id']})]))
      ..on('web_share_add', (_) => const FakeAnswer(replies: [
            CoreEvent('web_share_added', data: {
              'count': 1,
              'items': [
                {'id': '1', 'name': 'medXfer-0.9.0-arm64-v8a.apk', 'size': 42 << 20},
              ],
            }),
          ]));
    final state = AppState(core: core, folders: const _Folders(), filePicker: _Picker(), library: lib, history: MemoryHistoryStore());
    await openWebShare(state);

    expect(find.byKey(const Key('web-share-self-apk')), findsOneWidget);
    await tester.tap(find.byKey(const Key('web-share-self-apk')));
    await tester.pumpAndSettle();
    expect(find.text('medXfer-0.9.0-arm64-v8a.apk'), findsOneWidget);
    expect(find.byKey(const Key('web-share-self-apk-split')), findsNothing);
    expect(find.byKey(const Key('web-share-self-apk-arm64')), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const Key('web-share-start')), 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(find.byKey(const Key('web-share-start')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('web-share-start')));
    await tester.pumpAndSettle();
    expect(lib.opened.single, [(path: '/data/app/dev.medxfer.app/base.apk', name: 'medXfer-0.9.0-arm64-v8a.apk')]);
    expect(core.calls.firstWhere((c) => c.action == 'web_share_start').payload['items'], [
      {'fd': 81, 'name': 'medXfer-0.9.0-arm64-v8a.apk'},
    ]);

    // Remove during session, then re-add medXfer while session is running.
    await tester.scrollUntilVisible(find.byKey(const ValueKey('web-share-item-0')), 200, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('web-share-item-0')), matching: find.byIcon(Icons.close_rounded)));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const Key('web-share-self-apk')), 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(find.byKey(const Key('web-share-self-apk')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('web-share-self-apk')));
    await tester.pumpAndSettle();
    expect(core.calls.last.action, 'web_share_add');
    expect(core.calls.last.payload['items'], [
      {'fd': 82, 'name': 'medXfer-0.9.0-arm64-v8a.apk'},
    ]);
    expect(find.byKey(const ValueKey('web-share-item-1')), findsOneWidget);
  });

  testWidgets('#457: Share medXfer warns on Play Store split installs and hides button on desktop', (tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);

    // Desktop (NoLibrary, supported == false): button stays hidden.
    final desktopCore = FakeCore()
      ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'PC', 'instance': 'medXfer-7810'})]));
    final desktopState = AppState(core: desktopCore, folders: const _Folders(), filePicker: _Picker(), history: MemoryHistoryStore());
    await tester.pumpWidget(MedxferApp(key: const ValueKey('desktop'), state: desktopState, settings: AppSettings()));
    await desktopState.start();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('menu-browser')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('web-share-self-apk')), findsNothing);

    // Play Store split APK: warns clearly and never offers an uninstallable base.apk.
    final splitLib = _SelfLibrary(const SelfAppInfo(
      path: '/data/app/dev.medxfer.app/base.apk',
      size: 12 << 20,
      version: '0.9.0',
      abis: ['arm64-v8a'],
      split: true,
    ));
    final splitCore = FakeCore()
      ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'Galaxy A57', 'instance': 'medXfer-7810'})]));
    final splitState = AppState(core: splitCore, folders: const _Folders(), filePicker: _Picker(), library: splitLib, history: MemoryHistoryStore());
    await tester.pumpWidget(MedxferApp(key: const ValueKey('split'), state: splitState, settings: AppSettings()));
    await splitState.start();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('menu-browser')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('web-share-self-apk')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('web-share-self-apk-split')), findsOneWidget);
    expect(splitState.webShare.draft, isEmpty);
    expect(splitLib.opened, isEmpty);
  });

  testWidgets('#457: Web Share Wi-Fi card explains 2.4 GHz fallback when Wi-Fi is off and offers 5 GHz switch', (tester) async {
    final hotspot = _FakeHotspot(
      const HotspotInfo(
        ssid: 'AndroidShare_1234',
        passphrase: 'password1234',
        address: '10.18.56.84',
        wifiOff: true,
      ),
    );
    final core = FakeCore()
      ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'Galaxy A57', 'instance': 'medXfer-7810'})]))
      ..on('web_share_networks', (_) => const FakeAnswer(replies: [CoreEvent('web_share_networks', data: {'networks': []})]));
    final state = AppState(core: core, folders: const _Folders(), hotspot: hotspot, filePicker: _Picker(), history: MemoryHistoryStore());
    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MedxferApp(state: state, settings: AppSettings()));
    await state.start();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('menu-browser')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.byKey(const Key('web-share-make-network')), 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(find.byKey(const Key('web-share-make-network')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('web-share-make-network')));
    await tester.pumpAndSettle();

    expect(find.text('Réseau à 2,4 GHz'), findsOneWidget);
    expect(find.byKey(const Key('web-share-no-internet-hint')), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const Key('web-share-wifi-on')), 200, scrollable: find.byType(Scrollable).last);
    expect(find.byKey(const Key('web-share-wifi-on')), findsOneWidget);

    await state.connection.stopHotspot();
    await tester.pumpAndSettle();
  });
}