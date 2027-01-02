import 'media/pdf_document.dart';
import 'media/video_player_adapter.dart';
import 'platform/open_with.dart';
import 'dart:ffi' show IntPtr, sizeOf;
import 'dart:io';

import 'package:flutter/material.dart';

import 'about/about.dart';
import 'app.dart';
import 'app_state.dart';
import 'core/ffi_core.dart';
import 'dev/app_log.dart';
import 'perf.dart';
import 'platform/audio_background.dart';
import 'platform/background.dart';
import 'platform/awake.dart';
import 'platform/ble.dart';
import 'platform/cable.dart';
import 'platform/file_picker.dart';
import 'platform/firewall.dart';
import 'platform/folders.dart';
import 'platform/incoming_share.dart';
import 'platform/library.dart';
import 'platform/hotspot.dart';
import 'platform/network.dart';
import 'platform/open_folder.dart';
import 'platform/screen_controls.dart';
import 'platform/storage.dart';
import 'platform/native_qr_scanner.dart';
import 'settings.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  registerThirdPartyLicenses();
  if (sizeOf<IntPtr>() == 8) {
    PaintingBinding.instance.imageCache
      ..maximumSize = 2000
      ..maximumSizeBytes = 160 << 20;
  }
  AppLog.install();
  FrameStats.start();
  // Read before the first frame: the saved theme from the start, without a flash.
  final settings = AppSettings(store: FileSettingsStore(const SystemFolders().dataDir));
  await settings.load();
  final state = AppState(
    settings: settings,
    core: FfiCore(),
    folders: const SystemFolders(),
    network: systemNetworkInfo(),
    hotspot: systemHotspot(),
    ble: systemBle(),
    awake: systemAwake(),
    cable: systemCableLink(),
    firewall: systemFirewall(),
    qrScanner: systemQrScanner(),
    filePicker: systemFilePicker(),
    incomingShare: systemIncomingShare(args),
    folderOpener: systemFolderOpener(),
    storage: systemReceiveStorage(),
    background: systemBackground(),
    audioBackground: systemAudioBackground(),
    library: systemLibrary(),
    players: systemMediaPlayers(),
    openWith: systemOpenWith(),
    screen: systemScreenControls(),
    pdf: systemPdfReader(),
    resumeStore: FileSettingsStore(const SystemFolders().dataDir, name: 'resume.json'),
    desktop: Platform.isWindows || Platform.isLinux || Platform.isMacOS,
  );
  state.start();
  // A session that ends, or a kill, stops the app without closing its window: the same
  // shutdown, or the cable's profile stayed on the card (WP-E.2, real test of 1 November).
  if (Platform.isLinux || Platform.isMacOS) {
    for (final signal in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
      signal.watch().listen((_) async {
        await state.shutdown();
        exit(0);
      });
    }
  }
  runApp(MedxferApp(state: state, settings: settings));
}
