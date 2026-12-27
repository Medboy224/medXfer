/// V4 item info bottom sheet shown on long-press in the explorer, and shared Files tab reveal helper (#460).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app.dart';
import '../../app_state.dart';
import '../../l10n/app_localizations.dart';
import '../../library/explorer.dart';
import '../../platform/library.dart';
import '../../theme.dart';
import '../../widgets/format.dart';

/// Opens [dir] in medXfer's Files tab (scrolling to and highlighting [highlightPath] if given)
/// when the built-in explorer is available and granted all-files access. Falls back to the
/// external [FolderOpener] when [fallbackExternal] is true (desktop or Android without access).
Future<bool> openInFilesTab(
  BuildContext context, {
  required String dir,
  String? highlightPath,
  TabController? tabs,
  bool fallbackExternal = false,
}) async {
  final state = AppScope.of(context, listen: false).state;
  final controller = tabs ?? DefaultTabController.maybeOf(context);
  return openInFilesWith(
    state: state,
    tabs: controller,
    dir: dir,
    highlightPath: highlightPath,
    fallbackExternal: fallbackExternal,
  );
}

/// Core implementation decoupled from caller [BuildContext] so modal bottom sheets can navigate safely.
Future<bool> openInFilesWith({
  required AppState state,
  required TabController? tabs,
  required String dir,
  String? highlightPath,
  bool fallbackExternal = false,
}) async {
  final cleanDir = normalizePath(dir);
  if (state.library.supported && tabs != null && isUnderRoot(cleanDir, state.library.storageRoot)) {
    final granted = await state.storage.allFiles();
    if (granted) {
      unawaited(state.explorer.revealInFiles(cleanDir, highlightPath: highlightPath));
      if (tabs.index != 5) tabs.animateTo(5);
      return true;
    }
    if (!fallbackExternal) {
      if (tabs.index != 5) tabs.animateTo(5);
      return true;
    }
  }
  if (fallbackExternal && state.folderOpener.supported) {
    await state.folderOpener.open(dir);
    return true;
  }
  return false;
}

/// Displays full details of an installed app on long-press.
Future<void> showAppInfoSheet(BuildContext context, AppEntry app) {
  final l = AppLocalizations.of(context);
  return _showInfoSheet(
    context,
    title: l.appInfo,
    name: app.label,
    path: app.path,
    rows: [
      (l.infoPackage, app.package),
      (l.infoSize, formatBytes(context, app.size)),
      if (app.split) ('', l.appSplit),
      (l.fileLocation, app.path),
    ],
  );
}

/// Displays full details of a photo, video, or audio file on long-press.
Future<void> showMediaInfoSheet(BuildContext context, MediaEntry media) {
  final state = AppScope.of(context, listen: false).state;
  final tabs = DefaultTabController.maybeOf(context);
  final l = AppLocalizations.of(context);
  final folder = media.kind == MediaKind.audio ? parentNameOf(media.path) : (media.album.isNotEmpty ? media.album : parentNameOf(media.path));
  final canReveal = state.library.supported && tabs != null && isUnderRoot(media.path, state.library.storageRoot);
  return _showInfoSheet(
    context,
    title: l.fileInfo,
    name: media.name,
    path: media.path,
    rows: [
      if (folder.isNotEmpty) (l.infoFolder, folder),
      if (media.kind == MediaKind.audio && media.artist.isNotEmpty) (l.infoArtist, media.artist),
      if (media.kind == MediaKind.audio && media.album.isNotEmpty) (l.infoAlbum, media.album),
      (l.infoSize, formatBytes(context, media.size)),
      if (media.width > 0 && media.height > 0) (l.infoDimensions, '${media.width} × ${media.height}'),
      if (media.durationMs > 0) (l.infoDuration, formatClock(Duration(milliseconds: media.durationMs))),
      if (media.modified > 0) (l.infoDate, _formatDate(context, media.modified)),
      (l.fileLocation, media.path),
    ],
    onShowInFiles: canReveal
        ? () => unawaited(openInFilesWith(state: state, tabs: tabs, dir: parentDirOf(media.path), highlightPath: media.path))
        : null,
  );
}

/// Displays full details of a file or folder in the Files tab on long-press.
Future<void> showFileInfoSheet(BuildContext context, FileEntry file, {bool allowShowInFiles = false}) {
  final state = AppScope.of(context, listen: false).state;
  final tabs = DefaultTabController.maybeOf(context);
  final l = AppLocalizations.of(context);
  final folder = parentNameOf(file.path);
  final canReveal = allowShowInFiles && state.library.supported && tabs != null && isUnderRoot(file.path, state.library.storageRoot);
  return _showInfoSheet(
    context,
    title: file.dir ? l.folderInfo : l.fileInfo,
    name: file.name,
    path: file.path,
    dirSizeFuture: file.dir ? state.library.dirSize(file.path) : null,
    rows: [
      if (folder.isNotEmpty) (l.infoFolder, folder),
      if (!file.dir) (l.infoSize, formatBytes(context, file.size)),
      if (file.modified > 0) (l.infoDate, _formatDate(context, file.modified)),
      (l.fileLocation, file.path),
    ],
    onShowInFiles: canReveal
        ? () => unawaited(openInFilesWith(state: state, tabs: tabs, dir: parentDirOf(file.path), highlightPath: file.path))
        : null,
  );
}

String _formatDate(BuildContext context, int seconds) {
  final when = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  final loc = MaterialLocalizations.of(context);
  return '${loc.formatShortDate(when)} ${loc.formatTimeOfDay(TimeOfDay.fromDateTime(when))}';
}

Future<void> _showInfoSheet(
  BuildContext context, {
  required String title,
  required String name,
  required String path,
  required List<(String, String)> rows,
  Future<int>? dirSizeFuture,
  VoidCallback? onShowInFiles,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final copiedText = AppLocalizations.of(context).pathCopied;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.72),
    builder: (sheetContext) => _ItemInfoSheet(
      title: title,
      name: name,
      path: path,
      rows: rows,
      dirSizeFuture: dirSizeFuture,
      onCopyPath: () {
        unawaited(Clipboard.setData(ClipboardData(text: path)));
        Navigator.pop(sheetContext);
        messenger
          ?..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text(copiedText)));
      },
      onShowInFiles: onShowInFiles == null
          ? null
          : () {
              Navigator.pop(sheetContext);
              onShowInFiles();
            },
    ),
  );
}

class _ItemInfoSheet extends StatelessWidget {
  const _ItemInfoSheet({
    required this.title,
    required this.name,
    required this.path,
    required this.rows,
    required this.onCopyPath,
    this.dirSizeFuture,
    this.onShowInFiles,
  });

  final String title;
  final String name;
  final String path;
  final List<(String, String)> rows;
  final Future<int>? dirSizeFuture;
  final VoidCallback onCopyPath;
  final VoidCallback? onShowInFiles;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    return SafeArea(
      child: SingleChildScrollView(
        key: const Key('item-info-sheet'),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: titleStyle(16)),
            const SizedBox(height: 8),
            Text(name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            if (dirSizeFuture != null)
              FutureBuilder<int>(
                future: dirSizeFuture,
                builder: (context, snap) => _InfoRow(
                  label: l.infoSize,
                  value: snap.hasData ? formatBytes(context, snap.data!) : l.sizing,
                ),
              ),
            for (final (label, value) in rows)
              if (label.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(value, style: TextStyle(color: c.warn, fontSize: 12, fontWeight: FontWeight.w600)),
                )
              else
                _InfoRow(label: label, value: value),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (onShowInFiles != null)
                  FilledButton.icon(
                    key: const Key('info-show-in-files'),
                    onPressed: onShowInFiles,
                    icon: const Icon(Icons.folder_open_rounded, size: 18),
                    label: Text(l.showInFiles),
                  ),
                OutlinedButton.icon(
                  key: const Key('info-copy-path'),
                  onPressed: onCopyPath,
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: Text(l.copyPath),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(label, style: TextStyle(color: c.muted, fontSize: 13, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(value, style: const TextStyle(fontSize: 13, fontFeatures: tabular)),
          ),
        ],
      ),
    );
  }
}
