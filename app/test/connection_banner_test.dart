// The connection's banner on the home screen and its sheet (mockup V4f, screen 32, #447), on
// the fake core: one line, the sheet's trust and actions, the bottom bar's send.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/app.dart';
import 'package:medxfer/app_state.dart';
import 'package:medxfer/core/core.dart';
import 'package:medxfer/core/fake_core.dart';
import 'package:medxfer/features/connect/connect_screen.dart';
import 'package:medxfer/library/selection.dart';
import 'package:medxfer/platform/file_picker.dart';
import 'package:medxfer/platform/folders.dart';
import 'package:medxfer/settings.dart';
import 'package:medxfer/transfer/history.dart';

class _TestFolders implements Folders {
  const _TestFolders();
  @override
  Future<String> dataDir() async => '/tmp/medxfer-test/data';
  @override
  Future<String> downloadDir() async => '/tmp/medxfer-test/out';
}

/// A phone's picker: files, no folder.
class _Picker implements FilePicker {
  const _Picker();
  @override
  bool get supported => true;
  @override
  bool get folders => false;
  @override
  Future<Picked> files() async => const Picked();
  @override
  Future<String?> folder() async => null;
  @override
  Future<void> close(List<OpenFile> files) async {}
}

const _paired = CoreEvent('paired', data: {'ip': '192.168.1.30', 'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW', 'mutual': false});

Future<(FakeCore, AppState)> _app(WidgetTester tester) async {
  final core = FakeCore()
    ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'Galaxy A57', 'instance': 'medXfer-7810'})]))
    ..on('trust_offer', (_) => const FakeAnswer())
    ..on('trust_list', (_) => const FakeAnswer())
    ..on('disconnect', (_) => const FakeAnswer(broadcast: [CoreEvent('disconnected', data: {'reason': 'user requested disconnect'})]));
  final state = AppState(core: core, folders: const _TestFolders(), filePicker: const _Picker(), history: MemoryHistoryStore());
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

final _banner = find.byKey(const Key('session-banner'));
final _sheet = find.byKey(const Key('connection-sheet'));
final _bar = find.byKey(const Key('bottom-bar'));
Finder _inBanner(String text) => find.descendant(of: _banner, matching: find.textContaining(text));
Finder _inSheet(String text) => find.descendant(of: _sheet, matching: find.text(text));
bool _enabled(WidgetTester tester, String key) => tester.widget<ButtonStyleButton>(find.byKey(Key(key))).enabled;

Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(_banner);
  await tester.pumpAndSettle();
  expect(_sheet, findsOneWidget);
}

void main() {
  testWidgets('#447: connected, one line of 40 dp; the bar sends without naming the device again; touched, the sheet', (tester) async {
    final (core, _) = await _app(tester);
    expect(_banner, findsNothing);
    core.emit(_paired);
    await tester.pumpAndSettle();

    expect(tester.getSize(_banner).height, inInclusiveRange(40, 44), reason: 'one line');
    expect(_inBanner('Connecté à Pixel 8'), findsOneWidget);
    expect(_inBanner('192.168.1.30'), findsOneWidget);
    expect(find.descendant(of: _banner, matching: find.byIcon(Icons.link_rounded)), findsOneWidget);
    expect(find.descendant(of: _bar, matching: find.textContaining('Pixel 8')), findsNothing, reason: 'named in the banner only');
    expect(find.descendant(of: _bar, matching: find.bySubtype<ButtonStyleButton>()), findsOneWidget);
    expect(find.descendant(of: _bar, matching: find.text('Envoyer des fichiers')), findsOneWidget);
    expect(_enabled(tester, 'send-files'), isTrue);

    await _openSheet(tester);
    expect(_inSheet('Pixel 8'), findsOneWidget);
    expect(_inSheet('192.168.1.30'), findsOneWidget);
    expect(_inSheet('Session ponctuelle : pour vous reconnecter, il faudra de nouveau un QR ou un PIN.'), findsOneWidget);
    for (final action in ['Se souvenir de cet appareil', "Changer d'appareil", 'Se déconnecter']) {
      expect(_inSheet(action), findsOneWidget, reason: action);
    }
  });

  testWidgets('#447: trust offered from the sheet waits for the answer, then the device is trusted', (tester) async {
    final (core, _) = await _app(tester);
    core.emit(_paired);
    await tester.pumpAndSettle();
    await _openSheet(tester);

    await tester.tap(_inSheet('Se souvenir de cet appareil'));
    await tester.pumpAndSettle();
    expect(core.calls.last.action, 'trust_offer');
    expect(_inSheet('Confiance proposée : en attente de la réponse de Pixel 8.'), findsOneWidget);
    expect(_inSheet('Se souvenir de cet appareil'), findsNothing, reason: 'offered once');

    core.emit(const CoreEvent('trust_established', data: {'device_name': 'Pixel 8', 'fingerprint': 'BDIT-4HBW'}));
    await tester.pumpAndSettle();
    expect(_inSheet('Appareil de confiance : vous vous reconnecterez sans QR ni PIN.'), findsOneWidget);
    expect(_inSheet('Se souvenir de cet appareil'), findsNothing);
    expect(find.descendant(of: _banner, matching: find.byIcon(Icons.verified_user_rounded)), findsOneWidget);

    // Declined instead: a one-time session again, to offer later.
    core.emit(const CoreEvent('paired', data: {'ip': '192.168.1.31', 'device_name': 'Bureau', 'fingerprint': 'CQ2B-7XKD', 'mutual': false}));
    await tester.pumpAndSettle();
    await tester.tap(_inSheet('Se souvenir de cet appareil'));
    await tester.pumpAndSettle();
    core.emit(const CoreEvent('trust_declined', data: {'reason': 'declined'}));
    await tester.pumpAndSettle();
    expect(_inSheet('Session ponctuelle : pour vous reconnecter, il faudra de nouveau un QR ou un PIN.'), findsOneWidget);
    expect(_inSheet('Se souvenir de cet appareil'), findsOneWidget);
  });

  testWidgets('#447: the session lost: the banner and the sheet say it, and sending waits for it to come back', (tester) async {
    final (core, state) = await _app(tester);
    core.emit(_paired);
    await tester.pumpAndSettle();
    core.emit(const CoreEvent('reconnecting', data: {}));
    await tester.pumpAndSettle();

    expect(_inBanner('Reconnexion…'), findsOneWidget);
    expect(_inBanner('192.168.1.30'), findsNothing);
    expect(find.descendant(of: _banner, matching: find.byIcon(Icons.sync_rounded)), findsOneWidget);
    expect(_enabled(tester, 'send-files'), isFalse);
    state.selection.toggle(const Pick(path: '/storage/emulated/0/Download/a.pdf', name: 'a.pdf', size: 1000, kind: PickKind.file));
    await tester.pumpAndSettle();
    expect(_enabled(tester, 'basket-send'), isFalse);

    await _openSheet(tester);
    expect(_inSheet("Connexion perdue, on attend l'autre appareil…"), findsOneWidget);
    expect(_inSheet('Se souvenir de cet appareil'), findsNothing, reason: 'no session to offer it on');

    core.emit(_paired);
    await tester.pumpAndSettle();
    expect(_inBanner('192.168.1.30'), findsOneWidget);
    expect(_enabled(tester, 'basket-send'), isTrue);
  });

  testWidgets('#447: the sheet disconnects; it closes when the other device leaves', (tester) async {
    final (core, _) = await _app(tester);
    core.emit(_paired);
    await tester.pumpAndSettle();
    await _openSheet(tester);

    await tester.tap(_inSheet('Se déconnecter'));
    await tester.pumpAndSettle();
    expect(core.calls.last.action, 'disconnect');
    expect(_sheet, findsNothing);
    expect(_banner, findsNothing);
    expect(find.byKey(const Key('connect')), findsOneWidget);

    core.emit(_paired);
    await tester.pumpAndSettle();
    await _openSheet(tester);
    core.emit(const CoreEvent('disconnected', data: {'reason': 'peer disconnected'}));
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
  });

  testWidgets('#447: change device: the session ends first, then Connect opens and stays', (tester) async {
    final (core, _) = await _app(tester);
    core
      ..on('set_network_info', (_) => const FakeAnswer())
      ..on('set_discoverable', (_) => const FakeAnswer())
      ..on('scan', (_) => const FakeAnswer(replies: [CoreEvent('peers_list', data: [])]))
      ..on('pair_show', (_) => const FakeAnswer())
      ..on('pair_pin_show', (_) => const FakeAnswer());
    core.emit(_paired);
    await tester.pumpAndSettle();
    await _openSheet(tester);

    await tester.tap(_inSheet("Changer d'appareil"));
    await tester.pumpAndSettle();
    expect(core.calls.map((c) => c.action), contains('disconnect'));
    expect(find.byType(ConnectScreen), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(find.byType(ConnectScreen), findsOneWidget, reason: 'no session left to close it');

    // Another device: Connect closes, as after any pairing.
    core.emit(const CoreEvent('paired', data: {'ip': '192.168.1.31', 'device_name': 'Bureau', 'fingerprint': 'CQ2B-7XKD', 'mutual': false}));
    await tester.pumpAndSettle();
    expect(find.byType(ConnectScreen), findsNothing);
    expect(_inBanner('Connecté à Bureau'), findsOneWidget);
  });
}
