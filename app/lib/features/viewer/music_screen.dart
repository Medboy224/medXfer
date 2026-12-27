/// Persistent medXfer audio player and mini-player (#461): artwork-tinted dark backdrop anchored
/// in medXfer's accent, quick ±10 s skip, direct transfer selection, file info, and interactive
/// folder/album queue (bottom sheet on portrait, side pane on landscape/desktop).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../l10n/app_localizations.dart';
import '../../library/explorer.dart';
import '../../media/audio_controller.dart';
import '../../platform/library.dart';
import '../../theme.dart';
import '../../widgets/format.dart';
import '../../widgets/v4.dart';
import '../explorer/item_info_sheet.dart' show showMediaInfoSheet;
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
  double? _scrubSec;
  bool _showRemaining = false;
  double _beforeMute = 1;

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

  static String _extLabel(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot >= name.length - 1) return '';
    final ext = name.substring(dot + 1).toUpperCase();
    return ext.length <= 5 ? ext : '';
  }

  static String _subtitle(MediaEntry m) {
    final parts = [if (m.artist.isNotEmpty) m.artist, if (m.album.isNotEmpty) m.album];
    return parts.isNotEmpty ? parts.join(' · ') : parentNameOf(m.path);
  }

  String _fileBadge(BuildContext context, MediaEntry m) => [
    if (_extLabel(m.name).isNotEmpty) _extLabel(m.name),
    if (m.size > 0) formatBytes(context, m.size),
    if (_audio.queue.length > 1) '${_audio.index + 1} / ${_audio.queue.length}',
  ].join(' · ');

  void _openQueueSheet(BuildContext context, Color surface, Color accent) {
    final l = AppLocalizations.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: surface,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.68),
      builder: (ctx) => SafeArea(
        child: Column(
          key: const Key('audio-queue-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(children: [
                Expanded(child: Text(l.audioQueue, style: titleStyle(18, weight: FontWeight.w800, color: Colors.white))),
                Text('${_audio.index + 1} / ${_audio.queue.length}', style: const TextStyle(color: Colors.white60, fontSize: 13, fontFeatures: tabular)),
              ]),
            ),
            Flexible(child: _QueueList(audio: _audio, accent: accent, onPickTrack: (i) { Navigator.pop(ctx); unawaited(_audio.playAt(i)); })),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context).state;
    final accent = playerAccent(context);
    return ListenableBuilder(
      listenable: _audio,
      builder: (context, _) {
        final m = _audio.current ?? (widget.items != null && widget.index != null ? widget.items![widget.index!] : null);
        if (m == null) return const Scaffold(backgroundColor: Color(0xFF0E1113));
        final failed = _audio.error != null || (_audio.active && _audio.player == null);
        final topTint = _audio.ambiance ?? Color.lerp(const Color(0xFF12161A), accent, 0.14)!;
        const base = Color(0xFF0E1113);
        return Theme(
          data: ThemeData.dark(useMaterial3: true).copyWith(colorScheme: ColorScheme.dark(primary: accent)),
          child: Scaffold(
            backgroundColor: base,
            body: AnimatedContainer(
              duration: const Duration(milliseconds: 350),
              curve: Curves.easeOut,
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, stops: const [0.0, 0.55, 1.0], colors: [topTint, Color.lerp(topTint, base, 0.72)!, base]),
              ),
              child: SafeArea(
                child: LayoutBuilder(
                  builder: (context, box) => box.maxWidth > box.maxHeight && box.maxWidth >= 560
                      ? _landscape(context, m, accent, failed, state.desktop, state.openWith.supported)
                      : _portrait(context, m, accent, topTint, failed, state.desktop, state.openWith.supported, box.maxWidth),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _art(MediaEntry m, Color accent, double maxSide) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: maxSide, maxHeight: maxSide),
    child: AspectRatio(aspectRatio: 1, child: _ArtworkCard(key: const Key('audio-artwork'), bytes: _audio.artwork, accent: accent, glow: _audio.ambiance ?? accent, ext: _extLabel(m.name))),
  );

  Widget _cannotPlay(BuildContext context, MediaEntry m, Color accent, bool canOpenWith) => CannotPlay(
    accent: accent,
    unsupported: !_audio.supported,
    detail: _audio.error,
    onOpenWith: canOpenWith ? () => unawaited(AppScope.of(context, listen: false).state.openWith.open(m)) : null,
  );

  Widget _titleBlock(MediaEntry m, {required double size, int subLines = 1}) {
    final sub = _subtitle(m);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(m.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: titleStyle(size, weight: FontWeight.w800, color: Colors.white).copyWith(height: 1.18)),
        if (sub.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(sub, maxLines: subLines, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white70, fontSize: size > 20 ? 14 : 13))),
      ],
    );
  }

  Widget _portrait(BuildContext context, MediaEntry m, Color accent, Color surface, bool failed, bool desktop, bool canOpenWith, double width) {
    final l = AppLocalizations.of(context);
    final badge = _fileBadge(context, m);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      child: Column(children: [
        Row(children: [
          IconButton(key: const Key('player-close'), tooltip: l.closePlayer, icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 28), onPressed: () => Navigator.of(context).maybePop()),
          const SizedBox(width: 4),
          Expanded(child: Center(child: badge.isNotEmpty ? _BadgePill(text: badge) : const SizedBox.shrink())),
          IconButton(key: const Key('audio-info'), tooltip: l.fileInfo, icon: const Icon(Icons.info_outline_rounded, size: 21), onPressed: () => unawaited(showMediaInfoSheet(context, m))),
          if (canOpenWith) IconButton(key: const Key('open-with'), tooltip: l.openWithOther, icon: const Icon(Icons.open_in_new_rounded, size: 20), onPressed: () => unawaited(AppScope.of(context, listen: false).state.openWith.open(m))),
        ]),
        Expanded(child: Center(child: _art(m, accent, 300))),
        const SizedBox(height: 16),
        Align(alignment: Alignment.centerLeft, child: _titleBlock(m, size: 21)),
        const SizedBox(height: 12),
        if (failed) _cannotPlay(context, m, accent, canOpenWith) else ...[
          _seekBar(context, accent),
          const SizedBox(height: 6),
          _transportRow(context, accent, tight: width < 350),
          if (desktop) Padding(padding: const EdgeInsets.only(top: 4), child: _volumeRow(context, accent)),
        ],
        const SizedBox(height: 12),
        Row(children: [
          _repeatButton(context, accent),
          const SizedBox(width: 8),
          Expanded(child: _TransferPickPill(entry: m, accent: accent)),
          const SizedBox(width: 8),
          IconButton(
            key: const Key('audio-queue'),
            tooltip: l.audioQueue,
            icon: Icon(Icons.queue_music_rounded, color: _audio.queue.length > 1 ? Colors.white : Colors.white54),
            onPressed: _audio.queue.isNotEmpty ? () => _openQueueSheet(context, Color.lerp(surface, const Color(0xFF14171A), 0.5)!, accent) : null,
          ),
        ]),
      ]),
    );
  }

  Widget _landscape(BuildContext context, MediaEntry m, Color accent, bool failed, bool desktop, bool canOpenWith) {
    final l = AppLocalizations.of(context);
    final badge = _fileBadge(context, m);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          flex: 5,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              IconButton(key: const Key('player-close'), tooltip: l.closePlayer, icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 28), onPressed: () => Navigator.of(context).maybePop()),
              const SizedBox(width: 4),
              if (badge.isNotEmpty) Flexible(child: _BadgePill(text: badge)),
            ]),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [_art(m, accent, 168), const SizedBox(width: 16), Expanded(child: _titleBlock(m, size: 19, subLines: 2))]),
              ),
            ),
            if (failed) _cannotPlay(context, m, accent, canOpenWith) else ...[
              _seekBar(context, accent, compact: true),
              _transportRow(context, accent, tight: true, playSize: 52),
              if (desktop) _volumeRow(context, accent),
            ],
            const SizedBox(height: 6),
            Row(children: [_repeatButton(context, accent), const SizedBox(width: 8), Expanded(child: _TransferPickPill(entry: m, accent: accent))]),
          ]),
        ),
        const SizedBox(width: 16),
        Expanded(
          flex: 5,
          child: Material(
            color: Colors.white.withValues(alpha: 0.05),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: Colors.white.withValues(alpha: 0.08))),
            clipBehavior: Clip.antiAlias,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 6, 4),
                child: Row(children: [
                  Expanded(child: Text(l.audioQueue, style: titleStyle(15, weight: FontWeight.w800, color: Colors.white))),
                  IconButton(key: const Key('audio-info'), tooltip: l.fileInfo, icon: const Icon(Icons.info_outline_rounded, size: 20), onPressed: () => unawaited(showMediaInfoSheet(context, m))),
                  if (canOpenWith) IconButton(key: const Key('open-with'), tooltip: l.openWithOther, icon: const Icon(Icons.open_in_new_rounded, size: 20), onPressed: () => unawaited(AppScope.of(context, listen: false).state.openWith.open(m))),
                ]),
              ),
              Expanded(child: _QueueList(key: const Key('audio-landscape-queue'), audio: _audio, accent: accent, dense: true, onPickTrack: (i) => unawaited(_audio.playAt(i)))),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _seekBar(BuildContext context, Color accent, {bool compact = false}) {
    final l = AppLocalizations.of(context);
    final total = _audio.duration.inMilliseconds / 1000;
    final at = _scrubSec ?? (_audio.position.inMilliseconds / 1000).clamp(0, total > 0 ? total : 0).toDouble();
    final remaining = Duration(milliseconds: ((total - at).clamp(0, total > 0 ? total : 0) * 1000).round());
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: compact ? 4 : 5,
          activeTrackColor: accent,
          inactiveTrackColor: Colors.white24,
          thumbColor: Colors.white,
          thumbShape: RoundSliderThumbShape(enabledThumbRadius: _scrubSec != null ? 8 : 6),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
        ),
        child: Semantics(
          label: l.seekLabel,
          child: Slider(
            key: const Key('player-seek'),
            value: total > 0 ? at.clamp(0, total) : 0,
            max: total > 0 ? total : 1,
            onChanged: total > 0 ? (v) => setState(() => _scrubSec = v) : null,
            onChangeEnd: (v) { setState(() => _scrubSec = null); unawaited(_audio.seek(Duration(milliseconds: (v * 1000).round()))); },
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(formatClock(Duration(milliseconds: (at * 1000).round())), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600, fontFeatures: tabular)),
          GestureDetector(
            onTap: () => setState(() => _showRemaining = !_showRemaining),
            child: Text(_showRemaining ? '-${formatClock(remaining)}' : formatClock(_audio.duration), style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w600, fontFeatures: tabular)),
          ),
        ]),
      ),
    ]);
  }

  Widget _transportRow(BuildContext context, Color accent, {bool tight = false, double playSize = 64}) {
    final l = AppLocalizations.of(context);
    final gap = tight ? 4.0 : 12.0;
    final skip = tight ? 22.0 : 26.0;
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      IconButton(key: const Key('player-previous'), tooltip: l.previousItem, iconSize: tight ? 26 : 30, icon: const Icon(Icons.skip_previous_rounded), onPressed: _audio.hasPrevious ? () => unawaited(_audio.previous()) : null),
      SizedBox(width: gap),
      IconButton(key: const Key('player-back-10'), tooltip: l.seekBack10, iconSize: skip, color: Colors.white70, icon: const Icon(Icons.replay_10_rounded), onPressed: _audio.ready ? () => unawaited(_audio.seekBy(const Duration(seconds: -10))) : null),
      SizedBox(width: gap),
      DecoratedBox(
        decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: _audio.playing ? [BoxShadow(color: accent.withValues(alpha: 0.32), blurRadius: 18)] : null),
        child: IconButton.filled(
          key: const Key('player-play'),
          tooltip: _audio.playing ? l.pauseMedia : l.playMedia,
          iconSize: playSize * 0.52,
          style: IconButton.styleFrom(backgroundColor: accent, foregroundColor: Colors.black, minimumSize: Size(playSize, playSize)),
          icon: Icon(_audio.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
          onPressed: _audio.ready ? () => unawaited(_audio.togglePlay()) : null,
        ),
      ),
      SizedBox(width: gap),
      IconButton(key: const Key('player-forward-10'), tooltip: l.seekForward10, iconSize: skip, color: Colors.white70, icon: const Icon(Icons.forward_10_rounded), onPressed: _audio.ready ? () => unawaited(_audio.seekBy(const Duration(seconds: 10))) : null),
      SizedBox(width: gap),
      IconButton(key: const Key('player-next'), tooltip: l.nextItem, iconSize: tight ? 26 : 30, icon: const Icon(Icons.skip_next_rounded), onPressed: _audio.hasNext ? () => unawaited(_audio.next()) : null),
    ]);
  }

  Widget _volumeRow(BuildContext context, Color accent) {
    final l = AppLocalizations.of(context);
    final muted = _audio.volume <= 0;
    return Row(children: [
      IconButton(
        key: const Key('player-mute'),
        tooltip: muted ? l.unmuteSound : l.muteSound,
        iconSize: 20,
        icon: Icon(muted ? Icons.volume_off_rounded : Icons.volume_up_rounded, color: Colors.white70),
        onPressed: () {
          if (muted) { unawaited(_audio.setVolume(_beforeMute > 0 ? _beforeMute : 1)); }
          else { _beforeMute = _audio.volume; unawaited(_audio.setVolume(0)); }
        },
      ),
      Expanded(child: Semantics(label: l.volumeLabel, child: Slider(key: const Key('player-volume'), value: _audio.volume.clamp(0, 1).toDouble(), activeColor: accent, onChanged: (v) => unawaited(_audio.setVolume(v))))),
    ]);
  }

  Widget _repeatButton(BuildContext context, Color accent) {
    final l = AppLocalizations.of(context);
    final (icon, tip) = switch (_audio.repeat) {
      AudioRepeat.off => (Icons.repeat_rounded, l.audioRepeatOff),
      AudioRepeat.all => (Icons.repeat_rounded, l.audioRepeatAll),
      AudioRepeat.one => (Icons.repeat_one_rounded, l.audioRepeatOne),
    };
    return IconButton(key: const Key('audio-repeat'), tooltip: tip, icon: Icon(icon, color: _audio.repeat == AudioRepeat.off ? Colors.white54 : accent), onPressed: _audio.cycleRepeat);
  }
}

class _BadgePill extends StatelessWidget {
  const _BadgePill({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(20)),
    child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600, fontFeatures: tabular)),
  );
}

class _ArtworkCard extends StatelessWidget {
  const _ArtworkCard({super.key, required this.bytes, required this.accent, required this.glow, required this.ext});
  final Uint8List? bytes;
  final Color accent, glow;
  final String ext;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      boxShadow: [BoxShadow(color: glow.withValues(alpha: 0.40), blurRadius: 30, offset: const Offset(0, 12))],
    ),
    clipBehavior: Clip.antiAlias,
    child: bytes != null ? Image.memory(bytes!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => _placeholder()) : _placeholder(),
  );

  Widget _placeholder() => DecoratedBox(
    decoration: BoxDecoration(gradient: RadialGradient(center: const Alignment(-0.2, -0.2), radius: 1.0, colors: [accent.withValues(alpha: 0.24), const Color(0xFF171C20)])),
    child: Stack(alignment: Alignment.center, children: [
      Icon(Icons.music_note_rounded, size: 78, color: accent.withValues(alpha: 0.85)),
      if (ext.isNotEmpty) Positioned(bottom: 14, child: Text(ext, style: TextStyle(color: Colors.white.withValues(alpha: 0.45), fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1.2))),
    ]),
  );
}

/// Compact transfer-selection pill anchored in medXfer's basket flow.
class _TransferPickPill extends StatelessWidget {
  const _TransferPickPill({required this.entry, required this.accent});
  final MediaEntry entry;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final sel = AppScope.of(context).state.selection;
    final l = AppLocalizations.of(context);
    final pick = Explorer.pickMedia(entry);
    return ListenableBuilder(
      listenable: sel,
      builder: (context, _) {
        final on = sel.contains(pick.path);
        return Semantics(
          button: true,
          toggled: on,
          child: Material(
            color: on ? accent.withValues(alpha: 0.16) : Colors.white.withValues(alpha: 0.06),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: on ? accent : Colors.white24, width: 1.4)),
            child: InkWell(
              key: const Key('media-select'),
              borderRadius: BorderRadius.circular(24),
              onTap: () => sel.toggle(pick),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 42),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    PickBox(on: on, onImage: true, size: 19),
                    const SizedBox(width: 8),
                    Flexible(child: Text(on ? l.selectedWith(l.basketLine(sel.count, formatBytes(context, sel.bytes))) : l.selectThis, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: on ? Colors.white : Colors.white70))),
                  ]),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Interactive track list for the queue sheet and landscape side pane: tap to play, checkbox to pick.
class _QueueList extends StatelessWidget {
  const _QueueList({super.key, required this.audio, required this.accent, required this.onPickTrack, this.dense = false});
  final AudioController audio;
  final Color accent;
  final ValueChanged<int> onPickTrack;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final sel = AppScope.of(context).state.selection;
    return ListenableBuilder(
      listenable: Listenable.merge([audio, sel]),
      builder: (context, _) => ListView.builder(
        shrinkWrap: !dense,
        padding: const EdgeInsets.only(bottom: 12),
        itemCount: audio.queue.length,
        itemBuilder: (_, i) {
          final item = audio.queue[i];
          final cur = i == audio.index;
          final pick = Explorer.pickMedia(item);
          final sub = [if (item.artist.isNotEmpty) item.artist, if (item.album.isNotEmpty) item.album].join(' · ');
          return ListTile(
            key: ValueKey('audio-queue-$i'),
            dense: dense,
            leading: Icon(cur ? Icons.graphic_eq_rounded : Icons.music_note_rounded, size: dense ? 18 : 22, color: cur ? accent : Colors.white54),
            title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: cur ? accent : Colors.white, fontWeight: cur ? FontWeight.w800 : FontWeight.w500, fontSize: dense ? 13 : 14)),
            subtitle: sub.isEmpty ? null : Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white60, fontSize: 12)),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (item.durationMs > 0) Text(formatClock(Duration(milliseconds: item.durationMs)), style: const TextStyle(color: Colors.white54, fontSize: 12, fontFeatures: tabular)),
              IconButton(key: ValueKey('audio-queue-pick-$i'), visualDensity: VisualDensity.compact, onPressed: () => sel.toggle(pick), icon: PickBox(on: sel.contains(pick.path), onImage: true, size: 18)),
            ]),
            onTap: () => onPickTrack(i),
          );
        },
      ),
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
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final bg = isDark && audio.ambiance != null ? Color.lerp(c.section, audio.ambiance, 0.28)! : c.section;
        return Padding(
          padding: margin,
          child: Material(
            key: const Key('mini-audio-player'),
            color: bg,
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
