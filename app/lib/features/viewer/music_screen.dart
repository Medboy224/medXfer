/// A song (WP-8.2, mockup 22; persistent playback #461): backed by [AppState.audio] so leaving
/// this screen keeps music playing in [MiniAudioPlayer]. Visual redesign follows in PR 1b.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../l10n/app_localizations.dart';
import '../../media/audio_controller.dart';
import '../../platform/library.dart';
import '../../theme.dart';
import 'open_media.dart';
import 'player_controls.dart';

class MusicScreen extends StatefulWidget {
  const MusicScreen({super.key, this.items, this.index});

  /// Queue to start; omit when reopening an already-running session from [MiniAudioPlayer].
  final List<MediaEntry>? items;
  final int? index;

  @override
  State<MusicScreen> createState() => _MusicScreenState();
}

class _MusicScreenState extends State<MusicScreen> {
  late AudioController _audio;
  bool _bound = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_bound) return;
    _bound = true;
    _audio = AppScope.of(context, listen: false).state.audio;
    if (widget.items != null && widget.index != null) {
      // Defer past build so HomeScreen/MiniAudioPlayer listeners are never notified mid-build.
      scheduleMicrotask(() => unawaited(_audio.openQueue(widget.items!, widget.index!)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context).state;
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final accent = playerAccent(context);
    return ListenableBuilder(
      listenable: _audio,
      builder: (context, _) {
        final m = _audio.current ?? (widget.items != null && widget.index != null ? widget.items![widget.index!] : null);
        if (m == null) return const Scaffold();
        final p = _audio.player;
        final failed = _audio.error != null || p == null;
        final meta = [if (m.artist.isNotEmpty) m.artist, if (m.album.isNotEmpty) m.album, mediaDetails(context, m)].join(' · ');
        final (repIcon, repTip) = switch (_audio.repeat) {
          AudioRepeat.off => (Icons.repeat_rounded, l.audioRepeatOff),
          AudioRepeat.all => (Icons.repeat_rounded, l.audioRepeatAll),
          AudioRepeat.one => (Icons.repeat_one_rounded, l.audioRepeatOne),
        };
        return Theme(
          data: ThemeData.dark(useMaterial3: true).copyWith(colorScheme: ColorScheme.dark(primary: accent)),
          child: Scaffold(
            backgroundColor: c.background,
            body: SafeArea(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  PlayerHeader(entry: m, line: l.positionOf(_audio.index + 1, _audio.queue.length), close: Icons.keyboard_arrow_down_rounded),
                  Center(
                    child: Container(
                      key: const Key('audio-artwork'),
                      width: 260,
                      height: 260,
                      margin: const EdgeInsets.symmetric(vertical: 16),
                      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(24), border: Border.all(color: c.border)),
                      clipBehavior: Clip.antiAlias,
                      child: _audio.artwork != null
                          ? Image.memory(_audio.artwork!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => Icon(Icons.music_note_rounded, size: 96, color: accent))
                          : Icon(Icons.music_note_rounded, size: 96, color: accent),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(m.name, style: titleStyle(20, weight: FontWeight.w900)),
                              const SizedBox(height: 4),
                              Text(meta, style: TextStyle(color: c.muted, fontSize: 14)),
                            ],
                          ),
                        ),
                        IconButton(
                          key: const Key('audio-repeat'),
                          tooltip: repTip,
                          icon: Icon(repIcon, color: _audio.repeat == AudioRepeat.off ? c.muted : accent),
                          onPressed: _audio.cycleRepeat,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (failed)
                    CannotPlay(
                      accent: accent,
                      unsupported: !state.players.supported,
                      onOpenWith: state.openWith.supported ? () => unawaited(state.openWith.open(m)) : null,
                    )
                  else
                    PlayerControls(
                      player: p,
                      accent: accent,
                      onPrevious: _audio.hasPrevious ? () => unawaited(_audio.previous()) : null,
                      onNext: _audio.hasNext ? () => unawaited(_audio.next()) : null,
                    ),
                  Padding(padding: const EdgeInsets.fromLTRB(14, 8, 14, 0), child: MediaSelectButton(entry: m, accent: accent)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Compact persistent audio bar shown in [HomeScreen] and [DesktopHome] while a track is active (#461).
class MiniAudioPlayer extends StatelessWidget {
  const MiniAudioPlayer({super.key, this.margin = const EdgeInsets.fromLTRB(10, 0, 10, 8)});

  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final audio = AppScope.of(context).state.audio;
    final l = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: audio,
      builder: (context, _) {
        final m = audio.current;
        if (m == null) return const SizedBox.shrink();
        final dur = audio.duration.inMilliseconds;
        final progress = dur > 0 ? (audio.position.inMilliseconds / dur).clamp(0.0, 1.0) : 0.0;
        final sub = [if (m.artist.isNotEmpty) m.artist, if (m.album.isNotEmpty) m.album].join(' · ');
        return Padding(
          padding: margin,
          child: Material(
            key: const Key('mini-audio-player'),
            color: c.section,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            elevation: 2,
            shadowColor: c.shadow,
            child: InkWell(
              onTap: () => unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MusicScreen()))),
              child: LayoutBuilder(
                builder: (context, box) {
                  final narrow = box.maxWidth < 260;
                  final art = Container(
                    width: narrow ? 32 : 40,
                    height: narrow ? 32 : 40,
                    decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(narrow ? 8 : 10)),
                    clipBehavior: Clip.antiAlias,
                    child: audio.artwork != null
                        ? Image.memory(audio.artwork!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => Icon(Icons.music_note_rounded, size: 18, color: c.accent))
                        : Icon(Icons.music_note_rounded, size: 18, color: c.accent),
                  );
                  final info = Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        if (sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.muted, fontSize: 11)),
                      ],
                    ),
                  );
                  final controls = [
                    IconButton(
                      key: const Key('mini-audio-play'),
                      tooltip: audio.playing ? l.pauseMedia : l.playMedia,
                      visualDensity: narrow ? VisualDensity.compact : VisualDensity.standard,
                      icon: Icon(audio.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: c.accent),
                      onPressed: audio.ready ? () => unawaited(audio.togglePlay()) : null,
                    ),
                    IconButton(
                      key: const Key('mini-audio-next'),
                      tooltip: l.nextItem,
                      visualDensity: narrow ? VisualDensity.compact : VisualDensity.standard,
                      icon: const Icon(Icons.skip_next_rounded),
                      onPressed: audio.hasNext ? () => unawaited(audio.next()) : null,
                    ),
                    IconButton(
                      key: const Key('mini-audio-close'),
                      tooltip: l.audioStop,
                      visualDensity: narrow ? VisualDensity.compact : VisualDensity.standard,
                      icon: Icon(Icons.close_rounded, size: 20, color: c.muted),
                      onPressed: () => unawaited(audio.stop()),
                    ),
                  ];
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LinearProgressIndicator(value: progress, minHeight: 2, backgroundColor: Colors.transparent, color: c.accent),
                      if (narrow)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(children: [art, const SizedBox(width: 8), info]),
                              Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: controls),
                            ],
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                          child: Row(children: [art, const SizedBox(width: 10), info, ...controls]),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}
