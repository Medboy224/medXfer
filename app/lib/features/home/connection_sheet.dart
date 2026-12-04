/// The connection's sheet (mockup V4f, screen 32, #447): the device and its address, where its
/// trust stands, then remember it, change device, or disconnect.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../connection/connection.dart';
import '../../l10n/app_localizations.dart';
import '../../theme.dart';
import '../connect/connect_screen.dart';

/// Where the connection stands, as the banner and the sheet show it.
enum LinkState { reconnecting, trusted, offered, oneTime }

LinkState linkState(Connection c) {
  if (c.reconnecting) return LinkState.reconnecting;
  if (c.session?.mutual ?? false) return LinkState.trusted;
  return c.trustPending ? LinkState.offered : LinkState.oneTime;
}

/// A state's icon, and its color: a lost session never in the accent.
(IconData, Color) linkIcon(BuildContext context, LinkState s) => switch (s) {
      LinkState.reconnecting => (Icons.sync_rounded, context.colors.warn),
      LinkState.trusted => (Icons.verified_user_rounded, context.colors.accent),
      LinkState.offered || LinkState.oneTime => (Icons.link_rounded, context.colors.accent),
    };

Future<void> showConnectionSheet(BuildContext context) {
  final connection = AppScope.of(context, listen: false).state.connection;
  final navigator = Navigator.of(context);
  return showModalBottomSheet<void>(
    context: context,
    builder: (_) => ConnectionSheet(connection: connection, onSwitch: () => unawaited(_switchDevice(navigator, connection))),
  );
}

/// Ends the session, then opens Connect: Connect closes as soon as a session exists, the one
/// being left included.
Future<void> _switchDevice(NavigatorState navigator, Connection connection) async {
  final ended = Completer<void>();
  void check() {
    if (connection.session == null && !ended.isCompleted) ended.complete();
  }

  connection.addListener(check);
  try {
    await connection.disconnect();
    check();
    await ended.future.timeout(const Duration(seconds: 5));
  } on TimeoutException {
    return;
  } finally {
    connection.removeListener(check);
  }
  if (navigator.mounted) unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const ConnectScreen())));
}

class ConnectionSheet extends StatefulWidget {
  const ConnectionSheet({super.key, required this.connection, required this.onSwitch});

  final Connection connection;
  final VoidCallback onSwitch;

  @override
  State<ConnectionSheet> createState() => _ConnectionSheetState();
}

class _ConnectionSheetState extends State<ConnectionSheet> {
  Connection get _c => widget.connection;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (_c.session == null) return _close(); // ended here or by the other device
    setState(() {});
  }

  /// This sheet's own route: a window may stand above it (the other device's trust offer).
  void _close() {
    if (_closing) return;
    _closing = true;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    route.isCurrent ? Navigator.of(context).pop() : Navigator.of(context).removeRoute(route);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final s = _c.session;
    if (s == null) return const SizedBox.shrink();
    final state = linkState(_c);
    final (icon, color) = linkIcon(context, state);
    final name = s.name.isEmpty ? s.ip : s.name;
    final line = switch (state) {
      LinkState.reconnecting => l.reconnecting,
      LinkState.trusted => l.trustLineTrusted,
      LinkState.offered => l.trustLineOffered(name),
      LinkState.oneTime => l.trustLineOneTime,
    };
    Widget action(String key, IconData icon, String label, VoidCallback onTap, {Color? color, Color? iconColor, bool outlined = false}) => ListTile(
      key: Key(key),
      minTileHeight: 52,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: outlined ? BorderSide(color: c.border, width: 2) : BorderSide.none,
      ),
      leading: Icon(icon, size: 20, color: iconColor ?? color ?? c.text),
      title: Text(label, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: color ?? c.text)),
      onTap: onTap,
    );
    return SafeArea(
      child: Padding(
        key: const Key('connection-sheet'),
        padding: const EdgeInsets.fromLTRB(12, 18, 12, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 4,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(color: c.soft, borderRadius: BorderRadius.circular(controlRadius)),
                    child: Icon(icon, size: 24, color: color),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: titleStyle(18, color: c.text)),
                        if (s.name.isNotEmpty) Text(s.ip, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.muted, fontSize: 13)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
              child: Text(line, style: TextStyle(fontSize: 13, height: 1.4, color: state == LinkState.reconnecting ? c.warn : c.muted)),
            ),
            if (state == LinkState.oneTime)
              action('sheet-remember', Icons.verified_user_outlined, l.offerTrust, () => unawaited(_c.offerTrust()), iconColor: c.accent, outlined: true),
            action('sheet-switch', Icons.swap_horiz_rounded, l.switchDevice, () {
              _close();
              widget.onSwitch();
            }),
            action('sheet-disconnect', Icons.logout_rounded, l.disconnect, () {
              _close();
              unawaited(_c.disconnect());
            }, color: c.danger),
          ],
        ),
      ),
    );
  }
}
