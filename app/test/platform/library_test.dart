// Android's library over the platform channel (Library.kt): the album asked, and the albums
// read with their counts and covers (V4f, screen 29).
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/platform/folders.dart' show platformChannel;
import 'package:medxfer/platform/library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the album chosen goes with libMedia; libAlbums gives each album, its count and its cover', () async {
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(platformChannel, (call) async {
      calls.add(call);
      return call.method == 'libAlbums'
          ? [
              {'name': 'Camera', 'count': 12, 'cover': 7},
              {'name': 'WhatsApp Video', 'count': 1, 'cover': 3},
              {'name': 'WhatsApp Business Video', 'key': '/w/WhatsApp Business Video', 'count': 4, 'cover': -9, 'hidden': true},
            ]
          : <Object?>[];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platformChannel, null));
    const library = AndroidLibrary();

    await library.media(MediaKind.images, order: const MediaOrder(album: 'Camera'));
    expect((calls.last.method, (calls.last.arguments as Map)['album']), ('libMedia', 'Camera'));
    await library.media(MediaKind.images);
    expect((calls.last.arguments as Map)['album'], '');

    final albums = await library.albums(MediaKind.video);
    expect((calls.last.method, (calls.last.arguments as Map)['kind']), ('libAlbums', 'video'));
    expect([for (final a in albums) (a.name, a.key, a.count, a.cover, a.hidden)], [
      ('Camera', 'Camera', 12, 7, false),
      ('WhatsApp Video', 'WhatsApp Video', 1, 3, false),
      ('WhatsApp Business Video', '/w/WhatsApp Business Video', 4, -9, true), // #448: read from the disk, kept by its folder
    ]);
  });

  test('#457: libSelfApp parses installed medXfer APK metadata and builds explicit filenames', () async {
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(platformChannel, (call) async {
      calls.add(call);
      if (call.method == 'libSelfApp') {
        return {
          'path': '/data/app/medxfer/base.apk',
          'size': 42000000,
          'version': '0.9.0',
          'abis': ['arm64-v8a'],
          'split': false,
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platformChannel, null));

    const library = AndroidLibrary();
    final info = await library.selfApp();
    expect(calls.single.method, 'libSelfApp');
    expect(info, isNotNull);
    expect((info!.path, info.size, info.version, info.split), ('/data/app/medxfer/base.apk', 42000000, '0.9.0', false));
    expect(info.abis, ['arm64-v8a']);
    expect(info.fileName, 'medXfer-0.9.0-arm64-v8a.apk');

    expect(
      const SelfAppInfo(path: '/base.apk', size: 1, version: '0.9.0', abis: ['arm64-v8a', 'armeabi-v7a']).fileName,
      'medXfer-0.9.0-universal.apk',
    );
    expect(
      const SelfAppInfo(path: '/base.apk', size: 1, version: '0.1.0+1', abis: ['armeabi-v7a']).fileName,
      'medXfer-0.1.0+1-armeabi-v7a.apk',
    );
    expect(const SelfAppInfo(path: '/base.apk', size: 1, version: '').fileName, 'medXfer.apk');
  });
}
