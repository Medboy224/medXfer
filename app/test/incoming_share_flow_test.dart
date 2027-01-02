import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/app.dart';
import 'package:medxfer/app_state.dart';
import 'package:medxfer/core/core.dart';
import 'package:medxfer/core/fake_core.dart';
import 'package:medxfer/library/selection.dart';
import 'package:medxfer/platform/folders.dart';
import 'package:medxfer/platform/incoming_share.dart';
import 'package:medxfer/settings.dart';
import 'package:medxfer/transfer/history.dart';

class _TestFolders implements Folders {
  const _TestFolders();
  @override
  Future<String> dataDir() async => '/tmp/medxfer-test/data';
  @override
  Future<String> downloadDir() async => '/tmp/medxfer-test/out';
}

class _FakeIncomingShare implements IncomingShare {
  _FakeIncomingShare({this.initial = const []});

  final List<SharedItem> initial;
  final _ctrl = StreamController<List<SharedItem>>.broadcast();
  bool _taken = false;

  void push(List<SharedItem> items) => _ctrl.add(items);

  @override
  Future<List<SharedItem>> takeInitial() async {
    if (_taken) return const [];
    _taken = true;
    return initial;
  }

  @override
  Stream<List<SharedItem>> get incoming => _ctrl.stream;

  @override
  void dispose() => unawaited(_ctrl.close());
}

Future<AppState> _mountApp(
  WidgetTester tester, {
  required _FakeIncomingShare share,
  bool desktop = false,
  Locale locale = const Locale('en'),
}) async {
  final core = FakeCore()
    ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'TestDevice'})]));
  final state = AppState(
    core: core,
    folders: const _TestFolders(),
    history: MemoryHistoryStore(),
    incomingShare: share,
    desktop: desktop,
  );
  tester.platformDispatcher.localesTestValue = [locale];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  addTearDown(state.dispose);
  await tester.pumpWidget(MedxferApp(state: state, settings: AppSettings()));
  await state.start();
  await tester.pumpAndSettle();
  return state;
}

void main() {
  test('Selection.plan treats content:// URIs as descriptor-only (#489)', () {
    final sel = Selection()
      ..addAll([
        const Pick(path: 'content://media/external/images/1', name: 'a.jpg', size: 100, kind: PickKind.file),
      ]);
    expect(sel.plan(), isA<ByDescriptor>());

    sel.toggle(const Pick(path: '/storage/emulated/0/Docs', name: 'Docs', size: 0, kind: PickKind.folder));
    expect(sel.plan(), isA<Mixed>());
  });

  testWidgets('Android cold-start share fills basket and shows notice (#489)', (tester) async {
    final share = _FakeIncomingShare(
      initial: const [
        SharedItem(path: 'content://media/1', name: 'vacation.jpg', size: 1024),
        SharedItem(path: 'content://media/2', name: 'invoice.pdf', size: 2048),
      ],
    );
    final state = await _mountApp(tester, share: share, locale: const Locale('en'));

    expect(state.selection.count, 2);
    expect(state.selection.bytes, 3072);
    expect(find.byKey(const Key('basket')), findsOneWidget);
    expect(find.text('2 items ready to send'), findsOneWidget);
  });

  testWidgets('Android warm-start share pops sub-screen back to home and adds to basket (#489)', (tester) async {
    final share = _FakeIncomingShare();
    final state = await _mountApp(tester, share: share, locale: const Locale('fr'));

    // Open Settings via overflow menu so a sub-screen is on top of HomeScreen.
    await tester.tap(find.byKey(const Key('home-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Réglages'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('basket')), findsNothing);

    share.push(const [SharedItem(path: 'content://com.whatsapp/doc/7', name: 'contrat.pdf', size: 500)]);
    await tester.pumpAndSettle();

    expect(state.selection.count, 1);
    expect(find.byKey(const Key('basket')), findsOneWidget);
    expect(find.text('1 élément prêt à envoyer'), findsOneWidget);
  });

  testWidgets('Desktop warm-start share ignores missing paths, switches to Home, and fills basket (#489)', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final tmp = Directory.systemTemp.createTempSync('medxfer-share-test-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final realFile = File('${tmp.path}${Platform.pathSeparator}demo.txt')..writeAsStringSync('hello medXfer');

    final share = _FakeIncomingShare();
    final state = await _mountApp(tester, share: share, desktop: true, locale: const Locale('en'));

    // Navigate away from Home to Settings on desktop.
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('drop-card')), findsNothing);

    share.push([
      SharedItem(path: realFile.path, name: 'demo.txt'),
      SharedItem(path: '${tmp.path}${Platform.pathSeparator}does-not-exist.bin', name: 'does-not-exist.bin'),
    ]);
    await tester.pumpAndSettle();

    expect(state.selection.count, 1);
    expect(state.selection.items.single.name, 'demo.txt');
    expect(find.byKey(const Key('drop-card')), findsOneWidget);
    expect(find.byKey(const Key('basket')), findsOneWidget);
    expect(find.text('1 item ready to send'), findsOneWidget);
  });
}
