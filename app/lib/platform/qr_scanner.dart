/// Reading a QR code with the camera (decision J5): an interface, and one adapter per library.
/// The screens know only [QrScanner]; native_qr_scanner.dart is Android's adapter (zxing-cpp, C8).
library;

import 'package:flutter/widgets.dart';

/// How the camera screen closed, when not by going back.
sealed class QrScan {
  const QrScan();
}

/// A medXfer link was read.
final class QrRead extends QrScan {
  const QrRead(this.text);

  final String text;
}

/// The user chose the PIN tab instead (mockup V4, screen 6).
final class QrTypePin extends QrScan {
  const QrTypePin();
}

abstract interface class QrScanner {
  /// A camera to scan with: Android. The desktops paste the link instead.
  bool get supported;

  /// Opens the camera until a medXfer link is read, or the PIN tab is chosen when [pinTab]
  /// shows it; null when the user goes back.
  Future<QrScan?> scan(BuildContext context, {bool pinTab = false});
}

/// No camera: the link is pasted.
class NoQrScanner implements QrScanner {
  const NoQrScanner();

  @override
  bool get supported => false;

  @override
  Future<QrScan?> scan(BuildContext context, {bool pinTab = false}) async => null;
}
