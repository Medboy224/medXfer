/// Background audio platform adapter (#461): bridges [AudioController] to Android's dedicated
/// `mediaPlayback` foreground service ([AudioService.kt]), media notification, audio focus,
/// and headset-unplug pause. Desktop platforms use the no-op implementation.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'folders.dart' show platformChannel;

/// Playback snapshot sent to the platform media notification and system MediaSession.
@immutable
class AudioNotice {
  const AudioNotice({
    required this.title,
    this.artist = '',
    required this.playing,
    this.positionMs = 0,
    this.durationMs = 0,
    this.hasPrevious = false,
    this.hasNext = false,
    this.artworkChanged = false,
    this.artwork,
  });

  final String title;
  final String artist;
  final bool playing;
  final int positionMs;
  final int durationMs;
  final bool hasPrevious;
  final bool hasNext;
  final bool artworkChanged;
  final Uint8List? artwork;
}

/// Remote playback commands originating from media notification, lock screen, audio focus, or headset.
enum AudioAction { play, pause, next, previous, stop, seek, duck, unduck }

@immutable
class AudioCommand {
  const AudioCommand(this.action, {this.position});

  final AudioAction action;
  final Duration? position;
}

abstract interface class AudioBackground {
  bool get supported;

  Stream<AudioCommand> get commands;

  Future<void> update(AudioNotice notice);

  Future<void> stop();

  Future<bool> askNotifications();

  void dispose();
}

class NoAudioBackground implements AudioBackground {
  const NoAudioBackground();

  @override
  bool get supported => false;

  @override
  Stream<AudioCommand> get commands => const Stream.empty();

  @override
  Future<void> update(AudioNotice notice) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<bool> askNotifications() async => true;

  @override
  void dispose() {}
}

/// Bridges [AudioService.kt] over `dev.medxfer.app/audio`.
class AndroidAudioBackground implements AudioBackground {
  AndroidAudioBackground() {
    _channel.setMethodCallHandler(_onCall);
  }

  static const _channel = MethodChannel('dev.medxfer.app/audio');
  final _commands = StreamController<AudioCommand>.broadcast();

  @override
  bool get supported => true;

  @override
  Stream<AudioCommand> get commands => _commands.stream;

  Future<void> _onCall(MethodCall call) async {
    if (call.method != 'command' || _commands.isClosed) return;
    final m = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    final action = switch (m['action']) {
      'play' => AudioAction.play,
      'pause' => AudioAction.pause,
      'next' => AudioAction.next,
      'previous' => AudioAction.previous,
      'stop' => AudioAction.stop,
      'seek' => AudioAction.seek,
      'duck' => AudioAction.duck,
      'unduck' => AudioAction.unduck,
      _ => null,
    };
    if (action == null) return;
    final posMs = (m['positionMs'] as num?)?.toInt();
    _commands.add(AudioCommand(action, position: posMs != null ? Duration(milliseconds: posMs) : null));
  }

  @override
  Future<void> update(AudioNotice notice) async {
    try {
      await _channel.invokeMethod<void>('update', {
        'title': notice.title,
        'artist': notice.artist,
        'playing': notice.playing,
        'positionMs': notice.positionMs,
        'durationMs': notice.durationMs,
        'hasPrevious': notice.hasPrevious,
        'hasNext': notice.hasNext,
        'artworkChanged': notice.artworkChanged,
        if (notice.artworkChanged && notice.artwork != null) 'artwork': notice.artwork,
      });
    } on PlatformException {
      // ForegroundServiceStartNotAllowedException when started from background on Android 12+.
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on PlatformException {
      // Best-effort service stop.
    }
  }

  @override
  Future<bool> askNotifications() async => await platformChannel.invokeMethod<bool>('notificationPermission') ?? false;

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    unawaited(_commands.close());
  }
}

AudioBackground systemAudioBackground() => Platform.isAndroid ? AndroidAudioBackground() : const NoAudioBackground();
