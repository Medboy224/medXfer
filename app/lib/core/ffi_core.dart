/// The real core: the C library of cmd/libmedxfer, through dart:ffi (API-05, gate G2a).
///
/// - Every call runs in a worker isolate: an action that takes a while (a network scan) never
///   holds the interface.
/// - The events are read by a background isolate that waits in medxfer_next_event without
///   limit, then takes what else is queued, 256 at most, and sends the batch (B10). It stops
///   on the core's sentinel (B9): never killed inside a native call.
/// - No Dart pointer is given to the core (B8); every string the library returns is freed
///   with medxfer_free (B1).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'package:ffi/ffi.dart';

import 'core.dart';

/// The library's file name on this system.
String coreLibraryName() => Platform.isWindows ? 'medxfer.dll' : 'libmedxfer.so';

typedef _StrC = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _NextC = Pointer<Utf8> Function(Int32);
typedef _NextDart = Pointer<Utf8> Function(int);
typedef _VoidC = Void Function();
typedef _VoidDart = void Function();
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

/// The five functions of the library (bible §10.4).
class _Lib {
  _Lib(String path) : this._(DynamicLibrary.open(path));

  _Lib._(DynamicLibrary lib)
      : start = lib.lookupFunction<_StrC, _StrC>('medxfer_start'),
        call = lib.lookupFunction<_StrC, _StrC>('medxfer_call'),
        next = lib.lookupFunction<_NextC, _NextDart>('medxfer_next_event'),
        stop = lib.lookupFunction<_VoidC, _VoidDart>('medxfer_stop'),
        free = lib.lookupFunction<_FreeC, _FreeDart>('medxfer_free');

  final _StrC start;
  final _StrC call;
  final _NextDart next;
  final _VoidDart stop;
  final _FreeDart free;

  /// Calls fn with arg; Dart frees its own string, the library frees its own (B1).
  String roundTrip(_StrC fn, String arg) {
    final p = arg.toNativeUtf8();
    try {
      return FfiCore.takeNativeString(fn(p), free);
    } finally {
      calloc.free(p);
    }
  }
}

/// The core's events in the log of a release or profile build too: a real test followed without
/// the debug build, whose other signature would need the app uninstalled (29 October 2026).
const _logEvents = bool.fromEnvironment('MEDXFER_LOG_EVENTS');

/// The real core.
class FfiCore implements Core {
  FfiCore({String? libraryPath, @visibleForTesting Future<Isolate?> Function(SendPort, String)? spawnReader})
      : _path = libraryPath ?? coreLibraryName(),
        _spawn = spawnReader ?? _defaultSpawn;

  static Future<Isolate?> _defaultSpawn(SendPort port, String path) => Isolate.spawn(_readEvents, [port, path]);

  final String _path;
  final Future<Isolate?> Function(SendPort, String) _spawn;
  final _events = StreamController<CoreEvent>.broadcast();
  int _nextId = 0;
  bool _readerActive = false;
  Future<void>? _startingReader;

  /// Frees the C string even if UTF-8 decoding throws (B1, M-23).
  @visibleForTesting
  static String takeNativeString(Pointer<Utf8> ptr, void Function(Pointer<Utf8>) free) {
    if (ptr == nullptr) return '';
    try {
      return ptr.toDartString();
    } finally {
      free(ptr);
    }
  }

  /// Decodes one event JSON object, or returns null when malformed (M-23).
  @visibleForTesting
  static CoreEvent? decodeEvent(String raw) {
    try {
      final d = jsonDecode(raw);
      return d is Map<String, Object?> ? CoreEvent.fromJson(d) : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// True only when raw decodes to the sentinel event, ignoring filenames like "core_stopped" (H-13).
  @visibleForTesting
  static bool isStoppedEvent(String raw) => raw.contains(CoreEvent.stopped) && decodeEvent(raw)?.name == CoreEvent.stopped;

  @override
  Stream<CoreEvent> get events => _events.stream;

  @override
  Future<CoreStart> start(CoreConfig config) async {
    final path = _path;
    final json = jsonEncode(config.toJson());
    final out = await Isolate.run(() {
      final lib = _Lib(path);
      return lib.roundTrip(lib.start, json);
    });
    final started = CoreStart.fromJson(jsonDecode(out) as Map<String, Object?>);
    if (started.ok) {
      await _startReader();
    }
    return started;
  }

  @override
  Future<CoreReply> call(String action, [Map<String, Object?>? payload]) async {
    final id = 'ui-${++_nextId}';
    final request = jsonEncode({'id': id, 'action': action, 'payload': ?payload});
    final path = _path;
    final out = await Isolate.run(() {
      final lib = _Lib(path);
      return lib.roundTrip(lib.call, request);
    });
    return CoreReply.fromJson(jsonDecode(out) as Map<String, Object?>);
  }

  @override
  Future<void> stop() async {
    final path = _path;
    // The core wakes the reader with its sentinel (B9); the reader then leaves by itself.
    await Isolate.run(() => _Lib(path).stop());
  }

  Future<void> _startReader() {
    if (_readerActive) return Future.value(); // a hot restart: the reader runs already
    return _startingReader ??= _spawnReader();
  }

  @visibleForTesting
  Future<void> ensureReaderStarted() => _startReader();

  Future<void> _spawnReader() async {
    final port = ReceivePort();
    port.listen((msg) {
      if (msg is! List) return;
      if (deliverBatch(msg)) {
        port.close();
        _readerActive = false;
      }
    });
    try {
      await _spawn(port.sendPort, _path);
      _readerActive = true;
    } catch (_) {
      port.close();
      rethrow;
    } finally {
      _startingReader = null;
    }
  }

  /// Delivers decoded events from one batch to listeners; returns true when stopped (H-13, M-23).
  @visibleForTesting
  bool deliverBatch(List<Object?> msg) {
    var stopped = false;
    for (final s in msg) {
      if (s is! String) continue;
      final e = decodeEvent(s);
      if (e == null) {
        debugPrint('core: ignored malformed event');
        continue;
      }
      // Debug builds, or --dart-define=MEDXFER_LOG_EVENTS=true: each event's name in the log
      // (logcat), the core's own log lines whole. No other data: it may name files or hold a
      // PIN.
      if (kDebugMode || _logEvents) {
        debugPrint(e.name == 'log' ? 'core log: ${e.data}' : 'core event: ${e.name}${e.id == null ? '' : ' (${e.id})'}');
      }
      _events.add(e);
      if (e.name == CoreEvent.stopped) {
        stopped = true;
      }
    }
    return stopped;
  }

  /// The reader isolate: one blocking wait, then the rest of the queue, sent as one batch.
  static void _readEvents(List<Object> args) {
    final out = args[0] as SendPort;
    final lib = _Lib(args[1] as String);
    String? take(int timeoutMs) {
      final p = lib.next(timeoutMs);
      if (p == nullptr) return null;
      try {
        return takeNativeString(p, lib.free);
      } on FormatException {
        return null;
      }
    }

    while (true) {
      final first = take(-1); // no limit: the core wakes us, at the latest on stop (B9)
      if (first == null) continue;
      final batch = <String>[first];
      var stopped = isStoppedEvent(first);
      while (!stopped && batch.length < 256) {
        final s = take(0);
        if (s == null) break;
        batch.add(s);
        stopped = isStoppedEvent(s);
      }
      out.send(batch);
      if (stopped) return;
    }
  }
}
