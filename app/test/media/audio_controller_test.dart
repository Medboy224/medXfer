import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/media/audio_controller.dart';
import 'package:medxfer/media/media_player.dart';
import 'package:medxfer/platform/library.dart';

class _FakePlayer extends MediaPlayer {
  final opened = <int>[];
  bool _ready = false;
  bool _playing = false;
  bool _finished = false;
  Duration _position = Duration.zero;
  Duration _duration = const Duration(minutes: 3);
  double _volume = 1;
  bool disposed = false;

  @override
  Future<void> open(MediaEntry m) async {
    opened.add(m.id);
    _ready = true;
    _finished = false;
    _position = Duration.zero;
    _duration = Duration(milliseconds: m.durationMs > 0 ? m.durationMs : 180000);
    notifyListeners();
  }

  @override
  bool get ready => _ready;
  @override
  bool get playing => _playing;
  @override
  bool get finished => _finished;
  @override
  Duration get position => _position;
  @override
  Duration get duration => _duration;
  @override
  double get volume => _volume;
  @override
  double get aspect => 0;
  @override
  String? get error => null;

  @override
  Future<void> play() async {
    _playing = true;
    _finished = false;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> seek(Duration to) async {
    _position = to;
    _finished = false;
    notifyListeners();
  }

  @override
  Future<void> setVolume(double v) async {
    _volume = v;
    notifyListeners();
  }

  void finish() {
    _playing = false;
    _finished = true;
    notifyListeners();
  }

  @override
  Widget view({BoxFit fit = BoxFit.contain}) => const SizedBox.shrink();

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

class _FakePlayers implements MediaPlayers {
  final made = <_FakePlayer>[];

  @override
  bool get supported => true;

  @override
  MediaPlayer create() {
    final p = _FakePlayer();
    made.add(p);
    return p;
  }
}

class _ArtLibrary extends NoLibrary {
  _ArtLibrary(this.art);
  final Map<int, Uint8List> art;
  int thumbCalls = 0;

  @override
  bool get supported => true;

  @override
  Future<Uint8List?> thumbnail(MediaKind kind, int id, int size) async {
    thumbCalls++;
    return kind == MediaKind.audio ? art[id] : null;
  }
}

const _tracks = [
  MediaEntry(id: 1, kind: MediaKind.audio, name: 'one.mp3', path: '/music/one.mp3', size: 1024, artist: 'Artist A', album: 'Album 1', durationMs: 120000),
  MediaEntry(id: 2, kind: MediaKind.audio, name: 'two.mp3', path: '/music/two.mp3', size: 2048, artist: 'Artist B', album: 'Album 2', durationMs: 180000),
];

void main() {
  test('#461: AudioController persists across reopen, loads cached artwork, obeys repeat modes, and stops cleanly', () async {
    final players = _FakePlayers();
    final lib = _ArtLibrary({1: Uint8List.fromList([1, 2, 3]), 2: Uint8List.fromList([4, 5, 6])});
    final audio = AudioController(players: players, library: lib);
    addTearDown(audio.dispose);

    expect(audio.active, isFalse);
    await audio.openQueue(_tracks, 0);
    await Future<void>.delayed(Duration.zero);
    final p = players.made.single;
    expect((audio.active, audio.playing, audio.current?.id), (true, true, 1));
    expect(p.opened, [1]);
    expect(audio.artwork, Uint8List.fromList([1, 2, 3]));
    expect(lib.thumbCalls, 1);

    // Reopening the same track keeps current playback position without re-opening.
    await audio.seek(const Duration(seconds: 42));
    await audio.openQueue(_tracks, 0);
    expect(p.opened, [1]);
    expect(audio.position, const Duration(seconds: 42));

    // Repeat off: auto-advances 1 -> 2, then stops at end of queue.
    p.finish();
    await Future<void>.delayed(Duration.zero);
    expect(audio.current?.id, 2);
    expect(p.opened, [1, 2]);
    p.finish();
    await Future<void>.delayed(Duration.zero);
    expect((audio.current?.id, audio.playing), (2, false));

    // Repeat all: wraps from last track back to first (and previous wraps back to last).
    audio.cycleRepeat();
    expect(audio.repeat, AudioRepeat.all);
    expect((audio.hasPrevious, audio.hasNext), (true, true));
    p.finish();
    await Future<void>.delayed(Duration.zero);
    expect((audio.current?.id, audio.playing), (1, true));
    expect(lib.thumbCalls, 2, reason: 'track 1 artwork served from cache');

    // Repeat one: replays current track from 0 without opening a new track.
    audio.cycleRepeat();
    expect(audio.repeat, AudioRepeat.one);
    await audio.seek(const Duration(seconds: 30));
    p.finish();
    await Future<void>.delayed(Duration.zero);
    expect((audio.current?.id, audio.position, audio.playing), (1, Duration.zero, true));

    // Stop pauses, disposes player, and hides active session.
    await audio.stop();
    expect((audio.active, audio.current, p.disposed), (false, null, true));
  });

  test('#461 (PR 1b): deriveAmbianceColor stays dark and legible, and seekBy clamps cleanly', () async {
    expect(deriveAmbianceColor(Uint8List.fromList([0, 0, 0, 0])), isNull);

    final emerald = deriveAmbianceColor(Uint8List.fromList([30, 190, 110, 255, 40, 200, 120, 255]))!;
    final hsl = HSLColor.fromColor(emerald);
    expect(hsl.lightness, inInclusiveRange(0.10, 0.19));
    expect(hsl.saturation, inInclusiveRange(0.11, 0.39));

    final mono = deriveAmbianceColor(Uint8List.fromList([180, 180, 180, 255]))!;
    expect(HSLColor.fromColor(mono).lightness, inInclusiveRange(0.10, 0.19));

    final players = _FakePlayers();
    final audio = AudioController(players: players, library: const NoLibrary());
    addTearDown(audio.dispose);
    await audio.openQueue(_tracks, 0);
    await audio.seekBy(const Duration(seconds: 10));
    expect(audio.position, const Duration(seconds: 10));
    await audio.seekBy(const Duration(seconds: -30));
    expect(audio.position, Duration.zero);
    await audio.seekBy(const Duration(minutes: 10));
    expect(audio.position, audio.duration);
  });
}
