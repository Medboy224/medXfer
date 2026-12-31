import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

File _repoFile(String relativePath) {
  final fromApp = File('../$relativePath');
  if (fromApp.existsSync()) return fromApp;
  return File(relativePath);
}

File _androidMainFile(String relativePath) {
  final inApp = File('android/app/src/main/$relativePath');
  if (inApp.existsSync()) return inApp;
  return File('app/android/app/src/main/$relativePath');
}

String _stripXmlComments(String xml) => xml.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');

void main() {
  test('H-16 / CR-03 (#378, ID-06): Android backup and device-to-device extraction are disabled', () {
    final manifest = _stripXmlComments(_androidMainFile('AndroidManifest.xml').readAsStringSync());
    final appTag = RegExp(r'<application\b([^>]*)>', dotAll: true).firstMatch(manifest);
    expect(appTag, isNotNull, reason: 'AndroidManifest.xml must declare <application>');
    final attrs = appTag!.group(1)!;
    expect(attrs, contains(RegExp(r'android:allowBackup\s*=\s*"false"')));
    expect(attrs, contains(RegExp(r'android:fullBackupContent\s*=\s*"false"')));
    expect(attrs, contains(RegExp(r'android:dataExtractionRules\s*=\s*"@xml/data_extraction_rules"')));

    final rulesFile = _androidMainFile('res/xml/data_extraction_rules.xml');
    expect(rulesFile.existsSync(), isTrue, reason: 'data_extraction_rules.xml must exist');
    final rules = _stripXmlComments(rulesFile.readAsStringSync());
    expect(rules, isNot(contains(RegExp(r'<include\b'))));

    for (final section in ['cloud-backup', 'device-transfer']) {
      final match = RegExp('<$section\\b[^>]*>([\\s\\S]*?)</$section>').firstMatch(rules);
      expect(match, isNotNull, reason: 'Missing <$section> section');
      final body = match!.group(1)!;
      final excludes = RegExp(r'<exclude\b([^>]*)/?>').allMatches(body).map((m) => m.group(1)!).toList();
      for (final domain in ['root', 'file', 'database', 'sharedpref', 'external']) {
        final hasExclude = excludes.any(
          (e) => RegExp('domain\\s*=\\s*"$domain"').hasMatch(e) && RegExp(r'path\s*=\s*"\."').hasMatch(e),
        );
        expect(hasExclude, isTrue, reason: '<$section> must exclude domain="$domain" path="."');
      }
    }
  });

  test('H-17 (#378): Android 12 location declares both fine and coarse permissions up to SDK 32', () {
    final manifest = _stripXmlComments(_androidMainFile('AndroidManifest.xml').readAsStringSync());
    final permissions = RegExp(r'<uses-permission\b([^>]*)/?>')
        .allMatches(manifest)
        .map((m) => m.group(1)!)
        .toList();

    for (final name in [
      'android.permission.ACCESS_FINE_LOCATION',
      'android.permission.ACCESS_COARSE_LOCATION',
    ]) {
      final declared = permissions.any(
        (attrs) =>
            RegExp('android:name\\s*=\\s*"$name"').hasMatch(attrs) &&
            RegExp(r'android:maxSdkVersion\s*=\s*"32"').hasMatch(attrs),
      );
      expect(declared, isTrue, reason: 'Missing $name with android:maxSdkVersion="32"');
    }
  });

  test('#462: final Exansial applicationId, 0.9.0+10 version, and Play-compatible split versionCode flag', () {
    final gradle = _repoFile('app/android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('applicationId = "com.exansial.medxfer"'));
    expect(gradle, contains('namespace = "dev.medxfer.app"'));

    final pubspec = _repoFile('app/pubspec.yaml').readAsStringSync();
    expect(pubspec, contains(RegExp(r'^version:\s*0\.9\.0\+10\b', multiLine: true)));

    final about = _repoFile('app/lib/about/about.dart').readAsStringSync();
    expect(about, contains("const appVersion = '0.9.0';"));

    final folders = _repoFile('app/lib/platform/folders.dart').readAsStringSync();
    expect(folders, contains("const appId = 'com.exansial.medxfer';"));
    expect(folders, contains("MethodChannel('dev.medxfer.app/platform')"));

    final linuxCmake = _repoFile('app/linux/CMakeLists.txt').readAsStringSync();
    expect(linuxCmake, contains('set(APPLICATION_ID "com.exansial.medxfer")'));

    final pkgScript = _repoFile('scripts/package-android.ps1').readAsStringSync();
    expect(pkgScript, contains('-Pforce-version-code-ignoring-abi=true'));
    expect(pkgScript, contains('android-universal.apk'));
  });
}
