/// The explorer's lists (WP-B.9): apps, photos, videos, music, and the folder open in Files.
/// Loaded on first view, media by pages of [pageSize] as the grid scrolls; thumbnails kept in a
/// bounded memory cache (UI-1: smooth with thousands of photos, little memory).
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../platform/library.dart';
import 'selection.dart';

class MediaList {
  final items = <MediaEntry>[];
  bool loading = false;
  bool done = false;
  String? error;
}

/// The files of one category of the Files tab.
class FileList {
  final items = <FileEntry>[];
  bool loading = false;
  bool done = false;
  String? error;
}

/// One image to load, waiting for its turn.
class _Load {
  _Load(this.key, this.load);

  final String key;
  final Future<Uint8List?> Function() load;
  final done = Completer<Uint8List?>();
}

class Explorer extends ChangeNotifier {
  Explorer(this.library) {
    _changes = library.changes.listen((_) => unawaited(refresh()));
  }

  final Library library;
  StreamSubscription<void>? _changes;
  bool _disposed = false;
  bool _refreshing = false;
  bool _again = false;

  static const pageSize = 300;

  /// Thumbnails and icons kept, the most recent ones: at most [cacheSize] of them and
  /// [cacheBytes] in all. Android's thumbnails weigh 20 to 60 KB, the sharp ones 100 to 200 KB:
  /// bounded by their count only (300), the viewer's strip found its thumbnails gone (23
  /// November 2026).
  static const cacheSize = 2000;
  static const cacheBytes = 64 << 20;
  static const sharpCacheSize = 300;
  static const sharpCacheBytes = 24 << 20;
  int _bytes = 0;
  int _sharpBytes = 0;

  /// Images loading at once. The rest wait, the last asked first: after a fling, the tiles on
  /// screen come before those scrolled past, which are dropped once gone ([forget]). Keeping
  /// [parallel] above [parallelLow] leaves room for urgent tiles when low-priority loads fill theirs.
  static const parallel = 16;

  /// Sharp images ([image] with low) loading at once, and only while no other waits: made, they
  /// take up to 0.15 s each (kept, a few ms); the platform has 6 threads for all.
  static const parallelLow = 4;

  List<AppEntry>? _apps;
  bool _appsLoading = false;
  final _media = {for (final k in MediaKind.values) k: MediaList()};
  bool? _mediaAllowed;
  String? _dir;
  List<FileEntry>? _entries;
  String? _dirError;
  bool _dirLoading = false;
  int _dirRequest = 0;
  String? _highlightedPath;
  int _highlightEpoch = 0;

  final _images = <String, Uint8List>{}; // ordered: the most recent last
  final _sharpImages = <String, Uint8List>{}; // separate LRU so heavy sharp entries never evict base thumbs
  final _pending = <String, Future<Uint8List?>>{};
  final _waiting = <_Load>[];
  final _waitingLow = <_Load>[];
  int _running = 0;
  int _runningLow = 0;

  /// The Files tab: the folders, or one category of files.
  FileCategory? _category;
  final _files = {for (final c in FileCategory.values) c: FileList()};
  final _sizing = <String>{};

  final _orders = {for (final k in MediaKind.values) k: const MediaOrder()};
  final _columns = {MediaKind.images: 3, MediaKind.video: 2, MediaKind.audio: 1};
  final _asList = {MediaKind.images: false, MediaKind.video: false, MediaKind.audio: true};

  final _albums = <MediaKind, List<MediaAlbum>>{};
  final _albumsLoading = <MediaKind>{};

  List<AppEntry>? get apps => _apps;
  MediaList media(MediaKind k) => _media[k]!;

  /// The albums of a kind, as [Library.albums] gives them; null until [loadAlbums] read them.
  List<MediaAlbum>? albums(MediaKind k) => _albums[k];

  /// Reads the albums of a kind, once; [refresh] reads them again.
  Future<void> loadAlbums(MediaKind k) async {
    if (_albums.containsKey(k) || !_albumsLoading.add(k)) return;
    // No notice yet: it may be called while the toolbar builds; the answer notifies.
    try {
      _albums[k] = await library.albums(k);
    } on Object catch (e) {
      if (kDebugMode) debugPrint('explorer: albums of ${k.name} failed: $e');
      _albums[k] = const [];
    } finally {
      _albumsLoading.remove(k);
      notifyListeners();
    }
  }

  /// The order and search of a kind of media.
  MediaOrder order(MediaKind k) => _orders[k]!;

  /// Told each time the user changes a layout or an order, for the app to keep them (asked on
  /// 24 November 2026: they came back to their defaults at each start).
  VoidCallback? onPrefs;

  /// The layouts and orders, as kept: per kind, columns, list, sort and direction (the search,
  /// not).
  Map<String, Object?> get prefs => {
    for (final k in MediaKind.values)
      k.name: {'columns': _columns[k], 'list': _asList[k], 'sort': _orders[k]!.sort.name, 'descending': _orders[k]!.descending},
  };

  /// The layouts and orders kept, put back before the lists load; what is missing or unknown keeps
  /// its default.
  void applyPrefs(Map<String, Object?> prefs) {
    for (final k in MediaKind.values) {
      final p = prefs[k.name];
      if (p is! Map) continue;
      final c = p['columns'];
      if (c is int) _columns[k] = c.clamp(minColumns, maxColumns);
      final l = p['list'];
      if (l is bool) _asList[k] = l;
      final sort = MediaSort.values.where((s) => s.name == p['sort']).firstOrNull;
      final d = p['descending'];
      _orders[k] = _orders[k]!.copyWith(sort: sort, descending: d is bool ? d : null);
    }
  }

  /// A new order or search: the list loads again from its start, in that order.
  void setOrder(MediaKind k, MediaOrder o) {
    if (_orders[k] == o) return;
    final kept = _orders[k]!.sort != o.sort || _orders[k]!.descending != o.descending;
    _orders[k] = o;
    if (kept) onPrefs?.call();
    _media[k] = MediaList();
    notifyListeners();
    unawaited(more(k));
  }

  /// Columns of a grid (2 to 5), or a list.
  int columns(MediaKind k) => _columns[k]!;
  bool asList(MediaKind k) => _asList[k]!;

  static const minColumns = 2;
  static const maxColumns = 5;

  /// [quiet]: kept without a word to the listeners, by a pinch: each step rebuilt every tab in
  /// the middle of the gesture (real test of 18 November 2026), and once it was over, 16 to 63 ms
  /// for none that needed it (23 November 2026); the grid shows it itself.
  void setLayout(MediaKind k, {int? columns, bool? asList, bool quiet = false}) {
    final c = (columns ?? _columns[k]!).clamp(minColumns, maxColumns);
    final l = asList ?? _asList[k]!;
    if (c == _columns[k] && l == _asList[k]) return;
    _columns[k] = c;
    _asList[k] = l;
    onPrefs?.call();
    if (!quiet) notifyListeners();
  }

  bool? get mediaAllowed => _mediaAllowed;
  String get dir => _dir ?? library.storageRoot;
  List<FileEntry>? get entries => _entries;
  bool get dirLoading => _dirLoading;
  String? get highlightedPath => _highlightedPath;
  int get highlightEpoch => _highlightEpoch;
  FileCategory? get category => _category;
  FileList files(FileCategory c) => _files[c]!;

  /// Shows a category of files, or the folders (null).
  void showCategory(FileCategory? c) {
    if (_category == c) return;
    _category = c;
    _highlightedPath = null;
    notifyListeners();
    if (c != null && files(c).items.isEmpty) unawaited(moreFiles(c));
  }

  /// Clears any active file highlight in the Files tab.
  void clearHighlight() {
    if (_highlightedPath == null) return;
    _highlightedPath = null;
    notifyListeners();
  }

  /// The next page of a category, if any.
  Future<void> moreFiles(FileCategory c) async {
    final f = _files[c]!;
    if (f.loading || f.done) return;
    f.loading = true;
    try {
      final page = await library.files(c, offset: f.items.length, limit: pageSize);
      f.items.addAll(page);
      f.done = page.length < pageSize;
      f.error = null;
    } on Object catch (e) {
      f.error = '$e';
      f.done = true;
    } finally {
      f.loading = false;
      notifyListeners();
    }
  }

  /// Gives the picked folders their size once known: the basket then counts them.
  void sizeFolders(Selection selection) {
    for (final p in selection.items.where((p) => p.kind == PickKind.folder && p.size == 0).toList()) {
      if (!_sizing.add(p.path)) continue;
      library.dirSize(p.path).then((size) => selection.setSize(p.path, size), onError: (Object _) {}).whenComplete(() {
        _sizing.remove(p.path);
      });
    }
  }

  String? get dirError => _dirError;

  Stopwatch? _appsClock;
  int _appsIconsDone = 0;

  Future<void> loadApps() async {
    if (_apps != null || _appsLoading) return;
    _appsLoading = true;
    final clock = kProfileMode ? (Stopwatch()..start()) : null;
    _appsClock = clock;
    _appsIconsDone = 0;
    try {
      _apps = await library.apps();
      if (clock != null) debugPrint('perf: apps list ${clock.elapsedMilliseconds} ms (${_apps?.length ?? 0} apps)');
    } finally {
      _appsLoading = false;
      notifyListeners();
    }
  }

  Future<void> checkMedia() async {
    _mediaAllowed = await library.mediaAllowed();
    notifyListeners();
  }

  Future<void> askMedia() async {
    _mediaAllowed = await library.askMedia();
    notifyListeners();
  }

  /// The next page of a kind of media, if any.
  Future<void> more(MediaKind kind) async {
    final m = _media[kind]!;
    if (m.loading || m.done) return;
    // No notice yet: it may be called while a tab builds; the answer notifies.
    m.loading = true;
    try {
      final page = await library.media(kind, offset: m.items.length, limit: pageSize, order: _orders[kind]!);
      // Another order asked meanwhile: this page belongs to a list no longer shown.
      if (!identical(_media[kind], m)) return;
      m.items.addAll(page);
      if (kDebugMode) debugPrint('explorer: ${kind.name} +${page.length} (${m.items.length})');
      m.done = page.length < pageSize;
      m.error = null;
    } on Object catch (e) {
      if (kDebugMode) debugPrint('explorer: ${kind.name} failed: $e');
      m.error = '$e';
      m.done = true;
    } finally {
      m.loading = false;
      notifyListeners();
    }
  }

  Future<void> open(String path, {String? highlightPath}) async {
    final req = ++_dirRequest;
    _dir = normalizePath(path);
    _entries = null;
    _dirError = null;
    _dirLoading = true;
    _highlightedPath = highlightPath == null ? null : normalizePath(highlightPath);
    if (_highlightedPath != null) _highlightEpoch++;
    notifyListeners();
    try {
      final loaded = await library.listDir(_dir!);
      if (req != _dirRequest || _disposed) return;
      _entries = loaded;
    } on Object catch (e) {
      if (req != _dirRequest || _disposed) return;
      _dirError = '$e';
      _entries = const [];
    } finally {
      if (req == _dirRequest) {
        _dirLoading = false;
        notifyListeners();
      }
    }
  }

  /// Opens [dir] in the Files tab folder view and highlights [highlightPath] once loaded.
  /// Walks up to the nearest readable ancestor under [Library.storageRoot] if [dir] is gone.
  Future<void> revealInFiles(String dir, {String? highlightPath}) async {
    _category = null;
    final root = normalizePath(library.storageRoot);
    var current = normalizePath(dir);
    var target = highlightPath == null ? null : normalizePath(highlightPath);
    while (true) {
      await open(current, highlightPath: target);
      if (_dirError == null || root.isEmpty || current == root || !isUnderRoot(current, root)) return;
      final up = parentDirOf(current);
      if (up == current) return;
      current = up;
      target = null;
    }
  }

  /// The folder above the open one, or null at the storage's root.
  String? get parent {
    final d = dir;
    if (d == library.storageRoot || !d.contains('/')) return null;
    return d.substring(0, d.lastIndexOf('/'));
  }

  static bool _isSharp(String key) => key.endsWith('@sharp');

  /// A thumbnail or an icon already in the cache, made the most recent; null otherwise.
  Uint8List? cached(String key) {
    final map = _isSharp(key) ? _sharpImages : _images;
    final hit = map.remove(key);
    if (hit != null) map[key] = hit;
    return hit;
  }

  /// A thumbnail or an icon, from the cache, else loaded once however many ask, in its turn.
  /// [low]: a sharper one, loaded once no other waits ([parallelLow]).
  Future<Uint8List?> image(String key, Future<Uint8List?> Function() load, {bool low = false}) {
    final hit = cached(key);
    if (hit != null) return SynchronousFuture(hit);
    final pending = _pending[key];
    if (pending != null) {
      if (!low) {
        // Promote queued prefetch work so a newly visible tile jumps ahead of background strip loads.
        final lowIndex = _waitingLow.indexWhere((j) => j.key == key);
        if (lowIndex >= 0) {
          _waiting.add(_waitingLow.removeAt(lowIndex));
          _pump();
        } else {
          final index = _waiting.indexWhere((j) => j.key == key);
          if (index >= 0 && index < _waiting.length - 1) {
            _waiting.add(_waiting.removeAt(index));
          }
        }
      }
      return pending;
    }
    final job = _Load(key, load);
    (low ? _waitingLow : _waiting).add(job);
    _pending[key] = job.done.future;
    _pump();
    return job.done.future;
  }

  /// A tile left the screen before its image was loaded: it is not loaded.
  void forget(String key) {
    for (final waiting in [_waiting, _waitingLow]) {
      final i = waiting.indexWhere((j) => j.key == key);
      if (i < 0) continue;
      final job = waiting.removeAt(i);
      _pending.remove(key);
      job.done.complete(null);
    }
  }

  void _pump() {
    while (_running < parallel && (_waiting.isNotEmpty || (_runningLow < parallelLow && _waitingLow.isNotEmpty))) {
      final low = _waiting.isEmpty;
      final job = low ? _waitingLow.removeAt(0) : _waiting.removeLast(); // urgent: LIFO; prefetch: nearest-first FIFO
      _running++;
      if (low) _runningLow++;
      job
          .load()
          .then((bytes) {
            if (bytes != null) {
              if (_isSharp(job.key)) {
                final old = _sharpImages.remove(job.key);
                if (old != null) _sharpBytes -= old.length;
                _sharpImages[job.key] = bytes;
                _sharpBytes += bytes.length;
                while (_sharpImages.length > sharpCacheSize || (_sharpBytes > sharpCacheBytes && _sharpImages.length > 1)) {
                  final first = _sharpImages.keys.first;
                  _sharpBytes -= _sharpImages.remove(first)!.length;
                }
              } else {
                final old = _images.remove(job.key);
                if (old != null) _bytes -= old.length;
                _images[job.key] = bytes;
                _bytes += bytes.length;
                while (_images.length > cacheSize || (_bytes > cacheBytes && _images.length > 1)) {
                  final first = _images.keys.first;
                  _bytes -= _images.remove(first)!.length;
                }
              }
            }
            return bytes;
          })
          .catchError((Object e) {
            if (kDebugMode) debugPrint('explorer: image failed: $e');
            return null;
          })
          .then((bytes) {
            _pending.remove(job.key);
            _running--;
            if (low) _runningLow--;
            if (kProfileMode && bytes != null && job.key.startsWith('app:') && _appsClock != null) {
              _appsIconsDone++;
              if (_appsIconsDone == 1 || _appsIconsDone == 12 || _appsIconsDone == 20) {
                debugPrint('perf: apps icons $_appsIconsDone ready at ${_appsClock!.elapsedMilliseconds} ms');
              }
            }
            job.done.complete(bytes);
            _pump();
          });
    }
  }

  /// The device's content changed (a photo taken, a file added, an app installed), or the app
  /// comes back to the screen: what was loaded is read again, and replaced only where it
  /// differs; the scroll stays (real test of 22 November 2026: a screenshot showed only once the
  /// app restarted). Asked again while it reads, it reads once more after.
  Future<void> refresh() async {
    if (_refreshing) {
      _again = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _again = false;
        var changed = false;
        for (final k in MediaKind.values) {
          changed = await _reloadMedia(k) || changed;
        }
        for (final k in MediaKind.values) {
          changed = await _reloadAlbums(k) || changed;
        }
        for (final c in FileCategory.values) {
          changed = await _reloadFiles(c) || changed;
        }
        changed = await _reloadDir() || changed;
        changed = await _reloadApps() || changed;
        if (changed && !_disposed) notifyListeners();
      } while (_again && !_disposed);
    } on Object catch (e) {
      if (kDebugMode) debugPrint('explorer: refresh failed: $e');
    } finally {
      _refreshing = false;
    }
  }

  static bool _same<T>(List<T> a, List<T> b, bool Function(T, T) equal) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!equal(a[i], b[i])) return false;
    }
    return true;
  }

  /// A kind of media as far as it was loaded; a kind never shown loads when it is.
  Future<bool> _reloadMedia(MediaKind k) async {
    final m = _media[k]!;
    if ((m.items.isEmpty && !m.done) || m.loading || m.error != null || _disposed) return false;
    final want = math.max(m.items.length, pageSize);
    final items = await library.media(k, limit: want, order: _orders[k]!);
    // Another order, or a page, meanwhile: that list reads the device as it is.
    if (!identical(_media[k], m) || m.loading) return false;
    if (_same(items, m.items, (a, b) => a.id == b.id && a.name == b.name && a.size == b.size && a.modified == b.modified)) return false;
    _media[k] = MediaList()
      ..items.addAll(items)
      ..done = items.length < want;
    return true;
  }

  /// The albums of a kind, if read already. The album shown, gone from the device: all of them
  /// shown again, rather than an empty grid.
  Future<bool> _reloadAlbums(MediaKind k) async {
    final before = _albums[k];
    if (before == null || _albumsLoading.contains(k) || _disposed) return false;
    final albums = await library.albums(k);
    if (!identical(_albums[k], before)) return false;
    final shown = _orders[k]!.album;
    if (shown.isNotEmpty && !albums.any((a) => a.key == shown)) setOrder(k, _orders[k]!.copyWith(album: ''));
    if (_same(albums, before, (a, b) => a.key == b.key && a.name == b.name && a.count == b.count && a.cover == b.cover)) return false;
    _albums[k] = albums;
    return true;
  }

  static bool _sameFile(FileEntry a, FileEntry b) => a.path == b.path && a.name == b.name && a.size == b.size && a.dir == b.dir;

  Future<bool> _reloadFiles(FileCategory c) async {
    final f = _files[c]!;
    if ((f.items.isEmpty && !f.done) || f.loading || f.error != null || _disposed) return false;
    final want = math.max(f.items.length, pageSize);
    final items = await library.files(c, limit: want);
    if (!identical(_files[c], f) || f.loading) return false;
    if (_same(items, f.items, _sameFile)) return false;
    _files[c] = FileList()
      ..items.addAll(items)
      ..done = items.length < want;
    return true;
  }

  /// The folder open in Files.
  Future<bool> _reloadDir() async {
    final before = _entries;
    if (before == null || _dirError != null || _disposed) return false;
    final dir = this.dir;
    final entries = await library.listDir(dir);
    if (dir != this.dir || !identical(_entries, before)) return false; // another folder opened meanwhile
    if (_same(entries, before, _sameFile)) return false;
    _entries = entries;
    return true;
  }

  Future<bool> _reloadApps() async {
    final before = _apps;
    if (before == null || _appsLoading || _disposed) return false;
    final apps = await library.apps();
    if (!identical(_apps, before)) return false;
    if (_same(apps, before, (a, b) => a.package == b.package && a.label == b.label && a.size == b.size && a.path == b.path && a.split == b.split)) return false;
    final oldByPkg = {for (final a in before) a.package: a};
    for (final a in apps) {
      final prev = oldByPkg[a.package];
      if (prev != null && (prev.path != a.path || prev.size != a.size)) {
        final evicted = _images.remove('app:${a.package}');
        if (evicted != null) _bytes -= evicted.length;
      }
    }
    _apps = apps;
    return true;
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_changes?.cancel());
    super.dispose();
  }

  /// The picks of a tab's items, for "select all": 1 Apps, 2 Photos, 3 Videos, 4 Music, 5 Files.
  List<Pick> picksOf(int tab) => switch (tab) {
    1 => [for (final a in _apps ?? const <AppEntry>[]) pickApp(a)],
    2 => [for (final m in media(MediaKind.images).items) pickMedia(m)],
    3 => [for (final m in media(MediaKind.video).items) pickMedia(m)],
    4 => [for (final m in media(MediaKind.audio).items) pickMedia(m)],
    5 => [for (final e in _category == null ? _entries ?? const <FileEntry>[] : files(_category!).items) pickFile(e)],
    _ => const [],
  };

  static Pick pickApp(AppEntry a) => Pick(path: a.path, name: '${a.label}.apk', size: a.size, kind: PickKind.app, thumb: 'app:${a.package}');
  static Pick pickMedia(MediaEntry m) => Pick(path: m.path, name: m.name, size: m.size, kind: PickKind.media, thumb: '${m.kind.name}:${m.id}');
  static Pick pickFile(FileEntry e) =>
      Pick(path: e.path, name: e.name, size: e.size, kind: e.dir ? PickKind.folder : PickKind.file, thumb: e.dir ? null : 'file:${e.path}');
}

/// Normalizes a path to forward slashes without a trailing slash (except root "/").
String normalizePath(String path) {
  var p = path.replaceAll(r'\', '/');
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

/// Whether [path] is [root] itself or a descendant of [root].
bool isUnderRoot(String path, String root) {
  if (root.isEmpty) return false;
  final p = normalizePath(path);
  final r = normalizePath(root);
  return p == r || p.startsWith('$r/');
}

/// The parent directory of [path] (using normalized forward slashes).
String parentDirOf(String path) {
  final p = normalizePath(path);
  final i = p.lastIndexOf('/');
  return i <= 0 ? p : p.substring(0, i);
}

/// The folder name immediately containing [path], or empty if none.
String parentNameOf(String path) {
  final parent = parentDirOf(path);
  final i = parent.lastIndexOf('/');
  return i < 0 ? parent : parent.substring(i + 1);
}
