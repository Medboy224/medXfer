/// Persistent audio playback controller owned by [AppState] (#461): keeps music playing when
/// leaving [MusicScreen], drives [MiniAudioPlayer], and fetches embedded album artwork.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../platform/library.dart';
import 'media_player.dart';

/// Repeat modes for the audio queue.
enum AudioRepeat { off, all, one }

/// Derives a subtle dark ambient tint from raw RGBA artwork pixels for the player backdrop.
Color? deriveAmbianceColor(Uint8List rgba) {
  double r = 0, g = 0, b = 0, weight = 0;
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    if (rgba[i + 3] < 128) continue;
    final pr = rgba[i] / 255, pg = rgba[i + 1] / 255, pb = rgba[i + 2] / 255;
    final hi = pr > pg ? (pr > pb ? pr : pb) : (pg > pb ? pg : pb);
    final lo = pr < pg ? (pr < pb ? pr : pb) : (pg < pb ? pg : pb);
    final sat = hi == 0 ? 0.0 : (hi - lo) / hi;
    // Favor saturated mid-tones while remaining graceful on monochrome covers.
    final w = 0.15 + sat * 2.5;
    r += pr * w;
    g += pg * w;
    b += pb * w;
    weight += w;
  }
  if (weight <= 0) return null;
  final avg = Color.fromARGB(255, (r / weight * 255).round(), (g / weight * 255).round(), (b / weight * 255).round());
  final hsl = HSLColor.fromColor(avg);
  return HSLColor.fromAHSL(1, hsl.hue, hsl.saturation.clamp(0.12, 0.38), hsl.lightness.clamp(0.11, 0.18)).toColor();
}

Future<Color?> _extractAmbiance(Uint8List bytes) async {
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(bytes, targetWidth: 16, targetHeight: 16);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return data == null ? null : deriveAmbianceColor(data.buffer.asUint8List());
  } on Object {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

class AudioController extends ChangeNotifier {
  AudioController({required this.players, required this.library});

  final MediaPlayers players;
  final Library library;

  MediaPlayer? _player;
  List<MediaEntry> _queue = const [];
  int _index = -1;
  AudioRepeat _repeat = AudioRepeat.off;
  Uint8List? _artwork;
  Color? _ambiance;
  final _artCache = <int, (Uint8List?, Color?)>{};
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
  Color? get ambiance => _ambiance;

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
    final cached = _artCache[entry.id];
    _artwork = cached?.$1;
    _ambiance = cached?.$2;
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
    Color? tint;
    try {
      bytes = await library.thumbnail(MediaKind.audio, entry.id, 512);
      tint = bytes != null ? await _extractAmbiance(bytes) : null;
    } on Object {
      bytes = null;
      tint = null;
    }
    if (_artCache.length >= 16) _artCache.remove(_artCache.keys.first);
    _artCache[entry.id] = (bytes, tint);
    if (_disposed || seq != _openSeq) return;
    _artwork = bytes;
    _ambiance = tint;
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

  /// Seeks relative to [position], clamped to [0, duration].
  Future<void> seekBy(Duration delta) async {
    final p = _player;
    if (p == null || !p.ready) return;
    final maxMs = p.duration.inMilliseconds;
    final nextMs = (p.position.inMilliseconds + delta.inMilliseconds).clamp(0, maxMs > 0 ? maxMs : 0);
    await p.seek(Duration(milliseconds: nextMs));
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
    _ambiance = null;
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
