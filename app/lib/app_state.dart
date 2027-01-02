/// The state the screens share, over the core: is it started, what is this device called, and
/// the models of the connection (WP-B.2) and of the transfers (WP-B.3).
/// Plain ChangeNotifier (decision J4: no state library).
library;

import 'media/audio_controller.dart';
import 'media/media_player.dart';
import 'media/pdf_document.dart';
import 'media/resume_points.dart';
import 'platform/open_with.dart';
import 'platform/screen_controls.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'connection/ble_link.dart';
import 'connection/cable_watch.dart';
import 'connection/connection.dart';
import 'connection/firewall_watch.dart';
import 'background_keeper.dart';
import 'dev/dev_tools.dart';
import 'library/desktop_picks.dart';
import 'library/explorer.dart';
import 'library/selection.dart';
import 'platform/audio_background.dart';
import 'platform/awake.dart';
import 'platform/background.dart';
import 'platform/ble.dart';
import 'platform/cable.dart';
import 'core/core.dart';
import 'platform/file_picker.dart';
import 'platform/firewall.dart';
import 'platform/folders.dart';
import 'platform/incoming_share.dart';
import 'platform/library.dart';
import 'platform/hotspot.dart';
import 'platform/network.dart';
import 'platform/open_folder.dart';
import 'platform/qr_scanner.dart';
import 'platform/storage.dart';
import 'settings.dart';
import 'transfer/history.dart';
import 'transfer/receive_folders.dart';
import 'transfer/transfers.dart';
import 'transfer/web_share.dart';

enum CoreStatus { starting, ready, failed }

class AppState extends ChangeNotifier {
  AppState({
    required this.core,
    required this.folders,
    NetworkInfo network = const NoNetworkInfo(),
    Hotspot hotspot = const NoHotspot(),
    this.ble = const NoBle(),
    this.awake = const NoAwake(),
    CableLink cable = const NoCableLink(),
    Firewall firewall = const NoFirewall(),
    this.qrScanner = const NoQrScanner(),
    this.filePicker = const NoFilePicker(),
    this.incomingShare = const NoIncomingShare(),
    this.folderOpener = const NoFolderOpener(),
    this.storage = const NoReceiveStorage(),
    Background background = const NoBackground(),
    this.audioBackground = const NoAudioBackground(),
    this.library = const NoLibrary(),
    this.players = const NoMediaPlayers(),
    this.openWith = const NoOpenWith(),
    this.screen = const NoScreenControls(),
    this.pdf = const NoPdfReader(),
    SettingsStore? resumeStore,
    HistoryStore? history,
    AppSettings? settings,
    this.desktop = false,
  }) : connection = Connection(core, network: network, hotspot: hotspot),
       cable = CableWatch(cable),
       firewall = FirewallWatch(firewall),
       settings = settings ?? AppSettings(),
       resume = ResumePoints(store: resumeStore) {
    receiveFolders = ReceiveFolders(settings: this.settings, storage: storage, folders: folders);
    // Created now, not on first use: they listen to the core from its first event.
    transfers = Transfers(
      core,
      history: history ?? FileHistoryStore(folders.dataDir),
      peerName: () => connection.session?.name ?? '',
      downloadDir: folders.downloadDir,
      // The folder chosen in the settings, else the default (decisions J2 and J16, WP-B.10).
      placeFor: receiveFolders.placeFor,
    );
    explorer = Explorer(library)..applyPrefs(this.settings.explorerPrefs);
    // Kept at each change: a pinch makes one per number of columns it passes, saved quietly.
    explorer.onPrefs = () => this.settings.explorerPrefs = explorer.prefs;
    keeper = BackgroundKeeper(background: background, connection: connection, transfers: transfers);
    connection.addListener(_watchHotspot);
    transfers.addListener(_keepAwake);
    webShare.addListener(_keepAwake);
    // This device's network serves the browser share as long as it runs, then goes.
    connection.hotspotInUse = () => webShare.active;
    webShare.addListener(_webShareEnded);
    dev = DevTools(core, downloadDir: folders.downloadDir);
  }

  /// The developer panel's telemetry, benchmarks, report and bundle (WP-B.5).
  late final DevTools dev;

  /// A cable to another PC left without an address: the Linux app gives one (WP-E.2).
  final CableWatch cable;

  /// The networks Windows' firewall keeps medXfer out of, and the permission to be let in.
  final FirewallWatch firewall;

  /// The desktop layout (mockup « 10. Bureau »): a side menu and its pages, not the phone's
  /// tabs (DesktopHome).
  final bool desktop;

  /// The settings, saved: the receive folder among them.
  final AppSettings settings;

  /// Where received files go (WP-B.10).
  late final ReceiveFolders receiveFolders;

  /// What the phone holds, the explorer's lists, and what the user picked (WP-B.9).
  final Library library;
  late final Explorer explorer;
  final selection = Selection();

  /// The foreground service while something runs (API-08).
  late final BackgroundKeeper keeper;

  final Core core;
  final Folders folders;

  /// The other device: pairing, session, trust (WP-B.2). Listens to the core from the start.
  final Connection connection;

  /// The BLE radio (WP-D.3); none where the device has none (D4).
  final Ble ble;

  /// Kept awake while a transfer runs (#256): a phone's screen gone off, the network that
  /// carried it was lost (real tests of 2 and 3 November).
  final Awake awake;
  bool _awake = false;

  /// A video playing: the screen stays on too (WP-8.2), by the same flag as a transfer's, so that
  /// neither turns it off under the other.
  bool _playing = false;

  void playing(bool on) {
    if (on == _playing) return;
    _playing = on;
    _keepAwake();
  }

  void _keepAwake() {
    final a = transfers.active;
    // A guest session too: a phone gone to sleep would take its network away from the guest.
    final want = (a != null && a.stage != Stage.done) || webShare.active || _playing;
    if (want == _awake) return;
    _awake = want;
    unawaited(awake.keep(want));
  }

  bool _hadHotspot = false;
  HotspotInfo? _lastHotspot;

  void _watchHotspot() {
    final mine = connection.myHotspot;
    final has = mine != null;
    if (has && !_hadHotspot && firewall.firewall is! NoFirewall) unawaited(firewall.check());
    _hadHotspot = has;
    final prev = _lastHotspot;
    _lastHotspot = mine;
    if (mine != null && !identical(mine, prev) && webShare.session != null && webShare.onHotspot) {
      final addr = mine.address;
      if (addr != null && addr.isNotEmpty) unawaited(webShare.rebind(addr));
    }
  }

  bool _webShareRan = false;

  void _webShareEnded() {
    final ran = _webShareRan;
    _webShareRan = webShare.active;
    if (ran && !_webShareRan) unawaited(connection.releaseHotspot());
  }

  /// The path by BLE (bible §6.6, WP-D.3): the radio, the core, and this device's networks.
  late final BleLink bleLink = BleLink(core, ble, connection);

  /// The camera that reads QR codes (decision J5); none on the desktops.
  final QrScanner qrScanner;

  /// Sending and receiving, and their history (WP-B.3).
  late final Transfers transfers;

  /// Web Share: a browser sends and receives (J7). Listens to the core from the start.
  late final WebShare webShare = WebShare(core, openPicks: _openPicks, closeFiles: filePicker.close);

  /// The home's picks made ready for the core, as a send does: paths on a desktop, and for the
  /// folders on Android; files opened by the app otherwise (STO-16).
  Future<({List<String> paths, List<OpenFile> files})> _openPicks(List<Pick> picks) async {
    if (desktop) return (paths: [for (final p in picks) p.path], files: const <OpenFile>[]);
    final others = [
      for (final p in picks)
        if (p.kind != PickKind.folder) (path: p.path, name: p.name),
    ];
    return (
      paths: [
        for (final p in picks)
          if (p.kind == PickKind.folder) p.path,
      ],
      files: others.isEmpty ? const <OpenFile>[] : await library.open(others),
    );
  }

  /// The players of videos and songs (WP-8.2, D8), and another app for what they do not read.
  final MediaPlayers players;
  final OpenWith openWith;

  /// Persistent background audio playback shared between MusicScreen and the mini-player (#461).
  final AudioBackground audioBackground;
  late final AudioController audio = AudioController(players: players, library: library, background: audioBackground);

  /// The brightness and the media volume the video player's gestures change.
  final ScreenControls screen;

  /// What opens PDFs (WP-8.2, mockups 27 and 28).
  final PdfReader pdf;

  /// Where each video was left.
  final ResumePoints resume;

  /// Files and folders chosen on a desktop; the received folder opened.
  final FilePicker filePicker;
  final IncomingShare incomingShare;
  final FolderOpener folderOpener;

  /// Emits whenever incoming shared files are added to [selection] (#489).
  final ValueNotifier<({int seq, int count})> sharedNotice = ValueNotifier((seq: 0, count: 0));
  StreamSubscription<List<SharedItem>>? _shareSub;
  bool _shareStarted = false;

  /// Where received files go on Android, and the access to all files (WP-B.4).
  final ReceiveStorage storage;

  CoreStatus _status = CoreStatus.starting;
  String _deviceName = '';
  String? _error;
  StreamSubscription<CoreEvent>? _events;

  CoreStatus get status => _status;

  /// This device's name, as the core knows it (sent to a device once paired, DISC-06).
  String get deviceName => _deviceName;
  String? get error => _error;

  /// Starts the core and asks for its status.
  Future<void> start() async {
    _startIncomingShare();
    _events ??= core.events.listen(_onEvent);
    try {
      final started = await core.start(
        CoreConfig(dataDir: await folders.dataDir(), downloadDir: await folders.downloadDir(), deviceName: settings.deviceName),
      );
      if (!started.ok) {
        return _fail(started.error ?? 'unknown error');
      }
      if (started.schema != coreSchema) {
        return _fail('schema ${started.schema}, this interface speaks $coreSchema');
      }
      await connection.pushNetwork(); // before the status: its address comes from it (DISC-10)
      cable.start();
      firewall.start();
      final reply = await core.call('get_status');
      final status = reply.first('status');
      if (status != null) {
        _takeStatus(status);
        connection.takeStatus(status); // this device's generic name (DISC-07)
      }
      unawaited(transfers.loadHistory()); // the screens need not wait for it
      _status = CoreStatus.ready;
      notifyListeners();
    } catch (e) {
      _fail('$e');
    }
  }

  /// The app closes (the window's close button on the desktops): the core stops, which also
  /// wakes its event reader (B9). A reader left waiting keeps the process alive, without a
  /// window, holding the core's port. At most [wait]: the window closes anyway.
  Future<void> shutdown({Duration wait = const Duration(seconds: 3)}) async {
    await audio.stop().timeout(wait, onTimeout: () {}).catchError((Object _) {});
    await bleLink.stop().timeout(wait, onTimeout: () {}).catchError((Object _) {});
    // A network this computer made stops with the app: NetworkManager would keep it (WP-C.2).
    await connection.stopHotspot().timeout(wait, onTimeout: () {}).catchError((Object _) {});
    // So does the address it gave a cable: the user's own profile comes back (WP-E.2).
    await cable.stop().timeout(wait, onTimeout: () {}).catchError((Object _) {});
    firewall.stop();
    await core.stop().timeout(wait, onTimeout: () {}).catchError((Object _) {});
  }

  void _startIncomingShare() {
    if (_shareStarted) return;
    _shareStarted = true;
    _shareSub = incomingShare.incoming.listen(addSharedItems);
    unawaited(_drainInitialShare());
  }

  Future<void> _drainInitialShare() async {
    try {
      final initial = await incomingShare.takeInitial();
      if (initial.isNotEmpty) addSharedItems(initial);
    } catch (_) {
      // Launch handoff must never block app startup.
    }
  }

  /// Adds externally shared items into [selection] and raises [sharedNotice].
  int addSharedItems(List<SharedItem> items) {
    final picks = desktop
        ? existingPicksOfPaths([for (final item in items) item.path])
        : [
            for (final item in items)
              if (item.path.isNotEmpty)
                Pick(path: item.path, name: item.name, size: item.size, kind: PickKind.file),
          ];
    if (picks.isEmpty) return 0;
    selection.addAll(picks);
    if (desktop) explorer.sizeFolders(selection);
    sharedNotice.value = (seq: sharedNotice.value.seq + 1, count: picks.length);
    return picks.length;
  }

  void _fail(String error) {
    _status = CoreStatus.failed;
    _error = error;
    notifyListeners();
  }

  void _onEvent(CoreEvent e) {
    if (e.name == 'status') _takeStatus(e);
  }

  /// Renames this device (plan J8, WP-8.1b): kept in the settings for the next start, and
  /// given to the core now. Paired devices take it at their next connection, unless their user
  /// renamed this one (the core's trust store). Returns false if the core refused it.
  Future<bool> renameDevice(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) return false;
    final reply = await core.call('set_config', {'device_name': clean});
    if (reply.first('action_error') != null) return false;
    settings.deviceName = clean;
    _deviceName = clean;
    notifyListeners();
    return true;
  }

  void _takeStatus(CoreEvent e) {
    final name = e.map['device_name'];
    if (name is String && name != _deviceName) {
      _deviceName = name;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _events?.cancel();
    _shareSub?.cancel();
    incomingShare.dispose();
    sharedNotice.dispose();
    connection.removeListener(_watchHotspot);
    transfers.removeListener(_keepAwake);
    if (_awake) unawaited(awake.keep(false));
    bleLink.dispose();
    connection.dispose();
    cable.dispose();
    firewall.dispose();
    keeper.dispose();
    explorer.dispose();
    audio.dispose();
    audioBackground.dispose();
    selection.dispose();
    transfers.dispose();
    dev.dispose();
    super.dispose();
  }
}
