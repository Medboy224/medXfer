/// Persistent medXfer audio player and mini-player (#461): full-bleed blurred artwork backdrop,
/// living wave seekbar, clean 3-button hero transport, double-tap ±10 s on cover, discreet
/// transfer selection, file info, and interactive queue.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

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
  bool _showRemaining = false;
  double _beforeMute = 1;
  String? _seekFlash;
  Timer? _flashTimer;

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
  void dispose() {
    _flashTimer?.cancel();
    super.dispose();
  }

  void _quickSeek(int seconds) {
    if (!_audio.ready) return;
    unawaited(_audio.seekBy(Duration(seconds: seconds)));
    _flashTimer?.cancel();
    setState(() => _seekFlash = seconds > 0 ? '+$seconds s' : '$seconds s');
    _flashTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _seekFlash = null);
    });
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
        if (m == null) return const Scaffold(backgroundColor: Color(0xFF101318));
        final failed = _audio.error != null || (_audio.active && _audio.player == null);
        final sheetBg = Color.lerp(_audio.ambiance ?? const Color(0xFF181D24), const Color(0xFF111419), 0.45)!;
        return Theme(
          data: ThemeData.dark(useMaterial3: true).copyWith(colorScheme: ColorScheme.dark(primary: accent)),
          child: Scaffold(
            backgroundColor: const Color(0xFF101318),
            body: Stack(fit: StackFit.expand, children: [
              _ImmersiveBackdrop(key: const Key('audio-backdrop'), trackKey: m.path, artwork: _audio.artwork, ambiance: _audio.ambiance, accent: accent),
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, box) => box.maxWidth > box.maxHeight && box.maxWidth >= 560
                      ? _landscape(context, m, accent, failed, state.desktop, state.openWith.supported)
                      : _portrait(context, m, accent, sheetBg, failed, state.desktop, state.openWith.supported, box),
                ),
              ),
            ]),
          ),
        );
      },
    );
  }

  Widget _art(MediaEntry m, Color accent, double maxSide) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: maxSide, maxHeight: maxSide),
    child: AspectRatio(
      aspectRatio: 1,
      child: _ArtworkCard(
        key: const Key('audio-artwork'),
        bytes: _audio.artwork,
        accent: accent,
        glow: _audio.ambiance ?? accent,
        ext: _extLabel(m.name),
        flash: _seekFlash,
        onDoubleTapSeek: _quickSeek,
      ),
    ),
  );

  Widget _cannotPlay(BuildContext context, MediaEntry m, Color accent, bool canOpenWith) => CannotPlay(
    accent: accent,
    unsupported: !_audio.supported,
    detail: _audio.error,
    onOpenWith: canOpenWith ? () => unawaited(AppScope.of(context, listen: false).state.openWith.open(m)) : null,
  );

  Widget _titleRow(MediaEntry m, Color accent, {required double size, int subLines = 1}) {
    final sub = _subtitle(m);
    return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      Expanded(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(m.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: titleStyle(size, weight: FontWeight.w800, color: Colors.white).copyWith(height: 1.14, letterSpacing: -0.3)),
            if (sub.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 5), child: Text(sub, maxLines: subLines, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white.withValues(alpha: 0.74), fontSize: size > 21 ? 14.5 : 13, fontWeight: FontWeight.w500))),
          ],
        ),
      ),
      const SizedBox(width: 10),
      _PickIconToggle(entry: m, accent: accent),
    ]);
  }

  Widget _portrait(BuildContext context, MediaEntry m, Color accent, Color sheetBg, bool failed, bool desktop, bool canOpenWith, BoxConstraints box) {
    final l = AppLocalizations.of(context);
    final badge = _fileBadge(context, m);
    final artSide = math.min(box.maxWidth - 48, box.maxHeight * 0.45).clamp(150.0, 380.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 14),
      child: Column(children: [
        Row(children: [
          IconButton(key: const Key('player-close'), tooltip: l.closePlayer, icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30), onPressed: () => Navigator.of(context).maybePop()),
          const SizedBox(width: 4),
          Expanded(child: Center(child: badge.isNotEmpty ? _BadgePill(text: badge) : const SizedBox.shrink())),
          IconButton(key: const Key('audio-info'), tooltip: l.fileInfo, icon: const Icon(Icons.info_outline_rounded, size: 21), onPressed: () => unawaited(showMediaInfoSheet(context, m))),
          if (canOpenWith) IconButton(key: const Key('open-with'), tooltip: l.openWithOther, icon: const Icon(Icons.open_in_new_rounded, size: 20), onPressed: () => unawaited(AppScope.of(context, listen: false).state.openWith.open(m))),
        ]),
        Expanded(child: Center(child: _art(m, accent, artSide))),
        const SizedBox(height: 20),
        _titleRow(m, accent, size: 24),
        const SizedBox(height: 18),
        if (failed) _cannotPlay(context, m, accent, canOpenWith) else ...[
          _seekBar(context, accent),
          const SizedBox(height: 14),
          _transportRow(context, accent, playSize: 70, gap: 28),
          if (desktop) Padding(padding: const EdgeInsets.only(top: 6), child: _volumeRow(context, accent)),
        ],
        const SizedBox(height: 12),
        Row(children: [
          _repeatButton(context, accent),
          const Spacer(),
          IconButton(
            key: const Key('audio-queue'),
            tooltip: l.audioQueue,
            icon: Icon(Icons.queue_music_rounded, color: _audio.queue.length > 1 ? Colors.white : Colors.white54),
            onPressed: _audio.queue.isNotEmpty ? () => _openQueueSheet(context, sheetBg, accent) : null,
          ),
        ]),
      ]),
    );
  }

  Widget _landscape(BuildContext context, MediaEntry m, Color accent, bool failed, bool desktop, bool canOpenWith) {
    final l = AppLocalizations.of(context);
    final badge = _fileBadge(context, m);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          flex: 5,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              IconButton(key: const Key('player-close'), tooltip: l.closePlayer, icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 28), onPressed: () => Navigator.of(context).maybePop()),
              const SizedBox(width: 4),
              if (badge.isNotEmpty) Flexible(child: _BadgePill(text: badge)),
              const Spacer(),
              _repeatButton(context, accent),
            ]),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [_art(m, accent, 192), const SizedBox(width: 18), Expanded(child: _titleRow(m, accent, size: 20, subLines: 2))]),
              ),
            ),
            if (failed) _cannotPlay(context, m, accent, canOpenWith) else ...[
              _seekBar(context, accent, compact: true),
              const SizedBox(height: 6),
              _transportRow(context, accent, playSize: 56, gap: 20),
              if (desktop) _volumeRow(context, accent),
            ],
          ]),
        ),
        const SizedBox(width: 18),
        Expanded(
          flex: 5,
          child: Material(
            color: Colors.black.withValues(alpha: 0.26),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: Colors.white.withValues(alpha: 0.10))),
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

  Widget _seekBar(BuildContext context, Color accent, {bool compact = false}) => _WaveSeekBar(
    key: const Key('player-seek'),
    position: _audio.position,
    duration: _audio.duration,
    playing: _audio.playing,
    accent: accent,
    compact: compact,
    showRemaining: _showRemaining,
    onToggleRemaining: () => setState(() => _showRemaining = !_showRemaining),
    onSeek: (to) => unawaited(_audio.seek(to)),
  );

  Widget _transportRow(BuildContext context, Color accent, {required double playSize, required double gap}) {
    final l = AppLocalizations.of(context);
    final sideSize = playSize * 0.50;
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      IconButton(key: const Key('player-previous'), tooltip: l.previousItem, iconSize: sideSize, color: Colors.white, disabledColor: Colors.white24, icon: const Icon(Icons.skip_previous_rounded), onPressed: _audio.hasPrevious ? () => unawaited(_audio.previous()) : null),
      SizedBox(width: gap),
      DecoratedBox(
        decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: _audio.playing ? [BoxShadow(color: accent.withValues(alpha: 0.42), blurRadius: 24, spreadRadius: 1)] : null),
        child: IconButton.filled(
          key: const Key('player-play'),
          tooltip: _audio.playing ? l.pauseMedia : l.playMedia,
          iconSize: playSize * 0.54,
          style: IconButton.styleFrom(backgroundColor: accent, foregroundColor: Colors.black, minimumSize: Size(playSize, playSize)),
          icon: Icon(_audio.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
          onPressed: _audio.ready ? () => unawaited(_audio.togglePlay()) : null,
        ),
      ),
      SizedBox(width: gap),
      IconButton(key: const Key('player-next'), tooltip: l.nextItem, iconSize: sideSize, color: Colors.white, disabledColor: Colors.white24, icon: const Icon(Icons.skip_next_rounded), onPressed: _audio.hasNext ? () => unawaited(_audio.next()) : null),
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

/// Full-bleed blurred album artwork backdrop with calibrated dark veil, or accent mesh when untagged.
class _ImmersiveBackdrop extends StatelessWidget {
  const _ImmersiveBackdrop({super.key, required this.trackKey, required this.artwork, required this.ambiance, required this.accent});
  final String trackKey;
  final Uint8List? artwork;
  final Color? ambiance;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final tint = ambiance ?? Color.lerp(const Color(0xFF1A222D), accent, 0.28)!;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 420),
      child: Stack(
        key: ValueKey('$trackKey-${artwork != null}'),
        fit: StackFit.expand,
        children: [
          if (artwork != null) ...[
            ClipRect(
              child: Transform.scale(
                scale: 1.24,
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 52, sigmaY: 52, tileMode: TileMode.mirror),
                  child: Image.memory(artwork!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => _mesh(tint)),
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.52, 1.0],
                  colors: [tint.withValues(alpha: 0.34), Color.lerp(tint, Colors.black, 0.42)!.withValues(alpha: 0.56), Color.lerp(tint, Colors.black, 0.62)!.withValues(alpha: 0.78)],
                ),
              ),
            ),
          ] else
            _mesh(tint),
        ],
      ),
    );
  }

  Widget _mesh(Color tint) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color.lerp(const Color(0xFF19222C), accent, 0.24)!, Color.lerp(const Color(0xFF131820), tint, 0.45)!, const Color(0xFF101319)],
      ),
    ),
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(center: const Alignment(-0.45, -0.55), radius: 1.15, colors: [accent.withValues(alpha: 0.26), Colors.transparent]),
      ),
    ),
  );
}

class _ArtworkCard extends StatelessWidget {
  const _ArtworkCard({super.key, required this.bytes, required this.accent, required this.glow, required this.ext, required this.flash, required this.onDoubleTapSeek});
  final Uint8List? bytes;
  final Color accent, glow;
  final String ext;
  final String? flash;
  final ValueChanged<int> onDoubleTapSeek;

  @override
  Widget build(BuildContext context) {
    TapDownDetails? lastDown;
    return LayoutBuilder(
      builder: (context, box) => GestureDetector(
        onDoubleTapDown: (d) => lastDown = d,
        onDoubleTap: () {
          final dx = lastDown?.localPosition.dx ?? box.maxWidth / 2;
          onDoubleTapSeek(dx < box.maxWidth / 2 ? -10 : 10);
        },
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            boxShadow: [BoxShadow(color: glow.withValues(alpha: 0.44), blurRadius: 36, offset: const Offset(0, 18))],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(fit: StackFit.expand, children: [
            if (bytes != null) Image.memory(bytes!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => _placeholder()) else _placeholder(),
            if (flash != null)
              Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.62), borderRadius: BorderRadius.circular(24)),
                  child: Text(flash!, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800, fontFeatures: tabular)),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _placeholder() => CustomPaint(
    painter: _RingsPainter(accent: accent),
    child: Stack(alignment: Alignment.center, children: [
      Icon(Icons.music_note_rounded, size: 84, color: accent.withValues(alpha: 0.90)),
      if (ext.isNotEmpty) Positioned(bottom: 18, child: Text(ext, style: TextStyle(color: Colors.white.withValues(alpha: 0.50), fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1.6))),
    ]),
  );
}

class _RingsPainter extends CustomPainter {
  const _RingsPainter({required this.accent});
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    canvas.drawRect(Offset.zero & size, Paint()..shader = RadialGradient(center: const Alignment(-0.2, -0.2), radius: 1.0, colors: [accent.withValues(alpha: 0.26), const Color(0xFF161B22)]).createShader(Offset.zero & size));
    final ring = Paint()..style = PaintingStyle.stroke..strokeWidth = 1.0..color = Colors.white.withValues(alpha: 0.08);
    for (final f in const [0.36, 0.56, 0.76]) {
      canvas.drawCircle(c, r * f, ring);
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.accent != accent;
}

/// Tactile Material You-inspired seekbar: living gentle sine wave while playing, flattening smoothly
/// in pause or while dragging for exact precision, with a vertical pill playhead.
class _WaveSeekBar extends StatefulWidget {
  const _WaveSeekBar({
    super.key,
    required this.position,
    required this.duration,
    required this.playing,
    required this.accent,
    required this.compact,
    required this.showRemaining,
    required this.onToggleRemaining,
    required this.onSeek,
  });

  final Duration position, duration;
  final bool playing, compact, showRemaining;
  final Color accent;
  final VoidCallback onToggleRemaining;
  final ValueChanged<Duration> onSeek;

  @override
  State<_WaveSeekBar> createState() => _WaveSeekBarState();
}

class _WaveSeekBarState extends State<_WaveSeekBar> with TickerProviderStateMixin {
  late final AnimationController _amp = AnimationController(vsync: this, duration: const Duration(milliseconds: 260));
  late final AnimationController _phase = AnimationController.unbounded(vsync: this);
  double? _dragFrac;
  Duration _lastPos = Duration.zero;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncWave(initial: true);
  }

  @override
  void didUpdateWidget(_WaveSeekBar old) {
    super.didUpdateWidget(old);
    if (old.playing != widget.playing || old.position != widget.position) _syncWave();
  }

  void _syncWave({bool initial = false}) {
    final animate = widget.playing && _dragFrac == null && !MediaQuery.of(context).disableAnimations;
    if (animate) {
      if (_amp.value < 1 && _amp.status != AnimationStatus.forward) _amp.forward();
      if (initial || widget.position != _lastPos) {
        _lastPos = widget.position;
        // Finite phase glide per playback tick: smooth 60/120 Hz flow on real devices without stalling tests.
        unawaited(_phase.animateTo(_phase.value + 0.65, duration: const Duration(milliseconds: 520), curve: Curves.linear));
      }
    } else {
      if (_amp.value > 0 && _amp.status != AnimationStatus.reverse) _amp.reverse();
      _phase.stop();
    }
  }

  @override
  void dispose() {
    _amp.dispose();
    _phase.dispose();
    super.dispose();
  }

  double _fracOf(double dx, double width) => width <= 0 ? 0.0 : (dx / width).clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final totalMs = widget.duration.inMilliseconds;
    final liveFrac = totalMs > 0 ? (widget.position.inMilliseconds / totalMs).clamp(0.0, 1.0) : 0.0;
    final frac = _dragFrac ?? liveFrac;
    final at = Duration(milliseconds: (frac * totalMs).round());
    final remaining = Duration(milliseconds: ((1 - frac) * totalMs).round());
    return Column(mainAxisSize: MainAxisSize.min, children: [
      LayoutBuilder(
        builder: (context, box) => Semantics(
          slider: true,
          label: l.seekLabel,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: totalMs > 0 ? (d) => widget.onSeek(Duration(milliseconds: (_fracOf(d.localPosition.dx, box.maxWidth) * totalMs).round())) : null,
            onHorizontalDragStart: totalMs > 0 ? (d) { setState(() => _dragFrac = _fracOf(d.localPosition.dx, box.maxWidth)); _syncWave(); } : null,
            onHorizontalDragUpdate: totalMs > 0 ? (d) => setState(() => _dragFrac = _fracOf(d.localPosition.dx, box.maxWidth)) : null,
            onHorizontalDragEnd: totalMs > 0
                ? (_) {
                    final f = _dragFrac;
                    setState(() => _dragFrac = null);
                    _syncWave();
                    if (f != null) widget.onSeek(Duration(milliseconds: (f * totalMs).round()));
                  }
                : null,
            child: SizedBox(
              height: widget.compact ? 26 : 34,
              width: double.infinity,
              child: AnimatedBuilder(
                animation: Listenable.merge([_amp, _phase]),
                builder: (_, _) => CustomPaint(
                  painter: _WaveSeekPainter(progress: frac, amplitude: _amp.value * (widget.compact ? 2.6 : 3.4), phase: _phase.value * math.pi * 2, accent: widget.accent, dragging: _dragFrac != null),
                ),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 2),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(formatClock(at), style: TextStyle(color: Colors.white.withValues(alpha: 0.76), fontSize: 12, fontWeight: FontWeight.w600, fontFeatures: tabular)),
        GestureDetector(
          onTap: widget.onToggleRemaining,
          child: Text(widget.showRemaining ? '-${formatClock(remaining)}' : formatClock(widget.duration), style: TextStyle(color: Colors.white.withValues(alpha: 0.60), fontSize: 12, fontWeight: FontWeight.w600, fontFeatures: tabular)),
        ),
      ]),
    ]);
  }
}

class _WaveSeekPainter extends CustomPainter {
  const _WaveSeekPainter({required this.progress, required this.amplitude, required this.phase, required this.accent, required this.dragging});
  final double progress, amplitude, phase;
  final Color accent;
  final bool dragging;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final x = (size.width * progress).clamp(0.0, size.width);
    final activeColor = Color.lerp(accent, Colors.white, 0.22)!;
    // Unplayed track.
    if (x + 6 < size.width) {
      canvas.drawLine(Offset(x + 6, cy), Offset(size.width, cy), Paint()..color = Colors.white.withValues(alpha: 0.24)..strokeWidth = 3.0..strokeCap = StrokeCap.round);
    }
    // Played living wave (straightens cleanly when amplitude == 0).
    if (x > 1) {
      final path = Path()..moveTo(0, cy + math.sin(phase) * amplitude);
      for (double px = 2; px <= x; px += 2) {
        final fade = px > x - 10 ? ((x - px) / 10).clamp(0.0, 1.0) : 1.0;
        path.lineTo(px, cy + math.sin(px * (2 * math.pi / 26) + phase) * amplitude * fade);
      }
      canvas.drawPath(path, Paint()..color = activeColor.withValues(alpha: 0.24)..style = PaintingStyle.stroke..strokeWidth = 7.0..strokeCap = StrokeCap.round);
      canvas.drawPath(path, Paint()..color = activeColor..style = PaintingStyle.stroke..strokeWidth = 3.4..strokeCap = StrokeCap.round);
    }
    // Vertical rounded capsule playhead.
    final thumbH = dragging ? 22.0 : 16.0;
    final thumbW = dragging ? 5.0 : 4.0;
    final rect = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x.clamp(thumbW / 2, size.width - thumbW / 2), cy), width: thumbW, height: thumbH), const Radius.circular(3));
    canvas.drawRRect(rect, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_WaveSeekPainter old) => old.progress != progress || old.amplitude != amplitude || old.phase != phase || old.accent != accent || old.dragging != dragging;
}

/// Discreet frosted basket toggle next to the track title, replacing the heavy bottom pill.
class _PickIconToggle extends StatelessWidget {
  const _PickIconToggle({required this.entry, required this.accent});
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
        return Tooltip(
          message: on ? l.selectedWith(l.basketLine(sel.count, formatBytes(context, sel.bytes))) : l.selectThis,
          child: Semantics(
            button: true,
            toggled: on,
            child: Material(
              color: on ? accent.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: BorderSide(color: on ? accent.withValues(alpha: 0.85) : Colors.white.withValues(alpha: 0.14))),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const Key('media-select'),
                onTap: () => sel.toggle(pick),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: on ? 12 : 10, vertical: 10),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    PickBox(on: on, onImage: true, size: 19),
                    if (on) Padding(padding: const EdgeInsets.only(left: 6), child: Text('${sel.count}', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800, fontFeatures: tabular))),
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
