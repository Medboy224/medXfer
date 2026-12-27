/// The History tab: the last transfers, newest first (decision J8). A received one opens inside
/// medXfer's Files tab on Android (with all-files access), or in the system file manager otherwise.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../l10n/app_localizations.dart';
import '../../library/explorer.dart' show isUnderRoot, normalizePath;
import '../../theme.dart';
import '../explorer/explorer_tabs.dart' show bottomRoom;
import '../explorer/item_info_sheet.dart' show openInFilesTab;
import '../../transfer/history.dart';
import '../../widgets/format.dart';

class HistoryTab extends StatelessWidget {
  const HistoryTab({super.key});

  static String _displayFolder(String folder, String root) {
    final clean = normalizePath(folder);
    if (root.isNotEmpty && isUnderRoot(clean, root)) {
      final rel = clean.substring(normalizePath(root).length).replaceFirst(RegExp(r'^/+'), '');
      return rel.isEmpty ? '/' : rel.replaceAll('/', ' › ');
    }
    return folder;
  }

  static String? _highlightTarget(HistoryEntry e) {
    if (e.folder.isEmpty || e.name.isEmpty) return null;
    final first = e.name.replaceAll(r'\', '/').split('/').first;
    if (first.isEmpty) return null;
    return '${normalizePath(e.folder)}/$first';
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
            void openEntry() => unawaited(openInFilesTab(context, dir: e.folder, highlightPath: _highlightTarget(e), fallbackExternal: true));
            return Material(
              color: c.surface,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: ValueKey('history-$i'),
                contentPadding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
                onTap: canOpen ? openEntry : null,
                leading: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: c.section, borderRadius: BorderRadius.circular(12)),
                  child: Icon(received ? Icons.south_west_rounded : Icons.north_east_rounded, color: c.accent),
                ),
                title: Text(
                  e.name.isEmpty ? (received ? l.historyReceived(e.device) : l.historySent(e.device)) : e.name,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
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
                          text: _displayFolder(e.folder, state.library.storageRoot),
                          style: TextStyle(color: c.accent, fontWeight: FontWeight.w600),
                        ),
                      ],
                      TextSpan(text: '\n${dates.formatShortDate(local)} ${dates.formatTimeOfDay(TimeOfDay.fromDateTime(local))}'),
                    ],
                  ),
                ),
                isThreeLine: true,
                trailing: canOpen
                    ? IconButton(
                        key: ValueKey('history-open-$i'),
                        tooltip: l.openFolder,
                        icon: const Icon(Icons.folder_open_rounded),
                        onPressed: openEntry,
                      )
                    : null,
              ),
            );
          },
        );
      },
    );
  }
}
