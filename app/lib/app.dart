/// The app: the theme the user picked, the languages, and the screens.
library;

import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_state.dart';
import 'features/connect/connection_prompts.dart';
import 'features/desktop/desktop_home.dart';
import 'features/dev/dev_banner.dart';
import 'features/transfer/transfer_prompts.dart';
import 'features/home/home_screen.dart';
import 'l10n/app_localizations.dart';
import 'settings.dart';
import 'theme.dart';
import 'transfer/transfers.dart' show Stage;

/// Gives the screens the shared state and the settings.
class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.state, required this.settings, required super.child});

  final AppState state;
  final AppSettings settings;

  /// listen: false in initState, or where a change of scope must not rebuild.
  static AppScope of(BuildContext context, {bool listen = true}) => listen
      ? context.dependOnInheritedWidgetOfExactType<AppScope>()!
      : context.getInheritedWidgetOfExactType<AppScope>()!;

  @override
  bool updateShouldNotify(AppScope old) => state != old.state || settings != old.settings;
}

class MedxferApp extends StatefulWidget {
  const MedxferApp({super.key, required this.state, required this.settings});

  final AppState state;
  final AppSettings settings;

  @override
  State<MedxferApp> createState() => _MedxferAppState();
}

class _MedxferAppState extends State<MedxferApp> {
  // What the other device asks of this user opens above any screen (ConnectionPrompts).
  final _navigator = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();

  AppState get state => widget.state;
  AppSettings get settings => widget.settings;

  late final AppLifecycleListener _lifecycle;
  int _seenShareSeq = 0;

  @override
  void initState() {
    super.initState();
    // Closing the window stops the core first (AppState.shutdown).
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        await state.shutdown();
        return AppExitResponse.exit;
      },
    );
    state.sharedNotice.addListener(_onSharedNotice);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onSharedNotice());
  }

  void _onSharedNotice() {
    if (!mounted) return;
    final notice = state.sharedNotice.value;
    if (notice.seq <= _seenShareSeq || notice.count <= 0) return;
    final ctx = _navigator.currentContext;
    if (ctx == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onSharedNotice());
      return;
    }
    _seenShareSeq = notice.seq;
    final active = state.transfers.active;
    if (!state.desktop && (active == null || active.stage == Stage.done)) {
      _navigator.currentState?.popUntil((r) => r.isFirst);
    }
    final l = AppLocalizations.of(ctx);
    _messenger.currentState
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(l.sharedReadyToSend(notice.count))));
  }

  @override
  void dispose() {
    state.sharedNotice.removeListener(_onSharedNotice);
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      settings: settings,
      child: ListenableBuilder(
        listenable: settings,
        builder: (context, _) {
          final dark = settings.theme == ThemeChoice.black ? Palette.black : Palette.dark;
          final mode = switch (settings.theme) {
            ThemeChoice.system => ThemeMode.system,
            ThemeChoice.light => ThemeMode.light,
            ThemeChoice.dark || ThemeChoice.black => ThemeMode.dark,
          };
          return MaterialApp(
            onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
            debugShowCheckedModeBanner: false,
            theme: buildTheme(Palette.light, settings.accent),
            darkTheme: buildTheme(dark, settings.accent),
            themeMode: mode,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            navigatorKey: _navigator,
            scaffoldMessengerKey: _messenger,
            builder: (context, child) => DevBanner(
              settings: settings,
              navigator: _navigator,
              child: ConnectionPrompts(
                connection: state.connection,
                navigator: _navigator,
                messenger: _messenger,
                child: TransferPrompts(
                  transfers: state.transfers,
                  navigator: _navigator,
                  messenger: _messenger,
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            ),
            home: state.desktop ? const DesktopHome() : const HomeScreen(),
          );
        },
      ),
    );
  }
}
