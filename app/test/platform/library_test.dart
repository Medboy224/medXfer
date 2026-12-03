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
    expect([for (final a in albums) (a.name, a.count, a.cover)], [('Camera', 12, 7), ('WhatsApp Video', 1, 3)]);
  });
}
