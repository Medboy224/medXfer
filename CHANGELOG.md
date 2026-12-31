# Changelog

All notable changes to **medXfer** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and medXfer uses [Semantic Versioning](https://semver.org/).

## [0.9.0-beta] - Unreleased

First public beta release for Android (`com.exansial.medxfer`), Windows (x64), Linux (x64), and CLI (`xfer`).

### Added
- **Encrypted local transfer core (Go)**: mutual TLS 1.3 with pinned ECDSA P-256 identities, chunked SHA-256 verification, crash-safe `.part` + `MXST` journal storage confined with `os.Root`, automatic disk-full pause/resume, and multi-stream scheduling.
- **Pairing & discovery**: QR code, 6-digit PIN (channel-bound CPace `draft-irtf-cfrg-cpace-21`), mDNS + UDP beacon discovery, Bluetooth LE discovery with automatic 5 GHz Wi-Fi Direct/hotspot handoff, and opt-in mutual trust.
- **Web Share v2**: temporary HTTPS portal with dual QR (Wi-Fi + Web Share URL), 6-digit PIN fallback, guest uploads confined by `os.Root`, and one-tap self-sharing of the medXfer APK.
- **Automatic English receive categories**: flat files sorted into `Images/`, `Videos/`, `Audio/`, `Apps/`, `Documents/`, `Other/`, and sent folders preserved under `Folders/<name>/` without timestamped wrappers.
- **Flutter "Version 4" UI**: dark/light/AMOLED themes, 4 accents, Archivo font, full-screen file/media explorer with fast thumbnail caching, long-press item info sheets, expandable per-item History navigating directly inside the Files tab.
- **Built-in viewers & background audio**: image viewer with pinch/wheel zoom, dual-engine video player (ExoPlayer + libmpv fallback on Android, Media Foundation on Windows, system libmpv on Linux), PDF reader, persistent `MiniAudioPlayer`, and Android foreground `AudioService` with lock-screen media controls.
- **Beta readiness**: final Android package ID `com.exansial.medxfer` (`0.9.0+10`), Play-compatible split APK `versionCode`, universal APK support, About screen with Gate G4 pre-audit notice and full open-source license registry, and `SECURITY.md`.
- **CLI (`xfer`)**: `send`, `recv`, `pair`, `node`, `ctl`, `trust`, `name`, `share`, `bench`, `report`, `bundle`, and `id`.

### Security
- PIN and Bluetooth pairing cryptography (`pkg/pake`, `pkg/pairing/ble.go`) is awaiting independent external review (Gate G4, see [docs/medxfer-g4-dossier-revue.md](docs/medxfer-g4-dossier-revue.md)). QR code pairing is recommended for maximum security.
