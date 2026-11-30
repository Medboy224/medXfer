import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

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
}
