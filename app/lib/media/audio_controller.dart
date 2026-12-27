/// Persistent audio playback controller owned by [AppState] (#461): keeps music playing when
/// leaving [MusicScreen], drives [MiniAudioPlayer], and fetches embedded album artwork.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../platform/library.dart';
import 'media_player.dart';

/// Repeat modes for the audio queue.
enum AudioRepeat { off, all, one }

class AudioController extends ChangeNotifier {
  AudioController({required this.players, required this.library});

  final MediaPlayers players;
  final Library library;

  MediaPlayer? _player;
  List<MediaEntry> _queue = const [];
  int _index = -1;
  AudioRepeat _repeat = AudioRepeat.off;
  Uint8List? _artwork;
  final _artCache = <int, Uint8List?>{};
  int _openSeq = 0;
  bool _advancing = false;
  bool _disposed = false;

  bool get supported => players.supported;
  bool get active => _player != null && _index >= 0 && _index < _queue.length;
  MediaPlayer? get player => _player;
  List<MediaEntry> get queue => List.unmodifiable(_queue);
  int get index => _index;
  MediaEntry? get current => active ? _queue[_index] : null;
  AudioRepeat get repeat => _repeat;
  Uint8List? get artwork => _artwork;

  bool get ready => _player?.ready ?? false;
  bool get playing => _player?.playing ?? false;
  String? get error => _player?.error;
  Duration get position => _player?.position ?? Duration.zero;
  Duration get duration => _player?.duration ?? Duration.zero;
  double get volume => _player?.volume ?? 1;

  bool get hasPrevious => _repeat == AudioRepeat.all ? _queue.length > 1 : _index > 0;
  bool get hasNext => _repeat == AudioRepeat.all ? _queue.length > 1 : _index < _queue.length - 1;

  /// Opens [items] at [index]. Reopening the currently loaded track keeps its playback position.
  Future<void> openQueue(List<MediaEntry> items, int index) async {
    if (_disposed || items.isEmpty || index < 0 || index >= items.length) return;
    final target = items[index];
    if (active && current!.path == target.path && error == null) {
      _queue = List.of(items);
      _index = index;
      notifyListeners();
      return;
    }
    _queue = List.of(items);
    await playAt(index);
  }

  /// Opens and plays track [i] in the current queue, loading embedded artwork in the background.
  Future<void> playAt(int i) async {
    if (_disposed || i < 0 || i >= _queue.length) return;
    final seq = ++_openSeq;
    _advancing = false;
    _index = i;
    final entry = _queue[i];
    _artwork = _artCache[entry.id];
    final p = _player ??= players.create()..addListener(_onPlayer);
    notifyListeners();
    unawaited(_loadArtwork(entry, seq));
    await p.open(entry);
    if (_disposed || seq != _openSeq) return;
    if (p.error == null) await p.play();
    if (!_disposed && seq == _openSeq) notifyListeners();
  }

  Future<void> _loadArtwork(MediaEntry entry, int seq) async {
    if (_artCache.containsKey(entry.id) || !library.supported || entry.id <= 0) return;
    Uint8List? bytes;
    try {
      bytes = await library.thumbnail(MediaKind.audio, entry.id, 512);
    } on Object {
      bytes = null;
    }
    if (_artCache.length >= 16) _artCache.remove(_artCache.keys.first);
    _artCache[entry.id] = bytes;
    if (_disposed || seq != _openSeq) return;
    _artwork = bytes;
    notifyListeners();
  }

  void _onPlayer() {
    if (_disposed) return;
    final p = _player;
    if (p != null && p.finished && !_advancing) {
      if (_repeat == AudioRepeat.one) {
        _advancing = true;
        unawaited(_replayCurrent());
      } else if (_index < _queue.length - 1) {
        _advancing = true;
        unawaited(playAt(_index + 1));
      } else if (_repeat == AudioRepeat.all && _queue.isNotEmpty) {
        _advancing = true;
        unawaited(playAt(0));
      }
    }
    notifyListeners();
  }

  Future<void> _replayCurrent() async {
    final p = _player;
    if (p == null || _disposed) return;
    await p.seek(Duration.zero);
    await p.play();
    _advancing = false;
  }

  Future<void> play() async {
    if (_player != null && _player!.ready) await _player!.play();
  }

  Future<void> pause() async {
    if (_player != null && _player!.playing) await _player!.pause();
  }

  Future<void> togglePlay() async {
    final p = _player;
    if (p == null || !p.ready) return;
    p.playing ? await p.pause() : await p.play();
  }

  Future<void> seek(Duration to) async {
    if (_player != null && _player!.ready) await _player!.seek(to);
  }

  Future<void> setVolume(double v) async {
    if (_player != null) await _player!.setVolume(v.clamp(0.0, 1.0));
  }

  Future<void> next() async {
    if (_queue.isEmpty) return;
    if (_index < _queue.length - 1) {
      await playAt(_index + 1);
    } else if (_repeat == AudioRepeat.all) {
      await playAt(0);
    }
  }

  Future<void> previous() async {
    if (_queue.isEmpty) return;
    if (_index > 0) {
      await playAt(_index - 1);
    } else if (_repeat == AudioRepeat.all) {
      await playAt(_queue.length - 1);
    }
  }

  void cycleRepeat() {
    _repeat = AudioRepeat.values[(_repeat.index + 1) % AudioRepeat.values.length];
    notifyListeners();
  }

  /// Stops playback, disposes the underlying player, and hides the mini-player.
  Future<void> stop() async {
    _openSeq++;
    _advancing = false;
    final p = _player;
    _player = null;
    _queue = const [];
    _index = -1;
    _artwork = null;
    if (p != null) {
      p.removeListener(_onPlayer);
      if (p.playing) {
        try {
          await p.pause();
        } on Object {
          // Best-effort pause during teardown.
        }
      }
      p.dispose();
    }
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    final p = _player;
    _player = null;
    p
      ?..removeListener(_onPlayer)
      ..dispose();
    super.dispose();
  }
}
