/// App version metadata and third-party open-source license registration (#462, WP-8.8).
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Matches pubspec.yaml version (decision D7 of the J8 plan).
const appVersion = '0.9.0';
const appVersionLabel = '$appVersion-beta';
const appLegalese = '© 2026 Exansial · Apache License 2.0';

bool _licensesRegistered = false;

/// Registers non-Dart shipped open-source components (Go core, Android native libraries, and
/// the bundled Archivo font) in Flutter's [LicenseRegistry] once.
void registerThirdPartyLicenses() {
  if (_licensesRegistered) return;
  _licensesRegistered = true;
  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks(
      ['medXfer'],
      'Copyright 2026 Exansial & medXfer contributors\n\n'
      'Licensed under the Apache License, Version 2.0.\n'
      'You may obtain a copy of the License at https://www.apache.org/licenses/LICENSE-2.0',
    );
    yield const LicenseEntryWithLineBreaks(
      ['Go standard library', 'golang.org/x/sys', 'golang.org/x/net', 'golang.org/x/mod', 'golang.org/x/sync', 'golang.org/x/tools'],
      'Copyright The Go Authors.\n\n'
      'Redistribution and use in source and binary forms, with or without modification, are '
      'permitted under the 3-Clause BSD License (https://go.dev/LICENSE).',
    );
    yield const LicenseEntryWithLineBreaks(
      ['github.com/gtank/ristretto255', 'filippo.io/edwards25519', 'github.com/miekg/dns'],
      'Distributed under the 3-Clause BSD License.',
    );
    yield const LicenseEntryWithLineBreaks(
      ['github.com/hashicorp/mdns', 'github.com/skip2/go-qrcode'],
      'Distributed under the MIT License.',
    );
    yield const LicenseEntryWithLineBreaks(
      ['AndroidX CameraX', 'AndroidX Activity', 'zxing-cpp (io.github.zxing-cpp:android)'],
      'Licensed under the Apache License, Version 2.0.\n'
      'https://www.apache.org/licenses/LICENSE-2.0',
    );
    yield const LicenseEntryWithLineBreaks(
      ['libmpv / FFmpeg (media_kit_libs_android_video, Android)'],
      'Distributed under the GNU Lesser General Public License, Version 3 (LGPL-3.0), '
      'built without GPL components.\n'
      'https://www.gnu.org/licenses/lgpl-3.0.html',
    );
    final ofl = await rootBundle.loadString('assets/fonts/OFL.txt');
    yield LicenseEntryWithLineBreaks(['Archivo (Font Software)'], ofl);
  });
}
