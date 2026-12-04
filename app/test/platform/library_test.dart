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
}
