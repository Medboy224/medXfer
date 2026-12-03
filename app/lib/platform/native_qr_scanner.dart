/// Android's adapter of [QrScanner]: the app's own camera screen (QrScanActivity.kt), whose
/// reader is zxing-cpp (Apache 2.0), its own Android library. It replaced flutter_zxing: with it,
/// the same reader found the code but misread it, up to a minute without a reading, its camera's
/// pipeline at fault; on this screen it reads in 0.4 to 1 s, near and far (decision C8 of the J6c
/// plan, #227). Another reader would replace the Kotlin decoder alone.
library;

import 'dart:io';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'folders.dart' show platformChannel;
import 'qr_scanner.dart';

/// Each scan measured in the log (logcat, tag medxfer-scan) with
/// --dart-define=MEDXFER_LOG_EVENTS=true: how long from the camera opening to the reading, over
/// how many pictures.
const _logScans = bool.fromEnvironment('MEDXFER_LOG_EVENTS');

class NativeQrScanner implements QrScanner {
  const NativeQrScanner();

  @override
  bool get supported => Platform.isAndroid;

  @override
  Future<QrScan?> scan(BuildContext context, {bool pinTab = false}) async {
    final answer = await platformChannel.invokeMethod<Object?>('scanQr', scanArguments(context, pinTab: pinTab));
    return scanEnd(answer);
  }
}

/// What the camera screen draws (mockup V4, screen 6): the texts in the app's language and the
/// colors of the theme and accent the user chose. The screen draws them; it picks none.
@visibleForTesting
Map<String, Object?> scanArguments(BuildContext context, {required bool pinTab}) {
  final l = AppLocalizations.of(context);
  final c = context.colors;
  final light = Theme.of(context).brightness == Brightness.light;
  int argb(Color color) => color.toARGB32();
  return {
    'title': l.scanTitle,
    'back': l.backLabel,
    'tabScan': l.scanQrShort,
    'tabPin': pinTab ? l.typePin : null,
    'aim': l.scanAim,
    'body': l.scanBody,
    'hint': l.scanHint,
    'zoom': l.scanZoom,
    'log': _logScans,
    'light': light,
    'colors': {
      'background': argb(c.background),
      'section': argb(c.section),
      'text': argb(c.text),
      'muted': argb(c.muted),
      'strong': argb(c.strong),
      'onStrong': argb(c.onStrong),
      // The viewfinder stays dark in every theme: it takes the accent's bright shade, which the
      // light theme keeps for the text of its dark buttons.
      'bright': argb(light ? c.onStrong : c.accent),
      'onBright': argb(Palette.dark.background),
    },
  };
}

/// The camera screen's answer: {text} read, {pin} for the PIN tab, null for back.
@visibleForTesting
QrScan? scanEnd(Object? answer) {
  if (answer is! Map) return null;
  final text = answer['text'];
  if (text is String) return QrRead(text);
  if (answer['pin'] == true) return const QrTypePin();
  return null;
}

QrScanner systemQrScanner() => Platform.isAndroid ? const NativeQrScanner() : const NoQrScanner();
