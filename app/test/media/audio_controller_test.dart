import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/media/audio_controller.dart';
import 'package:medxfer/media/media_player.dart';
import 'package:medxfer/platform/audio_background.dart';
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

  void tick(Duration at) {
    _position = at;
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

class _FakeAudioBackground implements AudioBackground {
  final notices = <AudioNotice>[];
  int stops = 0;
  int notifAsks = 0;
  final _cmds = StreamController<AudioCommand>.broadcast();

  void emit(AudioCommand cmd) => _cmds.add(cmd);

  @override
  bool get supported => true;

  @override
  Stream<AudioCommand> get commands => _cmds.stream;

  @override
  Future<void> update(AudioNotice notice) async => notices.add(notice);

  @override
  Future<void> stop() async => stops++;

  @override
  Future<bool> askNotifications() async {
    notifAsks++;
    return true;
  }

  @override
  void dispose() => unawaited(_cmds.close());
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

  test('#461 (Lot 8): AudioController syncs Android AudioBackground without tick spam and obeys remote commands', () async {
    final players = _FakePlayers();
    final art1 = Uint8List.fromList([1, 2, 3]);
    final lib = _ArtLibrary({1: art1});
    final bg = _FakeAudioBackground();
    final audio = AudioController(players: players, library: lib, background: bg);
    addTearDown(() {
      audio.dispose();
      bg.dispose();
    });

    await audio.openQueue(_tracks, 0);
    await Future<void>.delayed(Duration.zero);
    final p = players.made.single;
    expect(bg.notifAsks, 1, reason: 'notification permission requested once on first active playback');
    expect(bg.notices.last.title, 'one.mp3');
    expect(bg.notices.last.artist, 'Artist A · Album 1');
    expect((bg.notices.last.playing, bg.notices.last.hasPrevious, bg.notices.last.hasNext), (true, false, true));
    expect(bg.notices.any((n) => n.artworkChanged && n.artwork == art1), isTrue);

    // Routine playback position ticks must not spam platform channel / notification updates.
    final countAfterOpen = bg.notices.length;
    p.tick(const Duration(seconds: 5));
    p.tick(const Duration(seconds: 6));
    expect(bg.notices.length, countAfterOpen);

    // Explicit seek forces a fresh MediaSession position sync without resending artwork bytes.
    await audio.seek(const Duration(seconds: 30));
    expect(bg.notices.length, countAfterOpen + 1);
    expect((bg.notices.last.positionMs, bg.notices.last.artworkChanged), (30000, false));

    // Remote commands: duck/unduck, pause, play, seek, next, previous, stop.
    bg.emit(const AudioCommand(AudioAction.duck));
    await Future<void>.delayed(Duration.zero);
    expect(audio.volume, closeTo(0.25, 0.001));
    bg.emit(const AudioCommand(AudioAction.unduck));
    await Future<void>.delayed(Duration.zero);
    expect(audio.volume, closeTo(1.0, 0.001));

    bg.emit(const AudioCommand(AudioAction.pause));
    await Future<void>.delayed(Duration.zero);
    expect((audio.playing, bg.notices.last.playing), (false, false));

    bg.emit(const AudioCommand(AudioAction.play));
    await Future<void>.delayed(Duration.zero);
    expect((audio.playing, bg.notices.last.playing), (true, true));

    bg.emit(const AudioCommand(AudioAction.seek, position: Duration(seconds: 45)));
    await Future<void>.delayed(Duration.zero);
    expect((audio.position, bg.notices.last.positionMs), (const Duration(seconds: 45), 45000));

    bg.emit(const AudioCommand(AudioAction.next));
    await Future<void>.delayed(Duration.zero);
    expect((audio.current?.id, bg.notices.last.title, bg.notices.last.hasPrevious), (2, 'two.mp3', true));

    bg.emit(const AudioCommand(AudioAction.previous));
    await Future<void>.delayed(Duration.zero);
    expect((audio.current?.id, bg.notices.last.title), (1, 'one.mp3'));

    bg.emit(const AudioCommand(AudioAction.stop));
    await Future<void>.delayed(Duration.zero);
    expect((audio.active, p.disposed, bg.stops), (false, true, 1));
    expect(bg.notifAsks, 1);
  });
}
