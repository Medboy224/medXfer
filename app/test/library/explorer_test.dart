// The explorer's image cache (WP-B.9): loaded once however many ask, then served from memory,
// the oldest dropped past the bound.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'dart:async';

import 'package:medxfer/library/explorer.dart';
import 'package:medxfer/library/selection.dart';
import 'package:medxfer/platform/library.dart';

void main() {
  test('an image is loaded once, its future completes, then the cache serves it', () async {
    final e = Explorer(const NoLibrary());
    var loads = 0;
    Future<Uint8List?> load() async {
      loads++;
      return Uint8List.fromList([1, 2, 3]);
    }

    final a = e.image('images:1', load);
    final b = e.image('images:1', load);
    // Both callers get the bytes: the future must complete (it once waited for itself).
    expect(await a.timeout(const Duration(seconds: 1)), [1, 2, 3]);
    expect(await b.timeout(const Duration(seconds: 1)), [1, 2, 3]);
    expect(loads, 1);
    expect(e.cached('images:1'), [1, 2, 3]);
    expect(await e.image('images:1', load), [1, 2, 3]);
    expect(loads, 1);
  });

  test('past the bound, the least recently used image goes', () async {
    final e = Explorer(const NoLibrary());
    for (var i = 0; i < Explorer.cacheSize + 1; i++) {
      await e.image('k$i', () async => Uint8List(1));
    }
    expect(e.cached('k0'), isNull);
    expect(e.cached('k${Explorer.cacheSize}'), isNotNull);
  });

  test('a failed load gives null, and is tried again later', () async {
    final e = Explorer(const NoLibrary());
    expect(await e.image('x', () async => throw StateError('gone')), isNull);
    expect(await e.image('x', () async => Uint8List(2)), hasLength(2));
  });

  test('at most a few loads at once, the last asked first; a tile gone is not loaded', () async {
    final e = Explorer(const NoLibrary());
    final started = <String>[];
    final gates = <String, Completer<Uint8List?>>{};
    Future<Uint8List?> Function() load(String k) => () {
      started.add(k);
      return (gates[k] = Completer<Uint8List?>()).future;
    };
    for (var i = 0; i < Explorer.parallel + 3; i++) {
      e.image('k$i', load('k$i'));
    }
    // The first ones start at once, while there is room.
    expect(started, [for (var i = 0; i < Explorer.parallel; i++) 'k$i']);
    e.forget('k${Explorer.parallel}'); // scrolled away while waiting
    gates['k0']!.complete(Uint8List(1));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    // The last asked of those waiting goes next; the forgotten one never.
    expect(started.last, 'k${Explorer.parallel + 2}');
    expect(started, isNot(contains('k${Explorer.parallel}')));
  });

  test('#429: urgent image load promotes queued low-priority prefetch and keeps nearest-first order', () async {
    final e = Explorer(const NoLibrary());
    final started = <String>[];
    final gates = <String, Completer<Uint8List?>>{};
    Future<Uint8List?> Function() load(String k) => () {
      started.add(k);
      return (gates[k] = Completer<Uint8List?>()).future;
    };
    for (var i = 0; i < Explorer.parallelLow + 3; i++) {
      e.image('low-$i', load('low-$i'), low: true);
    }
    // Only parallelLow background loads start; the rest wait in FIFO order.
    expect(started, [for (var i = 0; i < Explorer.parallelLow; i++) 'low-$i']);

    // A visible tile asks for low-5 with high priority: promoted at once into reserved slots.
    e.image('low-5', load('low-5'));
    expect(started, contains('low-5'));
    expect(started, isNot(contains('low-4')));

    gates['low-0']!.complete(Uint8List(1));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(started, contains('low-4'), reason: 'nearest queued low task starts before later ones');
    expect(started, isNot(contains('low-6')));
  });

  test('#429: sharp cache entries do not evict base thumbnails', () async {
    final e = Explorer(const NoLibrary());
    await e.image('images:1', () async => Uint8List(4));
    for (var i = 0; i < Explorer.sharpCacheSize + 5; i++) {
      await e.image('images:s$i@sharp', () async => Uint8List(4));
    }
    expect(e.cached('images:1'), isNotNull);
    expect(e.cached('images:s0@sharp'), isNull);
  });

  test('a picked folder gets its size once walked', () async {
    final e = Explorer(_Sizes());
    final s = Selection()..toggle(const Pick(path: '/Docs', name: 'Docs', size: 0, kind: PickKind.folder));
    e.sizeFolders(s);
    await Future<void>.delayed(Duration.zero);
    expect(s.bytes, 42);
  });

  test('a category of files, in pages', () async {
    final e = Explorer(_Sizes());
    e.showCategory(FileCategory.documents);
    await Future<void>.delayed(Duration.zero);
    expect(e.files(FileCategory.documents).items.single.name, 'a.pdf');
    expect(e.picksOf(5).single.path, '/a.pdf');
    e.showCategory(null);
    expect(e.category, isNull);
  });

  test('V4f, screen 29: the albums are read once, again on refresh; an album chosen goes to the platform, and back to all once gone', () async {
    final library = _Albums();
    final e = Explorer(library);
    await e.loadAlbums(MediaKind.images);
    await e.loadAlbums(MediaKind.images);
    expect(library.asked, 1);
    expect([for (final a in e.albums(MediaKind.images)!) (a.name, a.count, a.cover)], [('Camera', 2, 1), ('WhatsApp', 1, 3)]);
    expect(e.albums(MediaKind.video), isNull);

    e.setOrder(MediaKind.images, e.order(MediaKind.images).copyWith(album: 'WhatsApp'));
    expect(library.orders.last, const MediaOrder(album: 'WhatsApp'));
    await Future<void>.delayed(Duration.zero);

    library.list = const [MediaAlbum(name: 'Camera', count: 3, cover: 4)];
    await e.refresh();
    expect(library.asked, 2);
    expect(e.albums(MediaKind.images)!.single.count, 3);
    expect(e.order(MediaKind.images).album, '');
    expect(library.orders.last, const MediaOrder());
  });

  test('#448: a hidden album is kept by its folder, beside an album of the same name, until the index holds its photos', () async {
    const dir = '/storage/emulated/0/WhatsApp Business/Media/WhatsApp Business Images';
    const camera = MediaAlbum(name: 'Camera', count: 2, cover: 1);
    final library = _Albums()..list = const [MediaAlbum(name: 'WhatsApp Business Images', key: dir, count: 2, cover: -1, hidden: true), camera];
    final e = Explorer(library);
    await e.loadAlbums(MediaKind.images);
    e.setOrder(MediaKind.images, const MediaOrder(album: dir));
    await Future<void>.delayed(Duration.zero);

    library.list = [...library.list, const MediaAlbum(name: 'WhatsApp Business Images', count: 1, cover: 5)];
    await e.refresh();
    expect(e.albums(MediaKind.images)!.length, 3);
    expect(e.order(MediaKind.images).album, dir);

    // Shown again by WhatsApp: indexed under its name, no longer read from the disk.
    library.list = const [MediaAlbum(name: 'WhatsApp Business Images', count: 3, cover: 5), camera];
    await e.refresh();
    expect(e.order(MediaKind.images).album, '');
    expect(library.orders.last, const MediaOrder());
  });
}

class _Albums extends NoLibrary {
  int asked = 0;
  List<MediaAlbum> list = const [MediaAlbum(name: 'Camera', count: 2, cover: 1), MediaAlbum(name: 'WhatsApp', count: 1, cover: 3)];
  final orders = <MediaOrder>[];
  @override
  Future<List<MediaAlbum>> albums(MediaKind kind) async {
    asked++;
    return list;
  }

  @override
  Future<List<MediaEntry>> media(MediaKind kind, {int offset = 0, int limit = 200, MediaOrder order = const MediaOrder()}) async {
    orders.add(order);
    return const [];
  }
}

class _Sizes extends NoLibrary {
  const _Sizes();
  @override
  Future<int> dirSize(String path) async => 42;
  @override
  Future<List<FileEntry>> files(FileCategory category, {int offset = 0, int limit = 200}) async =>
      offset > 0 ? const [] : const [FileEntry(name: 'a.pdf', path: '/a.pdf', dir: false, size: 1)];
}
