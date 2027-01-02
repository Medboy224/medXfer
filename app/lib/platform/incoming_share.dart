/// Files shared into medXfer from other apps (Android ACTION_SEND / ACTION_SEND_MULTIPLE)
/// or passed via OS shell handoff on desktops (CLI arguments and single-instance IPC, #489).
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// A single incoming item to add to the send basket.
class SharedItem {
  const SharedItem({required this.path, required this.name, this.size = 0});

  final String path;
  final String name;
  final int size;

  static SharedItem? fromWire(Object? raw) {
    if (raw is String) {
      final path = normalizeLaunchPath(raw);
      if (path == null) return null;
      return SharedItem(path: path, name: _leafName(path));
    }
    if (raw is Map<Object?, Object?>) {
      final path = '${raw['path'] ?? ''}'.trim();
      if (path.isEmpty) return null;
      final rawName = '${raw['name'] ?? ''}'.trim();
      final size = (raw['size'] as num?)?.toInt() ?? 0;
      return SharedItem(path: path, name: rawName.isEmpty ? _leafName(path) : rawName, size: size < 0 ? 0 : size);
    }
    return null;
  }

  static String _leafName(String path) {
    final trimmed = path.replaceAll(RegExp(r'[/\\]+$'), '');
    final slash = trimmed.lastIndexOf('/');
    final backslash = trimmed.lastIndexOf('\\');
    final cut = slash > backslash ? slash : backslash;
    return cut >= 0 && cut + 1 < trimmed.length ? trimmed.substring(cut + 1) : trimmed;
  }

  @override
  bool operator ==(Object other) => other is SharedItem && other.path == path && other.name == name && other.size == size;

  @override
  int get hashCode => Object.hash(path, name, size);
}

/// Normalizes a desktop launch path, decoding local `file://` URIs (e.g. FreeDesktop `%U`).
String? normalizeLaunchPath(String raw, {bool? windows}) {
  final s = raw.trim();
  if (s.isEmpty || s.startsWith('-')) return null;
  if (s.length >= 7 && s.substring(0, 7).toLowerCase() == 'file://') {
    final uri = Uri.tryParse(s);
    if (uri == null || uri.scheme != 'file') return null;
    if (uri.host.isNotEmpty && uri.host.toLowerCase() != 'localhost') return null;
    try {
      // Dart's Uri.toFilePath rejects any non-empty authority, including "localhost".
      final local = uri.host.isEmpty ? uri : uri.replace(host: '');
      final decoded = local.toFilePath(windows: windows ?? Platform.isWindows);
      return decoded.isEmpty ? null : decoded;
    } catch (_) {
      return null;
    }
  }
  return s;
}

/// Filters desktop command-line arguments to candidate file/folder paths, ignoring flags.
List<String> filterLaunchPaths(List<String> args, {bool? windows}) {
  final out = <String>[];
  final seen = <String>{};
  for (final raw in args) {
    final s = normalizeLaunchPath(raw, windows: windows);
    if (s != null && seen.add(s)) out.add(s);
  }
  return out;
}

abstract interface class IncomingShare {
  /// Returns items handed to the process at launch; drained once.
  Future<List<SharedItem>> takeInitial();

  /// Emits batches arriving while the app is already running.
  Stream<List<SharedItem>> get incoming;

  void dispose();
}

class NoIncomingShare implements IncomingShare {
  const NoIncomingShare();

  @override
  Future<List<SharedItem>> takeInitial() async => const [];

  @override
  Stream<List<SharedItem>> get incoming => const Stream.empty();

  @override
  void dispose() {}
}

class ChannelIncomingShare implements IncomingShare {
  ChannelIncomingShare({MethodChannel? channel, List<String> initialArgs = const []})
    : _channel = channel ?? const MethodChannel('dev.medxfer.app/share'),
      _initialArgs = filterLaunchPaths(initialArgs) {
    _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;
  final List<String> _initialArgs;
  final _incoming = StreamController<List<SharedItem>>.broadcast();
  bool _initialTaken = false;
  bool _disposed = false;

  Future<Object?> _onCall(MethodCall call) async {
    if (_disposed || call.method != 'shared') return null;
    final items = _parseList(call.arguments);
    if (items.isNotEmpty) _incoming.add(items);
    return null;
  }

  @override
  Future<List<SharedItem>> takeInitial() async {
    if (_initialTaken) return const [];
    _initialTaken = true;
    final out = <SharedItem>[
      for (final path in _initialArgs) SharedItem(path: path, name: SharedItem._leafName(path)),
    ];
    final seen = {for (final item in out) item.path};
    try {
      final raw = await _channel.invokeMethod<Object?>('takeInitial');
      for (final item in _parseList(raw)) {
        if (seen.add(item.path)) out.add(item);
      }
    } on MissingPluginException {
      // Platforms without a native share channel rely solely on launch arguments.
    } on PlatformException {
      // Ignore transient platform channel failures at launch.
    }
    return out;
  }

  static List<SharedItem> _parseList(Object? raw) {
    if (raw is! List) return const [];
    final out = <SharedItem>[];
    final seen = <String>{};
    for (final entry in raw) {
      final item = SharedItem.fromWire(entry);
      if (item != null && seen.add(item.path)) out.add(item);
    }
    return out;
  }

  @override
  Stream<List<SharedItem>> get incoming => _incoming.stream;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _channel.setMethodCallHandler(null);
    unawaited(_incoming.close());
  }
}

IncomingShare systemIncomingShare([List<String> launchArgs = const []]) {
  if (Platform.isAndroid) return ChannelIncomingShare();
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    return ChannelIncomingShare(initialArgs: launchArgs);
  }
  return const NoIncomingShare();
}
