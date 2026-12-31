// WP-B.10 on screen: the receive folder in the settings, chosen with the system's picker (a
// desktop), then back to the default one.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/about/about.dart';
import 'package:medxfer/app.dart';
import 'package:medxfer/app_state.dart';
import 'package:medxfer/core/core.dart';
import 'package:medxfer/core/fake_core.dart';
import 'package:medxfer/features/settings/licenses_screen.dart';
import 'package:medxfer/platform/file_picker.dart';
import 'package:medxfer/platform/folders.dart';
import 'package:medxfer/settings.dart';
import 'package:medxfer/transfer/history.dart';

class _Folders implements Folders {
  @override
  Future<String> dataDir() async => '/data';
  @override
  Future<String> downloadDir() async => '/home/awa/Downloads/medXfer';
}

/// The system's folder picker, answering [dir].
class _Picker implements FilePicker {
  _Picker(this.dir);
  final String dir;
  @override
  bool get supported => true;
  @override
  bool get folders => true;
  @override
  Future<Picked> files() async => const Picked();
  @override
  Future<String?> folder() async => dir;
  @override
  Future<void> close(List<OpenFile> files) async {}
}

void main() {
  testWidgets('the receive folder: the default, then one chosen, then the default again', (tester) async {
    // Real disk access: outside the test's fake time.
    final chosen = (await tester.runAsync(() => Directory.systemTemp.createTemp('medxfer-recu')))!;
    addTearDown(() => chosen.deleteSync(recursive: true));
    final settings = AppSettings(store: MemorySettingsStore());
    final core = FakeCore()..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'PC'})]));
    final state = AppState(core: core, folders: _Folders(), filePicker: _Picker(chosen.path), history: MemoryHistoryStore(), settings: settings);
    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(MedxferApp(state: state, settings: settings));
    await state.start();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('home-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Réglages'));
    await tester.pumpAndSettle();
    expect(find.text('Par défaut : /home/awa/Downloads/medXfer'), findsOneWidget);
    // A desktop: no sorting by type.
    expect(find.byKey(const Key('sort-by-type')), findsNothing);

    await tester.ensureVisible(find.byKey(const Key('receive-choose')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('receive-choose')));
      await Future<void>.delayed(const Duration(milliseconds: 200)); // the write test, on disk
    });
    await tester.pumpAndSettle();
    expect(settings.receiveDir, chosen.path);
    expect(find.text(chosen.path), findsOneWidget);
    expect(await tester.runAsync(state.receiveFolders.current), chosen.path);

    await tester.ensureVisible(find.byKey(const Key('receive-reset')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('receive-reset')));
    await tester.pumpAndSettle();
    expect(settings.receiveDir, '');
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.text('Par défaut : /home/awa/Downloads/medXfer'), findsOneWidget);
  });

  testWidgets('WP-8.1b: this device renamed: given to the core now, kept for the next start', (tester) async {
    final settings = AppSettings(store: MemorySettingsStore());
    final core = FakeCore()
      ..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'Samsung SM-A576B'})]))
      ..on('set_config', (_) => const FakeAnswer());
    final state = AppState(core: core, folders: _Folders(), history: MemoryHistoryStore(), settings: settings);
    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(MedxferApp(state: state, settings: settings));
    await state.start();
    await tester.pumpAndSettle();
    expect(core.config!.deviceName, '', reason: 'none chosen yet: the core names it');

    await tester.tap(find.byKey(const Key('home-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Réglages'));
    await tester.pumpAndSettle();
    expect(find.text('Samsung SM-A576B'), findsOneWidget);
    await tester.tap(find.byKey(const Key('device-rename')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('device-name-field')), '   ');
    await tester.pump();
    expect(find.text('Un nom est nécessaire'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('device-name-field')), 'Téléphone de Awa');
    await tester.pump();
    await tester.tap(find.byKey(const Key('device-name-save')));
    await tester.pumpAndSettle();
    expect(core.calls.last.action, 'set_config');
    expect(core.calls.last.payload, {'device_name': 'Téléphone de Awa'});
    expect(find.text('Téléphone de Awa'), findsOneWidget);
    expect(find.text('Nom enregistré.'), findsOneWidget);
    expect(settings.deviceName, 'Téléphone de Awa');

    // The next start gives it to the core.
    final next = FakeCore()..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'Téléphone de Awa'})]));
    final again = AppState(core: next, folders: _Folders(), history: MemoryHistoryStore(), settings: settings);
    await again.start();
    expect(next.config!.deviceName, 'Téléphone de Awa');
  });

  testWidgets('#462 / WP-8.8: About section shows 0.9.0-beta, G4 crypto notice, and opens open-source licenses', (tester) async {
    registerThirdPartyLicenses();
    final settings = AppSettings(store: MemorySettingsStore());
    final core = FakeCore()..on('get_status', (_) => const FakeAnswer(replies: [CoreEvent('status', data: {'device_name': 'PC'})]));
    final state = AppState(core: core, folders: _Folders(), history: MemoryHistoryStore(), settings: settings);
    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(MedxferApp(state: state, settings: settings));
    await state.start();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('home-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Réglages'));
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('about-version')), findsOneWidget);
    expect(find.text(appVersionLabel), findsOneWidget);
    expect(find.byKey(const Key('about-crypto-warning')), findsOneWidget);
    expect(find.textContaining('CPace'), findsOneWidget);

    // Verify all non-Dart shipped open-source components are registered in LicenseRegistry.
    final packages = <String>{};
    await tester.runAsync(() async {
      await for (final entry in LicenseRegistry.licenses) {
        packages.addAll(entry.packages);
      }
    });
    for (final pkg in ['medXfer', 'Go standard library', 'AndroidX CameraX', 'zxing-cpp (io.github.zxing-cpp:android)', 'Archivo (Font Software)']) {
      expect(packages, contains(pkg));
    }

    await tester.ensureVisible(find.byKey(const Key('about-licenses')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('about-licenses')));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();

    expect(find.byType(LicensesScreen), findsOneWidget);
    expect(find.text('Powered by Flutter'), findsNothing);
    expect(find.text('Propulsé par Go et Flutter'), findsOneWidget);
    expect(find.byKey(const Key('licenses-tech-go')), findsOneWidget);
    expect(find.byKey(const Key('licenses-tech-flutter')), findsOneWidget);
    expect(find.byKey(const ValueKey('license-pkg-medXfer')), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('license-pkg-Go standard library')), 200);
    await tester.tap(find.byKey(const ValueKey('license-pkg-Go standard library')));
    await tester.pumpAndSettle();
    expect(find.textContaining('The Go Authors'), findsOneWidget);
  });
}
