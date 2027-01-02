# Changelog

All notable changes to **medXfer** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and medXfer uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Fixed
- **Android hotspot creation, `no_address` & error guidance (#500)**: added Wi-Fi Direct band fallback (`5 GHz -> 2.4 GHz -> auto`) and `removeGroup` synchronization before `LocalOnlyHotspot`, broadened SoftAP/P2P IPv4 discovery (OEM interface names, `ConnectivityManager`, longer wait window, kernel bind probe, and `pushNetwork` synthesis) to fix `no_address` failures, fail-fast `location_off` detection on Android < 13, and accurate FR/EN error notices matching the real failure cause.

## [0.9.0-beta] - 2027-01-02

First public beta release for Android (`com.exansial.medxfer`), Windows (x64), Linux (x64), and CLI (`xfer`).

### Added
- **Encrypted local transfer core (Go)**: mutual TLS 1.3 with pinned ECDSA P-256 identities, chunked SHA-256 verification, crash-safe `.part` + `MXST` journal storage confined with `os.Root`, automatic disk-full pause/resume, and multi-stream scheduling.
- **Pairing & discovery**: QR code, 6-digit PIN (channel-bound CPace `draft-irtf-cfrg-cpace-21`), mDNS + UDP beacon discovery, Bluetooth LE discovery with automatic 5 GHz Wi-Fi Direct/hotspot handoff, opt-in mutual trust, and a discreet 2.4 GHz Bluetooth slowdown hint on the transfer screen.
- **Web Share v2**: temporary HTTPS portal with dual QR (Wi-Fi + Web Share URL), 6-digit PIN fallback, guest uploads confined by `os.Root`, and one-tap self-sharing of the medXfer APK.
- **Share from other apps & desktop right-click**: share one or multiple files directly to medXfer from any Android app (`ACTION_SEND` / `ACTION_SEND_MULTIPLE`, opened by descriptor with zero disk copy, `STO-16`), right-click **Send to → medXfer** on Windows, and **Open with → medXfer** (`file://` URI support) on Linux, with single-instance window handoff on desktop.
- **Automatic English receive categories**: flat files sorted into `Images/`, `Videos/`, `Audio/`, `Apps/`, `Documents/`, `Other/`, and sent folders preserved under `Folders/<name>/` without timestamped wrappers.
- **Flutter "Version 4" UI**: dark/light/AMOLED themes, 4 accents, Archivo font, V4 launcher icons, full-screen file/media explorer with fast thumbnail caching, long-press item info sheets, expandable per-item History navigating directly inside the Files tab, and a custom open-source Licenses screen crediting Go & Flutter.
- **Built-in viewers & background audio**: image viewer with pinch/wheel zoom, dual-engine video player (ExoPlayer + libmpv fallback on Android, Media Foundation on Windows, system libmpv on Linux), PDF reader, persistent `MiniAudioPlayer`, and Android foreground `AudioService` with lock-screen media controls.
- **Desktop & mobile packaging**: final Android package ID `com.exansial.medxfer` (`0.9.0+10`, Play Store upgrade-compatible universal and split APKs), Windows Inno Setup installer (automatic Private/Public firewall rule and *Send to* shortcut) plus portable `.zip`, Linux `.deb` package (`Recommends: libmpv2 | libmpv1`, desktop launcher & icons) plus portable `.tar.gz`, and `SHA256SUMS.txt`.
- **CLI (`xfer`)**: `send`, `recv`, `pair`, `node`, `ctl`, `trust`, `name`, `share`, `bench`, `report`, `bundle`, and `id`.

### Security
- PIN and Bluetooth pairing cryptography (`pkg/pake`, `pkg/pairing/ble.go`) is awaiting independent external review (Gate G4, see [docs/medxfer-g4-dossier-revue.md](docs/medxfer-g4-dossier-revue.md)). QR code pairing is recommended for maximum security.
- External Android `ACTION_SEND` URIs are strictly restricted to external `content://` authorities (rejecting `file://` and app-owned authorities, `ID-06`).

[Unreleased]: https://github.com/Medboy224/medXfer/compare/v0.9.0-beta...HEAD
[0.9.0-beta]: https://github.com/Medboy224/medXfer/releases/tag/v0.9.0-beta
