import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/media/media_kit_adapter.dart';
import 'package:medxfer/platform/library.dart';

bool _hasLibMpv() {
  final env = Platform.environment['LIBMPV_LIBRARY_PATH'];
  final names = Platform.isWindows
      ? [?env, 'libmpv-2.dll', 'mpv-2.dll', 'mpv-1.dll']
      : [?env, 'libmpv.so', 'libmpv.so.2', 'libmpv.so.1'];
  for (final name in names) {
    try {
      DynamicLibrary.open(name);
      return true;
    } catch (_) {}
  }
  return false;
}

void main() {
  test('#377 H-14: MediaKitAdapter restricts libmpv protocolWhitelist to file only', () {
    expect(MediaKitAdapter.playerConfiguration.protocolWhitelist, ['file']);
  });

  test(
    '#377 H-14: local playlist pointing to loopback HTTP opens no socket',
    () async {
      var hits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) {
        hits++;
        req.response.statusCode = 404;
        req.response.close();
      });
      final tmp = await Directory.systemTemp.createTemp('medxfer-h14-');
      addTearDown(() async {
        await server.close(force: true);
        await tmp.delete(recursive: true);
      });
      final playlist = File('${tmp.path}/evil.m3u8');
      await playlist.writeAsString('#EXTM3U\n#EXTINF:1,\nhttp://127.0.0.1:${server.port}/seg.ts\n');

      final adapter = MediaKitAdapter();
      addTearDown(adapter.dispose);
      await adapter.open(
        MediaEntry(id: 1, kind: MediaKind.video, name: 'evil.m3u8', path: playlist.path, size: 64),
      );
      expect(hits, 0);
    },
    skip: _hasLibMpv() ? null : 'libmpv not available on this test host',
  );
}
