// The real core through dart:ffi (B1, B4, B9, B10): started, called, its events read in
// batches by the reader isolate, then stopped, the reader woken by the sentinel. Needs the
// library: MEDXFER_LIB, else ../build/lib/<system>/ (scripts/build-lib.*); skipped without it.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/core/core.dart';
import 'package:medxfer/core/ffi_core.dart';

String? libraryPath() {
  final env = Platform.environment['MEDXFER_LIB'];
  if (env != null && File(env).existsSync()) return env;
  final dir = Platform.isWindows ? 'windows-amd64' : 'linux-amd64';
  final f = File('../build/lib/$dir/${coreLibraryName()}');
  return f.existsSync() ? f.absolute.path : null;
}

void main() {
  final path = libraryPath();
  test('the real core: start, call, events, stop', () async {
    final core = FfiCore(libraryPath: path);
    final tmp = await Directory.systemTemp.createTemp('medxfer-ffi-');
    addTearDown(() => tmp.delete(recursive: true));
    final events = <CoreEvent>[];
    final stopped = Completer<void>();
    final sub = core.events.listen((e) {
      events.add(e);
      if (e.name == CoreEvent.stopped && !stopped.isCompleted) stopped.complete();
    });

    final started = await core.start(CoreConfig(dataDir: '${tmp.path}/data', downloadDir: '${tmp.path}/out', deviceName: 'ffi-test'));
    expect(started.ok, isTrue, reason: started.error);
    expect(started.schema, coreSchema);
    final again = await core.start(CoreConfig(dataDir: '${tmp.path}/data', downloadDir: '${tmp.path}/out'));
    expect(again.alreadyStarted, isTrue, reason: 'B4');

    final reply = await core.call('get_status');
    expect(reply.ok, isTrue, reason: reply.error);
    expect(reply.first('status')?.map['device_name'], 'ffi-test');
    final bad = await core.call('no_such_action');
    expect(bad.ok, isFalse);

    await core.stop();
    await stopped.future.timeout(const Duration(seconds: 10));
    await sub.cancel();
  }, skip: path == null ? 'no library: scripts/build-lib.* builds it' : null);

  test('#377 H-13: a filename containing core_stopped does not stop the reader', () {
    expect(FfiCore.isStoppedEvent('{"event":"incoming_offer","data":{"file_name":"core_stopped"}}'), isFalse);
    expect(FfiCore.isStoppedEvent('{"event":"incoming_offer","data":{"file_name":"\\"core_stopped\\""}}'), isFalse);
    expect(FfiCore.isStoppedEvent('{"event":"core_stopped"}'), isTrue);
  });

  test('#377 M-23: malformed JSON in an event batch does not drop subsequent events', () async {
    final core = FfiCore();
    final events = <CoreEvent>[];
    final sub = core.events.listen(events.add);

    final stopped = core.deliverBatch([
      '{"event":"status","data":{"device_name":"ok1"}}',
      '{not valid json',
      '{"event":"paired","data":{"device_name":"ok2"}}',
    ]);
    await Future<void>.delayed(Duration.zero);

    expect(stopped, isFalse);
    expect(events.map((e) => e.name), ['status', 'paired']);
    await sub.cancel();
  });

  test('#377 M-23: concurrent _startReader calls spawn only one reader isolate and retry after failure', () async {
    var spawnCount = 0;
    Completer<Isolate?>? gate = Completer<Isolate?>();
    final core = FfiCore(
      spawnReader: (_, _) {
        spawnCount++;
        return gate!.future;
      },
    );

    final f1 = core.ensureReaderStarted();
    final f2 = core.ensureReaderStarted();
    await Future<void>.delayed(Duration.zero);
    expect(spawnCount, 1);

    gate.completeError(StateError('spawn failed'));
    await expectLater(Future.wait([f1, f2]), throwsStateError);

    gate = Completer<Isolate?>()..complete(null);
    await core.ensureReaderStarted();
    expect(spawnCount, 2);
  });

  test('#377 M-23: native string returned by C library is freed even when UTF-8 decoding throws', () {
    final bad = calloc<Uint8>(3);
    bad[0] = 0xFF;
    bad[1] = 0xFE;
    bad[2] = 0x00;
    var freed = false;
    void fakeFree(Pointer<Utf8> p) {
      freed = true;
      calloc.free(p);
    }

    expect(() => FfiCore.takeNativeString(bad.cast<Utf8>(), fakeFree), throwsFormatException);
    expect(freed, isTrue);
  });
}
