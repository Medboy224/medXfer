// The camera screen of Android (QrScanActivity.kt) draws what the Dart gives: the texts in the
// app's language and the colors of the theme and accent the user chose (#442).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/l10n/app_localizations.dart';
import 'package:medxfer/platform/folders.dart';
import 'package:medxfer/platform/native_qr_scanner.dart';
import 'package:medxfer/platform/qr_scanner.dart';
import 'package:medxfer/theme.dart';

/// A screen in French with [light] and [dark] themes, [mode] picking one; its context.
Future<BuildContext> _screen(WidgetTester tester, {required ThemeData light, ThemeData? dark, ThemeMode mode = ThemeMode.light}) async {
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      theme: light,
      darkTheme: dark,
      themeMode: mode,
      locale: const Locale('fr'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    ),
  );
  return context;
}

Map<String, Object?> _colors(Map<String, Object?> args) => (args['colors']! as Map).cast<String, Object?>();

void main() {
  testWidgets('#442: dark theme, orange accent: the page dark, the corners and the buttons orange', (tester) async {
    final context = await _screen(tester, light: buildTheme(Palette.dark, accents[2]));
    final args = scanArguments(context, pinTab: true);
    final c = _colors(args);
    expect(args['light'], isFalse);
    expect(c['background'], 0xFF0D0F0E);
    expect(c['text'], 0xFFF3F5F0);
    expect(c['muted'], 0xFFA7AEA6);
    expect(c['strong'], 0xFFFFA95A);
    expect(c['onStrong'], 0xFF0D0F0E);
    expect(c['bright'], 0xFFFFA95A);
    expect(c['onBright'], 0xFF0D0F0E);
  });

  testWidgets('#442: light theme, blue accent: the page light, the dark viewfinder keeps the bright blue', (tester) async {
    final context = await _screen(tester, light: buildTheme(Palette.light, accents[1]));
    final args = scanArguments(context, pinTab: true);
    final c = _colors(args);
    expect(args['light'], isTrue);
    expect(c['background'], 0xFFECEEE7);
    expect(c['section'], 0xFFE2E5DC);
    expect(c['text'], 0xFF111312);
    expect(c['strong'], 0xFF111312);
    expect(c['onStrong'], 0xFF7CC4FF);
    expect(c['bright'], 0xFF7CC4FF);
  });

  testWidgets('#442: black theme: the page black', (tester) async {
    final context = await _screen(tester, light: buildTheme(Palette.black, accents.first));
    expect(_colors(scanArguments(context, pinTab: true))['background'], 0xFF000000);
  });

  testWidgets('#442: « Comme le système », the phone in dark mode: the dark colors', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final context = await _screen(
      tester,
      light: buildTheme(Palette.light, accents[3]),
      dark: buildTheme(Palette.dark, accents[3]),
      mode: ThemeMode.system,
    );
    final args = scanArguments(context, pinTab: true);
    expect(args['light'], isFalse);
    expect(_colors(args)['background'], 0xFF0D0F0E);
    expect(_colors(args)['bright'], 0xFFC4AEFF);
  });

  testWidgets('#442: the texts of the mockup, in the app\'s language; the PIN tab only when asked', (tester) async {
    final context = await _screen(tester, light: buildTheme(Palette.dark, accents.first));
    final args = scanArguments(context, pinTab: true);
    expect(args['title'], 'Rejoindre');
    expect(args['tabScan'], 'Scanner un QR');
    expect(args['tabPin'], 'Taper un PIN');
    expect(args['aim'], "Visez le QR de l'autre appareil");
    expect(args['body'], 'medXfer rejoint son réseau, puis se connecte, sans rien taper.');
    expect(args['back'], 'Retour');
    expect(scanArguments(context, pinTab: false)['tabPin'], isNull);
  });

  test('#442: the answer of the camera screen: a link, the PIN tab, or back', () {
    expect(scanEnd({'text': 'medxfer://v1/pair?a=1'}), isA<QrRead>().having((r) => r.text, 'text', 'medxfer://v1/pair?a=1'));
    expect(scanEnd({'pin': true}), isA<QrTypePin>());
    expect(scanEnd(null), isNull);
    expect(scanEnd({'pin': false}), isNull);
    expect(scanEnd('medxfer://v1/pair'), isNull);
  });

  testWidgets('#442: scan asks the channel with the colors and returns its answer', (tester) async {
    final context = await _screen(tester, light: buildTheme(Palette.dark, accents.first));
    MethodCall? asked;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(platformChannel, (call) async {
      asked = call;
      return {'pin': true};
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(platformChannel, null));
    final end = await const NativeQrScanner().scan(context, pinTab: true);
    expect(end, isA<QrTypePin>());
    expect(asked?.method, 'scanQr');
    expect(((asked?.arguments as Map)['colors'] as Map)['bright'], 0xFFC5F03A);
  });
}
