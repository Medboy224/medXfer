/// The History tab: the last transfers, newest first (decision J8). A received one opens inside
/// medXfer's Files tab on Android (with all-files access), or in the system file manager otherwise.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../l10n/app_localizations.dart';
import '../../library/explorer.dart' show isUnderRoot, normalizePath;
import '../../platform/storage.dart' show typeFolderOf;
import '../../theme.dart';
import '../explorer/explorer_tabs.dart' show bottomRoom;
import '../explorer/item_info_sheet.dart' show openInFilesTab;
import '../../transfer/history.dart';
import '../../widgets/format.dart';

class HistoryTab extends StatefulWidget {
  const HistoryTab({super.key});
  @override
  State<HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<HistoryTab> {
  final _expanded = <int>{};
  static const _icons = {'Images': Icons.image_outlined, 'Videos': Icons.movie_outlined, 'Audio': Icons.music_note_outlined, 'Apps': Icons.android_outlined, 'Documents': Icons.description_outlined};

  static String _displayFolder(String folder, String root) {
    final clean = normalizePath(folder);
    if (root.isNotEmpty && isUnderRoot(clean, root)) {
      final rel = clean.substring(normalizePath(root).length).replaceFirst(RegExp(r'^/+'), '');
      return rel.isEmpty ? '/' : rel.replaceAll('/', ' › ');
    }
    return folder;
  }

  static String _foldersLabel(HistoryEntry e, String root) {
    final subs = e.items.length > 1 ? ({for (final it in e.items) if (it.folder.isNotEmpty) normalizePath(it.folder).split('/').last}..remove('')) : const <String>{};
    return subs.length > 1 ? '${_displayFolder(e.folder, root)} › ${subs.join(', ')}' : _displayFolder(e.folder, root);
  }

  static String _titleOf(HistoryEntry e, AppLocalizations l, bool received) => e.name.isNotEmpty
      ? e.name
      : (e.items.isNotEmpty ? (e.files > 1 ? '${e.items.first.name} · ${l.andMore(e.files - 1)}' : e.items.first.name) : (received ? l.historyReceived(e.device) : l.historySent(e.device)));

  static String? _highlightTarget(HistoryEntry e) {
    if (e.folder.isEmpty) return null;
    final first = (e.name.isNotEmpty ? e.name : (e.items.length == 1 ? e.items.first.name : '')).replaceAll(r'\', '/').split('/').first;
    return first.isEmpty ? null : '${normalizePath(e.folder)}/$first';
  }

  Widget _itemRow(BuildContext context, int i, int j, HistoryItem it, bool received, bool canOpen, String root) {
    final c = context.colors;
    final open = canOpen && it.folder.isNotEmpty && it.completed;
    final sub = '${formatBytes(context, it.size)}${received && it.folder.isNotEmpty ? ' · ${_displayFolder(it.folder, root)}' : ''}${it.completed ? '' : ' · ${AppLocalizations.of(context).statusSkipped}'}';
    return InkWell(
      key: ValueKey('history-$i-item-$j'),
      onTap: open ? () {
        final base = normalizePath(it.folder), rel = it.path.replaceAll(r'\', '/'), slash = rel.lastIndexOf('/');
        unawaited(openInFilesTab(context, dir: slash <= 0 ? base : '$base/${rel.substring(0, slash)}', highlightPath: rel.isEmpty ? null : '$base/$rel', fallbackExternal: true));
      } : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
        child: Row(children: [
          Icon(_icons[typeFolderOf(it.path)] ?? Icons.insert_drive_file_outlined, size: 18, color: it.completed ? c.accent : c.muted),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(it.path, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: c.muted)),
          ])),
          if (open) Icon(Icons.chevron_right_rounded, size: 18, color: c.muted),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context).state;
    final t = state.transfers;
    final l = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: t,
      builder: (context, _) {
        final entries = t.entries;
        if (entries.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(l.historyEmpty, style: TextStyle(color: c.muted)),
            ),
          );
        }
        final dates = MaterialLocalizations.of(context);
        return ListView.separated(
          key: const Key('history'),
          padding: EdgeInsets.fromLTRB(12, 8, 12, bottomRoom(context)),
          itemCount: entries.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, i) {
            final e = entries[i];
            final received = e.direction == Direction.received;
            final local = e.at.toLocal();
            final (outcome, color) = switch (e.outcome) {
              Outcome.completed => (l.statusCompleted, c.ok),
              Outcome.partial => (l.outcomePartial, c.muted),
              Outcome.canceled => (l.outcomeCanceled, c.muted),
              Outcome.rejected => (l.outcomeRejected, c.muted),
              Outcome.failed => (l.outcomeFailed, c.danger),
            };
            final canOpen = received && e.folder.isNotEmpty && e.outcome != Outcome.rejected && (state.library.supported || state.folderOpener.supported);
            final multi = e.items.length > 1;
            final keyId = Object.hash(e.at.microsecondsSinceEpoch, e.bytes, e.files, e.device);
            final expanded = multi && _expanded.contains(keyId);
            void openEntry() => unawaited(openInFilesTab(context, dir: e.folder, highlightPath: _highlightTarget(e), fallbackExternal: true));
            final tile = ListTile(
                key: ValueKey('history-$i'),
                contentPadding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
                onTap: multi ? () => setState(() => expanded ? _expanded.remove(keyId) : _expanded.add(keyId)) : (canOpen ? openEntry : null),
                leading: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: c.section, borderRadius: BorderRadius.circular(12)),
                  child: Icon(received ? Icons.south_west_rounded : Icons.north_east_rounded, color: c.accent),
                ),
                title: Text(_titleOf(e, l, received), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                // The outcome in the subtitle: the longest one does not fit beside a phone's tile.
                subtitle: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: '${received ? l.historyReceived(e.device) : l.historySent(e.device)}\n'),
                      TextSpan(text: '${l.filesCount(e.files)} · ${formatBytes(context, e.bytes)} · '),
                      TextSpan(text: outcome, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
                      if (received && e.folder.isNotEmpty) ...[
                        const TextSpan(text: '\n'),
                        TextSpan(
                          text: _foldersLabel(e, state.library.storageRoot),
                          style: TextStyle(color: c.accent, fontWeight: FontWeight.w600),
                        ),
                      ],
                      TextSpan(text: '\n${dates.formatShortDate(local)} ${dates.formatTimeOfDay(TimeOfDay.fromDateTime(local))}'),
                    ],
                  ),
                ),
                isThreeLine: true,
                trailing: (canOpen || multi)
                    ? Row(mainAxisSize: MainAxisSize.min, children: [
                        if (canOpen) IconButton(key: ValueKey('history-open-$i'), tooltip: l.openFolder, icon: const Icon(Icons.folder_open_rounded), onPressed: openEntry),
                        if (multi) Icon(expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: c.muted),
                      ])
                    : null,
              );
            return Material(
              color: c.surface,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: expanded
                  ? Column(mainAxisSize: MainAxisSize.min, children: [
                      tile,
                      const Divider(height: 1),
                      for (var j = 0; j < e.items.length; j++) _itemRow(context, i, j, e.items[j], received, canOpen, state.library.storageRoot),
                      if (e.files > e.items.length) Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 10), child: Align(alignment: Alignment.centerLeft, child: Text(l.andMore(e.files - e.items.length), style: TextStyle(fontSize: 12, color: c.muted)))),
                    ])
                  : tile,
            );
          },
        );
      },
    );
  }
}
